import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_quill/flutter_quill.dart'
    show FlutterQuillLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/_asset_cache.dart';
import 'package:saber/components/canvas/canvas_image.dart';
import 'package:saber/components/canvas/canvas_text_box.dart';
import 'package:saber/components/canvas/image/editor_image.dart';
import 'package:saber/data/editor/page_clipboard.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  Future<EditorState> pumpEditor(WidgetTester tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);

    await tester.pumpWidget(
      TranslationProvider(
        child: ScreenshotApp(
          device: GoldenScreenshotDevices.androidPhone.device,
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            FlutterQuillLocalizations.delegate,
          ],
          home: Editor(),
        ),
      ),
    );
    final editorState = tester.state<EditorState>(find.byType(Editor));
    addTearDown(editorState.cancelAutosaveAndMarkSaved);
    return editorState;
  }

  Future<void> unmountEditor(WidgetTester tester, EditorState editor) async {
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    // Let the images' delayed unload timers finish.
    await tester.pump(const Duration(seconds: 10));
  }

  EditorTextBox addTextBox(EditorState editor, String text, Rect rect) {
    final textBox = EditorTextBox(pageIndex: 0, rect: rect)
      ..quill.controller.document.insert(0, text);
    editor.listenToTextBox(textBox);
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      editor.coreInfo.pages.first.textBoxes.add(textBox);
      editor.currentTool = Select.currentSelect;
    });
    return textBox;
  }

  /// Taps [finder] to make it the active item in select mode.
  Future<void> activate(WidgetTester tester, Finder finder) async {
    await tester.tapAt(tester.getCenter(finder));
    // Text boxes wait to see if it's a double tap.
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> pressCtrl(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(key);
    await tester.sendKeyUpEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  testGoldens('Editor: Delete and Ctrl+X remove the active text box', (
    tester,
  ) async {
    final editor = await pumpEditor(tester);
    final pages = editor.coreInfo.pages;
    final textBox = addTextBox(
      editor,
      'Delete me',
      const Rect.fromLTWH(100, 100, 300, 40),
    );
    await tester.pumpAndSettle();

    await activate(tester, find.byType(CanvasTextBox));
    expect(CanvasImage.activeItem, same(textBox));

    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(pages[0].textBoxes, isEmpty);

    editor.undo();
    await tester.pump();
    expect(pages[0].textBoxes, [textBox]);

    // Ctrl+X removes it too.
    await activate(tester, find.byType(CanvasTextBox));
    await pressCtrl(tester, LogicalKeyboardKey.keyX);
    await tester.runAsync(() => Future.delayed(Duration.zero));
    await tester.pump();
    expect(pages[0].textBoxes, isEmpty);
    editor.undo();
    await tester.pump();
    expect(pages[0].textBoxes, [textBox]);

    // While typing in a box, Delete and Backspace edit its text instead.
    textBox.quill.focusNode.requestFocus();
    await tester.pump();
    editor.deleteSelected();
    await tester.pump();
    expect(pages[0].textBoxes, [textBox]);

    await unmountEditor(tester, editor);
  });

  testGoldens('Editor: Ctrl+X a text box, Ctrl+V it onto another page', (
    tester,
  ) async {
    final editor = await pumpEditor(tester);
    final pages = editor.coreInfo.pages;
    final textBox = addTextBox(
      editor,
      'Moving house',
      const Rect.fromLTWH(100, 100, 300, 40),
    );
    // Something that stays on page 1, so the note has an (empty) page 2.
    addTextBox(editor, 'Staying', const Rect.fromLTWH(100, 400, 300, 40));
    editor.createPage(0);
    await tester.pumpAndSettle();

    await activate(tester, find.byType(CanvasTextBox).first);
    expect(CanvasImage.activeItem, same(textBox));
    // (Keys are tested in the first test: the key-binding package only
    // listens to the keyboard in the first test of a file.)
    await tester.runAsync(editor.cut);
    await tester.pump();
    expect(pages[0].textBoxes, isNot(contains(textBox)), reason: 'Ctrl+X');

    // Touch page 2, then paste: the box goes where the touch was.
    // (In this small test window, page 2 is behind the toolbar, so this
    // reports the touch directly instead of tapping.)
    expect(pages.length, greaterThanOrEqualTo(2));
    editor.onPointerDownOnPage(1, const Offset(150, 60));
    await tester.runAsync(editor.paste);
    await tester.pump();

    expect(pages[1].textBoxes, hasLength(1));
    final pasted = pages[1].textBoxes.single;
    expect(pasted.pageIndex, 1);
    expect(pasted.rect.left, closeTo(150, 0.01));
    expect(pasted.rect.top, closeTo(60, 0.01));
    expect(pasted.quill.controller.document.toPlainText(), 'Moving house\n');

    // Undo removes the pasted box; another undo brings the cut one back.
    editor.undo();
    await tester.pump();
    expect(pages[1].textBoxes, isEmpty);
    editor.undo();
    await tester.pump();
    expect(pages[0].textBoxes, contains(textBox));

    await unmountEditor(tester, editor);
  });

  testGoldens('Editor: Ctrl+X a picture, paste where the page was tapped', (
    tester,
  ) async {
    final editor = await pumpEditor(tester);
    final pages = editor.coreInfo.pages;
    final imageBytes = await tester.runAsync(
      () => File('assets/icon/icon.png').readAsBytes(),
    );
    final image = PngEditorImage(
      id: editor.coreInfo.nextImageId++,
      extension: '.png',
      imageProvider: MemoryImage(imageBytes!),
      pageIndex: 0,
      pageSize: pages.first.size,
      onMoveImage: editor.onMoveImage,
      onDeleteImage: editor.onDeleteImage,
      onMiscChange: null,
      assetCache: editor.coreInfo.assetCache,
      dstRect: const Rect.fromLTWH(100, 100, 200, 200),
      newImage: false,
    );
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      pages.first.images.add(image);
      editor.currentTool = Select.currentSelect;
    });
    await tester.pumpAndSettle();

    await activate(tester, find.byType(CanvasImage));
    expect(CanvasImage.activeItem, same(image));
    await tester.runAsync(editor.cut);
    await tester.pump();
    expect(pages[0].images, isEmpty);

    // Tap elsewhere on page 1 and paste there.
    await tester.tapAt(
      pages[0].renderBox!.localToGlobal(const Offset(500, 300)),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(editor.paste);
    await tester.pump();

    expect(pages[0].images, hasLength(1));
    final pasted = pages[0].images.single;
    expect(pasted.dstRect.left, closeTo(500, 0.01));
    expect(pasted.dstRect.top, closeTo(300, 0.01));
    expect(pasted.dstRect.size, const Size(200, 200));
    expect(pasted.id, isNot(image.id), reason: 'a pasted copy gets a new id');

    await unmountEditor(tester, editor);
  });

  testGoldens('Editor: cut in one note, paste into another', (tester) async {
    ItemClipboard.clear();
    final imageBytes = await tester.runAsync(
      () => File('assets/icon/icon.png').readAsBytes(),
    );

    // Note 1: a text box and a picture, both selected with the lasso.
    var editor = await pumpEditor(tester);
    final textBox = addTextBox(
      editor,
      'Moving notes',
      const Rect.fromLTWH(100, 100, 300, 40),
    );
    final image = PngEditorImage(
      id: editor.coreInfo.nextImageId++,
      extension: '.png',
      imageProvider: MemoryImage(imageBytes!),
      pageIndex: 0,
      pageSize: editor.coreInfo.pages.first.size,
      onMoveImage: editor.onMoveImage,
      onDeleteImage: editor.onDeleteImage,
      onMiscChange: null,
      assetCache: editor.coreInfo.assetCache,
      dstRect: const Rect.fromLTWH(100, 200, 200, 200),
      newImage: false,
    );
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      editor.coreInfo.pages.first.images.add(image);
      Select.currentSelect
        ..doneSelecting = true
        ..selectResult = SelectResult(
          pageIndex: 0,
          strokes: const [],
          images: [image],
          textBoxes: [textBox],
          path: Path(),
          pageIndexStart: null,
        );
    });
    // A new note starts with its title being typed; using the page
    // (here the lasso) ends that.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.runAsync(editor.cut);
    await tester.pump();
    expect(editor.coreInfo.pages.first.textBoxes, isEmpty);
    expect(editor.coreInfo.pages.first.images, isEmpty);
    await unmountEditor(tester, editor);

    // Note 2, a new one: Ctrl+V pastes both, with the picture's bytes.
    editor = await pumpEditor(tester);
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.currentTool = Select.currentSelect);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.runAsync(editor.paste);
    await tester.pump();
    final page = editor.coreInfo.pages.first;
    expect(page.textBoxes, hasLength(1));
    expect(
      page.textBoxes.single.quill.controller.document.toPlainText(),
      'Moving notes\n',
    );
    expect(page.images, hasLength(1));
    final pasted = page.images.single;
    expect(pasted.dstRect.size, const Size(200, 200));
    expect(pasted.onDeleteImage, isNotNull);
    // It saves with note 2, with the picture's bytes.
    final assets = OrderedAssetCache();
    page.toJson(assets);
    expect(assets.length, 1);
    expect(await tester.runAsync(() => assets.getBytes(0)), imageBytes);
    await unmountEditor(tester, editor);
    ItemClipboard.clear();
  });

  testGoldens('A pasted picture near the page edge is kept on the page', (
    tester,
  ) async {
    final imageBytes = await tester.runAsync(
      () => File('assets/icon/icon.png').readAsBytes(),
    );
    const pageSize = Size(1000, 1400);
    final image = PngEditorImage(
      id: 0,
      extension: '.png',
      imageProvider: MemoryImage(imageBytes!),
      pageIndex: 0,
      pageSize: pageSize,
      onMoveImage: null,
      onDeleteImage: null,
      onMiscChange: null,
      assetCache: AssetCache(),
      // Pasted near the bottom right corner; it gets its size on loading.
      dstRect: const Rect.fromLTWH(900, 1300, 0, 0),
    );
    await tester.runAsync(image.firstLoad);

    final rect = image.dstRect;
    expect(rect.isEmpty, isFalse);
    expect(rect.right, lessThanOrEqualTo(pageSize.width + 0.01));
    expect(rect.bottom, lessThanOrEqualTo(pageSize.height + 0.01));
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.top, greaterThanOrEqualTo(0));
  });
}
