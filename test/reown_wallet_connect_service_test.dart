import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/transactions/transaction_service.dart';
import 'package:mobile_wallet_demo/src/walletconnect/reown_wallet_connect_service.dart';
import 'package:mobile_wallet_demo/src/walletconnect/wallet_connect_inbound.dart';
import 'package:mobile_wallet_demo/src/walletconnect/wallet_connect_service.dart';
import 'package:reown_walletkit/reown_walletkit.dart';

import 'fixtures/reown_relay_fake.dart';

const String _topic = 'session-topic';
const String _address = '0x1111111111111111111111111111111111111111';

/// The wallet's Reown kit as a dApp on `@walletconnect/sign-client` drives it:
/// a session update is acknowledged, a session event never is, so Reown's
/// future for it never completes.
class _SignClientDappKit implements IReownWalletKit {
  _SignClientDappKit(this.session);

  @override
  final FakeReownCore core = FakeReownCore();

  SessionData session;
  final List<Map<String, Namespace>> updates = <Map<String, Namespace>>[];
  final List<({String chainId, SessionEventParams event})> events =
      <({String chainId, SessionEventParams event})>[];
  final List<JsonRpcResponse> responses = <JsonRpcResponse>[];

  @override
  Map<String, SessionData> getActiveSessions() => <String, SessionData>{
    session.topic: session,
  };

  @override
  Future<void> updateSession({
    required String topic,
    required Map<String, Namespace> namespaces,
  }) async {
    updates.add(namespaces);
    session = session.copyWith(namespaces: namespaces);
  }

  @override
  Future<void> emitSessionEvent({
    required String topic,
    required String chainId,
    required SessionEventParams event,
  }) {
    events.add((chainId: chainId, event: event));
    return Completer<void>().future;
  }

