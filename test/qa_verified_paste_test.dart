// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../qa_upgrade/verified_paste.dart';

void main() {
  final field = find.byType(TextField);
  late String clipboard;
  late TextEditingController controller;

  Future<void> start(WidgetTester tester, String? Function() read) async {
    clipboard = '';
    controller = TextEditingController();
    addTearDown(controller.dispose);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            clipboard = call.arguments['text'] as String;
          case 'Clipboard.getData':
            final text = read();
            return text == null ? null : {'text': text};
          case 'Clipboard.hasStrings':
            return {'value': clipboard.isNotEmpty};
        }
        return null;
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TextField(controller: controller)),
      ),
    );
    await tester.tap(field);
    await tester.pumpAndSettle();
  }

  Matcher failure(String code) =>
      throwsA(isA<ClipboardCheckError>().having((e) => e.code, 'code', code));

  testWidgets('waits for Android to return before writing the clipboard', (
    tester,
  ) async {
    await start(tester, () => clipboard);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    String? beforeResume;
    Future<void>.delayed(const Duration(seconds: 1), () {
      beforeResume = clipboard;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await pasteVerifiedText(tester, field, previous: '', next: 'expected');
    expect(beforeResume, isEmpty);
    expect(controller.text, 'expected');
    expect(clipboard, isEmpty);
  });

  testWidgets('a background app never writes or clears the clipboard', (
    tester,
  ) async {
    await start(tester, () => clipboard);
    clipboard = 'existing';
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await expectLater(
      () => pasteVerifiedText(tester, field, previous: '', next: 'expected'),
      failure('APP_NOT_RESUMED'),
    );
    expect(clipboard, 'existing');
    expect(controller.text, isEmpty);
  });

  testWidgets('a missing or ambiguous field leaves the clipboard intact', (
    tester,
  ) async {
    await start(tester, () => clipboard);
    clipboard = 'existing';
    await expectLater(
      () => pasteVerifiedText(
        tester,
        find.byKey(const ValueKey('absent')),
        previous: '',
        next: 'expected',
      ),
      failure('FIELD_NOT_FOUND'),
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Column(children: [TextField(), TextField()])),
      ),
    );
    await expectLater(
      () => pasteVerifiedText(tester, field, previous: '', next: 'expected'),
      failure('FIELD_NOT_UNIQUE'),
    );
    expect(clipboard, 'existing');
  });

  testWidgets('distinguishes unavailable data from other text', (tester) async {
    await start(tester, () => null);
    await expectLater(
      () => pasteVerifiedText(tester, field, previous: '', next: 'expected'),
      failure('EMPTY'),
    );
    expect(controller.text, isEmpty);
    expect(clipboard, isEmpty);
  });

  testWidgets('waits for the clipboard and replaces the entire previous text', (
    tester,
  ) async {
    var reads = 0;
    await start(
      tester,
      () => switch (reads++) {
        0 => null,
        1 => 'stale',
        _ => clipboard,
      },
    );
    await pasteVerifiedText(tester, field, previous: '', next: 'first');
    expect(controller.text, 'first');
    expect(clipboard, isEmpty);
    await tester.tap(field);
    await tester.pumpAndSettle();
    await pasteVerifiedText(tester, field, previous: 'first', next: 'second');
    expect(controller.text, 'second');
    expect(clipboard, isEmpty);
  });

  testWidgets('never pastes if the clipboard stays stale', (tester) async {
    await start(tester, () => 'stale');
    await expectLater(
      () => pasteVerifiedText(tester, field, previous: '', next: 'expected'),
      failure('MISMATCH'),
    );
    expect(controller.text, isEmpty);
    expect(clipboard, isEmpty);
  });

  testWidgets('detects a clipboard change during paste without repairing it', (
    tester,
  ) async {
    var reads = 0;
    await start(tester, () => reads++ == 0 ? clipboard : 'changed');
    await expectLater(
      () => pasteVerifiedText(tester, field, previous: '', next: 'expected'),
      failure('PASTE_MISMATCH'),
    );
    expect(controller.text, 'changed');
    expect(clipboard, isEmpty);
  });
}
