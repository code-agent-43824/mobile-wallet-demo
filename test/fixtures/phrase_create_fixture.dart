// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The words the new-phrase screen shows, read from the screen in order.
List<String> shownPhraseWords(WidgetTester tester) => [
  for (var index = 0; index < 24; index++)
    tester.widget<Text>(find.byKey(ValueKey('phrase-word-$index'))).data!,
];

/// The positions (from 0) the check asks for.
List<int> checkedPositions() => [
  for (final element
      in find
          .byWidgetPredicate(
            (widget) =>
                widget is TextField &&
                widget.key is ValueKey<String> &&
                (widget.key! as ValueKey<String>).value.startsWith(
                  'phrase-check-',
                ),
          )
          .evaluate())
    int.parse(
      (element.widget.key! as ValueKey<String>).value.substring(
        'phrase-check-'.length,
      ),
    ),
];

/// Types [words] back where the check asks.
Future<void> enterCheckedWords(WidgetTester tester, List<String> words) async {
  for (final position in checkedPositions()) {
    await tester.enterText(
      find.byKey(ValueKey('phrase-check-$position')),
      words[position],
    );
  }
}

/// «Создать кошелёк» from the welcome screen through the phrase and its
/// check, up to the form for the phone PIN. Needs the iteration override,
/// which keeps the phrase and its keys on the test's isolate.
Future<void> openPinFormInApp(WidgetTester tester) async {
  Future<void> tapShown(Finder finder) => _tapShown(tester, finder);

  await tapShown(find.text('Создать кошелёк'));
  await tapShown(find.text('Создать фразу'));
  final words = shownPhraseWords(tester);
  await tapShown(find.text('Я записал фразу'));
  await enterCheckedWords(tester, words);
  await tapShown(find.text('Проверить'));
  // With a card the screen asks where to keep the wallet.
  final onPhone = find.text('Сохранить на этом телефоне');
  if (onPhone.evaluate().isNotEmpty) await tapShown(onPhone);
}

Future<void> _tapShown(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.last);
  await tester.pumpAndSettle();
  await tester.tap(finder.last);
  await tester.pumpAndSettle();
}

/// [openPinFormInApp], then the PIN: up to the biometric choice.
Future<void> createWalletInApp(
  WidgetTester tester, {
  String pin = '1234',
}) async {
  await openPinFormInApp(tester);
  final fields = find.byType(TextField);
  await tester.enterText(fields.at(0), pin);
  await tester.enterText(fields.at(1), pin);
  await _tapShown(tester, find.text('Создать кошелёк'));
}
