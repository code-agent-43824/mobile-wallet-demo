import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:cryptography/cryptography.dart';

import '../errors/app_error.dart';
import '../phrase/phrase_keys.dart';
import '../phrase/wallet_phrase.dart';
import '../ton/ton_account.dart';
import 'encrypted_mnemonic_vault.dart';
import 'key_derivation.dart';
import 'key_storage_backend.dart';
import 'phone_secure_vault.dart';
import 'secure_key_value_store.dart';

/// The phone wallet's TON key. It comes from the phone's one phrase
/// (docs/JOURNAL.md 2026-12-09) by the scheme chosen when TON was turned on,
/// opened with the same PIN or biometrics; only its public key is kept here,
/// bound to the phone wallet it was derived from.
final class PhoneTonVault {
  PhoneTonVault({
    required PhoneSecureVault vault,
    required SecureKeyValueStore store,
  }) : _vault = vault,
       _store = store;

  static const storageKey = 'wallet.phone.ton.v1';

  final PhoneSecureVault _vault;
  final SecureKeyValueStore _store;

  /// Whether the phone holds a wallet TON can be turned on for.
  Future<bool> hasWallet() => _vault.hasWallet();

  /// The TON account, or null when the phone holds no wallet or TON is not
  /// on for the one it holds.
  Future<TonAccount?> getAccount() async => (await _read())?.account;

  /// Derives the phrase's TON key by its default scheme
  /// ([PhraseKeys.defaultTonScheme]) and keeps the public key.
  Future<TonAccount> enable({String? pin}) async {
    final summary = await _vault.getWalletSummary();
    if (summary == null) throw const WalletNotInitializedFailure();
    final (scheme, publicKey) = await _vault.withPhrase(
      pin: pin,
      use: _defaultKey,
    );
    return _write(summary, scheme, publicKey);
  }

  /// Keeps the TON key of [scheme] the user chose when the wallet was saved:
  /// its [publicKey], computed from the phrase just stored. Signing checks it
  /// against the phrase.
  Future<TonAccount> remember({
    required TonKeyScheme scheme,
    required List<int> publicKey,
  }) async {
    final summary = await _vault.getWalletSummary();
    if (summary == null) throw const WalletNotInitializedFailure();
    if (publicKey.length != 32) throw ArgumentError('Expected an Ed25519 key');
    return _write(summary, scheme, publicKey);
  }

  Future<TonAccount> _write(
    StoredWalletSummary summary,
    TonKeyScheme scheme,
    List<int> publicKey,
  ) async {
    final record = _PhoneTonRecord(
      wallet: _walletId(summary),
      scheme: scheme,
      publicKeyHex: hex.encode(publicKey),
    );
    await _store.write(storageKey, jsonEncode(record.toJson()));
    return record.account;
  }

  /// Forgets the public key; the phrase stays with the phone wallet.
  Future<void> forget() => _store.delete(storageKey);

  Future<bool> isBiometricUnlockAvailable() =>
      _vault.isBiometricUnlockAvailable();

  Future<bool> isBiometricUnlockEnabled() => _vault.isBiometricUnlockEnabled();

  /// Signs a TON cell [hash] for [account], the phone key's wallet of any
  /// version on either network.
  Future<Uint8List> sign({
    required TonAccount account,
    required Uint8List hash,
    String? pin,
  }) async {
    if (hash.length != 32) throw ArgumentError('Expected a TON cell hash');
    final record = await _read();
    if (record == null) throw const WalletNotInitializedFailure();
    if (record.account
            .onNetwork(account.network)
            .withVersion(account.version)
            .rawAddress !=
        account.rawAddress) {
      throw const VaultFailure.coded(AppErrorCode.txSenderMismatch);
    }
    final message = Uint8List.fromList(hash);
    final scheme = record.scheme;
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
            if (hex.encode(actual.bytes) != record.publicKeyHex) {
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
      '${summary.address}|${summary.createdAtUtc.toIso8601String()}';

  // Off the UI isolate ([runKeyDerivation]); static, so the closures sent
  // there hold nothing but their arguments.

  static Future<(TonKeyScheme, Uint8List)> _defaultKey(UnlockedPhrase secret) {
    final UnlockedPhrase(:phrase, :passphrase) = secret;
    (TonKeyScheme, Uint8List) derive() {
      final scheme = PhraseKeys.defaultTonScheme(WalletPhrase.analyze(phrase));
      final seed = PhraseKeys.tonPrivateSeed(
        phrase,
        scheme,
        passphrase: passphrase,
      );
      try {
        return (scheme, PhraseKeys.tonPublicKey(seed));
      } finally {
        seed.fillRange(0, seed.length, 0);
      }
    }

    return runKeyDerivation(derive);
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
  });

  factory _PhoneTonRecord.fromJson(Map<String, dynamic> json) {
    final publicKeyHex = json['publicKeyHex'] as String;
    if (hex.decode(publicKeyHex).length != 32) {
      throw const FormatException('TON public key');
    }
    return _PhoneTonRecord(
      wallet: json['wallet'] as String,
      scheme: TonKeyScheme.values.byName(json['scheme'] as String),
      publicKeyHex: publicKeyHex,
    );
  }

  /// The phone wallet the key was derived from.
  final String wallet;
  final TonKeyScheme scheme;
  final String publicKeyHex;

  TonAccount get account => TonAccount(hex.decode(publicKeyHex));

  Map<String, Object> toJson() => {
    'wallet': wallet,
    'scheme': scheme.name,
    'publicKeyHex': publicKeyHex,
  };
}
