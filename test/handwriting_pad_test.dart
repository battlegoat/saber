import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart'
    show FlutterQuillLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:perfect_freehand/perfect_freehand.dart';
import 'package:saber/components/canvas/_stroke.dart';
import 'package:saber/components/canvas/canvas_text_box.dart';
import 'package:saber/components/canvas/handwriting_pad.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/ocr/handwriting_reader.dart';
import 'package:saber/data/tools/_tool.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';
import 'package:sbn/has_size.dart';

import 'utils/test_mock_channel_handlers.dart';

Stroke testStroke(List<Offset> points) => Stroke(
  color: Stroke.defaultColor,
  pressureEnabled: false,
  options: StrokeOptions(),
  pageIndex: 0,
  page: const HasSize(Size(1000, 400)),
  toolId: .fountainPen,
)..addPoints(points);

void main() {
  const ocrChannel = MethodChannel('saber/ocr');

  /// What the recogniser reads, one answer per line of writing.
  late List<String> answers;
  late bool ready;

  setUp(() {
    answers = [];
    ready = true;
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
        .setMockMethodCallHandler(ocrChannel, (call) async {
          return switch (call.method) {
            'availability' => {'ink': ready, 'image': true},
            'recognizeInk' => answers.removeAt(0),
            _ => null,
          };
        });
  });
  tearDown(
    () => TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ocrChannel, null),
  );

  Future<void> pumpFrames(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<(EditorState, EditorTextBox)> setUpTextBox(WidgetTester tester) async {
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
    editor.transformationController.value = Matrix4.identity();
    await tester.pumpAndSettle();
    editor.onTapPageForText(0, const Offset(250, 300));
    await pumpFrames(tester);
    final textBox = editor.coreInfo.pages.first.textBoxes.single;
    expect(textBox.quill.focusNode.hasFocus, isTrue);
    return (editor, textBox);
  }

  Future<void> close(WidgetTester tester, EditorState editor) async {
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }

  Future<void> tapBox(WidgetTester tester, PointerDeviceKind kind) async {
    await tester.tapAt(
      tester.getTopLeft(find.byType(CanvasTextBox)) + const Offset(12, 14),
      kind: kind,
    );
    await pumpFrames(tester);
  }

  /// Draws a short stroke in the pad.
  Future<void> write(
    WidgetTester tester, {
    PointerDeviceKind kind = PointerDeviceKind.stylus,
  }) async {
    final pad = tester.getRect(find.byType(HandwritingPad));
    final pen = await tester.startGesture(pad.center, kind: kind);
    await pen.moveBy(const Offset(10, 30));
    await pen.up();
    await tester.pump();
  }

  bool okEnabled(WidgetTester tester) =>
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, t.editor.handwriting.ok),
          )
          .onPressed !=
      null;

  Future<void> tapOk(WidgetTester tester) async {
    await tester.tap(find.text(t.editor.handwriting.ok));
    await pumpFrames(tester);
  }

  String textOf(EditorTextBox box) =>
      box.quill.controller.document.toPlainText();

  testWidgets('a pen tap opens the pad, and OK enters the text', (
    tester,
  ) async {
    final (editor, textBox) = await setUpTextBox(tester);
    await tapBox(tester, PointerDeviceKind.stylus);
    expect(find.byType(HandwritingPad), findsOneWidget);
    expect(editor.coreInfo.pages.first.textBoxes, [
      textBox,
    ], reason: 'an empty box is kept while the pad is open');
    expect(okEnabled(tester), isFalse, reason: 'nothing is written yet');

    await write(tester, kind: PointerDeviceKind.touch);
    expect(okEnabled(tester), isFalse, reason: 'a palm does not write');

    await write(tester);
    answers = ['Hello'];
    await tapOk(tester);
    expect(find.byType(HandwritingPad), findsNothing);
    expect(textOf(textBox), 'Hello\n');
    expect(textBox.quill.focusNode.hasFocus, isTrue);

    // Straight on to more writing, after the first.
    textBox.quill.controller.moveCursorToEnd();
    final second = editor.writeInTextBox(textBox);
    await pumpFrames(tester);
    await write(tester);
    answers = ['world'];
    await tapOk(tester);
    await second;
    expect(textOf(textBox), 'Hello world\n');
    editor.undo();
    await pumpFrames(tester);
    expect(textOf(textBox), isNot('Hello world\n'));
    expect(tester.takeException(), isNull);
    await close(tester, editor);
  });

  testWidgets('a finger tap does not open the pad', (tester) async {
    final (editor, _) = await setUpTextBox(tester);
    await tapBox(tester, PointerDeviceKind.touch);
    expect(find.byType(HandwritingPad), findsNothing);
    await close(tester, editor);
  });

  testWidgets('cancelling leaves the text box being edited', (tester) async {
    final (editor, textBox) = await setUpTextBox(tester);
    await tapBox(tester, PointerDeviceKind.stylus);
    await write(tester);
    await tester.tap(find.text(t.editor.handwriting.cancel));
    await pumpFrames(tester);
    expect(find.byType(HandwritingPad), findsNothing);
    expect(editor.coreInfo.pages.first.textBoxes, [textBox]);
    expect(textBox.isEmpty, isTrue);
    expect(textBox.quill.focusNode.hasFocus, isTrue);
    await close(tester, editor);
  });

  testWidgets('unreadable writing stays in the pad', (tester) async {
    final (editor, _) = await setUpTextBox(tester);
    await tapBox(tester, PointerDeviceKind.stylus);
    await write(tester);
    answers = [''];
    await tapOk(tester);
    expect(find.text(t.editor.handwriting.couldNotRead), findsOneWidget);
    expect(okEnabled(tester), isTrue);

    await tester.tap(find.byTooltip(t.editor.handwriting.undo));
    await tester.pump();
    expect(okEnabled(tester), isFalse);
    await close(tester, editor);
  });

  testWidgets('OK waits for the recogniser to download', (tester) async {
    ready = false;
    final (editor, _) = await setUpTextBox(tester);
    await tapBox(tester, PointerDeviceKind.stylus);
    await write(tester);
    expect(okEnabled(tester), isFalse);
    ready = true;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(okEnabled(tester), isTrue);
    await close(tester, editor);
  });

  group('converting a lasso selection', () {
    /// Two lines of writing and a picture-like scribble, all selected.
    Future<(EditorState, List<Stroke>)> setUpSelection(
      WidgetTester tester,
    ) async {
      final (editor, _) = await setUpTextBox(tester);
      final page = editor.coreInfo.pages.first;
      page.textBoxes.clear();
      final strokes = [
        for (final top in [200.0, 300.0, 500.0])
          for (var x = 150.0; x <= 250; x += 20)
            testStroke([Offset(x, top), Offset(x + 5, top + 30)]),
      ];
      page.strokes.addAll(strokes);
      final select = Select.currentSelect;
      select
        ..onDragStart(const Offset(50, 50), 0)
        ..onDragUpdate(const Offset(900, 50))
        ..onDragUpdate(const Offset(900, 900))
        ..onDragUpdate(const Offset(50, 900))
        ..onDragEnd(page.strokes, page.images, page.textBoxes);
      expect(select.selectResult.strokes, hasLength(strokes.length));
      // ignore: invalid_use_of_protected_member
      editor.setState(() => editor.currentTool = select);
      await pumpFrames(tester);
      return (editor, strokes);
    }

    final button = find.byTooltip(t.editor.selectionBar.convertToText);

    testWidgets('puts a text box in its place, and undoes in one go', (
      tester,
    ) async {
      final (editor, strokes) = await setUpSelection(tester);
      final page = editor.coreInfo.pages.first;
      // The last line can't be read.
      answers = ['milk', 'eggs', ''];
      await tester.tap(button);
      await pumpFrames(tester);

      final textBox = page.textBoxes.single;
      expect(textOf(textBox), 'milk\neggs\n');
      expect(textBox.rect.left, 150);
      expect(textBox.rect.top, 200);
      expect(
        textBox.rect.height,
        lessThan(3 * editor.coreInfo.lineHeight),
        reason: 'wide enough for the lines not to wrap',
      );
      expect(
        page.strokes.toSet(),
        strokes.skip(12).toSet(),
        reason: 'what could not be read stays',
      );
      expect(Select.currentSelect.doneSelecting, isFalse);

      editor.undo();
      await pumpFrames(tester);
      expect(page.textBoxes, isEmpty);
      expect(page.strokes.toSet(), strokes.toSet());

      editor.redo();
      await pumpFrames(tester);
      expect(page.textBoxes, [textBox]);
      expect(textOf(textBox), 'milk\neggs\n');
      expect(page.strokes, hasLength(6));
      expect(tester.takeException(), isNull);
      await close(tester, editor);
    });

    testWidgets('changes nothing if none of it can be read', (tester) async {
      final (editor, strokes) = await setUpSelection(tester);
      final page = editor.coreInfo.pages.first;
      answers = ['', '', ''];
      await tester.tap(button);
      await pumpFrames(tester);
      expect(page.textBoxes, isEmpty);
      expect(page.strokes.toSet(), strokes.toSet());
      expect(find.text(t.editor.handwriting.couldNotRead), findsOneWidget);
      await close(tester, editor);
    });

    testWidgets('is off when no handwriting is selected', (tester) async {
      final (editor, _) = await setUpSelection(tester);
      // ignore: invalid_use_of_protected_member
      editor.setState(Select.currentSelect.selectResult.strokes.clear);
      await pumpFrames(tester);
      final iconButton = tester.widget<IconButton>(
        find.ancestor(of: button, matching: find.byType(IconButton)).first,
      );
      expect(iconButton.onPressed, isNull);
      await close(tester, editor);
    });
  });

  group('HandwritingReader', () {
    Future<String> read(
      List<(double left, double right, double top)> lines,
    ) async => (await HandwritingReader.read([
      for (final (left, right, top) in lines)
        for (var x = left; x <= right; x += 20)
          testStroke([Offset(x, top), Offset(x + 5, top + 30)]),
    ], width: 1000)).text;

    test('joins a line that ran out of room', () async {
      answers = ['one two', 'three'];
      expect(await read([(0, 900, 0), (0, 200, 100)]), 'one two three');
    });
    test('keeps other line breaks', () async {
      answers = ['milk', 'eggs'];
      expect(await read([(0, 200, 0), (0, 200, 100)]), 'milk\neggs');
    });
    test('joins words far apart on one line', () async {
      answers = ['left', 'right'];
      expect(await read([(0, 100, 0), (500, 600, 0)]), 'left right');
    });
    test('adds spaces only where needed', () {
      String spaced(String text, String existing, int at) =>
          HandwritingReader.spaced(text, existing, at, at);
      expect(spaced('a', '\n', 0), 'a');
      expect(spaced('b', 'a\n', 1), ' b');
      expect(spaced('b', 'a \n', 2), 'b');
      expect(spaced('b', 'ac\n', 1), ' b ');
      expect(spaced(', b', 'a\n', 1), ', b');
      expect(spaced('b', '(\n', 1), 'b');
    });
  });
}
