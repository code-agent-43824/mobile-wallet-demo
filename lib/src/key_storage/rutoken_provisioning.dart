import 'dart:convert';
import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:convert/convert.dart' show hex;
import 'package:bip39/bip39.dart' as bip39;
import 'package:unorm_dart/unorm_dart.dart' as unorm;
import 'package:web3dart/web3dart.dart' show bytesToHex, publicKeyToAddress;

import '../bitcoin/bitcoin_hd.dart';
import '../errors/app_error.dart';
import '../phrase/phrase_keys.dart';
import '../phrase/wallet_phrase.dart';
import 'bitcoin_key_store.dart';
import 'custody_backend.dart';
import 'key_derivation.dart';
import 'public_wallet_records.dart';
import 'rutoken_hardware_wallet.dart';
import 'rutoken_method_channel_adapter.dart';
import 'rutoken_ton_vault.dart';
import 'secure_key_value_store.dart';

class RutokenProvisioningResult {
  const RutokenProvisioningResult({
    required this.account,
    required this.publicAccount,
    this.serial,
  });

  final String? serial;
  final WalletAccountDescriptor account;
  final WalletAccountPublicKey publicAccount;
}

/// One wallet may be reached through several independently registered cards.
/// This list records observations, never a hardware group or its size.
typedef RutokenCardIdentity = ({String serial, String? label});

class RutokenCardProfile {
  const RutokenCardProfile({
    required this.id,
    required this.account,
    this.publicAccount,
    this.serial,
    this.label,
    this.cards = const [],
  });

  /// Stable identity of the profile: the lowercased address. Two cards holding
  /// the same key *are* the same wallet, so the address is the right key —
  /// and unlike the serial it exists for profiles registered before the
  /// serial was read (v1.53 and earlier).
  final String id;

  final WalletAccountDescriptor account;

  /// Public export data, absent on address-only transports.
  final WalletAccountPublicKey? publicAccount;

  final List<RutokenCardIdentity> cards;

  /// Preferred physical card for the biometric shortcut. Manual PIN entry
  /// does not depend on this preference.
  final String? serial;

  /// The token's own label, when the transport reported it.
  final String? label;

  static String idForAddress(String address) => address.toLowerCase();
}

/// Registers a wallet from a card or imports a backed-up phrase. These are
/// different operations. Attaching an existing wallet never writes to the card.
class RutokenProvisioningService {
  const RutokenProvisioningService({
    required RutokenNativeAdapter adapter,
    required SecureKeyValueStore store,
  }) : _adapter = adapter,
       _store = store;

  static const String accountPath = RutokenEthereumAdapter.accountPath;
  static const String addressPath = RutokenEthereumAdapter.addressPath;
  static const String _metadataKey = PublicWalletRecords.profiles;

  final RutokenNativeAdapter _adapter;
  final SecureKeyValueStore _store;

  /// The phrase's TON key by [scheme], or by its default one
  /// ([PhraseKeys.defaultTonScheme]): the private seed the card stores and
  /// its public key. The caller clears the seed.
  static Future<(Uint8List, Uint8List)> _tonKey(
    String mnemonic,
    String passphrase,
    TonKeyScheme? scheme,
  ) => runKeyDerivation(() {
    final seed = PhraseKeys.tonPrivateSeed(
      mnemonic,
      scheme ?? PhraseKeys.defaultTonScheme(WalletPhrase.analyze(mnemonic)),
      passphrase: passphrase,
    );
    return (seed, PhraseKeys.tonPublicKey(seed));
  });

