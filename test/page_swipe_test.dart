import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_gesture_detector.dart';
import 'package:saber/components/canvas/interactive_canvas.dart';
import 'package:saber/data/extensions/matrix4_extensions.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/tools/_tool.dart';
import 'package:saber/data/tools/eraser.dart';
import 'package:saber/data/tools/highlighter.dart';
import 'package:saber/data/tools/pen.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  late EditorState editor;
  late TransformationController controller;
  final canvas = find.byType(CanvasGestureDetector);

  Future<void> open(WidgetTester tester) async {
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);
    stows.lastZoomLock.value = false;
    stows.lastSingleFingerPanLock.value = false;
    stows.lastAxisAlignedPanLock.value = false;
    stows.editorFingerDrawing.value = false;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1280);
    addTearDown(tester.view.reset);
    CanvasTransformCache.clear();
    await tester.pumpWidget(
      TranslationProvider(child: MaterialApp(home: Editor())),
    );
    editor = tester.state<EditorState>(find.byType(Editor));
    await tester.pumpAndSettle();
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      editor.createPage(3);
      editor.currentTool = Select.currentSelect;
    });
    controller = tester
        .widget<InteractiveCanvasViewer>(find.byType(InteractiveCanvasViewer))
        .transformationController!;
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    stows.editorFingerDrawing.value = true;
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }

  /// Flings a finger across the canvas, starting at [from] of its width.
  Future<void> swipe(
    WidgetTester tester, {
    required double from,
    required Offset by,
    PointerDeviceKind kind = .touch,
  }) async {
    final rect = tester.getRect(canvas);
    final gesture = await tester.startGesture(
      Offset(rect.left + rect.width * from, rect.center.dy),
      kind: kind,
    );
    const steps = 20;
    for (var i = 1; i <= steps; i++) {
      final time = Duration(milliseconds: i * 10);
      await gesture.moveBy(by / steps.toDouble(), timeStamp: time);
      await tester.pump(const Duration(milliseconds: 10));
    }
    await gesture.up(timeStamp: const Duration(milliseconds: steps * 10));
    await tester.pumpAndSettle();
  }

  Future<void> fromLeft(WidgetTester tester) =>
      swipe(tester, from: 0.1, by: const Offset(350, 20));
  Future<void> fromRight(WidgetTester tester) =>
      swipe(tester, from: 0.9, by: const Offset(-350, 20));

  Rect pageRect(int index) {
    final box = editor.coreInfo.pages[index].renderBox!;
    return Rect.fromPoints(
      box.localToGlobal(Offset.zero),
      box.localToGlobal(box.size.bottomRight(Offset.zero)),
    );
  }

  testWidgets('swiping from a side puts the next page at the top', (
    tester,
  ) async {
    await open(tester);
    final top = tester.getRect(canvas).top;

    await fromRight(tester);
    expect(pageRect(1).top, closeTo(top, 0.5));
    await fromRight(tester);
    expect(pageRect(2).top, closeTo(top, 0.5));
    await fromLeft(tester);
    expect(pageRect(1).top, closeTo(top, 0.5));
    await fromLeft(tester);
    expect(pageRect(0).top, closeTo(top, 0.5));
    expect(controller.value.approxScale, closeTo(1, 0.001));

    // There's nothing before the first page.
    await fromLeft(tester);
    expect(editor.pageMostInView, 0);
    await close(tester);
  });

  testWidgets('swiping works with every kind of tool', (tester) async {
    await open(tester);
    for (final tool in [
      Pen.currentPen,
      Highlighter.currentHighlighter,
      Eraser(),
      Tool.textEditing,
    ]) {
      // ignore: invalid_use_of_protected_member
      editor.setState(() => editor.currentTool = tool);
      await tester.pumpAndSettle();
      await fromRight(tester);
      expect(editor.pageMostInView, 1, reason: '$tool');
      await fromLeft(tester);
      expect(editor.pageMostInView, 0, reason: '$tool');
    }
    expect(
      editor.coreInfo.pages.every((page) => page.isEmpty),
      isTrue,
      reason: 'nothing was drawn',
    );
    await close(tester);
  });

  testWidgets('full page mode shows the whole of the next page', (
    tester,
  ) async {
    await open(tester);
    tester.state<CanvasGestureDetectorState>(canvas).zoomToPage(0);
    await tester.pumpAndSettle();
    await fromRight(tester);
    final screen = tester.getRect(canvas);
    expect(pageRect(1).top, greaterThanOrEqualTo(screen.top - 0.5));
    expect(pageRect(1).bottom, lessThanOrEqualTo(screen.bottom + 0.5));
    await close(tester);
  });

  testWidgets('other gestures do not turn the page', (tester) async {
    await open(tester);

    Future<void> expectSamePage(Future<void> Function() gesture) async {
      final before = controller.value.getTranslation().y;
      await gesture();
      expect(controller.value.getTranslation().y, closeTo(before, 150));
      expect(editor.pageMostInView, 0);
    }

    // From the middle, too short, or too steep.
    await expectSamePage(
      () => swipe(tester, from: 0.5, by: const Offset(-300, 0)),
    );
    await expectSamePage(
      () => swipe(tester, from: 0.9, by: const Offset(-70, 0)),
    );
    await expectSamePage(
      () => swipe(tester, from: 0.9, by: const Offset(-200, 190)),
    );
    // With the pen, which selects.
    await expectSamePage(
      () => swipe(tester, from: 0.9, by: const Offset(-350, 0), kind: .stylus),
    );

    // With finger drawing on.
    stows.editorFingerDrawing.value = true;
    await tester.pump();
    await expectSamePage(() => fromRight(tester));
    stows.editorFingerDrawing.value = false;

    // Zoomed in, where it moves across the page.
    controller.value = Matrix4.diagonal3Values(2, 2, 2);
    await tester.pumpAndSettle();
    await expectSamePage(() => fromRight(tester));
    expect(controller.value.getTranslation().x, lessThan(-100));
    await close(tester);
  });
}
