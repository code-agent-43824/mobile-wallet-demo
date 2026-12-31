import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/key_storage/custody_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/key_storage_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/rutoken_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/ton/ton_account.dart';
import 'package:mobile_wallet_demo/src/ton/ton_wallet_controller.dart';
import 'package:mobile_wallet_demo/src/ton/ton_network.dart';

import 'fixtures/phone_wallet_fixture.dart';
import 'fixtures/ton_test_vectors.dart';

const _publicKey =
    'f6c450a16bb1c514e22f1977e390a3025599aa1e7b00068a6aacf2119484c1bd';
const _address = '0QC2w3H-ofk4DSeQynfr5fUiDdiVjxYoi8PGzW9Zd7X-sz0t';
const _signature =
    'af055d57adeb5069c9196e557ff271fc8e2467da3ac97c3ea09b1155e7e44121a'
    '5caf1e083b49f8721671af869d5c3b2e6344408200aceca1754ef143e1fab03';
final _hash = Uint8List.fromList(List.generate(32, (index) => index));

void main() {
  group('phone', () {
    setUp(() => PhoneSecureVault.debugIterationsOverride = 1);
    tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

    Future<bool> verifies(List<int> signature, String publicKeyHex) =>
        Ed25519().verify(
          _hash,
          signature: Signature(
            signature,
            publicKey: SimplePublicKey(
              hex.decode(publicKeyHex),
              type: KeyPairType.ed25519,
            ),
          ),
        );

    test('the TON key kept at save signs from the phone phrase after a '
        'restart', () async {
      final store = InMemorySecureKeyValueStore();
      final wallet = PhoneSecureVault(store: store);
      await wallet.importWallet(mnemonic: phoneTestPhrase, pin: '123456');
      final ton = PhoneTonVault(vault: wallet, store: store);
      expect(await ton.getAccount(), isNull);
      final account = await ton.remember(
        scheme: TonKeyScheme.native,
        publicKey: hex.decode(phoneTonPublicKey),
      );
      expect(account.publicKeyHex, phoneTonPublicKey);
      final stored = await store.read(PhoneTonVault.storageKey);
      expect(stored, contains('"scheme":"native"'));
      expect(stored, isNot(contains(phoneTestPhrase.split(' ').first)));

      final restarted = PhoneTonVault(
        vault: PhoneSecureVault(store: store),
        store: store,
      );
      final restored = (await restarted.getAccount())!;
      expect(restored.address, account.address);
      await expectLater(
        restarted.sign(account: restored, hash: _hash, pin: '654321'),
        throwsA(isA<InvalidPinFailure>()),
      );
      final signature = await restarted.sign(
        account: restored,
        hash: _hash,
        pin: '123456',
      );
      expect(await verifies(signature, phoneTonPublicKey), isTrue);
      // The same key signs for its other versions and networks.
      final older = await restarted.sign(
        account: restored
            .onNetwork(TonNetwork.mainnet)
            .withVersion(TonWalletVersion.v4r2),
        hash: _hash,
        pin: '123456',
      );
      expect(older, signature);
      // Another key's wallet is refused before the PIN is asked.
      await expectLater(
        restarted.sign(
          account: TonAccount(hex.decode(_publicKey)),
          hash: _hash,
          pin: '123456',
        ),
        throwsA(
          isA<VaultFailure>().having(
            (error) => error.errorCode,
            'code',
            AppErrorCode.txSenderMismatch,
          ),
        ),
      );
    });

    test(
      'a BIP-39 phrase that TON does not take signs with its SLIP-10 key',
      () async {
        final store = InMemorySecureKeyValueStore();
        final wallet = PhoneSecureVault(store: store);
        const phrase =
            'abandon abandon abandon abandon abandon abandon abandon abandon '
            'abandon abandon abandon about';
        await wallet.importWallet(mnemonic: phrase, pin: '123456');
        final ton = PhoneTonVault(vault: wallet, store: store);
        final keys = PhraseKeys.deriveSync(phrase);
        expect(keys.tonPublicKeys.keys, [TonKeyScheme.slip10]);
        final account = await ton.remember(
          scheme: TonKeyScheme.slip10,
          publicKey: keys.tonPublicKeys[TonKeyScheme.slip10]!,
        );
        expect(
          await store.read(PhoneTonVault.storageKey),
          contains('"scheme":"slip10"'),
        );
        final signature = await ton.sign(
          account: account,
          hash: _hash,
          pin: '123456',
        );
        expect(await verifies(signature, account.publicKeyHex), isTrue);
      },
    );

    test(
      'the scheme chosen at save signs, SLIP-10 with the BIP-39 passphrase',
      () async {
        final store = InMemorySecureKeyValueStore();
        final wallet = PhoneSecureVault(store: store);
        await wallet.importWallet(
          mnemonic: phoneTestPhrase,
          passphrase: 'extra words',
          pin: '123456',
        );
        final keys = PhraseKeys.deriveSync(
          phoneTestPhrase,
          passphrase: 'extra words',
        );
        final slip10 = keys.tonPublicKeys[TonKeyScheme.slip10]!;
        // The passphrase moves the SLIP-10 key, not the native one.
        expect(hex.encode(slip10), isNot(phoneTonSlip10PublicKey));
        expect(
          hex.encode(keys.tonPublicKeys[TonKeyScheme.native]!),
          phoneTonPublicKey,
        );
        final ton = PhoneTonVault(vault: wallet, store: store);
        final account = await ton.remember(
          scheme: TonKeyScheme.slip10,
          publicKey: slip10,
        );
        expect(account.publicKeyHex, hex.encode(slip10));
        final signature = await ton.sign(
          account: account,
          hash: _hash,
          pin: '123456',
        );
        expect(await verifies(signature, hex.encode(slip10)), isTrue);
      },
    );

    test('a key left by a deleted wallet is not the next wallet\'s', () async {
      final store = InMemorySecureKeyValueStore();
      final wallet = PhoneSecureVault(store: store);
      await wallet.importWallet(mnemonic: phoneTestPhrase, pin: '123456');
      final ton = PhoneTonVault(vault: wallet, store: store);
      await ton.remember(
        scheme: TonKeyScheme.native,
        publicKey: hex.decode(phoneTonPublicKey),
      );
      await wallet.clear();
      expect(await ton.getAccount(), isNull);
      await wallet.createWallet(pin: '123456');
      expect(await ton.getAccount(), isNull);
      expect(await store.read(PhoneTonVault.storageKey), isNotNull);
    });

    test(
      'a saved phone wallet recovers and signs with its other TON key',
      () async {
        final store = InMemorySecureKeyValueStore();
        final wallet = PhoneSecureVault(store: store);
        await wallet.importWallet(mnemonic: phoneTestPhrase, pin: phoneTestPin);
        final ton = PhoneTonVault(vault: wallet, store: store);
        await ton.remember(
          scheme: TonKeyScheme.native,
          publicKey: hex.decode(phoneTonPublicKey),
        );
        await expectLater(
          ton.recoverPublicKeys(pin: '654321'),
          throwsA(isA<InvalidPinFailure>()),
        );
        expect(await ton.canRecoverPublicKeys(), isTrue);

        await ton.recoverPublicKeys(pin: phoneTestPin);
        final accounts = await ton.getAccounts();
        expect(accounts.map((account) => account.publicKeyHex), [
          phoneTonPublicKey,
          phoneTonSlip10PublicKey,
        ]);
        expect(await ton.canRecoverPublicKeys(), isFalse);
        final signature = await ton.sign(
          account: accounts.last
              .onNetwork(TonNetwork.mainnet)
              .withVersion(TonWalletVersion.v4r2),
          hash: _hash,
          pin: phoneTestPin,
        );
        expect(await verifies(signature, phoneTonSlip10PublicKey), isTrue);
      },
    );
  });

  test(
    'a remembered card key keeps public metadata and signs on the exact card',
    () async {
      final store = InMemorySecureKeyValueStore();
      final adapter = _Card();
      final vault = RutokenTonVault(adapter: adapter, store: store);
      final key = RutokenTonKey(
        id: List.filled(16, 1),
        publicKey: hex.decode(_publicKey),
        generatedOnCard: false,
      );
      adapter.keys.add(key);
      final profile = await vault.remember('serial-a', key);
      expect(profile.key.account.address, _address);
      expect(adapter.closes, 0);
      final record = await store.read(RutokenTonVault.storageKey);
      expect(record, contains(_publicKey));
      expect(record, isNot(contains(tonTestMnemonic)));
      expect((await vault.profiles()).single.serial, 'serial-a');

      // Adopting the same card finds the same key, not a second wallet.
      expect((await vault.adopt(pin: '123456')).single.key.idHex, key.idHex);
      expect(await vault.profiles(), hasLength(1));
      expect(adapter.closes, 1);

      adapter.serial = 'serial-b';
      await expectLater(
        vault.sign(profile: profile, pin: '123456', hash: _hash),
        throwsA(
          isA<VaultFailure>().having(
            (error) => error.errorCode,
            'code',
            AppErrorCode.cardWrongCard,
          ),
        ),
      );
      expect(adapter.signs, 0);
      expect(adapter.closes, 2);
      adapter.serial = 'serial-a';
      expect(
        hex.encode(
          await vault.sign(profile: profile, pin: '123456', hash: _hash),
        ),
        _signature,
      );
      expect(adapter.signs, 1);
      expect(adapter.closes, 3);
    },
  );

  test(
    'one TON wallet signs with either registered card and its own CKA_ID',
    () async {
      final store = InMemorySecureKeyValueStore();
      final adapter = _Card();
      final vault = RutokenTonVault(adapter: adapter, store: store);
      RutokenTonKey key(int id, {bool other = false}) => RutokenTonKey(
        id: [id],
        publicKey: other ? List.filled(32, 9) : hex.decode(_publicKey),
        generatedOnCard: true,
      );
      final a = await vault.remember('serial-a', key(1));
      adapter.serial = 'serial-b';
      adapter.keys.addAll([key(1, other: true), key(2)]);
      final b = (await vault.adopt(pin: '2222')).last;
      expect(await vault.profiles(), hasLength(3));
      expect(await vault.wallets(), hasLength(2));
      expect((await vault.wallets(serials: {'serial-a'})).single.key.id, [1]);
      expect(TonWalletSelection.card(a), TonWalletSelection.card(b));
      expect(
        TonWalletSelection.phone(a.key.account),
        isNot(TonWalletSelection.card(a)),
      );

      final restarted = RutokenTonVault(adapter: adapter, store: store);
      expect(
        hex.encode(await restarted.sign(profile: a, pin: '2222', hash: _hash)),
        _signature,
      );
      expect(adapter.signedWith, [2]);
      adapter.serial = 'serial-a';
      adapter.keys
        ..clear()
        ..add(key(1));
      expect(
        hex.encode(await restarted.sign(profile: b, pin: '1111', hash: _hash)),
        _signature,
      );
      expect(adapter.signedWith, [1]);

      // Reusing the right id with a different key or changing the id on
      // the card without re-registration cannot reach the signing primitive.
      for (final replacement in [key(1, other: true), key(2)]) {
        adapter.keys
          ..clear()
          ..add(replacement);
        await expectLater(
          restarted.sign(profile: b, pin: '1111', hash: _hash),
          throwsA(
            isA<VaultFailure>().having(
              (e) => e.errorCode,
              'code',
              AppErrorCode.cardAddressMismatch,
            ),
          ),
        );
      }
      expect(adapter.signs, 2);
      expect(adapter.closes, 5);
      await expectLater(
        restarted.rememberCard('serial-b', [key(1), key(1, other: true)]),
        throwsA(isA<VaultFailure>()),
      );
      expect(await restarted.profiles(), hasLength(3));
    },
  );

  test('every Ed25519 key on a card is a wallet of its own', () async {
    final adapter = _Card();
    final store = InMemorySecureKeyValueStore();
    final vault = RutokenTonVault(adapter: adapter, store: store);
    // Keys another application made: other ids, one not 16 bytes long.
    final other = RutokenTonKey(
      id: List.filled(20, 7),
      publicKey: List.filled(32, 9),
      generatedOnCard: true,
    );
    adapter.keys
      ..add(other)
      ..add(
        RutokenTonKey(
          id: List.filled(16, 1),
          publicKey: hex.decode(_publicKey),
          generatedOnCard: false,
        ),
      );
    final adopted = await vault.adopt(pin: '123456');
    expect(adopted.map((profile) => profile.key.idHex), [
      other.idHex,
      '01' * 16,
    ]);
    expect(await vault.profiles(), hasLength(2));

    // Each signs with its own key, found by its id.
    final second = adopted.last;
    expect(
      hex.encode(await vault.sign(profile: second, pin: '123456', hash: _hash)),
      _signature,
    );
    expect(adapter.signedWith, second.key.id);

    // A key gone from the card is refused; adopting again forgets it.
    adapter.keys.remove(other);
    await expectLater(
      vault.sign(profile: adopted.first, pin: '123456', hash: _hash),
      throwsA(
        isA<VaultFailure>().having(
          (error) => error.errorCode,
          'code',
          AppErrorCode.cardAddressMismatch,
        ),
      ),
    );
    expect((await vault.adopt(pin: '123456')).single.key.idHex, '01' * 16);
    expect(await vault.profiles(), hasLength(1));

    // Another card's keys stay when this one is adopted again.
    adapter.serial = 'serial-b';
    await vault.adopt(pin: '123456');
    adapter.serial = 'serial-a';
    await vault.adopt(pin: '123456');
    expect((await vault.profiles()).map((profile) => profile.serial), [
      'serial-b',
      'serial-a',
    ]);

    adapter.keys.clear();
    await expectLater(
      vault.adopt(pin: '123456'),
      throwsA(
        isA<VaultFailure>().having(
          (error) => error.errorCode,
          'code',
          AppErrorCode.cardNoCompatibleWallet,
        ),
      ),
    );
  });
}