  /// Writes [mnemonic]'s master key to the card, and its TON key of
  /// [tonScheme] (the phrase's default when null) where the adapter can.
  Future<RutokenProvisioningResult> provision({
    required String mnemonic,
    required String passphrase,
    required String pin,
    TonKeyScheme? tonScheme,
  }) async {
    final normalizedMnemonic = _normalizeMnemonic(mnemonic);
    if (!bip39.validateMnemonic(normalizedMnemonic)) {
      throw const RutokenNativeException.coded(AppErrorCode.invalidMnemonic);
    }
    if (pin.isEmpty) {
      throw const RutokenNativeException.coded(AppErrorCode.cardPinEmpty);
    }

    Uint8List? seed;
    Uint8List? masterPrivateKey;
    Uint8List? masterChainCode;
    // The card also takes the phrase's TON key (Ed25519), where the adapter
    // can write one.
    final tonAdapter = _adapter is RutokenTonAdapter ? _adapter : null;
    Uint8List? tonSeed;
    Uint8List? tonPublicKey;
    try {
      if (tonAdapter != null) {
        (tonSeed, tonPublicKey) = await _tonKey(
          normalizedMnemonic,
          passphrase,
          tonScheme,
        );
      }
      seed = bip39.mnemonicToSeed(
        unorm.nfkd(normalizedMnemonic),
        passphrase: unorm.nfkd(passphrase),
      );
      final master = bip32.BIP32.fromSeed(seed);
      final privateKey = master.privateKey;
      if (privateKey == null || privateKey.length != 32) {
        throw const RutokenNativeException.coded(
          AppErrorCode.cardMasterKeyFailed,
        );
      }
      masterPrivateKey = Uint8List.fromList(privateKey);
      masterChainCode = Uint8List.fromList(master.chainCode);
      // An import already has the root in memory. Keep the public accounts
      // without requiring a second derivation on older hardware.
      final bitcoinAccounts = BitcoinAccountKey.allFromRoot(master);

      final accountNode = master.derivePath(accountPath);
      final addressNode = master.derivePath(addressPath);
      final expectedAddress =
          '0x${bytesToHex(publicKeyToAddress(_uncompressedXY(addressNode.publicKey)))}';
      final provisionalAccount = WalletAccountDescriptor(
        backendId: 'rutoken_nfc',
        address: expectedAddress,
        derivationPath: addressPath,
      );
      final publicAccount = WalletAccountPublicKey(
        account: provisionalAccount,
        accountPath: accountPath,
        accountDepth: accountNode.depth,
        compressedPublicKey: Uint8List.fromList(accountNode.publicKey),
        chainCode: Uint8List.fromList(accountNode.chainCode),
        sourceFingerprint: _asUint32(master.fingerprint),
        parentFingerprint: accountNode.parentFingerprint,
      );

      // Refuse unreadable local records before the first irreversible card
      // write. Repeat the checks against the latest records at publication.
      await BitcoinKeyStore(store: _store).read(walletAddress: expectedAddress);
      if (tonAdapter != null) {
        await RutokenTonVault(adapter: tonAdapter, store: _store).profiles();
      }
      final session = await _adapter.openSession(pin: pin);
      // The token's own identity, reported when the session opened. Recorded so
      // the picker can tell two cards apart by more than their address.
      final serial = session.serial;
      final tokenLabel = session.label;
      WalletAccountDescriptor? imported;
      RutokenTonKey? tonKey;
      Object? closeError;
      StackTrace? closeStackTrace;
      try {
        await _adapter.checkCardAccess(session, importing: true);
        // Keep only public recovery data before the first write, and only
        // after confirming that an import is allowed for this card.
        await _writeMetadata(publicAccount, state: 'pending');
        // TON first: writing the same key again completes or reuses it, so a
        // card left between the two writes can be written again, while the
        // master key is never replaced.
        if (tonAdapter != null && serial != null && serial.isNotEmpty) {
          tonKey = await tonAdapter.importTonKey(
            session: session,
            requireEmptyMasterSlot: true,
            seed: tonSeed!,
            publicKey: tonPublicKey!,
          );
          if (tonKey.account.publicKeyHex != hex.encode(tonPublicKey)) {
            throw const RutokenNativeException.coded(
              AppErrorCode.cardAddressMismatch,
            );
          }
        }
        imported = await _adapter.importWallet(
          session: session,
          masterPrivateKey: masterPrivateKey,
          chainCode: masterChainCode,
        );
      } finally {
        try {
          await _adapter.closeSession(session);
        } catch (error, stackTrace) {
          closeError = error;
          closeStackTrace = stackTrace;
        }
      }

      if (imported.derivationPath != addressPath ||
          imported.address.toLowerCase() != expectedAddress.toLowerCase()) {
        throw const RutokenNativeException.coded(
          AppErrorCode.cardAddressMismatch,
        );
      }
      final verifiedPublicAccount = WalletAccountPublicKey(
        account: imported,
        accountPath: publicAccount.accountPath,
        accountDepth: publicAccount.accountDepth,
        compressedPublicKey: publicAccount.compressedPublicKey,
        chainCode: publicAccount.chainCode,
        sourceFingerprint: publicAccount.sourceFingerprint,
        parentFingerprint: publicAccount.parentFingerprint,
      );
      await PublicWalletRecords.run(_store, (records) async {
        final bitcoinStore = BitcoinKeyStore(store: records);
        final known = await bitcoinStore.read(walletAddress: expectedAddress);
        await bitcoinStore.remember(
          walletAddress: expectedAddress,
          keys: BitcoinWalletKeys(
            accounts: bitcoinAccounts,
            legacyUsed: known?.legacyUsed ?? const {},
          ),
        );
        if (tonKey != null) {
          await RutokenTonVault(
            adapter: tonAdapter!,
            store: records,
          ).remember(serial!, tonKey);
        }
        await _writeMetadata(
          verifiedPublicAccount,
          state: 'active',
          serial: serial,
          label: tokenLabel,
          records: records,
        );
      });
      if (closeError != null) {
        Error.throwWithStackTrace(closeError, closeStackTrace!);
      }
      return RutokenProvisioningResult(
        account: imported,
        publicAccount: verifiedPublicAccount,
        serial: serial,
      );
    } finally {
      seed?.fillRange(0, seed.length, 0);
      masterPrivateKey?.fillRange(0, masterPrivateKey.length, 0);
      masterChainCode?.fillRange(0, masterChainCode.length, 0);
      tonSeed?.fillRange(0, tonSeed.length, 0);
    }
  }

