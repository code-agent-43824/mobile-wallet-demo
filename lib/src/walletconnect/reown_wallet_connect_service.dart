import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:reown_walletkit/reown_walletkit.dart';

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
class ReownWalletConnectService implements TonWalletConnectService {
  ReownWalletConnectService({String? projectId, PairingMetadata? metadata})
    : _projectId = projectId ?? wcProjectId,
      _metadata = metadata ?? _defaultMetadata;

  /// Wraps an already created [kit], skipping [init]'s relay connection, so
  /// tests can stand in for the dApp side.
  @visibleForTesting
  ReownWalletConnectService.withKit(IReownWalletKit kit, {bool listen = false})
    : _projectId = 'test',
      _metadata = _defaultMetadata,
      _kit = kit {
    if (listen) _subscribe(kit);
  }

  static const PairingMetadata _defaultMetadata = PairingMetadata(
    name: 'Wallet Demo',
    description: 'Flutter Ethereum and TON wallet demo.',
    url: 'https://github.com/code-agent-43824/mobile-wallet-demo',
    icons: <String>['https://avatars.githubusercontent.com/u/37784886'],
  );

  final String _projectId;
  final PairingMetadata _metadata;

  IReownWalletKit? _kit;
  Future<void>? _initializing;
  bool _disposed = false;
  bool _subscribed = false;

  final StreamController<WalletConnectSessionProposal> _proposals =
      StreamController<WalletConnectSessionProposal>.broadcast();
  final StreamController<WalletConnectRequest> _requests =
      StreamController<WalletConnectRequest>.broadcast();
  final StreamController<List<WalletConnectSession>> _sessions =
      StreamController<List<WalletConnectSession>>.broadcast();
  final _tonChanges = StreamController<void>.broadcast();
  final _tonPairings = <String>{};
  final _tonProposalIds = <int>{};
  final _tonRequests = <WalletConnectRequest>[];

  /// Keeps the original reown proposal data (by id) so [approveSession] can
  /// build the response namespaces (chains/methods/events) faithfully.
  final Map<int, ProposalData> _pendingProposals = <int, ProposalData>{};

  @override
  bool get isAvailable => _projectId.isNotEmpty;

  @override
  Future<void> init() =>
      _kit != null ? Future<void>.value() : _initializing ??= _initialize();

  Future<void> _initialize() async {
    try {
      final kit = await ReownWalletKit.createInstance(
        projectId: _projectId,
        metadata: _metadata,
      );
      if (_disposed) return;
      _subscribe(kit);
      _kit = kit;
      _emitSessions();
    } catch (_) {
      // Relay unreachable / init failure: stay constructed but inert. The UI
      // shows availability from [isAvailable]; pair/respond then surface a clear
      // error rather than crashing the (unawaited) init.
    } finally {
      _initializing = null;
    }
  }

  void _subscribe(IReownWalletKit kit) {
    kit.onSessionProposal.subscribe(_onProposal);
    kit.onSessionRequest.subscribe(_onRequest);
    kit.onSessionConnect.subscribe(_onSessionConnect);
    kit.onSessionDelete.subscribe(_onSessionDelete);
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
    await _requireKit().pair(uri: parsed);
  }

  @override
  Future<void> pairTon(String uri) async {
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
    await init();
    _tonPairings.add(identity.first);
    try {
      await _requireKit().pair(uri: parsed);
    } catch (_) {
      _tonPairings.remove(identity.first);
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
    _tonProposalIds.remove(proposal.id);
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
    if (_tonProposalIds.remove(proposal.id)) _emitTon();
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
        .where((value) => !_isTonSession(value))
        .map(_mapSession)
        .toList();
  }

  @override
  Stream<void> get tonChanges => _tonChanges.stream;

  @override
  List<WalletConnectSessionProposal> get tonProposals => [
    for (final id in _tonProposalIds)
      if (_pendingProposals[id] case final ProposalData proposal)
        _mapProposal(id, proposal),
  ];

  @override
  List<WalletConnectSession> get tonSessions =>
      (_kit?.getActiveSessions().values ?? const <SessionData>[])
          .where(_isTonSession)
          .map(_mapSession)
          .toList();

  @override
  List<WalletConnectRequest> get tonRequests => List.unmodifiable(_tonRequests);

  @override
  Stream<List<WalletConnectSession>> get sessionsChanges => _sessions.stream;

  @override
  Stream<WalletConnectRequest> get requests => _requests.stream;

  @override
  Future<void> respondResult({
    required WalletConnectRequest request,
    required Object result,
  }) async {
    _removeTonRequest(request);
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
    _removeTonRequest(request);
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
    }
    await _proposals.close();
    await _requests.close();
    await _sessions.close();
    await _tonChanges.close();
  }

  // --- reown event handlers ---

