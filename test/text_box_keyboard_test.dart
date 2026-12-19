import 'package:flutter_quill/flutter_quill.dart'
    show FlutterQuillLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_gesture_detector.dart';
import 'package:saber/components/canvas/canvas_text_box.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/tools/_tool.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  const keyboardHeight = 350.0;

  Future<EditorState> setUpEditor(WidgetTester tester) async {
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1200);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          localizationsDelegates:
              FlutterQuillLocalizations.localizationsDelegates,
          home: Editor(),
        ),
      ),
    );
    final editor = tester.state<EditorState>(find.byType(Editor));
    addTearDown(editor.cancelAutosaveAndMarkSaved);
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.currentTool = Tool.textEditing);
    await tester.pumpAndSettle();
    // Start at the top: the editor reopens where the last test scrolled to.
    editor.transformationController.value = Matrix4.identity();
    await tester.pumpAndSettle();
    return editor;
  }

  /// Draws enough frames for layout changes to be scrolled to and shown.
  Future<void> pumpFrames(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Rect canvasRect(WidgetTester tester) =>
      tester.getRect(find.byType(CanvasGestureDetector));

  double scroll(EditorState editor) =>
      editor.transformationController.value.getTranslation().y;

  /// Makes a text box [screenY] down the screen.
  Future<EditorTextBox> addTextBox(
    WidgetTester tester,
    EditorState editor,
    double screenY,
  ) async {
    final page = editor.coreInfo.pages.first;
    editor.onTapPageForText(
      0,
      page.renderBox!.globalToLocal(Offset(200, screenY)),
    );
    await pumpFrames(tester);
    return page.textBoxes.single;
  }

  Future<void> openKeyboard(WidgetTester tester) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: keyboardHeight);
    await pumpFrames(tester);
  }

  Future<void> close(WidgetTester tester, EditorState editor) async {
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }

  testWidgets('a new text box is scrolled above the keyboard', (tester) async {
    final editor = await setUpEditor(tester);
    final before = canvasRect(tester);
    final textBox = await addTextBox(tester, editor, before.bottom - 60);

    await openKeyboard(tester);
    final view = canvasRect(tester);
    expect(view.bottom, lessThan(before.bottom - 60), reason: 'it was covered');
    expect(textBox.quill.focusNode.hasFocus, isTrue);

    final box = tester.getRect(find.byType(CanvasTextBox));
    expect(box.top, greaterThanOrEqualTo(view.top));
    expect(box.bottom, lessThanOrEqualTo(view.bottom));
    expect(
      globalTypingRect(textBox)!.bottom,
      closeTo(view.bottom - 24, 1),
      reason: 'it scrolls no further than needed',
    );
    expect(tester.takeException(), isNull);
    await close(tester, editor);
  });

  testWidgets('nothing scrolls if the text box stays in view', (tester) async {
    final editor = await setUpEditor(tester);
    await addTextBox(tester, editor, canvasRect(tester).top + 150);
    await openKeyboard(tester);
    expect(scroll(editor), 0);
    await close(tester, editor);
  });

  testWidgets('keeps up with the text as it grows', (tester) async {
    final editor = await setUpEditor(tester);
    final textBox = await addTextBox(
      tester,
      editor,
      canvasRect(tester).bottom - 60,
    );
    await openKeyboard(tester);
    final scrollBefore = scroll(editor);

    const text = 'one\ntwo\nthree\nfour\nfive\nsix';
    textBox.quill.controller.replaceText(
      0,
      0,
      text,
      const TextSelection.collapsed(offset: text.length),
    );
    await pumpFrames(tester);

    expect(scroll(editor), lessThan(scrollBefore));
    final caret = globalTypingRect(textBox)!;
    final view = canvasRect(tester);
    expect(caret.top, greaterThanOrEqualTo(view.top));
    expect(caret.bottom, lessThanOrEqualTo(view.bottom));
    await close(tester, editor);
  });

  testWidgets('scrolling away is left alone until typing', (tester) async {
    final editor = await setUpEditor(tester);
    await addTextBox(tester, editor, canvasRect(tester).top + 150);
    await openKeyboard(tester);
    editor.transformationController.value = Matrix4.translationValues(
      0,
      -600,
      0,
    );
    await pumpFrames(tester);
    expect(scroll(editor), -600);
    await close(tester, editor);
  });
}
