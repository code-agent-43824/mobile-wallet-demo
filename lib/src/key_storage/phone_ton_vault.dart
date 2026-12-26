import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:cryptography/cryptography.dart';

import '../errors/app_error.dart';
import '../phrase/phrase_keys.dart';
import '../ton/ton_account.dart';
import 'encrypted_mnemonic_vault.dart';
import 'key_derivation.dart';
import 'key_storage_backend.dart';
import 'phone_secure_vault.dart';
import 'secure_key_value_store.dart';

/// The TON keys of the phone's phrase. The chosen scheme is first. Only
/// public keys are kept here, bound to the phone wallet they came from.
final class PhoneTonVault {
  PhoneTonVault({
    required PhoneSecureVault vault,
    required SecureKeyValueStore store,
  }) : _vault = vault,
       _store = store;

  static const storageKey = 'wallet.phone.ton.v1';

  final PhoneSecureVault _vault;

  /// The vault whose PIN signs with these keys.
  PhoneSecureVault get wallet => _vault;
  final SecureKeyValueStore _store;

  /// The primary TON account, or null when the phone has no TON keys.
  Future<TonAccount?> getAccount() async => (await _read())?.account;

  Future<List<TonAccount>> getAccounts() async =>
      (await getKeys()).values.toList();

  /// The accounts by the scheme their key was derived with, the chosen
  /// scheme first.
  Future<Map<TonKeyScheme, TonAccount>> getKeys() async => {
    for (final MapEntry(key: scheme, :value)
        in (await _read())?.publicKeys.entries ??
            const <MapEntry<TonKeyScheme, String>>[])
      scheme: TonAccount(hex.decode(value)),
  };

  /// Old records only contain the chosen scheme. The PIN or biometrics can
  /// recover the other public key when the saved phrase supports it.
  Future<bool> canRecoverPublicKeys() async {
    final record = await _read();
    return record != null && record.otherKeys == null;
  }

  /// Keeps the TON key of [scheme] the user chose when the wallet was saved:
  /// its [publicKey], computed from the phrase just stored. Signing checks it
  /// against the phrase.
  Future<TonAccount> remember({
    required TonKeyScheme scheme,
    required List<int> publicKey,
    Map<TonKeyScheme, Uint8List>? derivedKeys,
  }) async {
    final summary = await _vault.getWalletSummary();
    if (summary == null) throw const WalletNotInitializedFailure();
    if (publicKey.length != 32) throw ArgumentError('Expected an Ed25519 key');
    final record = _PhoneTonRecord(
      wallet: _walletId(summary),
      scheme: scheme,
      publicKeyHex: hex.encode(publicKey),
    );
    await _save(
      derivedKeys == null ? record : record.withDerivedKeys(derivedKeys),
    );
    return record.account;
  }

  Future<void> recoverPublicKeys({String? pin}) async {
    final record = await _read();
    if (record == null) throw const WalletNotInitializedFailure();
    if (record.otherKeys != null) return;
    final keys = await _vault.withPhrase(pin: pin, use: _deriveKeys);
    final latest = await _read();
    if (latest == null ||
        latest.wallet != record.wallet ||
        latest.scheme != record.scheme ||
        latest.publicKeyHex != record.publicKeyHex) {
      throw const VaultFailure.coded(AppErrorCode.txSenderMismatch);
    }
    await _save(latest.withDerivedKeys(keys.tonPublicKeys));
  }

  Future<void> _save(_PhoneTonRecord record) =>
      _store.write(storageKey, jsonEncode(record.toJson()));

  /// Forgets the public keys; the phrase stays with the phone wallet.
  Future<void> forget() => _store.delete(storageKey);

  Future<bool> isBiometricUnlockAvailable() =>
      _vault.isBiometricUnlockAvailable();

  Future<bool> isBiometricUnlockEnabled() => _vault.isBiometricUnlockEnabled();

