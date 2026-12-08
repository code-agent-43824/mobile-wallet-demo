// What waits for the user in WalletConnect, counted for the Связи tab: the
// EVM queue plus the TON and Bitcoin side channels, whose own pages answer.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/auth/biometric_auth.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/walletconnect/wallet_connect_service.dart';
import 'package:mobile_wallet_demo/src/wallet_flow_screen.dart';

/// The fake EVM relay with TON and Bitcoin side channels the test fills.
class _SideChannels extends FakeWalletConnectService
    implements TonWalletConnectService, BitcoinWalletConnectService {
  final _ton = StreamController<void>.broadcast();
  final _bitcoin = StreamController<void>.broadcast();

  @override
  final List<WalletConnectSessionProposal> tonProposals = [];
  @override
  final List<WalletConnectRequest> tonRequests = [];
  @override
  final List<WalletConnectSessionProposal> bitcoinProposals = [];
  @override
  final List<WalletConnectRequest> bitcoinRequests = [];

  @override
  Stream<void> get tonChanges => _ton.stream;
  @override
  Stream<void> get bitcoinChanges => _bitcoin.stream;

  void tonChanged() => _ton.add(null);
  void bitcoinChanged() => _bitcoin.add(null);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

WalletConnectRequest _request(int id, String chainId) => WalletConnectRequest(
  id: id,
  topic: 'topic-$id',
  chainId: chainId,
  method: 'signMessage',
  params: const [],
);

void main() {
  test(
    'counts EVM, TON and Bitcoin, and repaints on side-channel changes',
    () async {
      final relay = _SideChannels();
      final controller = WalletFlowController(
        store: InMemorySecureKeyValueStore(),
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
        walletConnectService: relay,
      );
      addTearDown(controller.dispose);
      var repaints = 0;
      controller.addListener(() => repaints++);
      expect(controller.walletConnectWaiting, 0);
      expect(controller.bitcoinWalletConnectChain, isNull);

      relay.simulateRequest(
        topic: 'evm-topic',
        method: 'personal_sign',
        params: const ['0x00'],
      );
      await pumpEventQueue();
      expect(controller.walletConnectWaiting, 1);

      relay.tonRequests.add(_request(7, 'ton:-3'));
      relay.tonChanged();
      await pumpEventQueue();
      expect(controller.tonWalletConnectWaiting, 1);
      expect(controller.walletConnectWaiting, 2);

      // The page opens on the network of the first waiting request.
      relay.bitcoinRequests
        ..add(_request(8, BitcoinChain.mainnet.caipId))
        ..add(_request(9, BitcoinChain.testnet4.caipId));
      final before = repaints;
      relay.bitcoinChanged();
      await pumpEventQueue();
      expect(repaints, greaterThan(before));
      expect(controller.bitcoinWalletConnectWaiting, 2);
      expect(controller.bitcoinWalletConnectChain, BitcoinChain.mainnet);
      expect(controller.walletConnectWaiting, 4);

      relay.bitcoinRequests.removeAt(0);
      relay.tonRequests.clear();
      relay.bitcoinChanged();
      await pumpEventQueue();
      expect(controller.bitcoinWalletConnectChain, BitcoinChain.testnet4);
      expect(controller.walletConnectWaiting, 2);
    },
  );
}
