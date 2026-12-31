import 'dart:async';
import 'dart:convert';

import 'package:pointycastle/digests/sha256.dart';

import '../errors/app_error.dart';
import 'key_storage_backend.dart';
import 'secure_key_value_store.dart';

/// One serialized read/modify/write for the public records shared by the card,
/// Bitcoin and TON screens. Never hold this queue over NFC or a network call.
/// A nested store participates in its caller's batch.
final class PublicWalletRecords implements SecureKeyValueStore {
  PublicWalletRecords._(this._store);

  static const bitcoin = 'wallet.bitcoin.keys.v2';
  static const obsoleteBitcoin = 'wallet.bitcoin.keys.v1';
  static const ton = 'wallet.rutoken_ton_testnet.v1';
  static const profiles = 'rutoken.public_account.v1';
  static const journal = 'rutoken.public_commit.v1';
  static const _order = [bitcoin, obsoleteBitcoin, ton, profiles];
  static const _corrupt = VaultFailure.coded(AppErrorCode.vaultCorrupt);

  final SecureKeyValueStore _store;
  final _changes = <String, String?>{};
  static Future<void>? _tail;

  static Future<T> run<T>(
    SecureKeyValueStore store,
    Future<T> Function(PublicWalletRecords records) action,
  ) async {
    if (store is PublicWalletRecords) return action(store);
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    try {
      if (previous != null) await previous;
      final batch = PublicWalletRecords._(store);
      final pending = await store.read(journal);
      if (pending != null) await batch._finish(pending);
      final value = await action(batch);
      await batch._commit();
      return value;
    } finally {
      if (identical(_tail, done.future)) _tail = null;
      done.complete();
    }
  }

  static Future<String?> readValue(SecureKeyValueStore store, String key) =>
      run(store, (records) => records.read(key));

  @override
  Future<String?> read(String key) async {
    if (!_order.contains(key)) throw ArgumentError.value(key);
    return _changes.containsKey(key) ? _changes[key] : await _store.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    if (!_order.contains(key) || key == obsoleteBitcoin) {
      throw ArgumentError.value(key);
    }
    _changes[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (key != obsoleteBitcoin) throw ArgumentError.value(key);
    if (await read(key) != null) _changes[key] = null;
  }

  static String? _digest(String? value) => value == null
      ? null
      : base64Encode(SHA256Digest().process(utf8.encode(value)));

  Future<void> _commit() async {
    if (_changes.isEmpty) return;
    if (_changes.length == 1) {
      return _apply(_changes.keys.single, _changes.values.single);
    }
    // Only the verified public documents go into the journal. Keep the
    // previous digest so a stale journal cannot replace a newer document.
    final payload = jsonEncode({
      for (final key in _order)
        if (_changes.containsKey(key))
          key: [_digest(await _store.read(key)), _changes[key]],
    });
    final pending = jsonEncode([_digest(payload), payload]);
    await _store.write(journal, pending);
    await _finish(pending);
  }

  Future<void> _finish(String pending) async {
    final writes = <String, String?>{};
    try {
      final envelope = jsonDecode(pending) as List;
      final payload = envelope[1] as String;
      if (envelope.length != 2 || envelope.first != _digest(payload)) {
        throw _corrupt;
      }
      final changes = jsonDecode(payload) as Map<String, dynamic>;
      if (changes.length < 2) throw _corrupt;
      for (final entry in changes.entries) {
        final key = entry.key;
        final pair = entry.value as List;
        final next = pair[1] as String?;
        if (!_order.contains(key) ||
            pair.length != 2 ||
            (key == obsoleteBitcoin) != (next == null)) {
          throw _corrupt;
        }
        final current = await _store.read(key);
        if (current == next) continue;
        if (_digest(current) != pair.first) throw _corrupt;
        writes[key] = next;
      }
    } on FormatException {
      throw _corrupt;
    } on TypeError {
      throw _corrupt;
    } on RangeError {
      throw _corrupt;
    }
    // Check *all* old values before replaying anything. Publish the selected
    // profile last, even if the previous process died during a write.
    for (final key in _order) {
      if (writes.containsKey(key)) await _apply(key, writes[key]);
    }
    await _store.delete(journal);
  }

  Future<void> _apply(String key, String? value) =>
      value == null ? _store.delete(key) : _store.write(key, value);
}
