import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// For disposable Android emulators only. The caller has tapped [field].
/// Never log its contents, write to the controller or retry the paste itself.
Future<void> pasteVerifiedText(
  WidgetTester tester,
  Finder field, {
  required String previous,
  required String next,
}) async {
  final state = tester.state<EditableTextState>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );
  state.requestKeyboard();
  await tester.pump(const Duration(milliseconds: 500));
  if (!state.widget.focusNode.hasFocus ||
      state.textEditingValue.text != previous ||
      next.isEmpty ||
      previous == next) {
    throw StateError('Unexpected field before paste');
  }

  try {
    await Clipboard.setData(ClipboardData(text: next));
    // The first Android clipboard read can still return an old value.
    for (var remaining = 12; remaining > 0; remaining--) {
      await tester.pump(const Duration(milliseconds: 250));
      if ((await Clipboard.getData(Clipboard.kTextPlain))?.text == next) break;
      if (remaining == 1) throw StateError('Clipboard did not match');
    }
    if (previous.isNotEmpty) {
      state.selectAll(SelectionChangedCause.toolbar);
      await tester.pump(const Duration(milliseconds: 300));
      if (state.textEditingValue.selection.textInside(previous) != previous) {
        throw StateError('Incomplete selection');
      }
    }
    await state.pasteText(SelectionChangedCause.toolbar);
    await tester.pump(const Duration(milliseconds: 500));
    if (state.textEditingValue.text != next) {
      throw StateError('Unexpected text after paste');
    }
    state.widget.focusNode.unfocus();
    await tester.pump(const Duration(seconds: 1));
    if (state.widget.focusNode.hasFocus ||
        state.textEditingValue.text != next) {
      throw StateError('Unexpected field after losing focus');
    }
  } finally {
    await Clipboard.setData(const ClipboardData(text: ''));
  }
}
