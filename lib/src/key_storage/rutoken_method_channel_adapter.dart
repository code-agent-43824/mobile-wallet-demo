import 'dart:ffi' show Abi;
import 'dart:io' show Platform;

import 'package:blockchain_utils/blockchain_utils.dart' show QuickCrypto;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:pointycastle/ecc/curves/secp256k1.dart';
import 'package:web3dart/web3dart.dart' show bytesToHex, publicKeyToAddress;

import '../bitcoin/bitcoin_hd.dart';
import '../bitcoin/bitcoin_network.dart';
import '../errors/app_error.dart';
import 'custody_backend.dart';
import 'rutoken_ton_vault.dart';

/// Whether this process can load the card libraries.
///
/// Tech debt: they ship for arm64-v8a only, so x86_64 emulators and 32-bit
/// phones run without cards. This is the process ABI, the same fact
/// `WalletDemoApplication.isRutokenSupported` checks on the Kotlin side.
bool get isRutokenSupportedOnThisDevice =>
    Platform.isAndroid && Abi.current() == Abi.androidArm64;

class RutokenNativeException implements Exception, CodedError {
  /// A failure whose text comes from outside the app; shown as is.
  const RutokenNativeException(String message, {this.code = 'rutoken_native'})
    : _message = message,
      errorCode = null,
      errorArgs = const <String, Object>{};

  const RutokenNativeException.coded(
    AppErrorCode this.errorCode, {
    this.code = 'rutoken_native',
    this.errorArgs = const <String, Object>{},
  }) : _message = null;

  final String? _message;

  /// The native layer's stable failure category (`rutoken_cancelled`, …).
  final String code;

  @override
  final AppErrorCode? errorCode;

  @override
  final Map<String, Object> errorArgs;

  @override
  String get message => _message ?? debugDescribeError(errorCode!, errorArgs);

  @override
  String toString() => message;
}

/// Public observations from a single uninterrupted presentation of a card.
/// No authenticated session or private operation is available from this data.
final class RutokenCardInfo {
  const RutokenCardInfo._({
    required String inspectionId,
    required this.serial,
    required this.label,
    required this.model,
    required this.mechanisms,
    required this.pinRetriesLeft,
    required this.pinLocked,
    required this.pinFinalTry,
    required this.pinChangeRequired,
  }) : _inspectionId = inspectionId;

  final String _inspectionId;
  final String? serial;
  final String? label;
  final String? model;
  final Set<int>? mechanisms;
  final int? pinRetriesLeft;
  final bool pinLocked;
  final bool pinFinalTry;
  final bool pinChangeRequired;
}