  /// Writes a TON-only phrase (TON, not BIP-39) to the card: only its native
  /// Ed25519 key, no master key and no Ethereum profile. The card's wallet is
  /// on the TON page.
  Future<RutokenTonProfile> provisionTon({
    required String mnemonic,
    required String pin,
  }) async {
    final normalized = _normalizeMnemonic(mnemonic);
    final analysis = WalletPhrase.analyze(normalized);
    if (analysis.bip39 || analysis.ton != TonPhraseKind.basic) {
      throw const RutokenNativeException.coded(AppErrorCode.invalidMnemonic);
    }
    final adapter = _adapter;
    if (adapter is! RutokenTonAdapter) {
      throw const RutokenNativeException.coded(
        AppErrorCode.cardProfileUnsupported,
      );
    }
    final (seed, publicKey) = await _tonKey(
      normalized,
      '',
      TonKeyScheme.native,
    );
    try {
      return await RutokenTonVault(
        adapter: adapter,
        store: _store,
      ).importKey(pin: pin, seed: seed, publicKey: publicKey);
    } finally {
      seed.fillRange(0, seed.length, 0);
    }
  }

  /// First tap only. Nothing here registers a wallet, creates a phrase,
  /// resumes an exchange or retries an interrupted generation command.
  Future<void> beginSet({required int cardCount, required String pin}) async {
    if (cardCount != 2 && cardCount != 3) {
      throw ArgumentError.value(
        cardCount,
        'cardCount',
        'Expected 2 or 3 cards.',
      );
    }
    final adapter = _adapter;
    if (adapter is! RutokenSetAdapter) {
      throw const RutokenNativeException.coded(AppErrorCode.cardSetUnavailable);
    }
    await _withSession(pin, (session) async {
      final status = await adapter.checkCardAccess(session, importing: true);
      if (status != RutokenSetState.canStart ||
          (session.serial?.trim().isEmpty ?? true)) {
        throw const RutokenNativeException.coded(
          AppErrorCode.cardSetUnavailable,
        );
      }
      await adapter.startSetWithMasters(session, cardCount: cardCount);
    });
  }

