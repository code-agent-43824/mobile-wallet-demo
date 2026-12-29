// Exercise the emulator's paste path on the real wallet forms in widget tests.
import 'package:flutter/services.dart';
// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../qa_upgrade/verified_paste.dart';

Future<void> pasteTestLink(
  WidgetTester tester,
  String link, {
  String previous = '',
}) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  var clipboard = '';
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    switch (call.method) {
      case 'Clipboard.setData':
        clipboard = call.arguments['text'] as String;
        return null;
      case 'Clipboard.getData':
        return {'text': clipboard};
      case 'Clipboard.hasStrings':
        return {'value': clipboard.isNotEmpty};
    }
    return null;
  });
  try {
    final input = find.byType(TextField);
    expect(input, findsOneWidget);
    await tester.ensureVisible(input);
    await tester.pumpAndSettle();
    await tester.tap(input);
    await tester.pumpAndSettle();
    await pasteVerifiedText(tester, input, previous: previous, next: link);
    expect(clipboard, isEmpty);
  } finally {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  }
}
