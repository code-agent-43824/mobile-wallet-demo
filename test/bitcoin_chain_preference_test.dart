import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_chain_preference.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_network.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';

void main() {
  test(
    'opens on testnet4 until Mainnet is chosen, then remembers it',
    () async {
      final store = InMemorySecureKeyValueStore();
      final preference = BitcoinChainPreference(store);
      expect(await preference.read(), BitcoinChain.testnet4);

      await preference.save(BitcoinChain.mainnet);
      expect(await BitcoinChainPreference(store).read(), BitcoinChain.mainnet);

      // Anything unknown falls back to the test network, never to Mainnet.
      await store.write(BitcoinChainPreference.storageKey, 'signet');
      expect(await preference.read(), BitcoinChain.testnet4);
    },
  );

  test('test coins are marked tBTC, Mainnet coins BTC', () {
    expect(BitcoinChain.testnet4.symbol, 'tBTC');
    expect(BitcoinChain.mainnet.symbol, 'BTC');
  });
}
