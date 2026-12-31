import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/toolbar/pen_modal.dart';
import 'package:saber/components/toolbar/toolbar.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/tools/highlighter.dart';
import 'package:saber/data/tools/pen.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  test('wrapLines lays buttons out like a Wrap', () {
    expect(Toolbar.wrapLines([1, 1, 1], 5), (1, 3));
    expect(Toolbar.wrapLines([1, 1, 1, 1, 1, 1], 4), (2, 2));
    // A pair that doesn't fit moves to the next line whole.
    expect(Toolbar.wrapLines([1, 1, 1, 2], 4), (2, 2));
    expect(Toolbar.wrapLines([1, 1, 2, 1], 4), (2, 1));
  });

  late EditorState editor;

  Future<void> open(
    WidgetTester tester,
    double width, {
    double height = 900,
    AxisDirection alignment = .down,
  }) async {
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);
    stows.editorToolbarAlignment.value = alignment;
    stows.hideFingerDrawingToggle.value = false;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, height);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      TranslationProvider(child: MaterialApp(home: Editor())),
    );
    editor = tester.state<EditorState>(find.byType(Editor));
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    stows.editorToolbarAlignment.value = .down;
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }

  final combined = find.byTooltip(t.editor.toolbar.drawingTools);
  final pencil = find.byTooltip(t.editor.pens.pencil);

  /// The width of one toolbar button, measured in a wide window.
  Future<double> buttonWidth(WidgetTester tester) async {
    await open(tester, 2000);
    expect(combined, findsNothing);
    final width = tester
        .getSize(
          find
              .ancestor(
                of: find.byTooltip(t.editor.toolbar.select),
                matching: find.byType(Padding),
              )
              .first,
        )
        .width;
    await close(tester);
    return width;
  }

  // The toolbar has 15 buttons (undo and redo stay together), plus 8 px
  // padding on each side.
  double widthFor(double button, int perLine) => button * perLine + 16 + 1;

  testWidgets('combines the drawing tools when only a few buttons wrap', (
    tester,
  ) async {
    final button = await buttonWidth(tester);
    // 13 a line: 13 + undo/redo and export wrap, 3 on the second line.
    await open(tester, widthFor(button, 13));
    expect(combined, findsOneWidget);
    expect(pencil, findsNothing);
    final list = find.text(t.editor.pens.highlighter);

    // With another tool in use, the first tap just picks the pen again.
    await tester.tap(find.byTooltip(t.editor.toolbar.select));
    await tester.pumpAndSettle();
    expect(editor.currentTool, isA<Select>());
    await tester.tap(combined);
    await tester.pumpAndSettle();
    expect(editor.currentTool, isA<Pen>());
    expect(list, findsNothing);
    expect(find.byWidgetPredicate((w) => w is PenModal), findsNothing);

    // The next tap opens a vertical list of the tools above the toolbar,
    // with the pen's size options.
    await tester.tap(combined);
    await tester.pumpAndSettle();
    expect(list, findsOneWidget);
    expect(find.text(t.editor.pens.laserPointer), findsOneWidget);
    expect(find.text(t.editor.toolbar.eraser), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is PenModal), findsOneWidget);
    final pencilTile = tester.getCenter(find.text(t.editor.pens.pencil));
    final highlighterTile = tester.getCenter(list);
    expect(highlighterTile.dy, greaterThan(pencilTile.dy));
    expect(
      tester.getRect(find.text(t.editor.toolbar.eraser)).bottom,
      lessThan(
        tester.getRect(find.byWidgetPredicate((w) => w is PenModal)).top,
      ),
    );

    // Choosing a tool uses it, and closes the list.
    await tester.tap(list);
    await tester.pumpAndSettle();
    expect(editor.currentTool, Highlighter.currentHighlighter);
    expect(list, findsNothing);
    expect(find.byWidgetPredicate((w) => w is PenModal), findsNothing);
    expect(Toolbar.drawingToolsOpen.value, isFalse);

    // Tapping the button again opens it again; tapping it once more closes.
    await tester.tap(combined);
    await tester.pumpAndSettle();
    expect(list, findsOneWidget);
    await tester.tap(combined);
    await tester.pumpAndSettle();
    expect(list, findsNothing);
    await close(tester);
  });

  testWidgets('a side toolbar opens a horizontal list beside it', (
    tester,
  ) async {
    // Measure the buttons and the space around the toolbar, side-on.
    await open(tester, 900, height: 2000, alignment: .left);
    final button = tester
        .getSize(
          find
              .ancestor(
                of: find.byTooltip(t.editor.toolbar.select),
                matching: find.byType(Padding),
              )
              .first,
        )
        .height;
    final overhead = 2000 - tester.getSize(find.byType(Toolbar)).height;
    await close(tester);

    await open(
      tester,
      900,
      height: overhead + widthFor(button, 13),
      alignment: .left,
    );
    expect(combined, findsOneWidget);
    await tester.tap(combined); // the pen is in use: opens the list
    await tester.pumpAndSettle();
    // Icons only, in a short row beside the toolbar; names are tooltips.
    expect(find.text(t.editor.pens.pencil), findsNothing);
    final pencilTile = find.byTooltip(t.editor.pens.pencil);
    final highlighterTile = find.byTooltip(t.editor.pens.highlighter);
    final eraserTile = find.byTooltip(t.editor.toolbar.toggleEraser);
    expect(pencilTile, findsOneWidget);
    final pencilAt = tester.getCenter(pencilTile);
    final highlighterAt = tester.getCenter(highlighterTile);
    expect(highlighterAt.dx, greaterThan(pencilAt.dx));
    expect(highlighterAt.dy, moreOrLessEquals(pencilAt.dy, epsilon: 1));
    expect(pencilAt.dx, greaterThan(tester.getRect(combined).right));
    expect(
      tester.getRect(eraserTile).right - tester.getRect(combined).right,
      lessThan(300),
    );

    // Choosing one uses it and closes the list.
    await tester.tap(highlighterTile);
    await tester.pumpAndSettle();
    expect(editor.currentTool, Highlighter.currentHighlighter);
    expect(highlighterTile, findsNothing);

    // Tapping the canvas closes it too.
    await tester.tap(combined);
    await tester.pumpAndSettle();
    expect(pencilTile, findsOneWidget);
    await tester.tapAt(const Offset(850, 300));
    await tester.pumpAndSettle();
    expect(pencilTile, findsNothing);
    await close(tester);
  });

  testWidgets('keeps the tools apart when they fit on one line', (
    tester,
  ) async {
    final button = await buttonWidth(tester);
    await open(tester, widthFor(button, 15));
    expect(combined, findsNothing);
    expect(pencil, findsOneWidget);
    expect(editor.currentTool, isA<Pen>());
    await close(tester);
  });

  testWidgets('keeps the tools apart when many buttons wrap', (tester) async {
    final button = await buttonWidth(tester);
    // 9 a line: 6 on the second line, more than combining would save.
    await open(tester, widthFor(button, 9));
    expect(combined, findsNothing);
    expect(pencil, findsOneWidget);
    await close(tester);
  });
}
