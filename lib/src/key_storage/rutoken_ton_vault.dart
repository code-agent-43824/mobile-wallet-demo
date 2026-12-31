import 'dart:convert';
import 'dart:typed_data';

import 'package:convert/convert.dart';

import '../errors/app_error.dart';
import '../ton/ton_account.dart';
import 'custody_backend.dart';
import 'key_storage_backend.dart';
import 'public_wallet_records.dart';
import 'secure_key_value_store.dart';

/// An Ed25519 key pair on the card: its CKA_ID and public key. Wallet
/// Demo's own and Rutoken's demo wallet's use 16-byte ids; any non-empty id
/// up to 64 bytes is taken.
final class RutokenTonKey {
  RutokenTonKey({
    required List<int> id,
    required List<int> publicKey,
    required this.generatedOnCard,
  }) : id = Uint8List.fromList(id).asUnmodifiableView(),
       account = TonAccount(publicKey) {
    if (this.id.isEmpty || this.id.length > 64) {
      throw const FormatException('Invalid Rutoken TON key identity');
    }
  }

  final Uint8List id;
  final TonAccount account;
  final bool generatedOnCard;

  String get idHex => hex.encode(id);
}

abstract interface class RutokenTonAdapter implements RutokenNativeAdapter {
  /// Every Ed25519 key pair on the card, whoever made it.
  Future<List<RutokenTonKey>> readTonKeys(RutokenNativeSession session);
  Future<RutokenTonKey> importTonKey({
    required RutokenNativeSession session,
    bool requireEmptyMasterSlot = false,
    required Uint8List seed,
    required Uint8List publicKey,
  });
  Future<Uint8List> signTonHash({
    required RutokenNativeSession session,
    required Uint8List keyId,
    required Uint8List hash,
  });
}

final class RutokenTonProfile {
  const RutokenTonProfile({required this.serial, required this.key});

  final String serial;
  final RutokenTonKey key;
}

/// Stores card profiles separately from Ethereum and signs in one NFC session.
final class RutokenTonVault {
  RutokenTonVault({
    required RutokenTonAdapter adapter,
    required SecureKeyValueStore store,
  }) : _adapter = adapter,
       _store = store;

  static const storageKey = PublicWalletRecords.ton;
  final RutokenTonAdapter _adapter;
  final SecureKeyValueStore _store;
  bool _busy = false;
  bool _cancelled = false;

  Future<List<RutokenTonProfile>> profiles() => _profiles(_store);

  Future<List<RutokenTonProfile>> _profiles(SecureKeyValueStore store) async {
    final raw = await PublicWalletRecords.readValue(store, storageKey);
    if (raw == null) return [];
    try {
      return [
        for (final value in jsonDecode(raw) as List)
          RutokenTonProfile(
            serial: value['serial'] as String,
            key: RutokenTonKey(
              id: hex.decode(value['id'] as String),
              publicKey: hex.decode(value['publicKey'] as String),
              generatedOnCard: value['generatedOnCard'] as bool,
            ),
          ),
      ];
    } catch (_) {
      throw const VaultFailure.coded(AppErrorCode.cardDataCorrupted);
    }
  }

  /// Keep physical bindings in storage, but show and scan each key once.
  Future<List<RutokenTonProfile>> wallets({Set<String>? serials}) async {
    final unique = <String, RutokenTonProfile>{};
    for (final profile in await profiles()) {
      if (serials != null && !serials.contains(profile.serial)) continue;
      unique.putIfAbsent(profile.key.account.publicKeyHex, () => profile);
    }
    return List.unmodifiable(unique.values);
  }

  /// Replace only the keys of the card actually read in this session.
  Future<List<RutokenTonProfile>> rememberCard(
    String serial,
    List<RutokenTonKey> keys,
  ) => _register(serial, keys, replaceCard: true);

  /// Takes every Ed25519 key on the card as a wallet of its own (owner
  /// decision, docs/JOURNAL.md 2026-12-09), in place of what was known of
  /// this card before.
  Future<List<RutokenTonProfile>> adopt({required String pin}) =>
      _withSession(pin, (session, serial) async {
        final keys = await _adapter.readTonKeys(session);
        if (keys.isEmpty) {
          throw const VaultFailure.coded(AppErrorCode.cardNoCompatibleWallet);
        }
        return rememberCard(serial, keys);
      });

  /// Writes a TON-only phrase's key — [seed] with its [publicKey] — to the
  /// card and remembers it; the card gets nothing else
  /// (`RutokenProvisioningService.provisionTon`).
  Future<RutokenTonProfile> importKey({
    required String pin,
    required Uint8List seed,
    required Uint8List publicKey,
  }) => _withSession(pin, (session, serial) async {
    final key = await _adapter.importTonKey(
      session: session,
      seed: seed,
      publicKey: publicKey,
    );
    if (key.account.publicKeyHex != hex.encode(publicKey)) {
      throw const VaultFailure.coded(AppErrorCode.cardAddressMismatch);
    }
    return (await _register(serial, [key])).single;
  }, importing: true);

  /// Remembers the TON key that writing the wallet's phrase put on the card
  /// [serial] (`RutokenProvisioningService.provision`).
  Future<RutokenTonProfile> remember(String serial, RutokenTonKey key) async =>
      (await _register(serial, [key])).single;

