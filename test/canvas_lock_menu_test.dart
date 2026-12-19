import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_gesture_detector.dart';
import 'package:saber/components/canvas/hud/canvas_lock_menu.dart';
import 'package:saber/components/canvas/interactive_canvas.dart';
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
}
