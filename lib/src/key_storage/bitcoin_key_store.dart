import 'dart:convert';

import '../bitcoin/bitcoin_local_data.dart';
import '../bitcoin/bitcoin_network.dart';
import 'secure_key_value_store.dart';

/// Bitcoin public keys by wallet, keyed by the wallet's Ethereum address:
/// Bitcoin uses the Ethereum key (docs/JOURNAL.md 2026-12-08), so the phone
/// wallet and every card have one entry, the same on every network. Only
/// public keys are kept; deleting a wallet or forgetting a card drops its
/// entry.
final class BitcoinKeyStore {
  BitcoinKeyStore({required SecureKeyValueStore store}) : _store = store;

  static const String storageKey = 'wallet.bitcoin.keys.v1';

  final SecureKeyValueStore _store;

  Future<Map<BitcoinChain, BitcoinAccount>?> read({
    required String walletAddress,
  }) async {
    final publicKeyHex = (await _all())[walletAddress.toLowerCase()];
    return publicKeyHex == null ? null : _accounts(publicKeyHex);
  }

  Future<Map<BitcoinChain, BitcoinAccount>> remember({
    required String walletAddress,
    required String publicKeyHex,
  }) async {
    final all = await _all()
      ..[walletAddress.toLowerCase()] = publicKeyHex;
    await _store.write(storageKey, jsonEncode(all));
    return _accounts(publicKeyHex);
  }

  /// Drops the wallet's key and what the Bitcoin page kept for its
  /// addresses: the cached reads and any send awaiting a block.
  Future<void> forget({required String walletAddress}) async {
    final all = await _all();
    final publicKeyHex = all.remove(walletAddress.toLowerCase());
    if (publicKeyHex == null) return;
    await BitcoinLocalData(_store).forget(_accounts(publicKeyHex).values);
    await _store.write(storageKey, jsonEncode(all));
  }

  static Map<BitcoinChain, BitcoinAccount> _accounts(String publicKeyHex) => {
    for (final chain in BitcoinChain.values)
      chain: BitcoinAccount(chain: chain, publicKeyHex: publicKeyHex),
  };

  Future<Map<String, String>> _all() async {
    final raw = await _store.read(storageKey);
    if (raw == null) return <String, String>{};
    try {
      return (jsonDecode(raw) as Map<String, dynamic>).cast<String, String>();
    } on Object {
      return <String, String>{};
    }
  }
}
