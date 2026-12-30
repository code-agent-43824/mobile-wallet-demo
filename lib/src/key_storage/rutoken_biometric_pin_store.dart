import 'dart:convert';

import '../auth/biometric_auth.dart';
import '../errors/app_error.dart';
import 'biometric_secret_store.dart';
import 'key_storage_backend.dart';
import 'secure_key_value_store.dart';

/// A card can be reset and a wallet can be shared. Neither field alone
/// identifies a PIN. Serials are opaque, case-sensitive token metadata.
typedef RutokenPinBinding = ({String address, String serial});

/// A biometric PIN and the offer decision belong to one physical card
/// within a wallet. Unbound entries from older releases are never tried.
class RutokenBiometricPinStore {
  RutokenBiometricPinStore({
    required SecureKeyValueStore store,
    required BiometricAuthGateway biometricAuth,
    BiometricSecretStore? secretStore,
    BiometricPromptText? biometricPromptText,
  }) : _store = store,
       _biometricAuth = biometricAuth,
       _biometricPromptText = biometricPromptText ?? defaultBiometricPromptText,
       _secretStore =
           secretStore ??
           GatedBiometricSecretStore(
             store: store,
             biometricAuth: biometricAuth,
             namespace: 'wallet.rutoken_pin_secret.v1.',
           );

  static const String _decisionPrefix = 'wallet.rutoken_pin_offer.v1.';

  final SecureKeyValueStore _store;
  final BiometricAuthGateway _biometricAuth;
  final BiometricSecretStore _secretStore;
  final BiometricPromptText _biometricPromptText;

  Future<bool> isAvailable() => _secretStore.isAvailable();

  Future<bool> isEnabled(RutokenPinBinding card) async {
    return await _store.read(_decisionKey(card)) == 'enabled';
  }

  Future<bool> shouldOffer(RutokenPinBinding card) async {
    return await isAvailable() && await _store.read(_decisionKey(card)) == null;
  }

  Future<void> enable({
    required RutokenPinBinding card,
    required String pin,
  }) async {
    if (pin.isEmpty) {
      throw const VaultFailure.coded(AppErrorCode.cardPinEmpty);
    }
    if (!await isAvailable()) {
      throw const BiometricUnavailableFailure();
    }
    await _biometricAuth.authenticate(
      reason: _biometricPromptText(BiometricPrompt.saveCardPin),
    );
    final bytes = utf8.encode(pin);
    try {
      await _secretStore.store(id: _secretId(card), secret: bytes);
      await _store.write(_decisionKey(card), 'enabled');
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<void> decline(RutokenPinBinding card) async {
    await _secretStore.delete(_secretId(card));
    await _store.write(_decisionKey(card), 'declined');
  }

  /// Drops everything held for [card] when the phone forgets that card.
  ///
  /// Unlike [decline], the *decision* goes too: the user declined nothing here,
  /// so connecting the same card again should offer biometrics afresh rather
  /// than silently inherit an answer from a registration that no longer exists.
  Future<void> forget(RutokenPinBinding card) async {
    await _secretStore.delete(_secretId(card));
    await _store.delete(_decisionKey(card));
  }

  Future<String> retrieve(RutokenPinBinding card) async {
    if (!await isEnabled(card)) {
      throw const BiometricNotEnabledFailure();
    }
    final bytes = await _secretStore.retrieve(
      id: _secretId(card),
      reason: _biometricPromptText(BiometricPrompt.releaseCardPin),
    );
    if (bytes == null) {
      throw const BiometricNotEnabledFailure();
    }
    try {
      return utf8.decode(bytes, allowMalformed: false);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  /// A changed or blocked PIN must never be attempted automatically again.
  Future<void> invalidate(RutokenPinBinding card) => forget(card);

  /// Called only when the user explicitly forgets the entire wallet.
  Future<void> forgetLegacy(String address) async {
    final oldId = address.toLowerCase().replaceFirst('0x', '');
    await _secretStore.delete('pin.$oldId');
    await _store.delete('$_decisionPrefix$oldId');
  }

  String _decisionKey(RutokenPinBinding card) =>
      '${_decisionPrefix}card.${_cardId(card)}';

  String _secretId(RutokenPinBinding card) => 'pin.card.${_cardId(card)}';

  String _cardId(RutokenPinBinding card) {
    final serial = card.serial.trim();
    if (serial.isEmpty || card.address.isEmpty) {
      throw const VaultFailure.coded(AppErrorCode.cardNotRegistered);
    }
    return '${card.address.toLowerCase()}.${base64Url.encode(utf8.encode(serial))}';
  }
}
