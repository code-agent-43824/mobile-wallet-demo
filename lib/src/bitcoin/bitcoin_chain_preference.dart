import '../key_storage/secure_key_value_store.dart';
import 'bitcoin_network.dart';

/// The Bitcoin page's network choice, kept apart from key material.
///
/// Without a stored choice the page opens on testnet4: Mainnet moves real
/// money, so it is chosen, never fallen into.
final class BitcoinChainPreference {
  BitcoinChainPreference(this._store);

  static const storageKey = 'settings.bitcoin.network';
  static const defaultChain = BitcoinChain.testnet4;

  final SecureKeyValueStore _store;

  Future<BitcoinChain> read() async {
    final stored = await _store.read(storageKey);
    return BitcoinChain.values.firstWhere(
      (chain) => chain.name == stored,
      orElse: () => defaultChain,
    );
  }

  Future<void> save(BitcoinChain chain) => _store.write(storageKey, chain.name);
}
