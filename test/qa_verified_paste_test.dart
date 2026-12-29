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

  Matcher fieldError(String code) =>
      throwsA(isA<FieldInputError>().having((e) => e.code, 'code', code));

  testWidgets('private input never reads or writes clipboard contents', (
    tester,
  ) async {
    final writes = <String>[];
    final clipboardCalls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method.startsWith('Clipboard.')) {
          clipboardCalls.add(call.method);
        }
        // Flutter may ask whether to enable the Paste action on focus.
        if (call.method == 'Clipboard.hasStrings') return {'value': true};
        return null;
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TextField(obscureText: true, onChanged: writes.add),
        ),
      ),
    );
    await enterVerifiedText(tester, field, 'first');
    await enterVerifiedText(tester, find.byType(EditableText), 'second');
    expect(writes, ['first', 'second']);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isFalse,
    );
    expect(clipboardCalls, everyElement('Clipboard.hasStrings'));
  });

  testWidgets(
    'private input respects formatters and fails without repairing or disclosing the value',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TextField(
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            ),
          ),
        ),
      );
      await expectLater(
        () => enterVerifiedText(tester, field, 'synthetic'),
        throwsA(
          isA<FieldInputError>()
              .having((e) => e.code, 'code', 'EDIT_MISMATCH')
              .having(
                (e) => e.toString(),
                'description',
                isNot(contains('synthetic')),
              ),
        ),
      );
      expect(
        tester
            .state<EditableTextState>(find.byType(EditableText))
            .textEditingValue
            .text,
        isEmpty,
      );
    },
  );

  testWidgets('private input needs a single editable field', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [TextField(readOnly: true), TextField(enabled: false)],
          ),
        ),
      ),
    );
    await expectLater(
      () => enterVerifiedText(tester, field, 'sample'),
      fieldError('EXPECTED_ONE_EDITOR'),
    );
    await expectLater(
      () => enterVerifiedText(tester, field.first, 'sample'),
      fieldError('NOT_EDITABLE'),
    );
    await expectLater(
      () => enterVerifiedText(tester, field.last, 'sample'),
      fieldError('NOT_EDITABLE'),
    );
  });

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
