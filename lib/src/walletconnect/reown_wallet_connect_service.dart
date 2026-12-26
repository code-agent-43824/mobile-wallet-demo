import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:reown_walletkit/reown_walletkit.dart';

import '../bitcoin/bitcoin_dapp.dart';
import '../bitcoin/bitcoin_network.dart';
import '../blockchain/network_config.dart';
import '../errors/app_error.dart';
import '../ton/ton_network.dart';
import '../ton/ton_requests.dart';
import 'wallet_connect_service.dart';
import 'wallet_connect_v2.dart';
import 'wc_config.dart';

/// Real relay-backed [WalletConnectService] over `reown_walletkit` (Phase 9
/// chunk 9.2). Maps reown's `ReownWalletKit` + its `Event<T>` callbacks onto our
/// interface and broadcast streams. Android/iOS only (reown isn't supported on
/// Windows/desktop) — `MobileWalletDemoApp` only selects this on mobile when a
/// `WC_PROJECT_ID` is configured; otherwise the `UnavailableWalletConnectService`
/// is used and the `FakeWalletConnectService` drives tests.
///
/// Only the integration is here; it can't be unit-tested without a live relay,
/// so correctness of the *flows* is covered by the fake + the inbound coordinator
/// tests, and this path is validated by on-device dogfooding.
class ReownWalletConnectService
    implements TonWalletConnectService, BitcoinWalletConnectService {
  ReownWalletConnectService({
    String? projectId,
    PairingMetadata? metadata,
    @visibleForTesting String relayUrl = ReownConstants.DEFAULT_RELAY_URL,
  }) : _projectId = projectId ?? wcProjectId,
       _metadata = metadata ?? _defaultMetadata,
       _relayUrl = relayUrl;

  /// Wraps an already created [kit], skipping [init]'s relay connection, so
  /// tests can stand in for the dApp side.
  @visibleForTesting
  ReownWalletConnectService.withKit(IReownWalletKit kit, {bool listen = false})
    : _projectId = 'test',
      _metadata = _defaultMetadata,
      _relayUrl = ReownConstants.DEFAULT_RELAY_URL,
      _kit = kit {
    if (listen) _subscribe(kit);
  }

  static const PairingMetadata _defaultMetadata = PairingMetadata(
    name: 'Wallet Demo',
    description: 'Flutter Ethereum, TON and Bitcoin wallet demo.',
    url: 'https://github.com/code-agent-43824/mobile-wallet-demo',
    icons: <String>['https://avatars.githubusercontent.com/u/37784886'],
  );

  final String _projectId;
  final PairingMetadata _metadata;
  final String _relayUrl;

  IReownWalletKit? _kit;
  Future<void>? _initializing;
  Future<void>? _reconnecting;
  bool _disposed = false;
  bool _subscribed = false;

  final StreamController<WalletConnectSessionProposal> _proposals =
      StreamController<WalletConnectSessionProposal>.broadcast();
  final StreamController<WalletConnectRequest> _requests =
      StreamController<WalletConnectRequest>.broadcast();
  final StreamController<List<WalletConnectSession>> _sessions =
      StreamController<List<WalletConnectSession>>.broadcast();
  final StreamController<WalletConnectRelayState> _relay =
      StreamController<WalletConnectRelayState>.broadcast();
  WalletConnectRelayState? _announcedRelay;
  final _ton = _SideChannel('ton');
  final _bitcoin = _SideChannel('bip122');
  late final List<_SideChannel> _sides = [_ton, _bitcoin];

  /// Keeps the original reown proposal data (by id) so [approveSession] can
  /// build the response namespaces (chains/methods/events) faithfully.
  final Map<int, ProposalData> _pendingProposals = <int, ProposalData>{};

  @override
  bool get isAvailable => _projectId.isNotEmpty;

  @override
  WalletConnectRelayState get relayState {
    if (_initializing != null || _reconnecting != null) {
      return WalletConnectRelayState.connecting;
    }
    return _kit?.core.relayClient.isConnected ?? false
        ? WalletConnectRelayState.ready
        : WalletConnectRelayState.offline;
  }

  @override
  Stream<WalletConnectRelayState> get relayStateChanges => _relay.stream;

  /// Reown announces a connection and a failed attempt, but a socket the
  /// other side closed only shows in `isConnected`, so its heartbeat, which
  /// brings such a socket back, is listened to as well.
  void _relayChanged([Object? _]) {
    final state = relayState;
    if (_relay.isClosed || state == _announcedRelay) return;
    _announcedRelay = state;
    _relay.add(state);
  }

  @override
  Future<void> reconnect() {
    final kit = _kit;
    if (kit == null) return init();
    final running = _reconnecting ??= _connectRelay(kit);
    _relayChanged();
    return running;
  }

  Future<void> _connectRelay(IReownWalletKit kit) async {
    try {
      // Reports a failure through its error event, not by throwing.
      await kit.core.relayClient.connect();
    } finally {
      _reconnecting = null;
      _relayChanged();
    }
  }

  @override
  Future<void> init() {
    if (_kit != null) return Future<void>.value();
    final running = _initializing ??= _initialize();
    _relayChanged();
    return running;
  }

  Future<void> _initialize() async {
    try {
      final kit = await ReownWalletKit.createInstance(
        projectId: _projectId,
        relayUrl: _relayUrl,
        metadata: _metadata,
      );
      if (_disposed) return;
      _subscribe(kit);
      _kit = kit;
      _emitSessions();
    } catch (_) {
      // Init failure: stay constructed but inert, with [relayState] offline;
      // [reconnect] starts over.
    } finally {
      _initializing = null;
      _relayChanged();
    }
  }

  void _subscribe(IReownWalletKit kit) {
    kit.onSessionProposal.subscribe(_onProposal);
    kit.onSessionRequest.subscribe(_onRequest);
    kit.onSessionConnect.subscribe(_onSessionConnect);
    kit.onSessionDelete.subscribe(_onSessionDelete);
    final core = kit.core;
    core.relayClient.onRelayClientConnect.subscribe(_relayChanged);
    core.relayClient.onRelayClientDisconnect.subscribe(_relayChanged);
    core.relayClient.onRelayClientError.subscribe(_relayChanged);
    core.heartbeat.onPulse.subscribe(_relayChanged);
    _subscribed = true;
  }

  IReownWalletKit _requireKit() {
    final kit = _kit;
    if (kit == null) {
      throw const WalletConnectServiceException.coded(
        AppErrorCode.wcNotInitialized,
      );
    }
    return kit;
  }

  @override
  Future<void> pair({required String uri}) async {
    final Uri parsed;
    try {
      parsed = Uri.parse(uri.trim());
    } on FormatException {
      throw const WalletConnectServiceException.coded(
        AppErrorCode.wcInvalidUri,
      );
    }
    await _pair(parsed);
  }

  /// How long the relay may take to answer a pairing; it usually needs well
  /// under a second.
  static const Duration _relayAnswerTimeout = Duration(seconds: 10);

  /// Pairs over a link that answers. A phone that moved from mobile data to
  /// Wi-Fi can keep a socket that looks open and carries nothing; Reown waits
  /// on it without end. It stores the pairing before it asks the relay, and
  /// follows every stored one again on a new link.
  Future<void> _pair(Uri uri) async {
    final kit = await _connectedKit();
    try {
      await kit.pair(uri: uri).timeout(_relayAnswerTimeout);
    } on TimeoutException {
      await kit.core.relayClient.disconnect();
      await _connectedKit();
    }
  }

  /// The kit with its relay link up. Reown accepts a pairing without one and
  /// loses it silently.
  Future<IReownWalletKit> _connectedKit() async {
    if (relayState != WalletConnectRelayState.ready) await reconnect();
    if (relayState != WalletConnectRelayState.ready) {
      throw const WalletConnectServiceException.coded(
        AppErrorCode.wcNotInitialized,
      );
    }
    return _requireKit();
  }

  @override
  Future<void> pairTon(String uri) => _pairSide(_ton, uri);

  @override
  Future<void> pairBitcoin(String uri) => _pairSide(_bitcoin, uri);

  /// Pairs from a TON or Bitcoin page: the proposal that comes over this
  /// pairing goes to that page whatever namespaces it names.
  Future<void> _pairSide(_SideChannel side, String uri) async {
    final parsed = Uri.tryParse(uri.trim());
    final identity = parsed?.path.split('@');
    if (parsed == null ||
        parsed.scheme != 'wc' ||
        identity == null ||
        identity.length != 2 ||
        identity[0].isEmpty ||
        identity[1] != '2') {
      throw const WalletConnectServiceException.coded(
        AppErrorCode.wcInvalidUri,
      );
    }
    side.pairings.add(identity.first);
    try {
      await _pair(parsed);
    } catch (_) {
      side.pairings.remove(identity.first);
      rethrow;
    }
  }

  @override
  Stream<WalletConnectSessionProposal> get sessionProposals =>
      _proposals.stream;

  @override
  Future<WalletConnectSession> approveSession({
    required WalletConnectSessionProposal proposal,
    required List<String> accounts,
  }) => _approve(proposal, accounts);

  @override
  Future<WalletConnectSession> approveTonSession({
    required WalletConnectSessionProposal proposal,
    required String account,
    required String publicKey,
    required String stateInit,
  }) => _approve(
    proposal,
    [account],
    properties: {'ton_getPublicKey': publicKey, 'ton_getStateInit': stateInit},
  );

  @override
  Future<WalletConnectSession> approveBitcoinSession({
    required WalletConnectSessionProposal proposal,
    required String account,
    required List<Map<String, Object>> addresses,
  }) async {
    final session = await _approve(
      proposal,
      [account],
      properties: {bitcoinAddressesProperty: jsonEncode(addresses)},
    );
    final parts = account.split(':');
    await announceBitcoinAddresses(
      topic: session.topic,
      chainId: '${parts[0]}:${parts[1]}',
      addresses: addresses,
    );
    return session;
  }

  @override
  Future<void> announceBitcoinAddresses({
    required String topic,
    required String chainId,
    required List<Map<String, Object>> addresses,
  }) async {
    final kit = _kit;
    final namespace = kit?.getActiveSessions()[topic]?.namespaces['bip122'];
    if (kit == null ||
        namespace == null ||
        !namespace.events.contains(bitcoinAddressesChanged)) {
      return;
    }
    // Sent without waiting, as chainChanged: @walletconnect/sign-client
    // never acknowledges a session event (see switchSessionChain).
    kit
        .emitSessionEvent(
          topic: topic,
          chainId: chainId,
          event: SessionEventParams(
            name: bitcoinAddressesChanged,
            data: addresses,
          ),
        )
        .ignore();
  }

  Future<WalletConnectSession> _approve(
    WalletConnectSessionProposal proposal,
    List<String> accounts, {
    Map<String, String>? properties,
  }) async {
    final data = _pendingProposals[proposal.id];
    if (data == null) {
      throw const WalletConnectServiceException.coded(
        AppErrorCode.wcProposalExpired,
      );
    }
    final response = await _requireKit().approveSession(
      id: proposal.id,
      namespaces: _approvedNamespaces(data, accounts),
      sessionProperties: properties,
    );
    _pendingProposals.remove(proposal.id);
    for (final side in _sides) {
      side.proposalIds.remove(proposal.id);
    }
    final session = response.session;
    _emitSessions();
    if (session == null) {
      throw const WalletConnectServiceException.coded(
        AppErrorCode.wcRelayNoSession,
      );
    }
    return _mapSession(session);
  }

  @override
  Future<void> rejectSession({
    required WalletConnectSessionProposal proposal,
    String? reason,
  }) async {
    _pendingProposals.remove(proposal.id);
    for (final side in _sides) {
      if (side.proposalIds.remove(proposal.id)) side.emit();
    }
    final kit = _kit;
    if (kit == null) {
      return;
    }
    await kit.rejectSession(
      id: proposal.id,
      reason: ReownSignError(
        code: 5000,
        message: reason ?? DappErrorText.userRejected,
      ),
    );
  }

  @override
  List<WalletConnectSession> get activeSessions {
    final kit = _kit;
    if (kit == null) {
      return const <WalletConnectSession>[];
    }
    return kit
        .getActiveSessions()
        .values
        .where((value) => !_sides.any((side) => side.ownsSession(value)))
        .map(_mapSession)
        .toList();
  }

  @override
  Stream<void> get tonChanges => _ton.changes.stream;

  @override
  List<WalletConnectSessionProposal> get tonProposals => _proposalsOf(_ton);

  @override
  List<WalletConnectSession> get tonSessions => _sessionsOf(_ton);

  @override
  List<WalletConnectRequest> get tonRequests =>
      List.unmodifiable(_ton.requests);

  @override
  Stream<void> get bitcoinChanges => _bitcoin.changes.stream;

  @override
  List<WalletConnectSessionProposal> get bitcoinProposals =>
      _proposalsOf(_bitcoin);

  @override
  List<WalletConnectSession> get bitcoinSessions => _sessionsOf(_bitcoin);

  @override
  List<WalletConnectRequest> get bitcoinRequests =>
      List.unmodifiable(_bitcoin.requests);

  List<WalletConnectSessionProposal> _proposalsOf(_SideChannel side) => [
    for (final id in side.proposalIds)
      if (_pendingProposals[id] case final ProposalData proposal)
        _mapProposal(id, proposal),
  ];

  List<WalletConnectSession> _sessionsOf(_SideChannel side) =>
      (_kit?.getActiveSessions().values ?? const <SessionData>[])
          .where(side.ownsSession)
          .map(_mapSession)
          .toList();

  @override
  Stream<List<WalletConnectSession>> get sessionsChanges => _sessions.stream;

  @override
  Stream<WalletConnectRequest> get requests => _requests.stream;

  @override
  Future<void> respondResult({
    required WalletConnectRequest request,
    required Object result,
  }) async {
    _removeSideRequest(request);
    final JsonRpcResponse response = JsonRpcResponse(
      id: request.id,
      jsonrpc: '2.0',
      result: result,
    );
    await _requireKit().respondSessionRequest(
      topic: request.topic,
      response: response,
    );
  }

  @override
  Future<void> respondError({
    required WalletConnectRequest request,
    required int code,
    required String message,
  }) async {
    _removeSideRequest(request);
    final JsonRpcResponse response = JsonRpcResponse(
      id: request.id,
      jsonrpc: '2.0',
      error: JsonRpcError(code: code, message: message),
    );
    await _requireKit().respondSessionRequest(
      topic: request.topic,
      response: response,
    );
  }

  @override
  Future<void> switchSessionChain({
    required String topic,
    required int chainId,
  }) async {
    final kit = _requireKit();
    final session = kit.getActiveSessions()[topic];
    final namespace = session?.namespaces['eip155'];
    if (session == null || namespace == null || namespace.accounts.isEmpty) {
      throw const WalletConnectServiceException.coded(
        AppErrorCode.wcRelayNoSession,
      );
    }
    final chain = 'eip155:$chainId';
    final chains = namespace.chains ?? <String>[];
    if (!chains.contains(chain)) {
      // The session's account is the same on every EVM chain.
      final address = namespace.accounts.first.split(':').last;
      await kit.updateSession(
        topic: topic,
        namespaces: <String, Namespace>{
          ...session.namespaces,
          'eip155': Namespace(
            chains: <String>[...chains, chain],
            accounts: <String>[...namespace.accounts, '$chain:$address'],
            methods: namespace.methods,
            events: namespace.events,
          ),
        },
      );
    }
    if (namespace.events.contains('chainChanged')) {
      // Reown waits for the peer's reply to everything it sends, but
      // @walletconnect/sign-client acknowledges a session update and never
      // answers a session event. Awaiting the event left the switch request
      // unanswered and the request queue stuck, so it is sent without waiting.
      kit
          .emitSessionEvent(
            topic: topic,
            chainId: chain,
            event: SessionEventParams(name: 'chainChanged', data: chainId),
          )
          .ignore();
    }
    _emitSessions();
  }

  @override
  Future<void> disconnect({required String topic}) async {
    final kit = _kit;
    if (kit == null) {
      return;
    }
    await kit.disconnectSession(
      topic: topic,
      reason: const ReownSignError(
        code: 6000,
        message: DappErrorText.disconnected,
      ),
    );
    _emitSessions();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    final kit = _kit;
    if (kit != null && _subscribed) {
      kit.onSessionProposal.unsubscribe(_onProposal);
      kit.onSessionRequest.unsubscribe(_onRequest);
      kit.onSessionConnect.unsubscribe(_onSessionConnect);
      kit.onSessionDelete.unsubscribe(_onSessionDelete);
      final core = kit.core;
      core.relayClient.onRelayClientConnect.unsubscribe(_relayChanged);
      core.relayClient.onRelayClientDisconnect.unsubscribe(_relayChanged);
      core.relayClient.onRelayClientError.unsubscribe(_relayChanged);
      core.heartbeat.onPulse.unsubscribe(_relayChanged);
    }
    await _proposals.close();
    await _requests.close();
    await _sessions.close();
    await _relay.close();
    for (final side in _sides) {
      await side.changes.close();
    }
  }

  // --- reown event handlers ---

  void _onProposal(SessionProposalEvent event) {
    _pendingProposals[event.id] = event.params;
    // A pairing made on a page claims its proposal before the namespaces do.
    final side =
        _sides
            .where((side) => side.pairings.remove(event.params.pairingTopic))
            .firstOrNull ??
        _sides.where((side) => side.proposedOnly(event.params)).firstOrNull;
    if (side != null) {
      if (!_validSideOrigin(event)) {
        final proposal = _mapProposal(event.id, event.params);
        unawaited(
          rejectSession(
            proposal: proposal,
            reason: 'The dApp origin could not be verified.',
          ).catchError((Object _) {}),
        );
        return;
      }
      side.proposalIds.add(event.id);
      side.emit();
    } else if (!_proposals.isClosed) {
      _proposals.add(_mapProposal(event.id, event.params));
    }
  }

  static bool _validSideOrigin(SessionProposalEvent event) {
    final context = event.verifyContext;
    if (context == null) return true;
    if (context.validation.invalid ||
        context.validation.scam ||
        context.isScam == true) {
      return false;
    }
    if (!context.validation.valid) return true;
    final origin = Uri.tryParse(context.origin);
    final declared = Uri.tryParse(event.params.proposer.metadata.url);
    return origin != null &&
        declared != null &&
        origin.scheme == 'https' &&
        declared.scheme == 'https' &&
        origin.host == declared.host &&
        origin.port == declared.port;
  }

  void _onRequest(SessionRequestEvent event) {
    final request = _mapRequest(event);
    final side = _sides.where((side) => side.owns(request.chainId)).firstOrNull;
    if (side != null) {
      if (!side.requests.any(
        (value) => value.id == request.id && value.topic == request.topic,
      )) {
        side.requests.add(request);
        side.emit();
      }
    } else if (!_requests.isClosed) {
      _requests.add(request);
    }
  }

  void _onSessionConnect(SessionConnect event) => _emitSessions();

  void _onSessionDelete(SessionDelete event) {
    for (final side in _sides) {
      side.requests.removeWhere((request) => request.topic == event.topic);
    }
    _emitSessions();
  }

  void _emitSessions() {
    if (!_sessions.isClosed) {
      _sessions.add(activeSessions);
    }
    for (final side in _sides) {
      side.emit();
    }
  }

  void _removeSideRequest(WalletConnectRequest request) {
    for (final side in _sides) {
      if (side.requests.remove(request)) side.emit();
    }
  }

  // --- mapping helpers ---

  WalletConnectPeer _mapPeer(PairingMetadata m) {
    return WalletConnectPeer(
      name: m.name,
      url: m.url,
      description: m.description,
      iconUrl: m.icons.isNotEmpty ? m.icons.first : null,
    );
  }

  WalletConnectSessionProposal _mapProposal(int id, ProposalData data) {
    final chains = <String>{};
    final methods = <String>{};
    void collect(String key, RequiredNamespace ns) {
      final nsChains = ns.chains;
      if (nsChains != null) {
        chains.addAll(nsChains);
      } else if (key.contains(':')) {
        chains.add(key);
      }
      methods.addAll(ns.methods);
    }

    data.requiredNamespaces.forEach(collect);
    data.optionalNamespaces.forEach(collect);
    return WalletConnectSessionProposal(
      id: id,
      pairingTopic: data.pairingTopic,
      peer: _mapPeer(data.proposer.metadata),
      requiredChains: chains.toList(),
      requiredMethods: methods.toList(),
    );
  }

  WalletConnectSession _mapSession(SessionData s) {
    final chains = <String>{};
    final accounts = <String>{};
    s.namespaces.forEach((key, ns) {
      accounts.addAll(ns.accounts);
      final nsChains = ns.chains;
      if (nsChains != null) {
        chains.addAll(nsChains);
      }
      for (final account in ns.accounts) {
        final parts = account.split(':');
        if (parts.length >= 2) {
          chains.add('${parts[0]}:${parts[1]}');
        }
      }
    });
    return WalletConnectSession(
      topic: s.topic,
      peer: _mapPeer(s.peer.metadata),
      chains: chains.toList(),
      accounts: accounts.toList(),
      connectedAtUtc: DateTime.now().toUtc(),
    );
  }

  WalletConnectRequest _mapRequest(SessionRequestEvent event) {
    final params = event.params;
    return WalletConnectRequest(
      id: event.id,
      topic: event.topic,
      chainId: event.chainId,
      method: event.method,
      params: params is List ? List<Object?>.from(params) : <Object?>[params],
    );
  }

  /// Builds the approval namespaces from the original proposal, attaching the
  /// wallet's CAIP-10 [accounts] to each namespace by chain/prefix.
  Map<String, Namespace> _approvedNamespaces(
    ProposalData data,
    List<String> accounts,
  ) => const WalletConnectNamespacePolicy().build(
    requiredNamespaces: data.requiredNamespaces,
    optionalNamespaces: data.optionalNamespaces,
    accounts: accounts,
  );
}

