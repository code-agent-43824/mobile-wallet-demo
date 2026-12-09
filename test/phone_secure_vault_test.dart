import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/airgap/account_export.dart';
import 'package:mobile_wallet_demo/src/auth/biometric_auth.dart';
import 'package:mobile_wallet_demo/src/bitcoin/bitcoin_key_access.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/key_storage/key_storage_backend.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';
import 'package:mobile_wallet_demo/src/phrase/wallet_phrase.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';

void main() {
  group('PhoneSecureVault', () {
    late InMemorySecureKeyValueStore store;
    late PhoneSecureVault vault;

    setUp(() {
      store = InMemorySecureKeyValueStore();
      vault = PhoneSecureVault(store: store, pbkdf2Iterations: 1000);
    });

    test(
      'keeps the BIP-39 passphrase sealed with the phrase and derives with it',
      () async {
        const phrase =
            'abandon abandon abandon abandon abandon abandon abandon '
            'abandon abandon abandon abandon about';
        final imported = await vault.importWallet(
          mnemonic: phrase,
          passphrase: 'TREZOR',
          pin: '123456',
        );
        final expected = PhraseKeys.deriveSync(phrase, passphrase: 'TREZOR');
        expect(imported.address, expected.ethereumAddress);
        expect(
          imported.address,
          isNot(PhraseKeys.deriveSync(phrase).ethereumAddress),
        );
        expect(
          await store.read(PhoneSecureVault.storageKey),
          isNot(contains('TREZOR')),
        );

        vault.lock();
        final reopened = await vault.unlock(pin: '123456');
        expect(reopened.passphrase, 'TREZOR');
        expect(reopened.address, expected.ethereumAddress);
        final secret = await vault.withPhrase(
          pin: '123456',
          use: (secret) => secret,
        );
        expect(secret.phrase, phrase);
        expect(secret.passphrase, 'TREZOR');
        // Bitcoin and the AirGap account come from the same seed.
        expect(
          (await PhoneBitcoinAccess(
            reopened,
          ).accountKeys()).map((account) => account.toJson()),
          expected.bitcoinAccounts.map((account) => account.toJson()),
        );
        expect(
          const AccountExportDeriver()
              .deriveAccountExport(
                mnemonic: reopened.mnemonic,
                passphrase: reopened.passphrase,
              )
              .origin
              ?.sourceFingerprint,
          expected.masterFingerprint!.buffer.asByteData().getUint32(0),
        );
      },
    );

    test('a wallet without a passphrase stores no passphrase box', () async {
      await vault.importWallet(
        mnemonic:
            'abandon abandon abandon abandon abandon abandon abandon '
            'abandon abandon abandon abandon about',
        pin: '123456',
      );
      expect(
        await store.read(PhoneSecureVault.storageKey),
        isNot(contains('passphraseBox')),
      );
      vault.lock();
      expect((await vault.unlock(pin: '123456')).passphrase, isEmpty);
    });

    test('refuses to create or import over an existing wallet', () async {
      final first = await vault.createWallet(pin: '123456');

      await expectLater(
        vault.createWallet(pin: '654321'),
        throwsA(isA<VaultFailure>()),
      );
      await expectLater(
        vault.importWallet(
          mnemonic:
              'abandon abandon abandon abandon abandon abandon abandon '
              'abandon abandon abandon abandon about',
          pin: '654321',
        ),
        throwsA(isA<VaultFailure>()),
      );

      vault.lock();
      final reopened = await vault.unlock(pin: '123456');
      expect(
        reopened.mnemonic,
        first.mnemonic,
        reason: 'the seed is the only copy of the key and must survive',
      );
    });

    test(
      'creates wallet, stores encrypted payload and unlocks with PIN',
      () async {
        final material = await vault.createWallet(pin: '123456');
        final storedPayload = await store.read(PhoneSecureVault.storageKey);

        expect(await vault.hasWallet(), isTrue);
        expect(material.address, startsWith('0x'));
        // One phrase for every chain: 24 words, valid for BIP-39 and TON.
        final phrase = WalletPhrase.analyze(material.mnemonic);
        expect(phrase.words, hasLength(24));
        expect(phrase.bip39, isTrue);
        expect(phrase.ton, TonPhraseKind.basic);
        expect(storedPayload, isNotNull);
        expect(storedPayload, isNot(contains(material.mnemonic)));

        vault.lock();
        expect(vault.isUnlocked, isFalse);

        final unlockedMaterial = await vault.unlock(pin: '123456');
        expect(unlockedMaterial.address, material.address);
        expect(unlockedMaterial.privateKeyHex, material.privateKeyHex);
      },
    );

    test(
      'imports known mnemonic and derives expected first EVM address',
      () async {
        const mnemonic =
            'test test test test test test test test test test test junk';

        final material = await vault.importWallet(
          mnemonic: mnemonic,
          pin: '654321',
        );

        expect(
          material.address,
          equals('0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266'),
        );
      },
    );

    test('rejects invalid pin on unlock', () async {
      await vault.createWallet(pin: '123456');
      vault.lock();

      expect(
        () => vault.unlock(pin: '000000'),
        throwsA(isA<InvalidPinFailure>()),
      );
    });

    test('returns wallet summary without exposing mnemonic', () async {
      final material = await vault.createWallet(pin: '123456');
      final summary = await vault.getWalletSummary();

      expect(summary, isNotNull);
      expect(summary!.address, material.address);
      expect(summary.backendId, 'phone_secure_vault');
    });

    test('enables biometric unlock and unlocks without PIN re-entry', () async {
      vault = PhoneSecureVault(
        store: store,
        biometricAuth: const SimulatedBiometricAuthGateway(),
        pbkdf2Iterations: 1000,
      );

      final material = await vault.createWallet(pin: '123456');
      await vault.setBiometricUnlockEnabled(enabled: true, pin: '123456');
      expect(await vault.isBiometricUnlockEnabled(), isTrue);

      vault.lock();
      final unlockedMaterial = await vault.unlockWithBiometrics();
      expect(unlockedMaterial.address, material.address);
      expect(unlockedMaterial.privateKeyHex, material.privateKeyHex);
    });

    test(
      'enabling biometrics does not persist the PIN or a key in the vault record',
      () async {
        vault = PhoneSecureVault(
          store: store,
          biometricAuth: const SimulatedBiometricAuthGateway(),
        );

        await vault.createWallet(pin: '123456');
        await vault.setBiometricUnlockEnabled(enabled: true, pin: '123456');

        final payload = await store.read(PhoneSecureVault.storageKey);
        expect(payload, isNotNull);
        // The seed-vault record must not carry the PIN or any biometric key
        // material; the biometric secret lives in a separate gated store.
        expect(payload, isNot(contains('123456')));
        expect(payload!.toLowerCase(), isNot(contains('wrapkey')));
        expect(payload.toLowerCase(), isNot(contains('biometriccipher')));
      },
    );

    test('reports how long the lockout still lasts', () async {
      var fakeNow = DateTime.utc(2026, 1, 1, 12, 0, 0);
      vault = PhoneSecureVault(
        store: store,
        maxUnlockAttempts: 1,
        unlockLockout: const Duration(minutes: 5),
        now: () => fakeNow,
        pbkdf2Iterations: 1000,
      );

      await vault.createWallet(pin: '123456');
      vault.lock();
      await expectLater(
        vault.unlock(pin: '000000'),
        throwsA(isA<InvalidPinFailure>()),
      );

      // The vault reports the wait as data; readable units are the UI's job
      // (see error_text_test.dart).
      await expectLater(
        vault.unlock(pin: '123456'),
        throwsA(
          isA<VaultLockedOutFailure>().having(
            (failure) => failure.remaining,
            'remaining',
            const Duration(minutes: 5),
          ),
        ),
      );

      fakeNow = fakeNow.add(const Duration(minutes: 4, seconds: 40));
      await expectLater(
        vault.unlock(pin: '123456'),
        throwsA(
          isA<VaultLockedOutFailure>().having(
            (failure) => failure.remaining,
            'remaining',
            const Duration(seconds: 20),
          ),
        ),
      );
    });

    test('locks out after too many failed unlock attempts', () async {
      var fakeNow = DateTime.utc(2026, 1, 1, 12, 0, 0);
      vault = PhoneSecureVault(
        store: store,
        maxUnlockAttempts: 3,
        unlockLockout: const Duration(minutes: 5),
        now: () => fakeNow,
        pbkdf2Iterations: 1000,
      );

      await vault.createWallet(pin: '123456');
      vault.lock();

      for (var i = 0; i < 3; i++) {
        await expectLater(
          vault.unlock(pin: '000000'),
          throwsA(isA<InvalidPinFailure>()),
        );
      }

      // Locked out now: even the correct PIN is rejected until the window ends.
      await expectLater(
        vault.unlock(pin: '123456'),
        throwsA(isA<VaultLockedOutFailure>()),
      );

      fakeNow = fakeNow.add(const Duration(minutes: 6));
      final material = await vault.unlock(pin: '123456');
      expect(material.address, startsWith('0x'));
    });

    test(
      'surfaces a typed failure for an unsupported schema version',
      () async {
        await store.write(PhoneSecureVault.storageKey, '{"schemaVersion": 2}');
        await expectLater(
          vault.getWalletSummary(),
          throwsA(isA<UnsupportedVaultSchemaFailure>()),
        );
      },
    );

    test('surfaces a typed failure for a corrupt payload', () async {
      await store.write(PhoneSecureVault.storageKey, 'definitely not json');
      await expectLater(
        vault.getWalletSummary(),
        throwsA(isA<CorruptVaultPayloadFailure>()),
      );
    });

    test('keeps a TON-only phrase without an Ethereum address', () async {
      final keys = PhraseKeys.deriveSync(_tonOnly);
      expect(keys.ethereumAddress, isNull);

      final summary = await vault.importTonPhrase(
        phrase: _tonOnly,
        pin: '123456',
      );
      expect(summary.address, isNull);
      expect(summary.hasEthereum, isFalse);
      expect(
        await store.read(PhoneSecureVault.storageKey),
        isNot(contains('"address"')),
      );

      // No Ethereum key to open; the PIN is still checked by the vault.
      await expectLater(
        vault.unlock(pin: '123456'),
        throwsA(
          isA<VaultFailure>().having(
            (f) => f.errorCode,
            'code',
            AppErrorCode.walletTonOnly,
          ),
        ),
      );
      await vault.verifyAccess(pin: '123456');
      await expectLater(
        vault.verifyAccess(pin: '000000'),
        throwsA(isA<InvalidPinFailure>()),
      );

      final publicKey = keys.tonPublicKeys[TonKeyScheme.native]!;
      final ton = PhoneTonVault(vault: vault, store: store);
      final account = await ton.remember(
        scheme: TonKeyScheme.native,
        publicKey: publicKey,
      );
      expect(await ton.getAccount(), isNotNull);
      final hash = Uint8List.fromList(List.filled(32, 7));
      final signature = await ton.sign(
        account: account,
        hash: hash,
        pin: '123456',
      );
      expect(
        await Ed25519().verify(
          hash,
          signature: Signature(
            signature,
            publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
          ),
        ),
        isTrue,
      );
    });

    test('keeps only a TON phrase as a TON-only wallet', () async {
      await expectLater(
        vault.importTonPhrase(
          phrase:
              'abandon abandon abandon abandon abandon abandon abandon '
              'abandon abandon abandon abandon about',
          pin: '123456',
        ),
        throwsA(isA<InvalidMnemonicFailure>()),
      );
      expect(await vault.hasWallet(), isFalse);
      await vault.importTonPhrase(phrase: _tonOnly, pin: '123456');
      await expectLater(
        vault.importTonPhrase(phrase: _tonOnly, pin: '123456'),
        throwsA(
          isA<VaultFailure>().having(
            (f) => f.errorCode,
            'code',
            AppErrorCode.walletAlreadyExists,
          ),
        ),
      );
    });
  });
}

// A TON phrase that is not BIP-39 (also in phrase_keys_test.dart).
const _tonOnly =
    'skate achieve plate stereo noise scrub aspect online winter figure beef '
    'prison crunch release expire senior record twenty federal turn bone junk '
    'kick gun';
