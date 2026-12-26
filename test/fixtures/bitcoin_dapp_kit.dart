// A Bitcoin dApp on the WalletConnect relay, for widget tests that drive
// ReownWalletConnectService.withKit.
import 'dart:async';

import 'package:reown_walletkit/reown_walletkit.dart';

import 'reown_relay_fake.dart';

/// The relay as a Bitcoin dApp drives it: pairing brings its proposal,
/// approval opens a session, requests arrive and answers are recorded.
class BitcoinDappKit implements IReownWalletKit {
  static const testnet4 = 'bip122:00000000da84f2bafbbc53dee25a72ae';
  static const mainnet = 'bip122:000000000019d6689c085ae165831e93';

  @override
  final FakeReownCore core = FakeReownCore();

  final _proposal = Event<SessionProposalEvent>();
  final _request = Event<SessionRequestEvent>();
  final _connect = Event<SessionConnect>();
  final _delete = Event<SessionDelete>();
  final open = <String, SessionData>{};
  final responses = <JsonRpcResponse>[];
  final events = <SessionEventParams>[];
  Map<String, String>? properties;
  var _nextRequest = 30;

  static const _metadata = PairingMetadata(
    name: 'Bitcoin dApp',
    description: '',
    url: 'https://btc.dapp.example',
    icons: <String>[],
  );

  @override
  Event<SessionProposalEvent> get onSessionProposal => _proposal;
  @override
  Event<SessionRequestEvent> get onSessionRequest => _request;
  @override
  Event<SessionConnect> get onSessionConnect => _connect;
  @override
  Event<SessionDelete> get onSessionDelete => _delete;

  @override
  Future<PairingInfo> pair({required Uri uri}) async {
    final topic = uri.path.split('@').first;
    onSessionProposal.broadcast(
      SessionProposalEvent(
        21,
        ProposalData(
          id: 21,
          expiry: 4102444800,
          relays: [Relay('irn')],
          proposer: const ConnectionMetadata(
            publicKey: 'dapp-key',
            metadata: _metadata,
          ),
          requiredNamespaces: const {},
          optionalNamespaces: const {
            'bip122': RequiredNamespace(
              chains: [mainnet, testnet4],
              methods: [
                'getAccountAddresses',
                'signMessage',
                'signPsbt',
                'sendTransfer',
              ],
              events: ['bip122_addressesChanged'],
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
    properties = sessionProperties;
    final session = SessionData(
      topic: 'bitcoin-topic',
      pairingTopic: 'pairing',
      relay: Relay('irn'),
      expiry: 4102444800,
      acknowledged: true,
      controller: 'wallet-key',
      namespaces: namespaces,
      sessionProperties: sessionProperties,
      self: const ConnectionMetadata(
        publicKey: 'wallet-key',
        metadata: _metadata,
      ),
      peer: const ConnectionMetadata(
        publicKey: 'dapp-key',
        metadata: _metadata,
      ),
    );
    open[session.topic] = session;
    return ApproveResponse(topic: session.topic, session: session);
  }

  @override
  Map<String, SessionData> getActiveSessions() => Map.of(open);

  @override
  Future<void> emitSessionEvent({
    required String topic,
    required String chainId,
    required SessionEventParams event,
  }) {
    events.add(event);
    return Completer<void>().future;
  }

  @override
  Future<void> respondSessionRequest({
    required String topic,
    required JsonRpcResponse response,
  }) async => responses.add(response);

  @override
  Future<void> disconnectSession({
    required String topic,
    required ReownSignError reason,
  }) async {
    open.remove(topic);
  }

  /// Sends a `bip122` request on the session; returns its id.
  int ask(
    String method,
    Map<String, Object?> params, {
    String chainId = testnet4,
  }) {
    final id = _nextRequest++;
    onSessionRequest.broadcast(
      SessionRequestEvent(
        id,
        'bitcoin-topic',
        method,
        chainId,
        params,
        TransportType.relay,
      ),
    );
    return id;
  }

  JsonRpcResponse answer(int id) =>
      responses.lastWhere((response) => response.id == id);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
