import 'dart:convert';

import '../bitcoin/bitcoin_hd.dart';
import '../bitcoin/bitcoin_local_data.dart';
import '../bitcoin/bitcoin_network.dart';
import 'secure_key_value_store.dart';

/// Bitcoin account keys by wallet, keyed by the wallet's Ethereum address:
/// the phone wallet and every card have one entry with its BIP-84 and
/// BIP-44 accounts on every network (docs/JOURNAL.md 2026-12-09). Only
/// public keys and chain codes are kept; deleting a wallet or forgetting a
/// card drops its entry.
final class BitcoinKeyStore {
  BitcoinKeyStore({required SecureKeyValueStore store}) : _store = store;

  static const String storageKey = 'wallet.bitcoin.keys.v2';

  /// The single key on the Ethereum key's path that earlier versions kept;
  /// dropped on the next write, nothing in it is carried over.
  static const String _earlierKey = 'wallet.bitcoin.keys.v1';

  final SecureKeyValueStore _store;

  Future<BitcoinWalletKeys?> read({required String walletAddress}) async =>
      _decode((await _all())[walletAddress.toLowerCase()]);

  BitcoinWalletKeys? _decode(Object? json) {
    if (json == null) return null;
    try {
      return BitcoinWalletKeys.fromJson(json as Map<String, dynamic>);
    } on Object {
      return null;
    }
  }

  Future<void> remember({
    required String walletAddress,
    required BitcoinWalletKeys keys,
  }) async {
    final all = await _all()
      ..[walletAddress.toLowerCase()] = keys.toJson();
    await _store.write(storageKey, jsonEncode(all));
    await _store.delete(_earlierKey);
  }

  /// Records a scan against the current entry, preserving the other network
  /// and discarding a result for a wallet that was removed during the scan.
  Future<BitcoinWalletKeys?> rememberLegacyUse({
    required String walletAddress,
    required BitcoinWalletKeys scannedKeys,
    required BitcoinChain chain,
    required bool used,
    bool rescanned = false,
  }) async {
    final address = walletAddress.toLowerCase();
    final all = await _all();
    final current = _decode(all[address]);
    if (current == null || current.id(chain) != scannedKeys.id(chain)) {
      return null;
    }
    final updated = current.withLegacyUsed(chain, used, rescanned: rescanned);
    if (!identical(updated, current)) {
      all[address] = updated.toJson();
      await _store.write(storageKey, jsonEncode(all));
    }
    return updated;
  }

  /// Drops the wallet's keys and what the Bitcoin page kept for them: the
  /// cached reads and any send awaiting a block.
  Future<void> forget({required String walletAddress}) async {
    final keys = await read(walletAddress: walletAddress);
    final all = await _all();
    if (all.remove(walletAddress.toLowerCase()) == null) return;
    if (keys != null) {
      await BitcoinLocalData(
        _store,
      ).forget([for (final chain in BitcoinChain.values) keys.id(chain)]);
    }
    await _store.write(storageKey, jsonEncode(all));
  }

  Future<Map<String, Object?>> _all() async {
    final raw = await _store.read(storageKey);
    if (raw == null) return <String, Object?>{};
    try {
      return jsonDecode(raw) as Map<String, Object?>;
    } on Object {
      return <String, Object?>{};
    }
  }
}
