import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_quill/flutter_quill.dart'
    show FlutterQuillLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_image.dart';
import 'package:saber/components/canvas/canvas_text_box.dart';
import 'package:saber/components/canvas/image/editor_image.dart';
import 'package:saber/components/toolbar/editor_page_manager.dart';
import 'package:saber/components/toolbar/selection_bar.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/editor/page_clipboard.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockPrinting();
    setupMockFlutterSecureStorage();
    FlavorConfig.setup();
  });

  tearDown(() => PageClipboard.clipped.value = null);

  Uint8List picture(int width) =>
      img.encodePng(img.Image(width: width, height: 10));

  group('PageClipboard', () {
    late Directory documents;
    setUp(() async {
      documents = await Directory.systemTemp.createTemp('saber_page_clip');
      await FileManager.init(
        documentsDirectory: documents.path,
        shouldWatchRootDirectory: false,
      );
    });
    tearDown(() => documents.delete(recursive: true));

    /// Saves a note with a picture, a stroke-free text box and a size,
    /// and loads it back so its picture is read from its file.
    Future<EditorCoreInfo> savedNote(String path) async {
      final note = await EditorCoreInfo.loadFromFilePath(path);
      final page = EditorPage(size: const Size(500, 700));
      page.images.add(
        PngEditorImage(
          id: note.nextImageId++,
          assetCache: note.assetCache,
          extension: '.png',
          imageProvider: MemoryImage(picture(33)),
          pageIndex: 0,
          pageSize: page.size,
          onMoveImage: null,
          onDeleteImage: null,
          onMiscChange: null,
          naturalSize: const Size(33, 10),
          dstRect: const Rect.fromLTWH(10, 20, 33, 10),
        ),
      );
      page.textBoxes.add(
        EditorTextBox(pageIndex: 0, rect: const Rect.fromLTWH(0, 0, 200, 40))
          ..quill.controller.document.insert(0, 'Moved'),
      );
      note.pages.add(page);
      final (bson, assets) = note.saveToBinary(currentPageIndex: 0);
      await FileManager.writeNoteAssets('$path${Editor.extension}', assets);
      await FileManager.writeFile(
        '$path${Editor.extension}',
        bson,
        awaitWrite: true,
      );
      return EditorCoreInfo.loadFromFilePath(path);
    }

    testWidgets('a page moves to another notebook with its picture', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final from = await savedNote('/From');
        await PageClipboard.cut(from.pages.first);
        // The notebook it came from saves without it.
        File('${documents.path}/From${Editor.extension}.0').deleteSync();

        final into = await EditorCoreInfo.loadFromFilePath('/Into');
        final page = PageClipboard.paste(into)!;
        into.pages.add(page);
        expect(page.size, const Size(500, 700));
        expect(
          page.textBoxes.single.quill.controller.document.toPlainText(),
          'Moved\n',
        );

        final (_, assets) = into.saveToBinary(currentPageIndex: 0);
        expect(await assets.getBytes(0), picture(33));
        expect(page.images.single.dstRect, const Rect.fromLTWH(10, 20, 33, 10));

        // The clipboard keeps it, for pasting again.
        expect(PageClipboard.paste(into), isNotNull);
      });
    });
  });

  Future<EditorState> pumpEditor(WidgetTester tester) async {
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
    final editor = tester.state<EditorState>(find.byType(Editor));
    addTearDown(editor.cancelAutosaveAndMarkSaved);
    return editor;
  }

  testGoldens('the paste button cuts while a text box is selected', (
    tester,
  ) async {
    final editor = await pumpEditor(tester);
    final textBox = EditorTextBox(
      pageIndex: 0,
      rect: const Rect.fromLTWH(100, 100, 300, 40),
    )..quill.controller.document.insert(0, 'Cut me');
    editor.listenToTextBox(textBox);
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      editor.coreInfo.pages.first.textBoxes.add(textBox);
      editor.currentTool = Select.currentSelect;
    });
    await tester.pumpAndSettle();

    final cutButton = find.byTooltip(t.editor.selectionBar.cut);
    final pasteButton = find.byTooltip(t.editor.toolbar.pastePhoto);
    expect(pasteButton, findsOneWidget);
    expect(cutButton, findsNothing);

    await tester.tapAt(tester.getCenter(find.byType(CanvasTextBox)));
    await tester.pump(const Duration(milliseconds: 500));
    expect(CanvasImage.activeItem, same(textBox));
    expect(pasteButton, findsNothing);
    // The toolbar's, and the lasso bar's (select mode).
    expect(cutButton, findsWidgets);

    await tester.tap(cutButton.first);
    await tester.runAsync(() => Future.delayed(Duration.zero));
    await tester.pump();
    expect(editor.coreInfo.pages.first.textBoxes, isEmpty);
    expect(pasteButton, findsOneWidget, reason: 'nothing is selected now');
  });

  testWidgets('the lasso bar has Cut', (tester) async {
    var cuts = 0;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: SelectionBar(
              duplicateSelection: () {},
              cutSelection: () => cuts++,
              deleteSelection: () {},
              convertSelectionToText: null,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip(t.editor.selectionBar.cut));
    expect(cuts, 1);
  });

  testGoldens('pages can be cut and pasted, in any notebook', (tester) async {
    final editor = await pumpEditor(tester);
    final pages = editor.coreInfo.pages;
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      pages.first.textBoxes.add(
        EditorTextBox(pageIndex: 0, rect: const Rect.fromLTWH(0, 0, 200, 40))
          ..quill.controller.document.insert(0, 'First'),
      );
      pages.add(EditorPage(width: 600, height: 400));
      pages.add(EditorPage());
    });
    await tester.pump();
    expect(PageClipboard.hasPage, isFalse);

    await tester.runAsync(() => editor.cutPage(0));
    await tester.pump();
    expect(PageClipboard.hasPage, isTrue);
    expect(pages.first.size, const Size(600, 400));

    editor.pastePageAfter(0);
    await tester.pump();
    expect(
      pages[1].textBoxes.single.quill.controller.document.toPlainText(),
      'First\n',
    );
    expect(pages[1].textBoxes.single.pageIndex, 1);

    editor.undo();
    await tester.pump();
    expect(pages[1].textBoxes, isEmpty);
  });

  testWidgets('the page list pastes only once a page is cut', (tester) async {
    final coreInfo = EditorCoreInfo(filePath: '/x')
      ..pages.addAll([EditorPage(), EditorPage()]);
    final cut = <int>[], pasted = <int>[];
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: EditorPageManager(
              coreInfo: coreInfo,
              currentPageIndex: 0,
              redrawAndSave: () {},
              insertPageAfter: (_) {},
              duplicatePage: (_) {},
              cutPage: (i) async {
                cut.add(i);
                PageClipboard.clipped.value = const ClippedPage({}, []);
              },
              pastePageAfter: pasted.add,
              clearPage: (_) {},
              deletePage: (_) {},
              transformationController: TransformationController(),
            ),
          ),
        ),
      ),
    );
    final pasteButtons = find.byTooltip(t.editor.menu.pastePage);
    IconButton firstPaste() => tester.widget<IconButton>(
      find
          .ancestor(of: pasteButtons.first, matching: find.byType(IconButton))
          .first,
    );
    expect(firstPaste().onPressed, isNull);

    await tester.tap(find.byTooltip(t.editor.menu.cutPage).first);
    await tester.pump();
    expect(cut, [0]);
    expect(firstPaste().onPressed, isNotNull);
    await tester.tap(pasteButtons.first);
    expect(pasted, [0]);
  });
}