  Future<Uint8List> sign({
    required RutokenTonProfile profile,
    required String pin,
    required Uint8List hash,
  }) {
    if (hash.length != 32) throw ArgumentError('Expected a TON cell hash');
    final message = Uint8List.fromList(hash);
    return _withSession(pin, (session, serial) async {
      // CKA_ID is local to the tapped card. The displayed profile can come
      // from another card, so resolve the registered binding afresh.
      final bindings = (await profiles()).where(
        (item) => item.serial == serial,
      );
      if (bindings.isEmpty) {
        throw const VaultFailure.coded(AppErrorCode.cardWrongCard);
      }
      final publicKey = profile.key.account.publicKeyHex;
      final binding = bindings
          .where((item) => item.key.account.publicKeyHex == publicKey)
          .singleOrNull;
      if (binding == null) {
        throw const VaultFailure.coded(AppErrorCode.cardAddressMismatch);
      }
      _assertActive();
      final actual = (await _adapter.readTonKeys(
        session,
      )).where((key) => key.idHex == binding.key.idHex).singleOrNull;
      if (actual == null || actual.account.publicKeyHex != publicKey) {
        throw const VaultFailure.coded(AppErrorCode.cardAddressMismatch);
      }
      _assertActive();
      final signature = await _adapter.signTonHash(
        session: session,
        keyId: actual.id,
        hash: message,
      );
      if (!await profile.key.account.verify(message, signature)) {
        throw const VaultFailure.coded(AppErrorCode.cardAddressMismatch);
      }
      return signature;
    });
  }

  Future<void> cancelPendingOperation() async {
    if (!_busy) return;
    _cancelled = true;
    await _adapter.cancelPendingOperation();
  }

  /// Remembers [keys] of the card [serial]: they replace that card's known
  /// keys with [replaceCard], else the ones with the same ids.
  Future<List<RutokenTonProfile>> _register(
    String serial,
    List<RutokenTonKey> keys, {
    bool replaceCard = false,
  }) => PublicWalletRecords.run(_store, (records) async {
    _assertActive();
    if (serial.trim().isEmpty ||
        keys.map((key) => key.idHex).toSet().length != keys.length) {
      throw const VaultFailure.coded(AppErrorCode.cardProfileUnsupported);
    }
    final known = await _profiles(records);
    final added = [
      for (final key in keys) RutokenTonProfile(serial: serial, key: key),
    ];
    final ids = {for (final key in keys) key.idHex};
    final updated = [
      ...known.where(
        (candidate) =>
            candidate.serial != serial ||
            (!replaceCard && !ids.contains(candidate.key.idHex)),
      ),
      ...added,
    ];
    _assertActive();
    await _save(records, updated);
    return added;
  });

  /// Remove only this phone's bindings. Another card may still back the
  /// very same TON public key, and its CKA_ID must remain usable.
  Future<void> forgetCards(Set<String> serials) =>
      PublicWalletRecords.run(_store, (records) async {
        if (serials.isEmpty) return;
        final known = await _profiles(records);
        final remaining = known
            .where((p) => !serials.contains(p.serial))
            .toList();
        if (known.length != remaining.length) await _save(records, remaining);
      });

  Future<void> _save(
    SecureKeyValueStore store,
    List<RutokenTonProfile> updated,
  ) => store.write(
    storageKey,
    jsonEncode([
      for (final item in updated)
        {
          'serial': item.serial,
          'id': item.key.idHex,
          'publicKey': item.key.account.publicKeyHex,
          'generatedOnCard': item.key.generatedOnCard,
        },
    ]),
  );

  Future<T> _withSession<T>(
    String pin,
    Future<T> Function(RutokenNativeSession, String) use, {
    bool importing = false,
  }) => _operation(() => _openSession(pin, use, importing: importing));

  Future<T> _operation<T>(Future<T> Function() use) async {
    if (_busy) throw const VaultFailure.coded(AppErrorCode.cardNativeFailure);
    _busy = true;
    _cancelled = false;
    try {
      final result = await use();
      _assertActive();
      return result;
    } finally {
      _busy = false;
    }
  }

  Future<T> _openSession<T>(
    String pin,
    Future<T> Function(RutokenNativeSession, String) use, {
    required bool importing,
  }) async {
    if (pin.isEmpty) throw const VaultFailure.coded(AppErrorCode.cardPinEmpty);
    _assertActive();
    final session = await _adapter.openSession(pin: pin);
    Object? primaryFailure;
    try {
      _assertActive();
      final serial = session.serial;
      if (serial == null || serial.isEmpty) {
        throw const VaultFailure.coded(AppErrorCode.cardProfileUnsupported);
      }
      await _adapter.checkCardAccess(session, importing: importing);
      _assertActive();
      return await use(session, serial);
    } catch (error) {
      primaryFailure = error;
      rethrow;
    } finally {
      try {
        await _adapter.closeSession(session);
      } catch (_) {
        if (primaryFailure == null) rethrow;
      }
    }
  }

  void _assertActive() {
    if (_cancelled) throw const VaultFailure.coded(AppErrorCode.cardCancelled);
  }
}
