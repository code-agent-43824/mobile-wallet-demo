// Release smoke scenario with real platform storage and network. The create
// and verify phases run in separate app processes on an isolated CI runner.
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
// Flutter 3.50 deprecates the library in favour of package:material_ui;
// see docs/PLAN.md for the migration.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:uikit_tab_bar/uikit_tab_bar.dart';

/// The first chain read is real, so allow time for a slow emulator or RPC.
const Duration _stepTimeout = Duration(minutes: 2);

/// Finding a phrase valid for both BIP-39 and TON takes a variable number
/// of attempts, which can be slow on the Android debug emulator.
const Duration _androidPhraseTimeout = Duration(minutes: 10);

/// The Android emulator runs the app in debug mode, including the vault's
/// full 600k PBKDF2 rounds. Saving can exceed the normal UI wait there.
const Duration _walletSaveTimeout = Duration(minutes: 5);
final RegExp _addressPattern = RegExp(r'^0x[0-9a-fA-F]{40}$');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a new wallet reaches the dashboard', (tester) async {
    // The copy below is Russian, the app's primary language.
    await tester.pumpWidget(const MobileWalletDemoApp(locale: Locale('ru')));

    await _tapWhenShown(tester, find.text('Создать кошелёк'));
    final generation = Stopwatch()..start();
    await _tapWhenShown(tester, find.text('Создать фразу'));

    // The words stay in the app: the check types three of them back.
    await _waitFor(
      tester,
      find.byKey(const ValueKey('phrase-word-23')),
      timeout: defaultTargetPlatform == TargetPlatform.android
          ? _androidPhraseTimeout
          : _stepTimeout,
    );
    debugPrint('SMOKE_PHRASE_READY_MS=${generation.elapsedMilliseconds}');
    final words = [
      for (var index = 0; index < 24; index++)
        tester.widget<Text>(find.byKey(ValueKey('phrase-word-$index'))).data!,
    ];
    await _tapWhenShown(tester, find.text('Я записал фразу'));
    await _waitFor(tester, find.text('Проверить'));
    for (var index = 0; index < words.length; index++) {
      final field = find.byKey(ValueKey('phrase-check-$index'));
      if (field.evaluate().isNotEmpty) {
        await tester.enterText(field, words[index]);
      }
    }
    await tester.pump();
    await _tapWhenShown(tester, find.text('Проверить'));

    // A build that drives cards asks where to keep the wallet first.
    final onPhone = find.text('Сохранить на этом телефоне');
    final pinTitle = find.text('PIN этого телефона');
    await _waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            (widget.data == 'Сохранить на этом телефоне' ||
                widget.data == 'PIN этого телефона'),
      ),
    );
    if (pinTitle.evaluate().isEmpty) await _tapWhenShown(tester, onPhone);
    await _waitFor(tester, pinTitle);
    final pinFields = find.byType(TextField);
    await tester.enterText(pinFields.at(0), '1234');
    await tester.enterText(pinFields.at(1), '1234');
    await tester.pump();
    await _tapWhenShown(tester, find.text('Создать кошелёк'));

    await _tapWhenShown(
      tester,
      find.text('Пока без биометрии'),
      timeout: _walletSaveTimeout,
    );

    // The dashboard: the four tabs and the wallet's balance card. On iOS 26+
    // the tabs are UIKit's own bar, drawn natively: its labels are not in the
    // widget tree, only the platform view that hosts it.
    if (UIKitTabBar.isNativeSupported) {
      await _waitFor(tester, find.byType(UIKitTabBar));
    } else {
      for (final label in <String>[
        'Кошелёк',
        'Активность',
        'Связи',
        'Настройки',
      ]) {
        await _waitFor(tester, find.text(label));
      }
    }
    for (final label in <String>['Баланс', 'Получить']) {
      await _waitFor(tester, find.text(label));
    }

    // The address is public. The PIN and the phrase never leave the app.
    final address = await _readAddress(tester);
    // ignore: avoid_print
    print('SMOKE_WALLET_ADDRESS=$address');
  });

  testWidgets('the stored wallet survives a separate app launch', (
    tester,
  ) async {
    await tester.pumpWidget(const MobileWalletDemoApp(locale: Locale('ru')));
    final restoredAddress = await _readAddress(tester);
    // The host compares this public address with the create phase's output.
    // ignore: avoid_print
    print('SMOKE_WALLET_RESTORED=$restoredAddress');
  });
}

/// Reads the address from the «Получить» sheet on the wallet tab, where the
/// app opens. A test cannot tap UIKit's native tab bar on iOS 26+, so the
/// smoke stays off the other tabs.
Future<String> _readAddress(WidgetTester tester) async {
  await _tapWhenShown(tester, find.text('Получить'));
  await _waitFor(tester, find.text('Копировать адрес'));
  final addressFinder = find.byWidgetPredicate(
    (widget) =>
        widget is SelectableText && _addressPattern.hasMatch(widget.data ?? ''),
  );
  await _waitFor(tester, addressFinder);
  expect(addressFinder, findsOneWidget);
  return (addressFinder.evaluate().single.widget as SelectableText).data!;
}

/// Pumps frames until [finder] matches. `pumpAndSettle` cannot be used: the
/// dashboard keeps animating while it loads chain data.
Future<void> _waitFor(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = _stepTimeout,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (finder.evaluate().isEmpty) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out after $timeout waiting for $finder');
    }
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _tapWhenShown(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = _stepTimeout,
}) async {
  await _waitFor(tester, finder, timeout: timeout);
  final target = finder.last;
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pump();
}