/// Flutter platform-channel implementation of [RutokenNativeAdapter].
///
/// Native code owns NFC, login and PKCS#11 object/session lifetimes. This Dart
/// layer turns only public EC points into the account descriptor and keeps EVM
/// signature canonicalization in the already-tested EVM layer.
class MethodChannelRutokenNativeAdapter
    implements
        RutokenTonAdapter,
        RutokenBitcoinAdapter,
        RutokenEthereumAdapter,
        RutokenBoundSessionAdapter {
  MethodChannelRutokenNativeAdapter({
    MethodChannel? channel,
    this.confirmLastAttempt,
  }) : _channel = channel ?? const MethodChannel(_channelName);

  static const String _channelName = 'wallet_demo/rutoken';
  static const String addressPath = RutokenEthereumAdapter.addressPath;

  final MethodChannel _channel;
  final Future<bool> Function()? confirmLastAttempt;
  String? _pendingOperationId;
  static int _operationSequence = 0;

  @override
  Future<RutokenNativeSession> openSession({required String pin}) =>
      _openSession(pin);

  @override
  Future<RutokenNativeSession> openBoundSession({
    required String pin,
    required String expectedSerial,
  }) {
    if (expectedSerial.trim().isEmpty) {
      throw const RutokenNativeException.coded(
        AppErrorCode.cardWrongCard,
        code: 'rutoken_wrong_card',
      );
    }
    return _openSession(pin, expectedSerial: expectedSerial);
  }

  /// Read-only discovery. Android repeats the identity and PIN checks just
  /// before login, including after any pause for user confirmation.
  Future<RutokenCardInfo> inspectCard({String? expectedSerial}) async {
    final operationId =
        '${DateTime.now().microsecondsSinceEpoch}-${_operationSequence++}';
    _pendingOperationId = operationId;
    try {
      final data = await _invokeMap('inspectCard', {
        'operationId': operationId,
        'expectedSerial': ?expectedSerial,
      });
      final id = data['inspectionId'];
      final serial = _optionalString(data, 'tokenSerial');
      final retries = data['pinRetriesLeft'];
      final mechanisms = data['mechanisms'];
      if (id is! String ||
          id.isEmpty ||
          data['pinLocked'] is! bool ||
          data['pinFinalTry'] is! bool ||
          data['pinChangeRequired'] is! bool ||
          (retries != null && (retries is! int || retries < 0)) ||
          (mechanisms != null &&
              (mechanisms is! List || mechanisms.any((n) => n is! int)))) {
        throw const RutokenNativeException.coded(
          AppErrorCode.cardNativeFailure,
        );
      }
      if (expectedSerial != null && expectedSerial != serial) {
        throw const RutokenNativeException.coded(
          AppErrorCode.cardWrongCard,
          code: 'rutoken_wrong_card',
        );
      }
      return RutokenCardInfo._(
        inspectionId: id,
        serial: serial,
        label: _optionalString(data, 'tokenLabel'),
        model: _optionalString(data, 'tokenModel'),
        mechanisms: mechanisms is List
            ? Set<int>.unmodifiable(mechanisms.cast<int>())
            : null,
        pinRetriesLeft: retries as int?,
        pinLocked: data['pinLocked'] == true || retries == 0,
        pinFinalTry: data['pinFinalTry'] == true || retries == 1,
        pinChangeRequired: data['pinChangeRequired'] as bool,
      );
    } finally {
      if (_pendingOperationId == operationId) _pendingOperationId = null;
    }
  }

  Future<RutokenNativeSession> _openSession(
    String pin, {
    String? expectedSerial,
  }) async {
    if (pin.isEmpty) {
      throw const RutokenNativeException.coded(AppErrorCode.cardPinEmpty);
    }
    final card = await inspectCard(expectedSerial: expectedSerial);
    if (card.pinLocked) {
      throw const RutokenNativeException.coded(
        AppErrorCode.cardPinLocked,
        code: 'rutoken_pin_locked',
      );
    }
    if (expectedSerial != null &&
        (card.pinChangeRequired || card.pinFinalTry)) {
      throw const RutokenNativeException.coded(
        AppErrorCode.cardManualPin,
        code: 'rutoken_manual_pin',
      );
    }
    if (card.pinFinalTry && await confirmLastAttempt?.call() != true) {
      throw const RutokenNativeException.coded(
        AppErrorCode.cardLastTry,
        code: 'rutoken_last_try',
      );
    }
    final response = await _invokeMap(
      expectedSerial == null ? 'openSession' : 'openBoundSession',
      <String, Object?>{
        'inspectionId': card._inspectionId,
        'expectedSerial': ?expectedSerial,
        'confirmedLastTry': card.pinFinalTry,
        'pin': pin,
      },
    );
    final id = response['sessionId'];
    if (id is! String || id.isEmpty) {
      throw const RutokenNativeException.coded(AppErrorCode.cardNativeFailure);
    }
    final session = RutokenNativeSession(
      id: id,
      openedAtUtc: DateTime.now().toUtc(),
      serial: _optionalString(response, 'tokenSerial'),
      label: _optionalString(response, 'tokenLabel'),
      model: _optionalString(response, 'tokenModel'),
    );
    if (session.serial != card.serial) {
      try {
        await closeSession(session);
      } catch (_) {
        // Preserve the identity failure when a removed card cannot close.
      }
      throw const RutokenNativeException.coded(
        AppErrorCode.cardWrongCard,
        code: 'rutoken_wrong_card',
      );
    }
    return session;
  }

  @override
  Future<WalletAccountPublicKey> readEthereumAccountKey(
    RutokenNativeSession session,
    WalletAccountDescriptor account,
  ) async {
    final data = await _invokeMap('readEthereumAccountKey', {
      'sessionId': session.id,
    });
    final chainCode = _bytes(data, 'accountChainCode');
    if (chainCode.length != 32) {
      throw const RutokenNativeException.coded(AppErrorCode.cardDataCorrupted);
    }
    return WalletAccountPublicKey(
      account: account,
      accountPath: RutokenEthereumAdapter.accountPath,
      accountDepth: 3,
      compressedPublicKey: RutokenEcPoint.decode(
        _bytes(data, 'publicKey'),
      ).compressed,
      chainCode: chainCode,
      sourceFingerprint: _fingerprint(_bytes(data, 'masterPublicKey')),
      parentFingerprint: _fingerprint(_bytes(data, 'parentPublicKey')),
    );
  }

  @override
  Future<List<BitcoinAccountKey>> readBitcoinAccountKeys(
    RutokenNativeSession session, {
    int? masterFingerprint,
  }) async {
    final requested = [
      for (final purpose in BitcoinPurpose.values)
        for (final chain in BitcoinChain.values) (purpose, chain),
    ];
    final reply = await _invokeMap('readBitcoinAccountKeys', {
      'sessionId': session.id,
      'readMasterPoint': masterFingerprint == null,
      'accountPaths': [
        for (final (purpose, chain) in requested)
          RutokenDerivationPath.parse(BitcoinAccountKey.pathOf(purpose, chain)),
      ],
    });
    final results = reply['accounts'];
    if (results is! List || results.length != requested.length) {
      throw const RutokenNativeException(
        'Invalid Bitcoin accounts from the card.',
      );
    }
    final master =
        masterFingerprint ?? _fingerprint(_bytes(reply, 'masterPublicKey'));
    final accounts = <BitcoinAccountKey>[];
    for (var i = 0; i < requested.length; i++) {
      final (purpose, chain) = requested[i];
      final result = results[i];
      if (result is! Map<Object?, Object?>) {
        throw const RutokenNativeException(
          'Invalid Bitcoin account from the card.',
        );
      }
      final chainCode = _bytes(result, 'accountChainCode');
      if (chainCode.length != 32) {
        throw const RutokenNativeException(
          'Invalid Bitcoin chain code from the card.',
        );
      }
      final account = BitcoinAccountKey(
        purpose: purpose,
        chain: chain,
        publicKey: RutokenEcPoint.decode(
          _bytes(result, 'publicKey'),
        ).compressed,
        chainCode: chainCode,
        masterFingerprint: master,
        parentFingerprint: _fingerprint(_bytes(result, 'parentPublicKey')),
      );
      final first = RutokenEcPoint.decode(
        _bytes(result, 'firstPublicKey'),
      ).compressed;
      if (!listEquals(account.childPublicKey(index: 0), first)) {
        throw const RutokenNativeException.coded(
          AppErrorCode.cardAddressMismatch,
        );
      }
      accounts.add(account);
    }
    return List.unmodifiable(accounts);
  }

  static int _fingerprint(Uint8List encodedPoint) {
    final point = RutokenEcPoint.decode(encodedPoint).compressed;
    return ByteData.sublistView(
      Uint8List.fromList(QuickCrypto.hash160(point)),
    ).getUint32(0);
  }

  @override
  Future<void> cancelPendingOperation() async {
    final operationId = _pendingOperationId;
    if (operationId == null) return;
    try {
      await _channel.invokeMethod<void>('cancelOperation', <String, Object?>{
        'operationId': operationId,
      });
    } on PlatformException catch (error) {
      throw _nativeFailure(error);
    } on MissingPluginException {
      // The engine may disappear while an NFC wait is being cancelled.
    }
  }

  @override
  Future<WalletAccountDescriptor?> readAccountDescriptor(
    RutokenNativeSession session,
  ) async {
    final response = await _invokeMap(
      'readAccountDescriptor',
      <String, Object?>{'sessionId': session.id},
    );
    final address = RutokenEcPoint.decode(_bytes(response, 'addressPublicKey'));
    return WalletAccountDescriptor(
      backendId: 'rutoken_nfc',
      address: '0x${bytesToHex(publicKeyToAddress(address.uncompressedXY))}',
      derivationPath: addressPath,
    );
  }

  @override
  Future<RawEcdsaSignature> signDigest({
    required RutokenNativeSession session,
    required String derivationPath,
    required Uint8List digest,
  }) async {
    if (digest.length != 32) {
      throw ArgumentError.value(digest.length, 'digest', 'Expected 32 bytes.');
    }
    final signature = await _invokeBytes('signDigest', <String, Object?>{
      'sessionId': session.id,
      'derivationPath': RutokenDerivationPath.parse(derivationPath),
      'digest': digest,
    });
    return RawEcdsaSignature.fromBytes(signature);
  }

  @override
  Future<void> closeSession(RutokenNativeSession session) =>
      _invokeVoid('closeSession', <String, Object?>{'sessionId': session.id});

  @override
  Future<WalletAccountDescriptor> importWallet({
    required RutokenNativeSession session,
    required Uint8List masterPrivateKey,
    required Uint8List chainCode,
  }) async {
    if (masterPrivateKey.length != 32 || chainCode.length != 32) {
      throw const RutokenNativeException(
        'Rutoken provisioning requires a 32-byte master key and chain code.',
      );
    }
    final response = await _invokeMap('importWallet', <String, Object?>{
      'sessionId': session.id,
      'masterPrivateKey': masterPrivateKey,
      'chainCode': chainCode,
    });
    final address = RutokenEcPoint.decode(_bytes(response, 'addressPublicKey'));
    return WalletAccountDescriptor(
      backendId: 'rutoken_nfc',
      address: '0x${bytesToHex(publicKeyToAddress(address.uncompressedXY))}',
      derivationPath: addressPath,
    );
  }

  @override
  Future<List<RutokenTonKey>> readTonKeys(RutokenNativeSession session) async {
    try {
      final response = await _channel.invokeMethod<Object?>('readTonKeys', {
        'sessionId': session.id,
      });
      if (response is! List<Object?>) {
        throw const RutokenNativeException(
          'readTonKeys returned an invalid response.',
        );
      }
      return [
        for (final key in response)
          if (key is Map<Object?, Object?>)
            _tonKey(key)
          else
            throw const RutokenNativeException(
              'Invalid TON key from the card.',
            ),
      ];
    } on PlatformException catch (error) {
      throw _nativeFailure(error);
    } on MissingPluginException {
      throw const RutokenNativeException(
        'Rutoken native bridge is available only in the Android build.',
      );
    }
  }

  @override
  Future<RutokenTonKey> importTonKey({
    required RutokenNativeSession session,
    bool requireEmptyMasterSlot = false,
    required Uint8List seed,
    required Uint8List publicKey,
  }) async => _tonKey(
    await _invokeMap(
      requireEmptyMasterSlot ? 'importWalletTonKey' : 'importTonKey',
      {'sessionId': session.id, 'seed': seed, 'publicKey': publicKey},
    ),
  );

  @override
  Future<Uint8List> signTonHash({
    required RutokenNativeSession session,
    required Uint8List keyId,
    required Uint8List hash,
  }) => _invokeBytes('signTonHash', {
    'sessionId': session.id,
    'keyId': keyId,
    'hash': hash,
  });

  RutokenTonKey _tonKey(Map<Object?, Object?> response) {
    try {
      return RutokenTonKey(
        id: _bytes(response, 'keyId'),
        publicKey: _bytes(response, 'publicKey'),
        generatedOnCard: response['generatedOnCard'] as bool,
      );
    } on FormatException {
      throw const RutokenNativeException('Invalid TON key from the card.');
    } on TypeError {
      throw const RutokenNativeException('Invalid TON key from the card.');
    }
  }

  Future<Map<Object?, Object?>> _invokeMap(
    String method,
    Map<String, Object?> arguments,
  ) async {
    try {
      final response = await _channel.invokeMethod<Object?>(method, arguments);
      if (response is Map<Object?, Object?>) return response;
      throw RutokenNativeException('$method returned an invalid response.');
    } on PlatformException catch (error) {
      throw _nativeFailure(error);
    } on MissingPluginException {
      throw const RutokenNativeException(
        'Rutoken native bridge is available only in the Android build.',
      );
    }
  }

  Future<Uint8List> _invokeBytes(
    String method,
    Map<String, Object?> arguments,
  ) async {
    try {
      final response = await _channel.invokeMethod<Object?>(method, arguments);
      if (response is Uint8List) return response;
      throw RutokenNativeException('$method returned an invalid byte array.');
    } on PlatformException catch (error) {
      throw _nativeFailure(error);
    } on MissingPluginException {
      throw const RutokenNativeException(
        'Rutoken native bridge is unavailable in this build.',
        code: 'rutoken_unavailable',
      );
    }
  }

  Future<void> _invokeVoid(
    String method,
    Map<String, Object?> arguments,
  ) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on PlatformException catch (error) {
      throw _nativeFailure(error);
    } on MissingPluginException {
      // Idempotent teardown: a disappearing engine must not hide the original
      // operation result from the caller.
    }
  }

  RutokenNativeException _nativeFailure(PlatformException error) {
    final errorCode = switch (error.code) {
      'rutoken_cancelled' => AppErrorCode.cardCancelled,
      'rutoken_timeout' => AppErrorCode.cardTimeout,
      'rutoken_unsupported' => AppErrorCode.cardProfileUnsupported,
      'rutoken_wrong_card' => AppErrorCode.cardWrongCard,
      'rutoken_manual_pin' => AppErrorCode.cardManualPin,
      'rutoken_last_try' => AppErrorCode.cardLastTry,
      'rutoken_operation_state' => AppErrorCode.cardOperationState,
      'rutoken_session_expired' => AppErrorCode.cardSessionExpired,
      'rutoken_device_error' => AppErrorCode.cardDeviceError,
      'rutoken_storage_full' => AppErrorCode.cardStorageFull,
      'rutoken_pin_invalid' => AppErrorCode.cardPinInvalid,
      'rutoken_pin_locked' => AppErrorCode.cardPinLocked,
      'rutoken_nfc_lost' => AppErrorCode.cardNfcLost,
      'rutoken_ton_key_exists' ||
      'rutoken_wallet_exists' => AppErrorCode.cardAlreadyConfigured,
      _ => AppErrorCode.cardNativeFailure,
    };
    return RutokenNativeException.coded(errorCode, code: error.code);
  }

  Uint8List _bytes(Map<Object?, Object?> response, String key) {
    final value = response[key];
    if (value is Uint8List) return value;
    throw RutokenNativeException("Rutoken response has no '$key' bytes.");
  }

  /// Serial-less legacy cards may use manual login only.
  String? _optionalString(Map<Object?, Object?> response, String key) {
    final value = response[key];
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}

