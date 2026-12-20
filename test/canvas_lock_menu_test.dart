import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_gesture_detector.dart';
import 'package:saber/components/canvas/hud/canvas_lock_menu.dart';
import 'package:saber/components/canvas/interactive_canvas.dart';
import 'package:saber/data/extensions/matrix4_extensions.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  testWidgets('the app bar menu locks zooming and panning', (tester) async {
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);
    stows.lastZoomLock.value = false;
    stows.lastSingleFingerPanLock.value = false;
    stows.lastAxisAlignedPanLock.value = false;
    // A narrow phone, where the app bar has the least room.
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      TranslationProvider(child: MaterialApp(home: Editor())),
    );
    final editor = tester.state<EditorState>(find.byType(Editor));
    await tester.pumpAndSettle();

    InteractiveCanvasViewer viewer() =>
        tester.widget(find.byType(InteractiveCanvasViewer));
    Future<void> choose(String label) async {
      await tester.tap(find.byType(CanvasLockMenu));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    // Between the search and insert page buttons.
    final x = tester.getCenter(find.byType(CanvasLockMenu)).dx;
    expect(x, greaterThan(tester.getCenter(find.byIcon(Icons.search)).dx));
    expect(
      x,
      lessThan(tester.getCenter(find.byIcon(Icons.insert_page_break)).dx),
    );

    final hud = t.editor.hud;
    expect(find.byIcon(Icons.lock), findsNothing);
    await choose(hud.lockZoom);
    expect(find.byIcon(Icons.lock), findsOneWidget);
    expect(viewer().minScale, 1);
    expect(viewer().maxScale, 1);
    await choose(hud.unlockZoom);
    expect(viewer().maxScale, CanvasGestureDetector.kMaxScale);

    await choose(hud.lockSingleFingerPan);
    expect(viewer().panEnabled, isFalse);
    await choose(hud.unlockSingleFingerPan);
    expect(viewer().panEnabled, isTrue);

    await choose(hud.lockAxisAlignedPan);
    expect(viewer().panAxis, PanAxis.aligned);
    await choose(hud.unlockAxisAlignedPan);
    expect(viewer().panAxis, PanAxis.free);

    expect(tester.takeException(), isNull);
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });

  /// Zooms to the full page in a window of [size], with the second page in
  /// view, and checks that all of it can be seen.
  Future<void> testFullPage(WidgetTester tester, Size size) async {
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);
    stows.lastZoomLock.value = false;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    CanvasTransformCache.clear();
    await tester.pumpWidget(
      TranslationProvider(child: MaterialApp(home: Editor())),
    );
    final editor = tester.state<EditorState>(find.byType(Editor));
    await tester.pumpAndSettle();
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.createPage(2));
    final canvas = find.byType(CanvasGestureDetector);
    final controller = tester
        .widget<InteractiveCanvasViewer>(find.byType(InteractiveCanvasViewer))
        .transformationController!;
    final pages = editor.coreInfo.pages;
    CanvasGestureDetector.scrollToPage(
      pageIndex: 1,
      pages: pages,
      screenWidth: tester.getSize(canvas).width,
      transformationController: controller,
    );
    await tester.pumpAndSettle();

    Future<void> choose(String label) async {
      await tester.tap(find.byType(CanvasLockMenu));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      // Long enough for a zoom close to 1.0 to have been snapped to it.
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }

    void expectWholePageShown() {
      final screen = tester.getRect(canvas);
      final box = pages[1].renderBox!;
      final page = Rect.fromPoints(
        box.localToGlobal(Offset.zero),
        box.localToGlobal(pages[1].size.bottomRight(Offset.zero)),
      );
      expect(page.top, greaterThanOrEqualTo(screen.top - 0.5));
      expect(page.bottom, lessThanOrEqualTo(screen.bottom + 0.5));
      expect(page.left, greaterThanOrEqualTo(screen.left - 0.5));
      expect(page.right, lessThanOrEqualTo(screen.right + 0.5));
      expect(page.center.dx, closeTo(screen.center.dx, 0.5));
      final fillsHeight = (page.height - screen.height).abs() < 1;
      final fillsWidth = (page.width - screen.width).abs() < 1;
      expect(fillsHeight || fillsWidth, isTrue, reason: '$page in $screen');
    }

    final hud = t.editor.hud;
    await choose(hud.zoomToPage);
    expectWholePageShown();

    await choose(hud.zoomToActual);
    expect(controller.value.approxScale, closeTo(1, 0.001));

    // A locked zoom moves to the chosen level and stays locked.
    stows.lastZoomLock.value = true;
    await tester.pump();
    await choose(hud.zoomToPage);
    expectWholePageShown();
    final viewer = tester.widget<InteractiveCanvasViewer>(
      find.byType(InteractiveCanvasViewer),
    );
    expect(viewer.minScale, closeTo(controller.value.approxScale, 0.001));
    expect(viewer.maxScale, viewer.minScale);
    stows.lastZoomLock.value = false;

    expect(tester.takeException(), isNull);
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }

  for (final (name, size) in const [
    ('phone', Size(360, 780)),
    ('tablet on its side', Size(1280, 800)),
    ('tablet upright', Size(800, 1280)),
    // Here the whole page is at about 0.97x.
    ('window nearly a page high', Size(1200, 1480)),
  ]) {
    testWidgets('zooms to a full page or 1.0x: $name', (tester) async {
      await testFullPage(tester, size);
    });
  }
}
