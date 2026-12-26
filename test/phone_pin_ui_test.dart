// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/auth/biometric_auth.dart';
import 'package:mobile_wallet_demo/src/blockchain/blockchain_provider.dart';
import 'package:mobile_wallet_demo/src/blockchain/network_config.dart';
import 'package:mobile_wallet_demo/src/key_storage/phone_secure_vault.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/wallet_flow_screen.dart';

import 'fixtures/earlier_pin_records.dart';
import 'fixtures/phrase_create_fixture.dart';

const _rule = 'PIN — от 4 до 12 цифр, без букв, пробелов и других знаков.';
const _link = 'PIN с буквами или длиннее 12 цифр';

class _Store extends InMemorySecureKeyValueStore {
  bool failVaultWrites = false;

  @override
  Future<void> write(String key, String value) async {
    if (failVaultWrites && key == PhoneSecureVault.storageKey) {
      throw StateError('disk full');
    }
    await super.write(key, value);
  }
}

class _Chain implements BlockchainProvider {
  @override
  Future<WalletChainSnapshot> loadSnapshot({
    required EvmNetwork network,
    required String address,
  }) async => WalletChainSnapshot(
    network: network,
    address: address,
    nativeBalanceWei: BigInt.zero,
    nativeBalanceFormatted: '0',
    baseFeeGwei: 1,
    providerLabel: 'fake',
    fetchedAtUtc: DateTime.utc(2026, 12, 26),
    tokenBalances: const [],
    recentTransactions: const [],
  );
}

