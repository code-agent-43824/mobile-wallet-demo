import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Only fixed categories may reach the emulator log. Never include a field
/// value, clipboard contents or a pairing link in an exception.
class ClipboardCheckError extends StateError {
  ClipboardCheckError._(this.code) : super(code);

  final String code;
}

/// An EditableText can retain focus while a system window is in front of the
/// app. Android may then deny clipboard reads. Do not write during that time.
Future<void> waitForClipboardFocus(WidgetTester tester) async {
  for (var attempt = 0; attempt < 40; attempt++) {
    final state = tester.binding.lifecycleState;
    // A widget test can start without a lifecycle notification.
    if (state == AppLifecycleState.resumed || state == null) return;
    if (tester.binding is LiveTestWidgetsFlutterBinding) {
      // A paused Android activity does not draw frames.
      await Future<void>.delayed(const Duration(milliseconds: 250));
    } else {
      await tester.pump(const Duration(milliseconds: 250));
    }
  }
  throw ClipboardCheckError._('APP_NOT_RESUMED');
}

Future<void> verifyClipboard(WidgetTester tester, String expected) async {
  var sawText = false;
  for (var attempt = 0; attempt < 12; attempt++) {
    await waitForClipboardFocus(tester);
    await tester.pump(const Duration(milliseconds: 250));
    final value = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (value == expected) return;
    if (value != null && value.isNotEmpty) sawText = true;
  }
  throw ClipboardCheckError._(sawText ? 'MISMATCH' : 'EMPTY');
}

/// Like clipboard failures, only report a category, never an input value.
class FieldInputError extends StateError {
  FieldInputError._(this.code) : super(code);

  final String code;
}

/// Deliver an editing event to Flutter's focused input client. Unlike
/// WidgetTester.enterText this also works with a real IME in profile mode.
/// A phrase or PIN must never go through the platform clipboard.
Future<void> enterVerifiedText(
  WidgetTester tester,
  Finder field,
  String value,
) async {
  final editor = find.descendant(
    of: field,
    matching: find.byType(EditableText),
    matchRoot: true,
  );
  if (editor.evaluate().length != 1) {
    throw FieldInputError._('EXPECTED_ONE_EDITOR');
  }
  final state = tester.state<EditableTextState>(editor);
  if (state.widget.readOnly || !state.widget.focusNode.canRequestFocus) {
    throw FieldInputError._('NOT_EDITABLE');
  }
  await tester.ensureVisible(editor);
  state.requestKeyboard();
  await tester.pump(const Duration(milliseconds: 500));
  if (!state.mounted || !state.widget.focusNode.hasFocus) {
    throw FieldInputError._('NOT_FOCUSED');
  }
  state.updateEditingValue(
    TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    ),
  );
  await tester.pump(const Duration(milliseconds: 350));
  if (!state.mounted || state.textEditingValue.text != value) {
    throw FieldInputError._('EDIT_MISMATCH');
  }
  state.widget.focusNode.unfocus();
  await tester.pump(const Duration(milliseconds: 500));
  if (!state.mounted ||
      state.widget.focusNode.hasFocus ||
      state.textEditingValue.text != value) {
    throw FieldInputError._('AFTER_UNFOCUS');
  }
}

/// For disposable Android emulators only. The caller has tapped [field].
/// Never write to the controller or retry the paste itself.
Future<void> pasteVerifiedText(
  WidgetTester tester,
  Finder field, {
  required String previous,
  required String next,
}) async {
  await waitForClipboardFocus(tester);
  final editor = find.descendant(
    of: field,
    matching: find.byType(EditableText),
  );
  final count = editor.evaluate().length;
  if (count != 1) {
    throw ClipboardCheckError._(
      count == 0 ? 'FIELD_NOT_FOUND' : 'FIELD_NOT_UNIQUE',
    );
  }
  final state = tester.state<EditableTextState>(editor);
  state.requestKeyboard();
  await tester.pump(const Duration(milliseconds: 500));
  await waitForClipboardFocus(tester);
  void checkField() {
    if (!state.mounted || !state.widget.focusNode.hasFocus) {
      throw ClipboardCheckError._('FIELD_NOT_FOCUSED');
    }
    if (state.textEditingValue.text != previous ||
        next.isEmpty ||
        previous == next) {
      throw ClipboardCheckError._('UNEXPECTED_INITIAL_TEXT');
    }
  }

  checkField();
  try {
    await Clipboard.setData(ClipboardData(text: next));
    await verifyClipboard(tester, next);
    checkField();
    if (previous.isNotEmpty) {
      state.selectAll(SelectionChangedCause.toolbar);
      await tester.pump(const Duration(milliseconds: 300));
      if (state.textEditingValue.selection.textInside(previous) != previous) {
        throw ClipboardCheckError._('INCOMPLETE_SELECTION');
      }
    }
    await state.pasteText(SelectionChangedCause.toolbar);
    await tester.pump(const Duration(milliseconds: 500));
    if (state.textEditingValue.text != next) {
      throw ClipboardCheckError._('PASTE_MISMATCH');
    }
    state.widget.focusNode.unfocus();
    await tester.pump(const Duration(seconds: 1));
    if (state.widget.focusNode.hasFocus ||
        state.textEditingValue.text != next) {
      throw ClipboardCheckError._('AFTER_UNFOCUS');
    }
  } finally {
    await Clipboard.setData(const ClipboardData(text: ''));
  }
}