  @override
  Future<void> respondSessionRequest({
    required String topic,
    required JsonRpcResponse response,
  }) async {
    responses.add(response);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Unused implements TransactionBroadcaster, NonceProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _TonDappKit extends _SignClientDappKit {
  _TonDappKit() : super(_sepoliaSession());

  final _proposal = Event<SessionProposalEvent>();
  final _request = Event<SessionRequestEvent>();
  final _connect = Event<SessionConnect>();
  final _delete = Event<SessionDelete>();

  @override
  Event<SessionProposalEvent> get onSessionProposal => _proposal;
  @override
  Event<SessionRequestEvent> get onSessionRequest => _request;
  @override
  Event<SessionConnect> get onSessionConnect => _connect;
  @override
  Event<SessionDelete> get onSessionDelete => _delete;

  Map<String, String>? properties;
  late SessionData tonSession;

  @override
  Future<PairingInfo> pair({required Uri uri}) async {
    final topic = uri.path.split('@').first;
    onSessionProposal.broadcast(
      SessionProposalEvent(
        6,
        ProposalData(
          id: 6,
          expiry: 4102444800,
          relays: [Relay('irn')],
          proposer: session.peer,
          requiredNamespaces: const {},
          optionalNamespaces: const {
            'ton': RequiredNamespace(
              chains: ['ton:-239', 'ton:-3'],
              methods: ['ton_sendMessage', 'ton_signData'],
              events: [],
            ),
          },
          pairingTopic: topic,
        ),
      ),
    );
    return PairingInfo(
      topic: topic,
      expiry: 4102444800,
      relay: Relay('irn'),
      active: true,
    );
  }

  @override
  Future<ApproveResponse> approveSession({
    required int id,
    required Map<String, Namespace> namespaces,
    Map<String, String>? sessionProperties,
    String? relayProtocol,
    ProposalRequestsResponses? proposalRequestsResponses,
  }) async {
    expect(id, 6);
    properties = sessionProperties;
    tonSession = session.copyWith(
      topic: 'ton-topic',
      namespaces: namespaces,
      sessionProperties: sessionProperties,
    );
    return ApproveResponse(topic: tonSession.topic, session: tonSession);
  }

  @override
  Map<String, SessionData> getActiveSessions() => {
    session.topic: session,
    if (properties != null) tonSession.topic: tonSession,
  };
}

/// A Bitcoin-only dApp: its proposal names only `bip122`, so it reaches the
/// Bitcoin page without a pairing made there.
class _BitcoinDappKit extends _SignClientDappKit {
  _BitcoinDappKit() : super(_sepoliaSession());

  final _proposal = Event<SessionProposalEvent>();
  final _request = Event<SessionRequestEvent>();
  final _connect = Event<SessionConnect>();
  final _delete = Event<SessionDelete>();

  @override
  Event<SessionProposalEvent> get onSessionProposal => _proposal;
  @override
  Event<SessionRequestEvent> get onSessionRequest => _request;
  @override
  Event<SessionConnect> get onSessionConnect => _connect;
  @override
  Event<SessionDelete> get onSessionDelete => _delete;

  Map<String, String>? properties;
  SessionData? bitcoinSession;

  void propose() => onSessionProposal.broadcast(
    SessionProposalEvent(
      9,
      ProposalData(
        id: 9,
        expiry: 4102444800,
        relays: [Relay('irn')],
        proposer: session.peer,
        requiredNamespaces: const {},
        optionalNamespaces: const {
          'bip122': RequiredNamespace(
            chains: [_bitcoinMainnet, _bitcoinTestnet4],
            methods: [
              'signMessage',
              'signPsbt',
              'sendTransfer',
              'getAccountAddresses',
            ],
            events: ['bip122_addressesChanged'],
          ),
        },
        pairingTopic: 'unrelated-pairing',
      ),
    ),
  );

  @override
  Future<ApproveResponse> approveSession({
    required int id,
    required Map<String, Namespace> namespaces,
    Map<String, String>? sessionProperties,
    String? relayProtocol,
    ProposalRequestsResponses? proposalRequestsResponses,
  }) async {
    expect(id, 9);
    properties = sessionProperties;
    final approved = session.copyWith(
      topic: 'bitcoin-topic',
      namespaces: namespaces,
      sessionProperties: sessionProperties,
    );
    bitcoinSession = approved;
    return ApproveResponse(topic: approved.topic, session: approved);
  }

  @override
  Map<String, SessionData> getActiveSessions() => {
    session.topic: session,
    if (bitcoinSession case final SessionData bitcoin) bitcoin.topic: bitcoin,
  };
}

const _bitcoinMainnet = 'bip122:000000000019d6689c085ae165831e93';
const _bitcoinTestnet4 = 'bip122:00000000da84f2bafbbc53dee25a72ae';
const _bitcoinAddress = 'tb1qgsvdpdxec8hsu57lhxg5xem7refr233zqds492';

SessionData _sepoliaSession() {
  const metadata = PairingMetadata(
    name: 'dApp',
    description: '',
    url: 'https://dapp.example',
    icons: <String>[],
  );
  return SessionData(
    topic: _topic,
    pairingTopic: 'pairing-topic',
    relay: Relay('irn'),
    expiry: 4102444800,
    acknowledged: true,
    controller: 'wallet-key',
    namespaces: <String, Namespace>{
      'eip155': const Namespace(
        chains: <String>['eip155:11155111'],
        accounts: <String>['eip155:11155111:$_address'],
        methods: <String>['wallet_switchEthereumChain', 'personal_sign'],
        events: <String>['chainChanged', 'accountsChanged'],
      ),
    },
    self: const ConnectionMetadata(publicKey: 'wallet-key', metadata: metadata),
    peer: const ConnectionMetadata(publicKey: 'dapp-key', metadata: metadata),
  );
}

void main() {
  test(
    'TON pairing uses the SDK namespace, state-init properties and isolated request queue',
    () async {
      final kit = _TonDappKit();
      final service = ReownWalletConnectService.withKit(kit, listen: true);
      addTearDown(service.dispose);
      const tonAccount =
          'ton:-3:0QC2w3H-ofk4DSeQynfr5fUiDdiVjxYoi8PGzW9Zd7X-sz0t';
      await service.pairTon(
        'wc:pairing-topic@2?relay-protocol=irn&symKey=demo',
      );
      final proposal = service.tonProposals.single;
      await service.approveTonSession(
        proposal: proposal,
        account: tonAccount,
        publicKey: 'public-key',
        stateInit: 'account-init',
      );
      final namespace = kit.tonSession.namespaces['ton']!;
      expect(namespace.accounts, [tonAccount]);
      expect(namespace.chains, ['ton:-3']);
      expect(namespace.methods, ['ton_sendMessage', 'ton_signData']);
      expect(kit.properties, {
        'ton_getPublicKey': 'public-key',
        'ton_getStateInit': 'account-init',
      });
      expect(service.activeSessions.single.topic, _topic);
      expect(service.tonSessions.single.topic, 'ton-topic');
      final evmRequest = service.requests.first;
      kit.onSessionRequest.broadcast(
        SessionRequestEvent(7, 'ton-topic', 'ton_signData', 'ton:-3', {
          'type': 'text',
          'text': 'Authenticate',
        }, TransportType.relay),
      );
      kit.onSessionRequest.broadcast(
        SessionRequestEvent(8, _topic, 'personal_sign', 'eip155:11155111', [
          '0x00',
          _address,
        ], TransportType.relay),
      );
      expect((await evmRequest).id, 8);
      final request = service.tonRequests.single;
      expect(request.id, 7);
      expect((request.params.single as Map)['text'], 'Authenticate');
      await service.respondResult(
        request: request,
        result: {'signature': 'confirmed'},
      );
      expect(kit.responses.single.result, {'signature': 'confirmed'});
      expect(service.tonRequests, isEmpty);
    },
  );

  test('a Bitcoin-only proposal and its requests stay off the EVM and TON '
      'queues; approval carries the addresses', () async {
    final kit = _BitcoinDappKit();
    final service = ReownWalletConnectService.withKit(kit, listen: true);
    addTearDown(service.dispose);
    final evmProposals = <WalletConnectSessionProposal>[];
    final evmSubscription = service.sessionProposals.listen(evmProposals.add);
    addTearDown(evmSubscription.cancel);

    kit.propose();
    await Future<void>.delayed(Duration.zero);
    expect(evmProposals, isEmpty);
    expect(service.tonProposals, isEmpty);
    final proposal = service.bitcoinProposals.single;
    const addresses = [
      {'address': _bitcoinAddress, 'publicKey': '02ab', 'intention': 'payment'},
    ];
    await service.approveBitcoinSession(
      proposal: proposal,
      account: '$_bitcoinTestnet4:$_bitcoinAddress',
      addresses: addresses,
    );
    final namespace = kit.bitcoinSession!.namespaces['bip122']!;
    expect(namespace.chains, [_bitcoinTestnet4]);
    expect(namespace.accounts, ['$_bitcoinTestnet4:$_bitcoinAddress']);
    expect(namespace.events, ['bip122_addressesChanged']);
    expect(kit.properties, {
      'bip122_getAccountAddresses': jsonEncode(addresses),
    });
    expect(kit.events.single.chainId, _bitcoinTestnet4);
    expect(kit.events.single.event.name, 'bip122_addressesChanged');
    expect(kit.events.single.event.data, addresses);
    expect(service.bitcoinProposals, isEmpty);
    expect(service.bitcoinSessions.single.topic, 'bitcoin-topic');
    expect(service.activeSessions.single.topic, _topic);
    expect(service.tonSessions, isEmpty);

    kit.onSessionRequest.broadcast(
      SessionRequestEvent(
        11,
        'bitcoin-topic',
        'signMessage',
        _bitcoinTestnet4,
        {'account': _bitcoinAddress, 'message': 'Hello'},
        TransportType.relay,
      ),
    );
    final request = service.bitcoinRequests.single;
    expect((request.params.single as Map)['message'], 'Hello');
    expect(service.tonRequests, isEmpty);
    await service.respondResult(
      request: request,
      result: {'address': _bitcoinAddress, 'signature': '27aa'},
    );
    expect(kit.responses.single.id, 11);
    expect(service.bitcoinRequests, isEmpty);

    await service.announceBitcoinAddresses(
      topic: 'bitcoin-topic',
      chainId: _bitcoinTestnet4,
      addresses: addresses,
    );
    expect(kit.events, hasLength(2));
  });

  test('a chain switch is answered although the dApp never acknowledges '
      'chainChanged', () async {
    final kit = _SignClientDappKit(_sepoliaSession());
    final unused = _Unused();
    final coordinator = WalletConnectInboundCoordinator(
      service: ReownWalletConnectService.withKit(kit),
      transactionService: const LocalTransactionService(),
      broadcaster: unused,
      nonceProvider: unused,
    );
    const request = WalletConnectRequest(
      id: 42,
      topic: _topic,
      chainId: 'eip155:11155111',
      method: 'wallet_switchEthereumChain',
      params: <Object?>[
        <String, Object?>{'chainId': '0x1'},
      ],
    );

    // Awaiting the unacknowledged event used to hang here, so the dApp never
    // got its answer and the wallet's request queue stopped.
    await coordinator
        .handleRequest(request: request)
        .timeout(const Duration(seconds: 5));

    final namespace = kit.updates.single['eip155']!;
    expect(namespace.chains, <String>['eip155:11155111', 'eip155:1']);
    expect(namespace.accounts, contains('eip155:1:$_address'));
    expect(kit.events.single.chainId, 'eip155:1');
    expect(kit.events.single.event.name, 'chainChanged');
    expect(kit.events.single.event.data, 1);
    final response = kit.responses.single;
    expect(response.id, 42);
    expect(response.result, isTrue);
    expect(response.error, isNull);
  });
}
