// A harmless input probe for disposable Android emulators, including profile mode.
// No repository phrase, PIN, relay, or real pairing link is used here.
// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../../qa_upgrade/verified_paste.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('profile input with an unregistered keyboard', (t) async {
    if (t.testTextInput.isRegistered) {
      throw StateError('Expected platform keyboard');
    }
    const control = 'input-control';
    final input = find.byType(TextField);
    final editor = find.byType(EditableText);
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                TextField(autocorrect: false, enableSuggestions: false),
                TextField(obscureText: true),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pump(const Duration(seconds: 1));
    await waitForClipboardFocus(t);
    await Clipboard.setData(const ClipboardData(text: control));
    try {
      await verifyClipboard(t, control);
      await enterVerifiedText(t, input.first, 'ordinary words for test');
      await enterVerifiedText(t, editor.last, 'sample');
      await enterVerifiedText(t, input.last, 'replacement');
      await verifyClipboard(t, control);
      debugPrint('INPUT_PASS_EDIT');
      await t.tap(input.first);
      await t.pump(const Duration(milliseconds: 500));
      await pasteVerifiedText(
        t,
        input.first,
        previous: 'ordinary words for test',
        next: 'synthetic link',
      );
      final left = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (left != null && left.isNotEmpty) {
        throw StateError('Clipboard not empty');
      }
      debugPrint('INPUT_PASS_PASTE');
    } finally {
      await Clipboard.setData(const ClipboardData(text: ''));
    }
  }, timeout: const Timeout(Duration(minutes: 8)));
}
