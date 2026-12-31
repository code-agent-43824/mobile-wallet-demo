import 'dart:convert';

import '../bitcoin/bitcoin_hd.dart';
import '../bitcoin/bitcoin_local_data.dart';
import '../bitcoin/bitcoin_network.dart';
import '../errors/app_error.dart';
import 'key_storage_backend.dart';
import 'public_wallet_records.dart';
import 'secure_key_value_store.dart';

/// Bitcoin account keys by wallet, keyed by the wallet's Ethereum address:
/// the phone wallet and every card have one entry with its BIP-84 and
/// BIP-44 accounts on every network (docs/JOURNAL.md 2026-12-09). Only
/// public keys and chain codes are kept; deleting a wallet or forgetting a
/// card drops its entry.
final class BitcoinKeyStore {
  BitcoinKeyStore({required SecureKeyValueStore store}) : _store = store;

  static const String storageKey = PublicWalletRecords.bitcoin;

  /// The single key on the Ethereum key's path that earlier versions kept;
  /// dropped on the next write, nothing in it is carried over.
  static const String _earlierKey = PublicWalletRecords.obsoleteBitcoin;

  final SecureKeyValueStore _store;

  static const _corrupt = VaultFailure.coded(AppErrorCode.vaultCorrupt);

  Future<BitcoinWalletKeys?> read({required String walletAddress}) async =>
      _decode(await _all(_store), walletAddress.toLowerCase());

  BitcoinWalletKeys? _decode(Map<String, Object?> all, String address) {
    if (!all.containsKey(address)) return null;
    try {
      final json = all[address] as Map<String, dynamic>;
      final accounts = json['accounts'] as List;
      // Only the known pre-fingerprint format may be replaced by a fresh
      // read. A malformed current entry must not look like a new wallet.
      final legacy =
          accounts.isNotEmpty &&
          accounts.every(
            (a) =>
                a is Map &&
                !a.containsKey('masterFingerprint') &&
                !a.containsKey('parentFingerprint'),
          );
      final keys = BitcoinWalletKeys.fromJson(
        legacy
            ? {
                ...json,
                'accounts': [
                  for (final account in accounts)
                    {
                      ...account as Map<String, dynamic>,
                      'masterFingerprint': 0,
                      'parentFingerprint': 0,
                    },
                ],
              }
            : json,
      );
      final paths = {
        for (final chain in BitcoinChain.values)
          for (final purpose in BitcoinPurpose.values)
            BitcoinAccountKey.pathOf(purpose, chain),
      };
      for (final account in keys.accounts) {
        if (!paths.remove(account.path) ||
            account.chainCode.length != 32 ||
            account.publicKey.length != 33 ||
            (account.publicKey.first != 2 && account.publicKey.first != 3)) {
          throw _corrupt;
        }
      }
      if (paths.isNotEmpty) throw _corrupt;
      return legacy ? null : keys;
    } catch (_) {
      throw _corrupt;
    }
  }

  Future<void> remember({
    required String walletAddress,
    required BitcoinWalletKeys keys,
  }) => PublicWalletRecords.run(_store, (records) async {
    final address = walletAddress.toLowerCase();
    final all = await _all(records);
    _decode(all, address);
    all[address] = keys.toJson();
    await records.write(storageKey, jsonEncode(all));
    await records.delete(_earlierKey);
  });

  /// Records a scan against the current entry, preserving the other network
  /// and discarding a result for a wallet that was removed during the scan.
  Future<BitcoinWalletKeys?> rememberLegacyUse({
    required String walletAddress,
    required BitcoinWalletKeys scannedKeys,
    required BitcoinChain chain,
    required bool used,
    bool rescanned = false,
  }) => PublicWalletRecords.run(_store, (records) async {
    final address = walletAddress.toLowerCase();
    final all = await _all(records);
    final current = _decode(all, address);
    if (current == null || current.id(chain) != scannedKeys.id(chain)) {
      return null;
    }
    final updated = current.withLegacyUsed(chain, used, rescanned: rescanned);
    if (!identical(updated, current)) {
      all[address] = updated.toJson();
      await records.write(storageKey, jsonEncode(all));
    }
    return updated;
  });

  /// Drops the wallet's keys and what the Bitcoin page kept for them: the
  /// cached reads and any send awaiting a block.
  Future<void> forget({required String walletAddress}) =>
      PublicWalletRecords.run(_store, (records) async {
        final all = await _all(records);
        final keys = _decode(all, walletAddress.toLowerCase());
        if (all.remove(walletAddress.toLowerCase()) == null) return;
        if (keys != null) {
          await BitcoinLocalData(
            _store,
          ).forget([for (final chain in BitcoinChain.values) keys.id(chain)]);
        }
        await records.write(storageKey, jsonEncode(all));
      });

  Future<Map<String, Object?>> _all(SecureKeyValueStore store) async {
    final raw = await PublicWalletRecords.readValue(store, storageKey);
    if (raw == null) return <String, Object?>{};
    try {
      return jsonDecode(raw) as Map<String, Object?>;
    } on Object {
      throw _corrupt;
    }
  }
}
