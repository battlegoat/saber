import 'dart:io';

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
  testGoldens('Editor: image dragged over a page break changes page', (
    tester,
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
    final pageSize = pages.first.size;

    EditorImage addImage(Rect dstRect) {
      final image = PngEditorImage(
        id: editorState.coreInfo.nextImageId++,
        extension: '.png',
        imageProvider: MemoryImage(imageBytes!),
        pageIndex: 0,
        pageSize: pageSize,
        onMoveImage: editorState.onMoveImage,
        onDeleteImage: null,
        onMiscChange: null,
        assetCache: editorState.coreInfo.assetCache,
        dstRect: dstRect,
      );
      pages.first.images.add(image);
      return image;
    }

    /// Simulates what CanvasImage does at the end of a drag:
    /// update dstRect, then report the change.
    void dragImage(EditorImage image, Offset delta) {
      final start = image.dstRect;
      image.dstRect = start.shift(delta);
      image.onMoveImage!(
        image,
        Rect.fromLTRB(
          image.dstRect.left - start.left,
          image.dstRect.top - start.top,
          image.dstRect.right - start.right,
          image.dstRect.bottom - start.bottom,
        ),
      );
    }

    const size = Size(100, 100);
    final startRect = Offset(50, pageSize.height - 150) & size;

    // A drag that stays on the page keeps the image there.
    final stayer = addImage(startRect);
    dragImage(stayer, const Offset(0, 20));
    await tester.pump();
    expect(stayer.pageIndex, 0);
    expect(pages.first.images, contains(stayer));
    pages.first.images.remove(stayer);

    // Dragging the centre past the bottom moves it to the next page.
    final image = addImage(startRect);
    dragImage(image, const Offset(0, 120)); // centre is 20px past the bottom
    await tester.pump();
    expect(image.pageIndex, 1, reason: 'image should move to page 2');
    expect(pages[0].images, isNot(contains(image)));
    expect(pages[1].images, contains(image));
    expect(image.dstRect.size, size);
    expect(
      image.dstRect.top,
      lessThan(0),
      reason: 'image should sit across the top edge of page 2',
    );
    expect(
      pages.length,
      greaterThanOrEqualTo(3),
      reason: 'an empty page should follow the image',
    );

    // One undo puts it back where the drag started.
    editorState.undo();
    await tester.pump();
    expect(image.pageIndex, 0);
    expect(pages[0].images, contains(image));
    expect(image.dstRect, startRect);

    // Redo moves it to page 2 again.
    editorState.redo();
    await tester.pump();
    expect(image.pageIndex, 1);
    expect(pages[1].images, contains(image));

    // Dragging back up past the top returns it to page 1.
    dragImage(image, Offset(0, -image.dstRect.center.dy - 30));
    await tester.pump();
    expect(image.pageIndex, 0);
    expect(pages[0].images, contains(image));

    // Resizing with a handle never changes page.
    final resized = addImage(startRect);
    final start = resized.dstRect;
    resized.dstRect = Rect.fromLTWH(
      start.left,
      start.top,
      start.width,
      start.height + 400,
    );
    resized.onMoveImage!(
      resized,
      Rect.fromLTRB(0, 0, 0, resized.dstRect.bottom - start.bottom),
    );
    await tester.pump();
    expect(resized.pageIndex, 0);

    // Unmount the editor and let the images' delayed unload timers finish.
    editorState.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });

  testGoldens('Editor: dragged image jumps to the next page mid-drag', (
    tester,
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
    final pageSize = pages.first.size;

    final startRect = Offset(50, pageSize.height - 250) & const Size(200, 200);
    final image = PngEditorImage(
      id: editorState.coreInfo.nextImageId++,
      extension: '.png',
      imageProvider: MemoryImage(imageBytes!),
      pageIndex: 0,
      pageSize: pageSize,
      onMoveImage: editorState.onMoveImage,
      onDeleteImage: null,
      onMiscChange: null,
      assetCache: editorState.coreInfo.assetCache,
      dstRect: startRect,
      newImage: false,
    );
    // ignore: invalid_use_of_protected_member
    editorState.setState(() {
      pages.first.images.add(image);
      editorState.currentTool = Select.currentSelect;
    });
    await tester.pumpAndSettle();

    final imageFinder = find.byType(CanvasImage);
    expect(imageFinder, findsOneWidget);
    final imageState = tester.state(imageFinder);

    // Tap to activate the image so it can be dragged.
    await tester.tap(imageFinder);
    await tester.pump(const Duration(milliseconds: 500));

    final gesture = await tester.startGesture(tester.getCenter(imageFinder));
    // Move in small steps until the image hops onto page 2.
    for (var i = 0; i < 40 && image.pageIndex == 0; i++) {
      await gesture.moveBy(const Offset(0, 5));
      await tester.pump();
    }
    expect(image.pageIndex, 1, reason: 'image should move during the drag');
    expect(pages[1].images, contains(image));
    expect(pages[0].images, isNot(contains(image)));
    expect(
      tester.state(imageFinder),
      same(imageState),
      reason: 'the same widget should follow the image to page 2',
    );

    // The drag carries on after the image changed page.
    final topOnPage2 = image.dstRect.top;
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    expect(image.dstRect.top, greaterThan(topOnPage2));

    // Dragging back up returns it to page 1 before letting go.
    for (var i = 0; i < 80 && image.pageIndex == 1; i++) {
      await gesture.moveBy(const Offset(0, -5));
      await tester.pump();
    }
    expect(image.pageIndex, 0);
    // ...then down again, and let go on page 2.
    for (var i = 0; i < 80 && image.pageIndex == 0; i++) {
      await gesture.moveBy(const Offset(0, 5));
      await tester.pump();
    }
    expect(image.pageIndex, 1);
    await gesture.up();
    await tester.pump();
    expect(image.pageIndex, 1);

    // One undo takes it back to where the drag started.
    editorState.undo();
    await tester.pump();
    expect(image.pageIndex, 0);
    expect(pages[0].images, contains(image));
    expect(image.dstRect, startRect);

    editorState.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
