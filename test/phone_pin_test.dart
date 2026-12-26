import 'dart:convert';

import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/auth/biometric_auth.dart';
import 'package:mobile_wallet_demo/src/auth/phone_pin.dart';
import 'package:mobile_wallet_demo/src/errors/app_error.dart';
import 'package:mobile_wallet_demo/src/key_storage/key_storage_backend.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_ton_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';

import 'fixtures/earlier_pin_records.dart';
import 'fixtures/phone_wallet_fixture.dart';

/// Fails the next vault write, before or after the value is replaced.
class _FlakyStore extends InMemorySecureKeyValueStore {
  bool failBefore = false;
  bool failAfter = false;
  int vaultWrites = 0;

  @override
  Future<void> write(String key, String value) async {
    if (key != PhoneSecureVault.storageKey) return super.write(key, value);
    vaultWrites++;
    if (failBefore) {
      failBefore = false;
      throw StateError('disk full');
    }
    await super.write(key, value);
    if (failAfter) {
      failAfter = false;
      throw StateError('no reply');
    }
  }
}

Matcher _fails(AppErrorCode code) => throwsA(
  isA<VaultFailure>().having((failure) => failure.errorCode, 'code', code),
);

void main() {
  setUp(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  // A new instance on the same store is a restart of the app.
  PhoneSecureVault open(
    SecureKeyValueStore store, {
    DateTime Function()? now,
  }) => PhoneSecureVault(
    store: store,
    biometricAuth: const SimulatedBiometricAuthGateway(),
    now: now,
  );

  Future<_FlakyStore> earlier(String pin) async {
    final store = _FlakyStore();
    await store.write(PhoneSecureVault.storageKey, earlierPinRecords[pin]!);
    store.vaultWrites = 0;
    return store;
  }

  const broken = {
    'three digits': '123',
    'thirteen digits': '1234567890123',
    'a letter': '12a4',
    'a space': '1234 ',
    'other digits': '١٢٣٤',
    'nothing': '',
  };
  const valid = {
    'four digits': '1234',
    'twelve digits': '123456789012',
    'a leading zero': '0123',
  };

  for (final MapEntry(key: name, value: pin) in broken.entries) {
    test(
      'a new PIN with $name is refused before anything is written',
      () async {
        final store = _FlakyStore();
        final vault = open(store);
        expect(PhonePin.isValid(pin), isFalse);
        await expectLater(
          vault.createWallet(pin: pin),
          _fails(AppErrorCode.pinFormat),
        );
        await expectLater(
          vault.importWallet(mnemonic: phoneTestPhrase, pin: pin),
          _fails(AppErrorCode.pinFormat),
        );
        expect(await vault.hasWallet(), isFalse);

        await vault.importWallet(mnemonic: phoneTestPhrase, pin: '1234');
        final before = await store.read(PhoneSecureVault.storageKey);
        await expectLater(
          vault.changePin(current: '1234', next: pin),
          _fails(AppErrorCode.pinFormat),
        );
        expect(await store.read(PhoneSecureVault.storageKey), before);
        expect(store.vaultWrites, 1);
      },
    );
  }

  for (final MapEntry(key: name, value: pin) in valid.entries) {
    test('a new PIN with $name opens the wallet after a restart', () async {
      final store = _FlakyStore();
      final saved = await open(
        store,
      ).importWallet(mnemonic: phoneTestPhrase, pin: pin);
      expect((await open(store).unlock(pin: pin)).address, saved.address);
    });
  }

  test('a leading zero counts', () async {
    final store = _FlakyStore();
    await open(store).importWallet(mnemonic: phoneTestPhrase, pin: '0123');
    await expectLater(
      open(store).unlock(pin: '123'),
      _fails(AppErrorCode.invalidPin),
    );
    await open(store).changePin(current: '0123', next: '00000');
    await expectLater(
      open(store).unlock(pin: '0000'),
      _fails(AppErrorCode.invalidPin),
    );
    await open(store).unlock(pin: '00000');
  });

  for (final pin in earlierPinRecords.keys) {
    group('the v1.70.0 wallet with PIN $pin', () {
      test('opens with it and moves to a new one', () async {
        final store = await earlier(pin);
        expect((await open(store).unlock(pin: pin)).address, earlierPinAddress);

        final before = (await open(store).getWalletSummary())!;
        await open(store).changePin(current: pin, next: '0123');
        await expectLater(
          open(store).unlock(pin: pin),
          _fails(AppErrorCode.invalidPin),
        );
        expect(
          (await open(store).unlock(pin: '0123')).address,
          earlierPinAddress,
        );
        final after = (await open(store).getWalletSummary())!;
        expect(after.createdAtUtc, before.createdAtUtc);

        // The phrase stays sealed as it was: only the data key is new.
        final was = jsonDecode(earlierPinRecords[pin]!) as Map<String, dynamic>;
        final now =
            jsonDecode((await store.read(PhoneSecureVault.storageKey))!)
                as Map<String, dynamic>;
        expect(now.keys, was.keys);
        for (final field in was.keys) {
          final sealed = field.startsWith('dek') || field == 'pinSaltHex';
          expect(now[field], sealed ? isNot(was[field]) : was[field]);
        }
      });

      for (final after in [false, true]) {
        test('keeps it when the change is not saved '
            '(${after ? 'after' : 'before'} the value is replaced)', () async {
          final store = await earlier(pin);
          store
            ..failBefore = !after
            ..failAfter = after;
          await expectLater(
            open(store).changePin(current: pin, next: '4321'),
            _fails(AppErrorCode.pinNotSaved),
          );
          await expectLater(
            open(store).unlock(pin: '4321'),
            _fails(AppErrorCode.invalidPin),
          );
          expect(
            (await open(store).unlock(pin: pin)).address,
            earlierPinAddress,
          );
          await open(store).changePin(current: pin, next: '4321');
          await open(store).unlock(pin: '4321');
        });
      }

      test('counts wrong earlier PINs towards the same lockout', () async {
        final store = await earlier(pin);
        var now = DateTime.utc(2026, 12, 26);
        final vault = open(store, now: () => now);
        for (var attempt = 0; attempt < 5; attempt++) {
          await expectLater(
            attempt.isEven
                ? vault.verifyAccess(pin: '${pin}x')
                : vault.changePin(current: '${pin}x', next: '4321'),
            _fails(AppErrorCode.invalidPin),
          );
        }
        await expectLater(
          vault.verifyAccess(pin: pin),
          _fails(AppErrorCode.vaultLockedOut),
        );
        await expectLater(
          vault.changePin(current: pin, next: '4321'),
          _fails(AppErrorCode.vaultLockedOut),
        );
        now = now.add(const Duration(minutes: 5));
        await vault.changePin(current: pin, next: '4321');
        await vault.unlock(pin: '4321');
      });
    });
  }

  test('a change keeps biometrics, the passphrase and the TON key', () async {
    final store = _FlakyStore();
    final vault = open(store);
    final saved = await vault.importWallet(
      mnemonic: phoneTestPhrase,
      passphrase: 'extra',
      pin: '1234',
    );
    await vault.setBiometricUnlockEnabled(enabled: true, pin: '1234');
    final ton = PhoneTonVault(vault: vault, store: store);
    await ton.remember(
      scheme: TonKeyScheme.native,
      publicKey: hex.decode(phoneTonPublicKey),
    );

    await vault.changePin(current: '1234', next: '567890');

    final restarted = open(store);
    expect((await restarted.unlockWithBiometrics()).address, saved.address);
    restarted.lock();
    expect((await restarted.unlock(pin: '567890')).passphrase, 'extra');
    expect(
      (await PhoneTonVault(
        vault: restarted,
        store: store,
      ).getAccount())?.publicKeyHex,
      phoneTonPublicKey,
    );
  });
}