void main() {
  setUp(() => PhoneSecureVault.debugIterationsOverride = 2);
  tearDown(() => PhoneSecureVault.debugIterationsOverride = null);

  Future<void> start(WidgetTester tester, SecureKeyValueStore store) async {
    await tester.binding.setSurfaceSize(const Size(480, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      MobileWalletDemoApp(
        locale: const Locale('ru'),
        store: store,
        blockchainProvider: _Chain(),
        biometricAuthGateway: const SimulatedBiometricAuthGateway(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  Future<void> keypad(WidgetTester tester, String pin) async {
    for (final digit in pin.split('')) {
      await tester.tap(find.byKey(ValueKey('pin-key-$digit')).last);
      await tester.pump();
    }
  }

  /// [start], with lock-on-open turned on before it.
  Future<void> startLocked(WidgetTester tester, _Store store) async {
    final settings = WalletFlowController(
      store: store,
      biometricAuthGateway: const SimulatedBiometricAuthGateway(),
    );
    await settings.loadInitialState();
    await settings.setLockOnOpen(true);
    settings.dispose();
    await start(tester, store);
  }

  /// The app locked, with the v1.70.0 wallet of [pin].
  Future<_Store> lockedWith(WidgetTester tester, String pin) async {
    final store = _Store();
    await store.write(PhoneSecureVault.storageKey, earlierPinRecords[pin]!);
    await startLocked(tester, store);
    expect(find.text('Кошелёк заблокирован'), findsOneWidget);
    return store;
  }

  testWidgets('the new PIN form names the rule before anything is stored', (
    tester,
  ) async {
    final store = _Store();
    await start(tester, store);
    await openPinFormInApp(tester);
    final pin = find.widgetWithText(TextField, 'PIN');
    final confirm = find.widgetWithText(TextField, 'Подтверждение PIN');
    expect(find.text('От 4 до 12 цифр'), findsOneWidget);

    // Pasted through the field's own menu action, not typed.
    for (final pasted in ['12a4', '1234567890123', '1234 ']) {
      await tester.enterText(pin, '');
      await tester.pumpAndSettle();
      expect(find.text(_rule), findsNothing);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => <String, Object>{'text': pasted},
          'Clipboard.hasStrings' => <String, Object>{'value': true},
          _ => null,
        },
      );
      await tester
          .state<EditableTextState>(
            find.descendant(of: pin, matching: find.byType(EditableText)),
          )
          .pasteText(SelectionChangedCause.toolbar);
      await tester.pump();
      expect(find.text(_rule), findsOneWidget, reason: pasted);
      await tester.enterText(confirm, pasted);
      await tap(tester, 'Создать кошелёк');
      expect(find.text(_rule), findsOneWidget, reason: pasted);
      expect(await store.read(PhoneSecureVault.storageKey), isNull);
    }

    // Three digits are only unfinished while typing, and refused on submit.
    await tester.enterText(pin, '123');
    await tester.enterText(confirm, '123');
    await tester.pumpAndSettle();
    expect(find.text(_rule), findsNothing);
    await tap(tester, 'Создать кошелёк');
    expect(find.text(_rule), findsOneWidget);
    expect(await store.read(PhoneSecureVault.storageKey), isNull);

    await tester.enterText(pin, '0123');
    await tester.enterText(confirm, '0124');
    await tap(tester, 'Создать кошелёк');
    expect(find.text('PIN и подтверждение не совпадают.'), findsOneWidget);
    expect(await store.read(PhoneSecureVault.storageKey), isNull);

    await tester.enterText(confirm, '0123');
    await tap(tester, 'Создать кошелёк');
    expect(await store.read(PhoneSecureVault.storageKey), isNotNull);
  });

  testWidgets('the keypad hands over 4 to 12 digits', (tester) async {
    final store = _Store();
    await PhoneSecureVault(
      store: store,
    ).importWallet(mnemonic: earlierPinPhrase, pin: '012345678901');
    await startLocked(tester, store);

    OutlinedButton unlock() =>
        tester.widget(find.widgetWithText(OutlinedButton, 'Разблокировать'));
    await keypad(tester, '012');
    expect(unlock().onPressed, isNull);
    await keypad(tester, '3');
    expect(unlock().onPressed, isNotNull);
    // The thirteenth digit is not taken.
    await keypad(tester, '456789019');
    // Held sideways, the keypad leaves the dots a narrower column.
    await tester.binding.setSurfaceSize(const Size(640, 360));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tap(tester, 'Разблокировать');
    expect(find.text('Кошелёк заблокирован'), findsNothing);
  });

  for (final pin in earlierPinRecords.keys) {
    testWidgets('the lock screen takes PIN $pin and changes it', (
      tester,
    ) async {
      final store = await lockedWith(tester, pin);
      await tap(tester, _link);
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).obscureText, isTrue);

      await tester.enterText(field, '${pin}0');
      await tap(tester, 'Продолжить');
      expect(find.text('Неверный PIN.'), findsOneWidget);

      await tester.enterText(field, pin);
      await tap(tester, 'Продолжить');
      expect(find.text('Неверный PIN.'), findsNothing);
      expect(find.text('Новый PIN'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '0123');
      await tester.enterText(find.byType(TextField).last, '0123');

      // Not saved: the earlier PIN stays, and what was typed is not lost.
      store.failVaultWrites = true;
      await tap(tester, 'Сменить PIN');
      expect(find.textContaining('действует прежний'), findsOneWidget);
      store.failVaultWrites = false;
      await PhoneSecureVault(store: store).verifyAccess(pin: pin);

      await tap(tester, 'Сменить PIN');
      expect(find.text('PIN изменён'), findsOneWidget);
      await tap(tester, 'Продолжить');
      expect(find.text('Кошелёк заблокирован'), findsNothing);

      await start(tester, store);
      expect(find.text('Кошелёк заблокирован'), findsOneWidget);
      await keypad(tester, '0123');
      await tap(tester, 'Разблокировать');
      expect(find.text('Кошелёк заблокирован'), findsNothing);
    });
  }

  testWidgets('the earlier PIN can be kept, and wrong ones lock the vault', (
    tester,
  ) async {
    final store = await lockedWith(tester, '12a4');
    await tap(tester, _link);
    await tester.enterText(find.byType(TextField), '12a4');
    await tap(tester, 'Продолжить');
    await tap(tester, 'Продолжить с прежним PIN');
    expect(find.text('Кошелёк заблокирован'), findsNothing);

    await start(tester, store);
    await tap(tester, _link);
    for (var attempt = 0; attempt < 5; attempt++) {
      await tester.enterText(find.byType(TextField), 'wrong');
      await tap(tester, 'Продолжить');
      expect(find.text('Неверный PIN.'), findsOneWidget);
    }
    await tester.enterText(find.byType(TextField), '12a4');
    await tap(tester, 'Продолжить');
    expect(find.textContaining('Слишком много неверных'), findsOneWidget);
    await tap(tester, 'Отмена');
    expect(find.text('Кошелёк заблокирован'), findsOneWidget);
  });

  testWidgets('an operation sheet takes the earlier PIN and goes on', (
    tester,
  ) async {
    final store = _Store();
    await store.write(
      PhoneSecureVault.storageKey,
      earlierPinRecords['1234567890123']!,
    );
    await start(tester, store);
    await tap(tester, 'Связи');
    await tap(tester, 'Показать QR аккаунта');
    expect(find.text('Подтвердите операцию'), findsOneWidget);
    await tap(tester, _link);
    await tester.enterText(find.byType(TextField).last, '1234567890123');
    await tap(tester, 'Продолжить');
    await tester.enterText(find.byType(TextField).at(1), '4321');
    await tester.enterText(find.byType(TextField).at(2), '4321');
    await tap(tester, 'Сменить PIN');
    await tap(tester, 'Продолжить');
    // The export ran with the new PIN, with no second entry.
    expect(find.text('Готово'), findsWidgets);
    await PhoneSecureVault(store: store).verifyAccess(pin: '4321');
  });
}
