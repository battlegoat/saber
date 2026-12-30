import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_gesture_detector.dart';
import 'package:saber/components/canvas/interactive_canvas.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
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
    editor.setState(() => editor.createPage(9));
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

  /// Scrolls up by [distance] with a finger at a steady [speed] (px/s),
  /// lets go, and returns how far the canvas glides on its own after.
  Future<double> glideAfterRelease(
    WidgetTester tester, {
    required double distance,
    required double speed,
  }) async {
    final rect = tester.getRect(canvas);
    final gesture = await tester.startGesture(
      rect.center + const Offset(0, 200),
    );
    const stepMs = 10;
    final steps = (distance / speed * 1000 / stepMs).round();
    for (var i = 1; i <= steps; i++) {
      await gesture.moveBy(
        Offset(0, -distance / steps),
        timeStamp: Duration(milliseconds: i * stepMs),
      );
      await tester.pump(const Duration(milliseconds: stepMs));
    }
    final atRelease = controller.value.getTranslation().y;
    await gesture.up(timeStamp: Duration(milliseconds: steps * stepMs));
    await tester.pumpAndSettle();
    return (controller.value.getTranslation().y - atRelease).abs();
  }

  testWidgets('a slow, gentle release barely glides', (tester) async {
    await open(tester);
    final glide = await glideAfterRelease(tester, distance: 150, speed: 300);
    // Linear friction glided about 130 px here; Android's curve about 20.
    expect(glide, lessThan(40));
    await close(tester);
  });

  testWidgets('a fast flick still glides far', (tester) async {
    await open(tester);
    final glide = await glideAfterRelease(tester, distance: 300, speed: 3000);
    expect(glide, greaterThan(600));
    await close(tester);
  });
}