  Future<T> _withSession<T>(
    String pin,
    Future<T> Function(RutokenNativeSession session) run,
  ) async {
    if (pin.isEmpty) {
      throw const RutokenNativeException.coded(AppErrorCode.cardPinEmpty);
    }
    final session = await _adapter.openSession(pin: pin);
    Object? primaryFailure;
    try {
      return await run(session);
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

  /// Connects a ready wallet in one NFC session without importing any secrets.
  Future<WalletAccountDescriptor> adoptExisting({required String pin}) async =>
      (await connectCard(pin: pin)).account;

  /// Include the *actual* serial for PIN enrollment. The user's selection
  /// can change between the NFC operation and the biometric offer.
  Future<RutokenHardwareWallet> connectCard({required String pin}) async {
    final wallet = await _withSession(
      pin,
      (session) => RutokenHardwareWallet.read(_adapter, session),
    );
    return PublicWalletRecords.run(_store, (records) async {
      final address = wallet.account.address;
      final id = RutokenCardProfile.idForAddress(address);
      final previous = _activeEntries(
        await _loadDocument(records),
      ).map(_profileFromJson).where((profile) => profile.id == id).singleOrNull;
      final bitcoinStore = BitcoinKeyStore(store: records);
      final savedKeys = await bitcoinStore.read(walletAddress: address);
      wallet.verifyAgainst(previous?.publicAccount, savedKeys);
      final tonVault = _adapter is RutokenTonAdapter
          ? RutokenTonVault(adapter: _adapter, store: records)
          : null;
      if (wallet.finalized && previous != null && tonVault != null) {
        final known = await tonVault.wallets(
          serials: {for (final card in previous.cards) card.serial},
        );
        wallet.verifyTonKeys(known);
      }
      // Retain prior Bitcoin discovery results and publish the active profile last.
      if (wallet.bitcoin case final accounts? when savedKeys == null) {
        await bitcoinStore.remember(
          walletAddress: address,
          keys: BitcoinWalletKeys(accounts: accounts),
        );
      }
      if (wallet.ton case final keys?) {
        await tonVault!.rememberCard(wallet.serial!, keys);
      }
      if (wallet.ethereum case final publicAccount?) {
        await _writeMetadata(
          publicAccount,
          state: 'active',
          serial: wallet.serial,
          label: wallet.label,
          records: records,
        );
      } else {
        await _writeAccount(
          wallet.account,
          serial: wallet.serial,
          label: wallet.label,
          records: records,
        );
      }
      return wallet;
    });
  }

  /// Legacy profiles held just the preferred serial and label. Preserve
  /// those fields for old readers and extend the record only on a write.
  List<RutokenCardIdentity> _cards(Map<String, dynamic> entry) {
    final cards = <String, RutokenCardIdentity>{};
    void add(Map<String, dynamic> item) {
      final serial = (item['serial'] as String?)?.trim();
      if (serial == null || serial.isEmpty) return;
      cards[serial] = (
        serial: serial,
        label: item['label'] as String? ?? cards[serial]?.label,
      );
    }

    for (final item in (entry['cards'] as List? ?? const [])) {
      add(item as Map<String, dynamic>);
    }
    add(entry);
    return List.unmodifiable(cards.values);
  }

  /// Active wallet profiles in registration order. A pending import is
  /// recovery evidence and cannot be selected.
  Future<List<RutokenCardProfile>> loadProfiles() async {
    final document = await _loadDocument();
    return _activeEntries(document).map(_profileFromJson).toList();
  }

  /// Selected wallet and its preferred card, if registered.
  Future<RutokenCardProfile?> loadSelectedProfile() async {
    final document = await _loadDocument();
    final entry = _selectedEntry(document);
    return entry == null ? null : _profileFromJson(entry);
  }

  /// Points later operations at [profileId]. Unknown or half-written ids are
  /// refused rather than silently clearing the selection — an operation must
  /// never end up bound to "no card in particular".
  Future<void> selectProfile(String profileId, {String? serial}) =>
      PublicWalletRecords.run(_store, (records) async {
        final document = await _loadDocument(records);
        final profile = _activeEntries(
          document,
        ).where((entry) => entry['id'] == profileId).singleOrNull;
        if (profile == null) {
          throw const RutokenNativeException.coded(
            AppErrorCode.cardNotRegistered,
          );
        }
        if (serial != null) {
          final choice = _profileFromJson(
            profile,
          ).cards.where((card) => card.serial == serial).singleOrNull;
          if (choice == null) {
            throw const RutokenNativeException.coded(
              AppErrorCode.cardNotRegistered,
            );
          }
          profile['serial'] = choice.serial;
          profile['label'] = choice.label;
        }
        document['selectedId'] = profileId;
        await records.write(_metadataKey, jsonEncode(document));
      });

  /// Forget [profileId] and its local TON bindings without writing to any
  /// card. If selected, fall back to the first remaining active wallet.
  Future<void> forgetProfile(
    String profileId,
  ) => PublicWalletRecords.run(_store, (records) async {
    final document = await _loadDocument(records);
    final entries = _entries(document);
    final profiles = entries
        .where((entry) => entry['id'] != profileId)
        .toList();
    final adapter = _adapter;
    if (adapter is RutokenTonAdapter) {
      final forgotten = {
        for (final entry in entries.where((item) => item['id'] == profileId))
          for (final card in _cards(entry)) card.serial,
      };
      for (final entry in profiles) {
        forgotten.removeAll(_cards(entry).map((card) => card.serial));
      }
      await RutokenTonVault(
        adapter: adapter,
        store: records,
      ).forgetCards(forgotten);
    }
    document['profiles'] = profiles;
    if (document['selectedId'] == profileId) {
      final remaining = profiles.where((entry) => entry['state'] == 'active');
      document['selectedId'] = remaining.isEmpty ? null : remaining.first['id'];
    }
    await records.write(_metadataKey, jsonEncode(document));
  });

  Future<WalletAccountDescriptor?> loadAccountDescriptor() async {
    final entry = _selectedEntry(await _loadDocument());
    if (entry == null) return null;
    try {
      return _accountFromJson(entry);
    } catch (_) {
      throw const RutokenNativeException.coded(AppErrorCode.cardDataCorrupted);
    }
  }

  Future<WalletAccountPublicKey?> loadPublicAccount() async {
    final entry = _selectedEntry(await _loadDocument());
    if (entry == null || entry['compressedPublicKey'] == null) return null;
    try {
      return _publicAccountFromJson(entry);
    } catch (_) {
      throw const RutokenNativeException.coded(AppErrorCode.cardDataCorrupted);
    }
  }

  // --- persistence -----------------------------------------------------------
  //
  // One JSON document under [_metadataKey]: a list of card profiles plus the
  // id of the selected one. Schemas 1 and 2 held a single profile inline, so
  // they are migrated on read — an install that registered a card before v1.55
  // keeps it, still selected, without touching the token.

  Future<Map<String, dynamic>> _loadDocument([
    PublicWalletRecords? records,
  ]) async {
    final raw = await PublicWalletRecords.readValue(
      records ?? _store,
      _metadataKey,
    );
    if (raw == null) return _emptyDocument();
    Object? json;
    try {
      json = jsonDecode(raw);
    } catch (_) {
      throw const RutokenNativeException.coded(AppErrorCode.cardDataCorrupted);
    }
    if (json is! Map<String, dynamic>) {
      throw const RutokenNativeException.coded(AppErrorCode.cardDataCorrupted);
    }
    final schema = json['schema'];
    if (schema == 3) return json;
    if (schema == 1 || schema == 2) return _migrateSingleProfile(json);
    // A newer schema from a downgraded install: refuse rather than guess, so a
    // future format cannot be silently truncated back to this one.
    throw const RutokenNativeException.coded(AppErrorCode.cardDataCorrupted);
  }

  Map<String, dynamic> _emptyDocument() => <String, dynamic>{
    'schema': 3,
    'selectedId': null,
    'profiles': <Map<String, dynamic>>[],
  };

  /// Schemas 1/2 → 3. The single record becomes the one profile, selected when
  /// it was active; a `pending` record migrates as pending and stays unusable,
  /// preserving the crash-recovery marker rather than promoting it.
  Map<String, dynamic> _migrateSingleProfile(Map<String, dynamic> json) {
    final address = json['address'];
    if (address is! String || address.isEmpty) {
      throw const RutokenNativeException.coded(AppErrorCode.cardDataCorrupted);
    }
    final id = RutokenCardProfile.idForAddress(address);
    final entry = Map<String, dynamic>.from(json)
      ..remove('schema')
      ..['id'] = id;
    return <String, dynamic>{
      'schema': 3,
      'selectedId': json['state'] == 'active' ? id : null,
      'profiles': <Map<String, dynamic>>[entry],
    };
  }

  List<Map<String, dynamic>> _entries(Map<String, dynamic> document) {
    final profiles = document['profiles'];
    if (profiles is! List) {
      throw const RutokenNativeException.coded(AppErrorCode.cardDataCorrupted);
    }
    if (profiles.any((entry) => entry is! Map<String, dynamic>)) {
      throw const RutokenNativeException.coded(AppErrorCode.cardDataCorrupted);
    }
    return profiles.cast<Map<String, dynamic>>().toList();
  }

  List<Map<String, dynamic>> _activeEntries(Map<String, dynamic> document) =>
      _entries(document).where((entry) => entry['state'] == 'active').toList();

  Map<String, dynamic>? _selectedEntry(Map<String, dynamic> document) {
    final selectedId = document['selectedId'];
    if (selectedId is! String) return null;
    for (final entry in _activeEntries(document)) {
      if (entry['id'] == selectedId) return entry;
    }
    return null;
  }

  WalletAccountDescriptor _accountFromJson(Map<String, dynamic> json) =>
      WalletAccountDescriptor(
        backendId: json['backendId'] as String,
        address: json['address'] as String,
        derivationPath: json['derivationPath'] as String,
      );

  WalletAccountPublicKey _publicAccountFromJson(Map<String, dynamic> json) =>
      WalletAccountPublicKey(
        account: _accountFromJson(json),
        accountPath: json['accountPath'] as String,
        accountDepth: json['accountDepth'] as int,
        compressedPublicKey: base64Decode(
          json['compressedPublicKey'] as String,
        ),
        chainCode: base64Decode(json['chainCode'] as String),
        sourceFingerprint: json['sourceFingerprint'] as int,
        parentFingerprint: json['parentFingerprint'] as int,
      );

  RutokenCardProfile _profileFromJson(Map<String, dynamic> json) {
    try {
      return RutokenCardProfile(
        id: json['id'] as String,
        account: _accountFromJson(json),
        publicAccount: json['compressedPublicKey'] == null
            ? null
            : _publicAccountFromJson(json),
        cards: _cards(json),
        serial: (json['serial'] as String?)?.trim(),
        label: json['label'] as String?,
      );
    } catch (_) {
      throw const RutokenNativeException.coded(AppErrorCode.cardDataCorrupted);
    }
  }

  /// Inserts or replaces one profile, keeping registration order. Selecting it
  /// is deliberately tied to becoming `active`: a half-written entry must never
  /// be the card an operation binds to.
  Future<void> _upsertProfile(
    Map<String, dynamic> entry, {
    required String state,
    required SecureKeyValueStore store,
  }) => PublicWalletRecords.run(store, (records) async {
    final document = await _loadDocument(records);
    final id = entry['id'] as String;
    final profiles = _entries(document);
    final index = profiles.indexWhere((existing) => existing['id'] == id);
    final existing = index < 0 ? null : profiles[index];
    final active = existing?['state'] == 'active' ? existing : null;
    // A failed attempt to add a second card must never hide the first.
    if (active != null && state == 'pending') return;
    final stored = <String, dynamic>{...?active, ...entry, 'state': state};
    if (state == 'active') {
      final known = active == null ? <RutokenCardIdentity>[] : _cards(active);
      final serial = (entry['serial'] as String?)?.trim();
      final previous = known.where((card) => card.serial == serial).firstOrNull;
      final label = entry['label'] as String? ?? previous?.label;
      // Do not attribute a PIN from a serial-less tap to an older card.
      stored['serial'] = serial?.isEmpty == true ? null : serial;
      stored['label'] = label;
      stored['cards'] = [
        for (final card in known)
          {
            'serial': card.serial,
            'label': card.serial == serial ? label : card.label,
          },
        if (previous == null && serial != null && serial.isNotEmpty)
          {'serial': serial, 'label': label},
      ];
    }
    if (index == -1) {
      profiles.add(stored);
    } else {
      profiles[index] = stored;
    }
    document['profiles'] = profiles;
    if (state == 'active') {
      document['selectedId'] = id;
    }
    await records.write(_metadataKey, jsonEncode(document));
  });

  Future<void> _writeAccount(
    WalletAccountDescriptor account, {
    required PublicWalletRecords records,
    String? serial,
    String? label,
  }) {
    return _upsertProfile(
      <String, dynamic>{
        'id': RutokenCardProfile.idForAddress(account.address),
        'backendId': account.backendId,
        'address': account.address,
        'derivationPath': account.derivationPath,
        'serial': ?serial,
        'label': ?label,
      },
      state: 'active',
      store: records,
    );
  }

  Future<void> _writeMetadata(
    WalletAccountPublicKey publicAccount, {
    required String state,
    PublicWalletRecords? records,
    String? serial,
    String? label,
  }) {
    return _upsertProfile(
      <String, dynamic>{
        'id': RutokenCardProfile.idForAddress(publicAccount.account.address),
        'backendId': publicAccount.account.backendId,
        'address': publicAccount.account.address,
        'derivationPath': publicAccount.account.derivationPath,
        'accountPath': publicAccount.accountPath,
        'accountDepth': publicAccount.accountDepth,
        'compressedPublicKey': base64Encode(publicAccount.compressedPublicKey),
        'chainCode': base64Encode(publicAccount.chainCode),
        'sourceFingerprint': publicAccount.sourceFingerprint,
        'parentFingerprint': publicAccount.parentFingerprint,
        'serial': ?serial,
        'label': ?label,
      },
      state: state,
      store: records ?? _store,
    );
  }

  Uint8List _uncompressedXY(Uint8List compressed) =>
      RutokenEcPoint.decode(compressed).uncompressedXY;

  int _asUint32(Uint8List value) =>
      value.buffer.asByteData(value.offsetInBytes, 4).getUint32(0);

  String _normalizeMnemonic(String mnemonic) => mnemonic
      .trim()
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty)
      .join(' ');
}
