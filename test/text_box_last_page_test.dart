import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_text_box.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/tools/pen.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  testGoldens('Editor: last page still works after a text box visits it', (
    tester,
  ) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);
    // Tall enough to show both pages above the toolbar.
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      TranslationProvider(
        child: ScreenshotApp(
          device: GoldenScreenshotDevices.androidPhone.device,
          home: Editor(),
        ),
      ),
    );
    final editor = tester.state<EditorState>(find.byType(Editor));
    addTearDown(editor.cancelAutosaveAndMarkSaved);
    final pages = editor.coreInfo.pages;

    // One page with a text box near its bottom, and the empty last page.
    final pageHeight = pages[0].size.height;
    final box = EditorTextBox(
      pageIndex: 0,
      rect: Rect.fromLTWH(100, pageHeight - 120, 300, 60),
    )..quill.controller.document.insert(0, 'Move me');
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      editor.createPage(0);
      pages[0].textBoxes.add(box);
      editor.currentTool = Select.currentSelect;
    });
    editor.listenToTextBox(box);
    await tester.pumpAndSettle();
    expect(pages, hasLength(2));

    final boxFinder = find.byType(CanvasTextBox);

    /// Drags the box in small steps until it lands on [page], then lets go.
    Future<void> dragBoxTo(int page, {bool activate = false}) async {
      // Tap to activate it, then wait out the double-tap window.
      // After a drag it stays active.
      if (activate) {
        await tester.tap(boxFinder);
        await tester.pump(const Duration(milliseconds: 500));
      }
      var pointer = tester.getCenter(boxFinder);
      final gesture = await tester.startGesture(pointer);
      final step = page > box.pageIndex ? 4.0 : -4.0;
      for (var i = 0; i < 400 && box.pageIndex != page; i++) {
        pointer += Offset(0, step);
        await gesture.moveTo(pointer);
        await tester.pump();
      }
      // A little further, then let go.
      for (var i = 0; i < 5; i++) {
        pointer += Offset(0, step);
        await gesture.moveTo(pointer);
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(box.pageIndex, page);
    }

    await dragBoxTo(1, activate: true);
    expect(pages, hasLength(3), reason: 'a new empty last page');
    await dragBoxTo(0);
    expect(pages, hasLength(2), reason: 'the extra empty page goes again');

    // Both pages still take pen strokes (the last one used to stop
    // painting and taking pointer events).
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.currentTool = Pen.currentPen);
    await tester.pump();
    for (final pageIndex in [0, 1]) {
      final start = pages[pageIndex].renderBox!.localToGlobal(
        const Offset(200, 20),
      );
      final pen = await tester.startGesture(start);
      for (var i = 1; i <= 10; i++) {
        await pen.moveTo(start + Offset(i * 10.0, i * 5.0));
        await tester.pump();
      }
      await pen.up();
      await tester.pump();
      expect(pages[pageIndex].strokes, hasLength(1), reason: 'page $pageIndex');
    }

    // And the box can go back to the last page.
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.currentTool = Select.currentSelect);
    await tester.pump();
    await dragBoxTo(1, activate: true);

    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