  /// Signs a TON cell [hash] using the phone key that owns [account].
  Future<Uint8List> sign({
    required TonAccount account,
    required Uint8List hash,
    String? pin,
  }) async {
    if (hash.length != 32) throw ArgumentError('Expected a TON cell hash');
    final record = await _read();
    if (record == null) throw const WalletNotInitializedFailure();
    final scheme = record.publicKeys.entries
        .where((entry) => entry.value == account.publicKeyHex)
        .firstOrNull
        ?.key;
    if (scheme == null) {
      throw const VaultFailure.coded(AppErrorCode.txSenderMismatch);
    }
    final message = Uint8List.fromList(hash);
    return _vault.withPhrase(
      pin: pin,
      use: (secret) async {
        final seed = await _privateSeed(secret, scheme);
        try {
          final pair = await (await Ed25519().newKeyPairFromSeed(
            seed,
          )).extract();
          try {
            final actual = await pair.extractPublicKey();
            if (hex.encode(actual.bytes) != account.publicKeyHex) {
              throw const CorruptVaultPayloadFailure();
            }
            final signature = await Ed25519().sign(message, keyPair: pair);
            return Uint8List.fromList(signature.bytes);
          } finally {
            pair.destroy();
          }
        } finally {
          seed.fillRange(0, seed.length, 0);
        }
      },
    );
  }

  /// The record of the wallet the phone holds now; a record left by a
  /// deleted wallet reads as none.
  Future<_PhoneTonRecord?> _read() async {
    final raw = await _store.read(storageKey);
    if (raw == null) return null;
    final summary = await _vault.getWalletSummary();
    if (summary == null) return null;
    final _PhoneTonRecord record;
    try {
      record = _PhoneTonRecord.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      throw const CorruptVaultPayloadFailure();
    }
    return record.wallet == _walletId(summary) ? record : null;
  }

  static String _walletId(StoredWalletSummary summary) =>
      '${summary.address ?? ''}|${summary.createdAtUtc.toIso8601String()}';

  // Off the UI isolate ([runKeyDerivation]); static, so the closures sent
  // there hold nothing but their arguments.

  static Future<PhraseKeys> _deriveKeys(UnlockedPhrase secret) {
    final UnlockedPhrase(:phrase, :passphrase) = secret;
    return runKeyDerivation(
      () => PhraseKeys.deriveSync(phrase, passphrase: passphrase),
    );
  }

  static Future<Uint8List> _privateSeed(
    UnlockedPhrase secret,
    TonKeyScheme scheme,
  ) {
    final UnlockedPhrase(:phrase, :passphrase) = secret;
    return runKeyDerivation(
      () => PhraseKeys.tonPrivateSeed(phrase, scheme, passphrase: passphrase),
    );
  }
}

final class _PhoneTonRecord {
  const _PhoneTonRecord({
    required this.wallet,
    required this.scheme,
    required this.publicKeyHex,
    this.otherKeys,
  });

  factory _PhoneTonRecord.fromJson(Map<String, dynamic> json) {
    final otherKeys = json['otherKeys'] as Map<String, dynamic>?;
    return _PhoneTonRecord(
      wallet: json['wallet'] as String,
      scheme: TonKeyScheme.values.byName(json['scheme'] as String),
      publicKeyHex: _checkedKey(json['publicKeyHex'] as String),
      otherKeys: otherKeys?.map(
        (name, key) => MapEntry(
          TonKeyScheme.values.byName(name),
          _checkedKey(key as String),
        ),
      ),
    );
  }

  /// The phone wallet the key was derived from.
  final String wallet;
  final TonKeyScheme scheme;
  final String publicKeyHex;
  final Map<TonKeyScheme, String>? otherKeys;

  TonAccount get account => TonAccount(hex.decode(publicKeyHex));
  Map<TonKeyScheme, String> get publicKeys => {
    scheme: publicKeyHex,
    for (final entry
        in otherKeys?.entries ?? const <MapEntry<TonKeyScheme, String>>[])
      if (entry.key != scheme) entry.key: entry.value,
  };

  _PhoneTonRecord withDerivedKeys(Map<TonKeyScheme, Uint8List> derived) {
    final chosen = derived[scheme];
    if (chosen == null || hex.encode(chosen) != publicKeyHex) {
      throw const CorruptVaultPayloadFailure();
    }
    return _PhoneTonRecord(
      wallet: wallet,
      scheme: scheme,
      publicKeyHex: publicKeyHex,
      otherKeys: {
        for (final entry in derived.entries)
          if (entry.key != scheme)
            entry.key: _checkedKey(hex.encode(entry.value)),
      },
    );
  }

  static String _checkedKey(String key) {
    if (hex.decode(key).length != 32) {
      throw const FormatException('TON public key');
    }
    return key;
  }

  Map<String, Object> toJson() => {
    'wallet': wallet,
    'scheme': scheme.name,
    'publicKeyHex': publicKeyHex,
    if (otherKeys case final other?)
      'otherKeys': other.map((scheme, key) => MapEntry(scheme.name, key)),
  };
}
