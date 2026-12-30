import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/auth/biometric_auth.dart';
import 'package:mobile_wallet_demo/src/key_storage/rutoken_biometric_pin_store.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';

const _address = '0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266';

const _card = (address: _address, serial: 'RT-A');

void main() {
  test('same wallet, distinct cards, legacy unbound PIN never tried', () async {
    final store = InMemorySecureKeyValueStore();
    final gateway = _CountingBiometricGateway();
    final pins = RutokenBiometricPinStore(store: store, biometricAuth: gateway);
    final oldId = _address.substring(2).toLowerCase();
    await store.write('wallet.rutoken_pin_offer.v1.$oldId', 'enabled');
    await store.write('wallet.rutoken_pin_secret.v1.pin.$oldId', '3132');
    expect(await pins.isEnabled(_card), isFalse);
    expect(await pins.shouldOffer(_card), isTrue);
    await expectLater(pins.retrieve(_card), throwsA(anything));
    expect(gateway.authenticationCount, 0);
    const second = (address: _address, serial: 'RT-a');
    await pins.enable(card: _card, pin: '0123');
    await pins.decline(second);
    expect(await pins.retrieve(_card), '0123');
    expect(await pins.shouldOffer(second), isFalse);
    expect(await pins.isEnabled(second), isFalse);
    await pins.enable(card: second, pin: '9000');
    expect(await pins.retrieve(second), '9000');
    await pins.invalidate(second);
    expect(await pins.isEnabled(second), isFalse);
    expect(await pins.retrieve(_card), '0123');
    expect(
      await pins.isEnabled((address: '0x1234', serial: _card.serial)),
      isFalse,
    );
    await pins.forgetLegacy(_address);
    expect(await store.read('wallet.rutoken_pin_secret.v1.pin.$oldId'), isNull);
  });

  test(
    'declining remembers the one-time choice without storing a PIN',
    () async {
      final store = InMemorySecureKeyValueStore();
      final gateway = _CountingBiometricGateway();
      final pins = RutokenBiometricPinStore(
        store: store,
        biometricAuth: gateway,
      );

      expect(await pins.shouldOffer(_card), isTrue);
      await pins.decline(_card);

      expect(await pins.shouldOffer(_card), isFalse);
      expect(await pins.isEnabled(_card), isFalse);
      expect(gateway.authenticationCount, 0);
    },
  );

  test('enable and every retrieval require biometric authentication', () async {
    final store = InMemorySecureKeyValueStore();
    final gateway = _CountingBiometricGateway();
    final pins = RutokenBiometricPinStore(store: store, biometricAuth: gateway);

    await pins.enable(card: _card, pin: '12345678');
    expect(gateway.authenticationCount, 1);
    expect(await pins.isEnabled(_card), isTrue);

    expect(await pins.retrieve(_card), '12345678');
    expect(gateway.authenticationCount, 2);
  });
}

class _CountingBiometricGateway implements BiometricAuthGateway {
  int authenticationCount = 0;

  @override
  BiometricAuthMode get mode => BiometricAuthMode.local;

  @override
  Future<void> authenticate({required String reason}) async {
    authenticationCount++;
  }

  @override
  Future<bool> isAvailable() async => true;
}
