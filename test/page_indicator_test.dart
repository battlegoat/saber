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
  testWidgets('the page in view shows above the zoom level', (tester) async {
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);
    stows.editorFingerDrawing.value = false;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1280);
    addTearDown(tester.view.reset);
    CanvasTransformCache.clear();
    await tester.pumpWidget(
      TranslationProvider(child: MaterialApp(home: Editor())),
    );
    final editor = tester.state<EditorState>(find.byType(Editor));
    await tester.pumpAndSettle();
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.createPage(3));
    await tester.pumpAndSettle();
    final pages = editor.coreInfo.pages;
    final controller = tester
        .widget<InteractiveCanvasViewer>(find.byType(InteractiveCanvasViewer))
        .transformationController!;

    Future<void> scrollTo(int pageIndex) async {
      CanvasGestureDetector.scrollToPage(
        pageIndex: pageIndex,
        pages: pages,
        screenWidth: 800,
        transformationController: controller,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    // On the line just above the zoom level, in the same box.
    await scrollTo(2);
    expect(find.text('3/${pages.length}\n1.0x'), findsOneWidget);
    await scrollTo(0);
    expect(find.text('1/${pages.length}\n1.0x'), findsOneWidget);

    expect(tester.takeException(), isNull);
    stows.editorFingerDrawing.value = true;
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
