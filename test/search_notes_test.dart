import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/search_highlight.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/ocr/page_ocr.dart';
import 'package:saber/data/routes.dart';
import 'package:saber/data/search/note_search.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';
import 'package:saber/pages/home/search_notes.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  late Directory documents;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
  });

  setUp(() async {
    documents = await Directory.systemTemp.createTemp('saber_search_test');
    await FileManager.init(
      documentsDirectory: documents.path,
      shouldWatchRootDirectory: false,
    );
    NoteSearch.clearCache();
  });

  tearDown(() async {
    NoteSearch.clearCache();
    await documents.delete(recursive: true);
  });

  /// Saves a note with [textBoxes] (page → text) and [ocr] (page → line).
  Future<void> saveNote(
    String path, {
    Map<int, String> textBoxes = const {},
    Map<int, String> ocr = const {},
  }) async {
    final info = EditorCoreInfo(filePath: path);
    final pageCount = [
      ...textBoxes.keys,
      ...ocr.keys,
      0,
    ].reduce((a, b) => a > b ? a : b);
    for (var i = 0; i <= pageCount; i++) {
      info.pages.add(
        EditorPage(
          textBoxes: [
            if (textBoxes[i] case final text?)
              EditorTextBox(
                pageIndex: i,
                rect: const Rect.fromLTWH(100, 100, 300, 40),
              )..quill.controller.document.insert(0, text),
          ],
          ocr: ocr[i] == null
              ? null
              : PageOcr(
                  signature: 'test',
                  engine: 'test',
                  lines: [
                    OcrLine(ocr[i]!, const Rect.fromLTWH(100, 500, 300, 40)),
                  ],
                ),
        ),
      );
    }
    final (bson, _) = info.saveToBinary(currentPageIndex: 0);
    await FileManager.writeFile(
      path + Editor.extension,
      bson,
      awaitWrite: true,
      alsoUpload: false,
    );
    info.dispose();
  }

  Future<List<NoteText>> loadAll() async => (await NoteSearch.loadAll().last);

  test('finds text in text boxes, OCR text and names of all notes', () async {
    await saveNote(
      '/Groceries',
      textBoxes: {0: 'Buy apples\nand pears'},
      ocr: {1: 'Apple pie recipe'},
    );
    await saveNote('/Work/Plans', textBoxes: {0: 'Nothing to see'});
    await saveNote('/Work/Apple orchard');

    final notes = await loadAll();
    expect(notes.map((n) => n.filePath).toSet(), {
      '/Groceries',
      '/Work/Plans',
      '/Work/Apple orchard',
    });

    final results = NoteSearch.search(notes, 'APPLE');
    // A match in the name comes first.
    expect(results.map((r) => r.note.filePath).toList(), [
      '/Work/Apple orchard',
      '/Groceries',
    ]);
    expect(results.first.nameMatch, (0, 5));
    final hits = results[1].hits;
    expect(
      [for (final h in hits) (h.pageIndex, h.text, h.start)],
      [(0, 'Buy apples', 4), (1, 'Apple pie recipe', 0)],
    );

    expect(
      NoteSearch.search(notes, 'plans').single.note.filePath,
      '/Work/Plans',
    );
    expect(NoteSearch.search(notes, 'banana'), isEmpty);
    expect(NoteSearch.search(notes, '  '), isEmpty);
  });

  test('reads a note again only when it has changed', () async {
    await saveNote('/A', textBoxes: {0: 'first'});
    await saveNote('/B', textBoxes: {0: 'other'});
    final before = await loadAll();
    final again = await loadAll();
    for (var i = 0; i < before.length; i++) {
      expect(identical(before[i], again[i]), isTrue);
    }

    await Future<void>.delayed(const Duration(milliseconds: 20));
    await saveNote('/A', textBoxes: {0: 'second'});
    // Make sure the modified time changes even on coarse file systems.
    FileManager.getFile('/A${Editor.extension}')
        .setLastModifiedSync(DateTime.now().add(const Duration(minutes: 1)));
    final after = await loadAll();
    expect(NoteSearch.search(after, 'second').single.note.filePath, '/A');
    expect(NoteSearch.search(after, 'first'), isEmpty);

    await FileManager.deleteFile('/B${Editor.extension}', alsoUpload: false);
    expect((await loadAll()).map((n) => n.filePath), ['/A']);
  });

  testGoldens('the search page lists matches and opens the note there', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await saveNote(
        '/Groceries',
        textBoxes: {0: 'Buy apples'},
        ocr: {2: 'Apple pie recipe'},
      );
    });

    final opened = <Uri>[];
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const SearchNotesPage()),
        GoRoute(
          path: RoutePaths.edit,
          builder: (_, state) {
            opened.add(state.uri);
            return const Text('editor');
          },
        ),
      ],
    );
    await tester.pumpWidget(
      TranslationProvider(child: MaterialApp.router(routerConfig: router)),
    );
    for (
      var i = 0;
      i < 20 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(find.byType(LinearProgressIndicator), findsNothing);

    await tester.enterText(find.byType(TextField), 'apple');
    await tester.pump();
    expect(find.text('Groceries'), findsOneWidget);
    expect(find.text(t.home.searchNotes.page(number: 1)), findsOneWidget);
    expect(find.text(t.home.searchNotes.page(number: 3)), findsOneWidget);

    await tester.tap(find.text(t.home.searchNotes.page(number: 3)));
    await tester.pumpAndSettle();
    expect(opened.single.queryParameters, {
      'path': '/Groceries',
      'search': 'apple',
      'page': '2',
    });

    await tester.pumpWidget(const SizedBox());
  });

  testGoldens('a note opened from search shows the match', (tester) async {
    await tester.runAsync(() async {
      await saveNote(
        '/Groceries',
        textBoxes: {0: 'Buy apples'},
        ocr: {2: 'Apple pie recipe'},
      );
    });

    await tester.pumpWidget(
      TranslationProvider(
        child: ScreenshotApp(
          device: GoldenScreenshotDevices.androidPhone.device,
          home: Editor(
            path: '/Groceries',
            initialSearch: 'apple',
            initialSearchPage: 2,
          ),
        ),
      ),
    );
    final editor = tester.state<EditorState>(find.byType(Editor));
    for (var i = 0; i < 20 && PageSearchHighlight.match.value == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pump();
    expect(PageSearchHighlight.match.value?.pageIndex, 2);
    expect(find.text('2 of 2'), findsOneWidget);
    // The search field shows the search, but doesn't open the keyboard.
    final field = tester.widget<TextField>(
      find.widgetWithText(TextField, 'apple'),
    );
    expect(field.focusNode?.hasFocus, isFalse);

    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