/// Validates PKCS#11's optional DER OCTET STRING wrapper and normalizes either
/// compressed or uncompressed SEC1 secp256k1 public points.
class RutokenEcPoint {
  const RutokenEcPoint._({
    required this.compressed,
    required this.uncompressedXY,
  });

  final Uint8List compressed;
  final Uint8List uncompressedXY;

  static RutokenEcPoint decode(Uint8List encoded) {
    final raw = _unwrapOctetString(encoded);
    if (!_isCompressed(raw) && !_isUncompressed(raw)) {
      throw RutokenNativeException(
        'Rutoken EC point has unsupported SEC1 encoding '
        '(${raw.length} bytes, prefix ${_prefix(raw)}).',
      );
    }

    Uint8List compressed;
    Uint8List uncompressed;
    try {
      final point = ECCurve_secp256k1().curve.decodePoint(raw);
      if (point == null || point.isInfinity) {
        throw const FormatException('Point is not on secp256k1.');
      }
      compressed = Uint8List.fromList(point.getEncoded(true));
      uncompressed = Uint8List.fromList(point.getEncoded(false));
    } catch (_) {
      throw const RutokenNativeException(
        'Rutoken EC point is not a valid secp256k1 public key.',
      );
    }

    if (!_isCompressed(compressed) || !_isUncompressed(uncompressed)) {
      throw const RutokenNativeException(
        'Rutoken EC point normalization returned an invalid secp256k1 key.',
      );
    }
    return RutokenEcPoint._(
      compressed: compressed,
      uncompressedXY: Uint8List.sublistView(uncompressed, 1),
    );
  }