class _Card implements RutokenTonAdapter {
  String serial = 'serial-a';
  int imports = 0;
  int closes = 0;
  int signs = 0;
  final keys = <RutokenTonKey>[];
  Uint8List? signedWith;

  RutokenTonKey _keep(RutokenTonKey key) {
    keys
      ..removeWhere((known) => known.idHex == key.idHex)
      ..add(key);
    return key;
  }

  @override
  Future<RutokenNativeSession> openSession({required String pin}) async =>
      RutokenNativeSession(
        id: 'session',
        openedAtUtc: DateTime.utc(2026),
        serial: serial,
      );

  @override
  Future<void> closeSession(RutokenNativeSession session) async => closes++;

  @override
  Future<List<RutokenTonKey>> readTonKeys(RutokenNativeSession session) async =>
      List.of(keys);

  @override
  Future<RutokenTonKey> importTonKey({
    required RutokenNativeSession session,
    bool requireEmptyMasterSlot = false,
    required Uint8List seed,
    required Uint8List publicKey,
  }) async {
    imports++;
    expect(seed, hasLength(32));
    expect(hex.encode(publicKey), _publicKey);
    return _keep(
      RutokenTonKey(
        id: List.filled(16, 1),
        publicKey: publicKey,
        generatedOnCard: false,
      ),
    );
  }

  @override
  Future<Uint8List> signTonHash({
    required RutokenNativeSession session,
    required Uint8List keyId,
    required Uint8List hash,
  }) async {
    signs++;
    signedWith = keyId;
    expect(keys.map((key) => key.idHex), contains(hex.encode(keyId)));
    expect(hash, _hash);
    return Uint8List.fromList(hex.decode(_signature));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