/// One namespace handled on its own page — `ton` or `bip122` — beside the
/// EVM connections: its pairings, proposals and requests.
class _SideChannel {
  _SideChannel(this.namespace);

  final String namespace;
  final changes = StreamController<void>.broadcast();
  final pairings = <String>{};
  final proposalIds = <int>{};
  final requests = <WalletConnectRequest>[];

  bool owns(String key) => key == namespace || key.startsWith('$namespace:');

  bool ownsSession(SessionData data) => data.namespaces.keys.any(owns);

  bool proposedOnly(ProposalData data) {
    final namespaces = data.requiredNamespaces.isEmpty
        ? data.optionalNamespaces
        : data.requiredNamespaces;
    return namespaces.isNotEmpty && namespaces.keys.every(owns);
  }

  void emit() {
    if (!changes.isClosed) changes.add(null);
  }
}

/// Pure namespace policy kept outside the relay client so required rejection
/// and optional filtering are regression-testable without a live pairing.
class WalletConnectNamespacePolicy {
  const WalletConnectNamespacePolicy();

  Map<String, Namespace> build({
    required Map<String, RequiredNamespace> requiredNamespaces,
    required Map<String, RequiredNamespace> optionalNamespaces,
    required List<String> accounts,
  }) {
    // TON and Bitcoin sessions carry only their own namespace; anything else
    // is an EVM session.
    final side = <String>['ton', 'bip122']
        .where(
          (name) =>
              accounts.isNotEmpty &&
              accounts.every((account) => account.startsWith('$name:')),
        )
        .firstOrNull;
    bool named(String caipId) =>
        accounts.any((account) => account.startsWith('$caipId:'));
    final supportedChains = switch (side) {
      'ton' => {
        for (final network in TonNetwork.values)
          if (named(network.caipId)) network.caipId,
      },
      'bip122' => {
        for (final chain in BitcoinChain.values)
          if (named(chain.caipId)) chain.caipId,
      },
      _ => <String>{
        for (final config in evmNetworkConfigs.values)
          'eip155:${config.chainId}',
      },
    };
    final supportedMethods = switch (side) {
      'ton' =>
        TonDappMethod.values.map((method) => method.walletConnect).toSet(),
      'bip122' =>
        BitcoinDappMethod.values.map((method) => method.walletConnect).toSet(),
      _ => WalletConnectV2RequestCodec.supportedMethods,
    };
    // EVM events pass as asked; TON sends none, Bitcoin only its own.
    final supportedEvents = switch (side) {
      'ton' => const <String>{},
      'bip122' => const {bitcoinAddressesChanged},
      _ => null,
    };
    final approved = <String, _ApprovedNamespace>{};

    requiredNamespaces.forEach((key, namespace) {
      final chains = _namespaceChains(
        key,
        namespace,
        side: side,
        sideChains: supportedChains,
      );
      final unsupportedChains = chains.difference(supportedChains);
      final unsupportedMethods = namespace.methods
          .where((method) => !supportedMethods.contains(method))
          .toList();
      if (unsupportedChains.isNotEmpty ||
          unsupportedMethods.isNotEmpty ||
          (side != null &&
              (chains.isEmpty ||
                  !namespace.events.every(supportedEvents!.contains)))) {
        throw WalletConnectServiceException.coded(
          AppErrorCode.wcUnsupportedNamespaces,
          <String, Object>{
            'chains': unsupportedChains.isEmpty
                ? '—'
                : unsupportedChains.join(', '),
            'methods': unsupportedMethods.isEmpty
                ? '—'
                : unsupportedMethods.join(', '),
          },
        );
      }
      approved
          .putIfAbsent(side ?? key, _ApprovedNamespace.new)
          .add(
            chains: chains,
            methods: namespace.methods,
            events: namespace.events,
          );
    });

    optionalNamespaces.forEach((key, namespace) {
      final chains = _namespaceChains(
        key,
        namespace,
        side: side,
        sideChains: supportedChains,
      ).intersection(supportedChains);
      final methods = namespace.methods
          .where(supportedMethods.contains)
          .toList();
      if (chains.isEmpty || methods.isEmpty) {
        return;
      }
      approved
          .putIfAbsent(side ?? key, _ApprovedNamespace.new)
          .add(
            chains: chains,
            methods: methods,
            events: supportedEvents == null
                ? namespace.events
                : namespace.events.where(supportedEvents.contains),
          );
    });

    if (side != null && approved.isEmpty) {
      throw WalletConnectServiceException.coded(
        AppErrorCode.wcUnsupportedNamespaces,
        {'chains': side, 'methods': '—'},
      );
    }
    return <String, Namespace>{
      for (final entry in approved.entries)
        entry.key: Namespace(
          accounts: accounts.where((account) {
            final parts = account.split(':');
            final chain = parts.length >= 2
                ? '${parts[0]}:${parts[1]}'
                : account;
            return entry.value.chains.contains(chain);
          }).toList(),
          methods: entry.value.methods.toList(),
          events: entry.value.events.toList(),
          chains: entry.value.chains.toList(),
        ),
    };
  }

  /// The chains [namespace] names; a bare `ton` or `bip122` key without
  /// chains means every chain the wallet offers there.
  Set<String> _namespaceChains(
    String key,
    RequiredNamespace namespace, {
    required String? side,
    required Set<String> sideChains,
  }) =>
      (namespace.chains ??
              <String>[
                if (key.contains(':')) key else if (key == side) ...sideChains,
              ])
          .toSet();
}

class _ApprovedNamespace {
  final Set<String> chains = <String>{};
  final Set<String> methods = <String>{};
  final Set<String> events = <String>{};

  void add({
    required Iterable<String> chains,
    required Iterable<String> methods,
    required Iterable<String> events,
  }) {
    this.chains.addAll(chains);
    this.methods.addAll(methods);
    this.events.addAll(events);
  }
}