  void _onProposal(SessionProposalEvent event) {
    _pendingProposals[event.id] = event.params;
    if (_tonPairings.remove(event.params.pairingTopic) ||
        _proposesTonOnly(event.params)) {
      if (!_validTonOrigin(event)) {
        final proposal = _mapProposal(event.id, event.params);
        unawaited(
          rejectSession(
            proposal: proposal,
            reason: 'The dApp origin could not be verified.',
          ).catchError((Object _) {}),
        );
        return;
      }
      _tonProposalIds.add(event.id);
      _emitTon();
    } else if (!_proposals.isClosed) {
      _proposals.add(_mapProposal(event.id, event.params));
    }
  }

  static bool _validTonOrigin(SessionProposalEvent event) {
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
    if (request.chainId.startsWith('ton:')) {
      if (!_tonRequests.any(
        (value) => value.id == request.id && value.topic == request.topic,
      )) {
        _tonRequests.add(request);
        _emitTon();
      }
    } else if (!_requests.isClosed) {
      _requests.add(request);
    }
  }

  void _onSessionConnect(SessionConnect event) => _emitSessions();

  void _onSessionDelete(SessionDelete event) {
    _tonRequests.removeWhere((request) => request.topic == event.topic);
    _emitSessions();
  }

  void _emitSessions() {
    if (!_sessions.isClosed) {
      _sessions.add(activeSessions);
    }
    _emitTon();
  }

  void _emitTon() {
    if (!_tonChanges.isClosed) _tonChanges.add(null);
  }

  void _removeTonRequest(WalletConnectRequest request) {
    if (_tonRequests.remove(request)) _emitTon();
  }

  static bool _isTonSession(SessionData data) =>
      data.namespaces.keys.any((key) => key == 'ton' || key.startsWith('ton:'));

  static bool _proposesTonOnly(ProposalData data) {
    final namespaces = data.requiredNamespaces.isEmpty
        ? data.optionalNamespaces
        : data.requiredNamespaces;
    return namespaces.isNotEmpty &&
        namespaces.keys.every((key) => key == 'ton' || key.startsWith('ton:'));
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

/// Pure namespace policy kept outside the relay client so required rejection
/// and optional filtering are regression-testable without a live pairing.
class WalletConnectNamespacePolicy {
  const WalletConnectNamespacePolicy();

  Map<String, Namespace> build({
    required Map<String, RequiredNamespace> requiredNamespaces,
    required Map<String, RequiredNamespace> optionalNamespaces,
    required List<String> accounts,
  }) {
    final ton =
        accounts.isNotEmpty &&
        accounts.every((account) => account.startsWith('ton:'));
    final supportedChains = ton
        ? {
            for (final network in TonNetwork.values)
              if (accounts.any(
                (account) => account.startsWith('${network.caipId}:'),
              ))
                network.caipId,
          }
        : <String>{
            for (final config in evmNetworkConfigs.values)
              'eip155:${config.chainId}',
          };
    final supportedMethods = ton
        ? TonDappMethod.values.map((method) => method.walletConnect).toSet()
        : WalletConnectV2RequestCodec.supportedMethods;
    final approved = <String, _ApprovedNamespace>{};

    requiredNamespaces.forEach((key, namespace) {
      final chains = _namespaceChains(
        key,
        namespace,
        defaultTonChains: ton ? supportedChains : const {},
      );
      final unsupportedChains = chains.difference(supportedChains);
      final unsupportedMethods = namespace.methods
          .where((method) => !supportedMethods.contains(method))
          .toList();
      if (unsupportedChains.isNotEmpty ||
          unsupportedMethods.isNotEmpty ||
          (ton && (chains.isEmpty || namespace.events.isNotEmpty))) {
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
          .putIfAbsent(ton ? 'ton' : key, _ApprovedNamespace.new)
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
        defaultTonChains: ton ? supportedChains : const {},
      ).intersection(supportedChains);
      final methods = namespace.methods
          .where(supportedMethods.contains)
          .toList();
      if (chains.isEmpty || methods.isEmpty) {
        return;
      }
      approved
          .putIfAbsent(ton ? 'ton' : key, _ApprovedNamespace.new)
          .add(
            chains: chains,
            methods: methods,
            events: ton ? const [] : namespace.events,
          );
    });

    if (ton && approved.isEmpty) {
      throw const WalletConnectServiceException.coded(
        AppErrorCode.wcUnsupportedNamespaces,
        {'chains': 'ton', 'methods': '—'},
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

  Set<String> _namespaceChains(
    String key,
    RequiredNamespace namespace, {
    required Set<String> defaultTonChains,
  }) =>
      (namespace.chains ??
              <String>[
                if (key.contains(':'))
                  key
                else if (key == 'ton')
                  ...defaultTonChains,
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
