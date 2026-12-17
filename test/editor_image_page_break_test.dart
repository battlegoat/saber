import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_image.dart';
import 'package:saber/components/canvas/image/editor_image.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  /// Sets up an editor in select mode with one active picture on page 1.
  Future<({EditorState editor, EditorImage image})> setUpEditor(
    WidgetTester tester,
    Rect Function(Size pageSize) startRect,
  ) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);

    await tester.pumpWidget(
      TranslationProvider(
        child: ScreenshotApp(
          device: GoldenScreenshotDevices.androidPhone.device,
          home: Editor(),
        ),
      ),
    );

    final editorState = tester.state<EditorState>(find.byType(Editor));
    addTearDown(editorState.cancelAutosaveAndMarkSaved);

    final imageBytes = await tester.runAsync(
      () => File('assets/icon/icon.png').readAsBytes(),
    );
    final pages = editorState.coreInfo.pages;
    final image = PngEditorImage(
      id: editorState.coreInfo.nextImageId++,
      extension: '.png',
      imageProvider: MemoryImage(imageBytes!),
      pageIndex: 0,
      pageSize: pages.first.size,
      onMoveImage: editorState.onMoveImage,
      onDeleteImage: null,
      onMiscChange: null,
      assetCache: editorState.coreInfo.assetCache,
      dstRect: startRect(pages.first.size),
      newImage: false,
    );
    // ignore: invalid_use_of_protected_member
    editorState.setState(() {
      pages.first.images.add(image);
      editorState.currentTool = Select.currentSelect;
    });
    await tester.pumpAndSettle();

    // Tap to activate the picture so it can be dragged.
    await tester.tap(find.byType(CanvasImage));
    await tester.pump(const Duration(milliseconds: 500));

    return (editor: editorState, image: image);
  }

  Future<void> tearDownEditor(WidgetTester tester, EditorState editor) async {
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    // Let the images' delayed unload timers finish.
    await tester.pump(const Duration(seconds: 10));
  }

  testGoldens('Editor: dragged picture changes page when the pointer does', (
    tester,
  ) async {
    // A small picture: its centre can never get past the page edge,
    // but the pointer can.
    final (:editor, :image) = await setUpEditor(
      tester,
      (pageSize) => Offset(50, pageSize.height - 150) & const Size(80, 80),
    );
    final pages = editor.coreInfo.pages;
    final startRect = image.dstRect;
    final pageHeight = pages[0].size.height;
    final imageFinder = find.byType(CanvasImage);
    final imageState = tester.state(imageFinder);

    /// Where the pointer is, in page 1's coordinates.
    double pointerYOnPage1(Offset global) =>
        pages[0].renderBox!.globalToLocal(global).dy;

    var pointer = tester.getCenter(imageFinder);
    final gesture = await tester.startGesture(pointer);
    Future<void> moveBy(double dy) async {
      pointer += Offset(0, dy);
      await gesture.moveTo(pointer);
      await tester.pump();
    }

    // Move down in small steps until the picture hops onto page 2.
    for (var i = 0; i < 100 && image.pageIndex == 0; i++) {
      await moveBy(3);
      if (image.pageIndex == 0) {
        expect(
          pointerYOnPage1(pointer),
          lessThanOrEqualTo(pageHeight + EditorState.changePageThreshold),
          reason: 'should stay on page 1 until the pointer crosses',
        );
      }
    }
    expect(image.pageIndex, 1, reason: 'picture should follow the pointer');
    expect(
      pointerYOnPage1(pointer),
      greaterThan(pageHeight + EditorState.changePageThreshold),
    );
    expect(pages[1].images, contains(image));
    expect(pages[0].images, isNot(contains(image)));
    expect(
      tester.state(imageFinder),
      same(imageState),
      reason: 'the same widget should follow the picture to page 2',
    );

    // The drag carries on after the picture changed page.
    final topOnPage2 = image.dstRect.top;
    await moveBy(20);
    expect(image.dstRect.top, greaterThan(topOnPage2));

    // Dragging back up returns it to page 1 before letting go...
    for (var i = 0; i < 200 && image.pageIndex == 1; i++) {
      await moveBy(-3);
    }
    expect(image.pageIndex, 0);
    // ...then down again, and let go on page 2.
    for (var i = 0; i < 200 && image.pageIndex == 0; i++) {
      await moveBy(3);
    }
    expect(image.pageIndex, 1);
    await gesture.up();
    await tester.pump();
    expect(image.pageIndex, 1, reason: 'letting go keeps it on page 2');

    // One undo takes it back to where the drag started.
    editor.undo();
    await tester.pump();
    expect(image.pageIndex, 0);
    expect(pages[0].images, contains(image));
    expect(image.dstRect, startRect);

    // Redo moves it to page 2 again.
    editor.redo();
    await tester.pump();
    expect(image.pageIndex, 1);
    expect(pages[1].images, contains(image));

    await tearDownEditor(tester, editor);
  });

  testGoldens('Editor: picture stays on its page if the pointer does', (
    tester,
  ) async {
    final (:editor, :image) = await setUpEditor(
      tester,
      (pageSize) => Offset(50, pageSize.height - 150) & const Size(200, 200),
    );
    final pages = editor.coreInfo.pages;
    final pageHeight = pages[0].size.height;

    // Grab near the picture's top and drag down: the picture's centre
    // passes the page bottom before the pointer crosses.
    // (A quarter of the way down, clear of the resize handles.)
    final imageBox = tester.getRect(find.byType(CanvasImage));
    final grab = imageBox.center - Offset(0, imageBox.height / 4);
    // A mouse, so the drag starts at once (touch waits for a slop distance).
    final gesture = await tester.startGesture(
      grab,
      kind: PointerDeviceKind.mouse,
    );
    var pointer = grab;
    double pageY(Offset global) => pages[0].renderBox!.globalToLocal(global).dy;
    // Stop just short of where the pointer would take it to page 2.
    while (true) {
      final next = pointer + const Offset(0, 3);
      if (pageY(next) >= pageHeight + EditorState.changePageThreshold) break;
      pointer = next;
      await gesture.moveTo(pointer);
      await tester.pump();
    }
    expect(image.dstRect.center.dy, greaterThan(pageHeight));
    await gesture.up();
    await tester.pump();
    expect(image.pageIndex, 0);
    expect(pages[0].images, contains(image));

    // Resizing with a handle never changes page.
    final start = image.dstRect;
    image.dstRect = Rect.fromLTWH(
      start.left,
      start.top,
      start.width,
      start.height + 400,
    );
    image.onMoveImage!(
      image,
      Rect.fromLTRB(0, 0, 0, image.dstRect.bottom - start.bottom),
    );
    await tester.pump();
    expect(image.pageIndex, 0);

    await tearDownEditor(tester, editor);
  });
}