  static Uint8List _unwrapOctetString(Uint8List encoded) {
    if (_isCompressed(encoded) || _isUncompressed(encoded)) return encoded;
    if (encoded.length < 3 || encoded.first != 0x04) {
      throw const RutokenNativeException('Invalid DER EC-point wrapper.');
    }
    var offset = 1;
    var length = encoded[offset++];
    if ((length & 0x80) != 0) {
      final count = length & 0x7f;
      if (count == 0 || count > 2 || encoded.length < offset + count) {
        throw const RutokenNativeException('Invalid DER EC-point length.');
      }
      length = 0;
      for (var index = 0; index < count; index++) {
        length = (length << 8) | encoded[offset++];
      }
    }
    if (offset + length != encoded.length) {
      throw const RutokenNativeException('Truncated DER EC point.');
    }
    return Uint8List.sublistView(encoded, offset);
  }

  static bool _isCompressed(Uint8List value) =>
      value.length == 33 && (value.first == 0x02 || value.first == 0x03);

  static bool _isUncompressed(Uint8List value) =>
      value.length == 65 && value.first == 0x04;

  static String _prefix(Uint8List value) => value.isEmpty
      ? 'none'
      : '0x${value.first.toRadixString(16).padLeft(2, '0')}';
}

class RutokenDerivationPath {
  const RutokenDerivationPath._();

  static List<int> parse(String path) {
    final parts = path.split('/');
    if (parts.isEmpty || parts.first.toLowerCase() != 'm') {
      throw ArgumentError.value(
        path,
        'path',
        "Expected a path starting with 'm'.",
      );
    }
    return parts
        .skip(1)
        .map((part) {
          final hardened = part.endsWith("'") || part.endsWith('h');
          final digits = hardened ? part.substring(0, part.length - 1) : part;
          final index = int.tryParse(digits);
          if (index == null || index < 0 || index >= 0x80000000) {
            throw ArgumentError.value(
              path,
              'path',
              'Invalid BIP-32 component.',
            );
          }
          return hardened ? index | 0x80000000 : index;
        })
        .toList(growable: false);
  }
}
