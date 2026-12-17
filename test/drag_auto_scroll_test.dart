import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_image.dart';
import 'package:saber/components/canvas/canvas_text_box.dart';
import 'package:saber/components/canvas/image/editor_image.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  Future<EditorState> setUpEditor(WidgetTester tester) async {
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
    final editor = tester.state<EditorState>(find.byType(Editor));
    addTearDown(editor.cancelAutosaveAndMarkSaved);
    // Start at the top: the editor reopens where the last test scrolled to.
    editor.transformationController.value = Matrix4.identity();
    await tester.pumpAndSettle();
    return editor;
  }

  Future<void> tearDownEditor(WidgetTester tester, EditorState editor) async {
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }

  testGoldens('Editor: a new picture shows at once, in the page centre', (
    tester,
  ) async {
    final editor = await setUpEditor(tester);
    final page = editor.coreInfo.pages.first;
    final bytes = await tester.runAsync(
      () => File('assets/icon/icon.png').readAsBytes(),
    );

    // Already in select mode, so switching tools redraws nothing.
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.currentTool = Select.currentSelect);
    await tester.pumpAndSettle();

    await tester.runAsync(() => editor.addPicture(bytes!, '.png'));
    // One frame, no taps: the picture is already on the canvas.
    await tester.pump();
    expect(page.images, hasLength(1));
    expect(find.byType(CanvasImage), findsOneWidget);
    // No autosave: it would redraw the page and hide the bug below.
    editor.cancelAutosaveAndMarkSaved();

    // Once it knows its size, it sits in the middle of the page.
    final image = page.images.single;
    for (var i = 0; i < 50 && image.dstRect.isEmpty; i++) {
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(image.dstRect.isEmpty, isFalse);
    expect(image.dstRect.center.dx, closeTo(page.size.width / 2, 1));
    expect(image.dstRect.center.dy, closeTo(page.size.height / 2, 1));

    // It starts growing to that size straight away. (It used to stay at
    // its small placeholder size until something else redrew the page.)
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      tester.getSize(find.byType(CanvasImage)).width,
      greaterThan(image.dstRect.width / 2),
    );

    // And it's drawn at that size without touching the page. (It used to
    // stay at its tiny placeholder size until the page was redrawn.)
    await tester.pump(const Duration(milliseconds: 400));
    // (Sizes in page units.)
    final drawn = tester.getSize(find.byType(CanvasImage));
    expect(drawn.width, closeTo(image.dstRect.width, 1));
    expect(drawn.height, closeTo(image.dstRect.height, 1));

    await tearDownEditor(tester, editor);
  });

  testGoldens('Editor: dragging to the bottom edge scrolls and carries on', (
    tester,
  ) async {
    final editor = await setUpEditor(tester);
    final pages = editor.coreInfo.pages;
    final box = EditorTextBox(
      pageIndex: 0,
      rect: const Rect.fromLTWH(100, 100, 300, 60),
    )..quill.controller.document.insert(0, 'Drag me');
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      editor.createPage(0);
      pages[0].textBoxes.add(box);
      editor.currentTool = Select.currentSelect;
    });
    editor.listenToTextBox(box);
    await tester.pumpAndSettle();

    final boxFinder = find.byType(CanvasTextBox);
    await tester.tap(boxFinder);
    await tester.pump(const Duration(milliseconds: 500));

    // Drag down to just above the bottom of the screen, and hold.
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    var pointer = tester.getCenter(boxFinder);
    final gesture = await tester.startGesture(pointer);
    while (pointer.dy < screen.height - 15) {
      pointer += const Offset(0, 10);
      await gesture.moveTo(pointer);
      await tester.pump();
    }
    double scrollY() =>
        editor.transformationController.value.getTranslation().y;
    final scrollBefore = scrollY();
    final boxTopBefore = box.rect.top;
    final pageBefore = box.pageIndex;

    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    // The canvas scrolled up under the still pointer...
    expect(scrollY(), lessThan(scrollBefore - 100));
    // ...and the box came along: further down its page, or on the next.
    expect(
      box.pageIndex > pageBefore || box.rect.top > boxTopBefore + 50,
      isTrue,
      reason: 'the box should move with the scroll',
    );

    // Letting go stops the scrolling.
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 16));
    final settled = scrollY();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(scrollY(), settled);

    await tearDownEditor(tester, editor);
  });

  testGoldens('Editor: a new picture goes on the page mostly in view', (
    tester,
  ) async {
    final editor = await setUpEditor(tester);
    final pages = editor.coreInfo.pages;
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      editor.createPage(0); // page 1 is the empty last page
      editor.currentTool = Select.currentSelect;
    });
    await tester.pumpAndSettle();

    // Scroll so page 2 fills most of the screen, with the bottom of
    // page 1 still at the top.
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    final page2Top = pages[1].renderBox!.localToGlobal(Offset.zero).dy;
    editor.transformationController.value =
        editor.transformationController.value.clone()
          ..leftTranslateByDouble(0, -(page2Top - screen.height * 0.3), 0, 1);
    await tester.pumpAndSettle();
    expect(editor.currentPageIndex, 0, reason: 'page 1 is at the top');
    expect(editor.pageMostInView, 1);

    final bytes = await tester.runAsync(
      () => File('assets/icon/icon.png').readAsBytes(),
    );
    await tester.runAsync(() => editor.addPicture(bytes!, '.png'));
    await tester.pump();
    expect(pages[1].images, hasLength(1));
    expect(pages[0].images, isEmpty);

    await tearDownEditor(tester, editor);
  });

  testGoldens('Editor: dragging past the screen edge keeps scrolling', (
    tester,
  ) async {
    final editor = await setUpEditor(tester);
    final pages = editor.coreInfo.pages;
    final box = EditorTextBox(
      pageIndex: 0,
      rect: const Rect.fromLTWH(100, 100, 300, 60),
    )..quill.controller.document.insert(0, 'Drag me');
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      editor.createPage(0);
      pages[0].textBoxes.add(box);
      editor.currentTool = Select.currentSelect;
    });
    editor.listenToTextBox(box);
    await tester.pumpAndSettle();

    final boxFinder = find.byType(CanvasTextBox);
    editor.transformationController.value = Matrix4.identity();
    await tester.pumpAndSettle();
    await tester.tap(boxFinder);
    await tester.pump(const Duration(milliseconds: 500));

    // Drag right to the bottom of the screen, past the canvas (over the
    // toolbar), and hold there.
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    var pointer = tester.getCenter(boxFinder);
    final gesture = await tester.startGesture(pointer);
    while (pointer.dy < screen.height - 2) {
      pointer += const Offset(0, 10);
      if (pointer.dy > screen.height - 2) {
        pointer = Offset(pointer.dx, screen.height - 2);
      }
      await gesture.moveTo(pointer);
      await tester.pump();
    }

    // Long enough to scroll through two pages.
    for (var i = 0; i < 400 && box.pageIndex < 2; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(box.pageIndex, 2, reason: 'carried down onto page 3');
    // Still on screen, and still being dragged: it can be let go there.
    expect(boxFinder, findsOneWidget);
    final boxRect = tester.getRect(boxFinder);
    expect(boxRect.top, lessThan(screen.height));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(box.pageIndex, 2);
    expect(pages[2].textBoxes, contains(box));

    await tearDownEditor(tester, editor);
  });

  testGoldens('Editor: a picture dragged past the top or bottom follows', (
    tester,
  ) async {
    final editor = await setUpEditor(tester);
    final pages = editor.coreInfo.pages;
    final bytes = await tester.runAsync(
      () => File('assets/icon/icon.png').readAsBytes(),
    );
    final image = PngEditorImage(
      id: editor.coreInfo.nextImageId++,
      extension: '.png',
      imageProvider: MemoryImage(bytes!),
      pageIndex: 0,
      pageSize: pages.first.size,
      onMoveImage: editor.onMoveImage,
      onDeleteImage: null,
      onMiscChange: null,
      assetCache: editor.coreInfo.assetCache,
      dstRect: const Rect.fromLTWH(300, 300, 200, 200),
      newImage: false,
    );
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      editor.createPage(0);
      pages.first.images.add(image);
      editor.currentTool = Select.currentSelect;
    });
    await tester.pumpAndSettle();
    editor.transformationController.value = Matrix4.identity();
    await tester.pumpAndSettle();

    final imageFinder = find.byType(CanvasImage);
    await tester.tap(imageFinder);
    await tester.pump(const Duration(milliseconds: 500));

    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    var pointer = tester.getCenter(imageFinder);
    final gesture = await tester.startGesture(pointer);

    void expectOnScreen(String when) {
      expect(imageFinder, findsOneWidget, reason: when);
      final rect = tester.getRect(imageFinder);
      expect(
        rect.bottom > 0 && rect.top < screen.height,
        isTrue,
        reason: '$when: picture at $rect, page ${image.pageIndex}',
      );
    }

    Future<void> moveTo(double y) async {
      final step = y > pointer.dy ? 10.0 : -10.0;
      while ((y - pointer.dy).abs() > 10) {
        pointer += Offset(0, step);
        await gesture.moveTo(pointer);
        await tester.pump();
        // ignore: avoid_print
        expectOnScreen('moving the finger');
      }
      pointer = Offset(pointer.dx, y);
      await gesture.moveTo(pointer);
      await tester.pump();
    }

    // Down: to the very bottom of the screen, and hold.
    await moveTo(screen.height - 1);
    for (var i = 0; i < 400 && image.pageIndex < 2; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expectOnScreen('scrolling down');
    }
    expect(image.pageIndex, 2, reason: 'carried down onto page 3');

    // Up: to the very top of the screen, and hold.
    await moveTo(1);
    for (var i = 0; i < 600 && image.pageIndex > 0; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expectOnScreen('scrolling up');
    }
    expect(image.pageIndex, 0, reason: 'carried back up onto page 1');

    await gesture.up();
    await tester.pumpAndSettle();
    expect(pages[0].images, contains(image));

    await tearDownEditor(tester, editor);
  });
}
