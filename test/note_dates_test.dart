import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/home/preview_card.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/file_manager/note_dates.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  late Directory documents;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    FlavorConfig.setup();
  });

  setUp(() async {
    documents = await Directory.systemTemp.createTemp('saber_dates_test');
    await FileManager.init(
      documentsDirectory: documents.path,
      shouldWatchRootDirectory: false,
    );
  });

  tearDown(() => documents.delete(recursive: true));

  final created = DateTime(2026, 3, 4, 9, 30);
  final updated = DateTime(2026, 12, 17, 21, 1);

  EditorPage pageWithText() {
    final textBox = EditorTextBox(
      pageIndex: 0,
      rect: const Rect.fromLTWH(10, 10, 200, 40),
    )..quill.controller.document.insert(0, 'Hello');
    return EditorPage(textBoxes: [textBox]);
  }

  Future<void> saveNote(
    String path, {
    DateTime? createdAt,
    List<EditorPage>? pages,
  }) async {
    final info = EditorCoreInfo(filePath: path)
      ..pages.addAll(pages ?? [EditorPage()])
      ..created = createdAt;
    final (bson, _) = info.saveToBinary(currentPageIndex: 0);
    final file = FileManager.getFile(path + Editor.extension);
    await file.create(recursive: true);
    await file.writeAsBytes(bson);
    await file.setLastModified(updated);
  }

  test('a note keeps when it was made', () async {
    await saveNote('/Plans', createdAt: created);
    final dates = await NoteDates.of('/Plans');
    expect(dates.created, created);
    expect(dates.updated, updated);
  });

  test('the size counts the note, its pictures and its thumbnail', () async {
    await saveNote('/Plans', createdAt: created);
    final noteBytes = FileManager.getFile('/Plans${Editor.extension}')
        .lengthSync();
    await FileManager.getFile('/Plans${Editor.extension}.0')
        .writeAsBytes(List.filled(1000, 1));
    await FileManager.getFile('/Plans${Editor.extension}.p')
        .writeAsBytes(List.filled(500, 1));
    // Another note whose name starts the same isn't counted.
    await FileManager.getFile('/Plans 2${Editor.extension}')
        .writeAsBytes(List.filled(700, 1));
    expect(NoteDates.sizeOf('/Plans'), noteBytes + 1500);
    expect((await NoteDates.of('/Plans')).size, noteBytes + 1500);
  });

  test('counts the pages up to the last one used', () async {
    await saveNote('/Empty');
    expect((await NoteDates.of('/Empty')).pages, 1);

    // The blank page in the middle counts, but not the one at the end.
    final pages = [pageWithText(), EditorPage(), pageWithText(), EditorPage()];
    await saveNote('/Three', pages: pages);
    expect((await NoteDates.of('/Three')).pages, 3);
    expect((await NoteDates.of('/Three')).pages, 3, reason: 'kept');
  });

  test('counts the pages of older notes', () {
    expect(
      EditorCoreInfo.countPages({
        'z': [
          [1000.0, 1400.0],
          [1000.0, 1400.0],
          [1000.0, 1400.0],
        ],
        's': [
          {'i': 0},
          {'i': 1},
        ],
      }),
      2,
    );
    Map<String, dynamic> page(String text) => {
      'q': [
        {'insert': text},
      ],
    };
    expect(
      EditorCoreInfo.countPages({
        'z': [page('a\n'), page('b\n'), page('\n')],
      }),
      2,
    );
    expect(EditorCoreInfo.countPages({}), 1);
  });

  test('sizes read like 3.4 MB', () {
    expect(NoteDates.formatSize(900), '900 B');
    expect(NoteDates.formatSize(1536), '1.5 KB');
    expect(NoteDates.formatSize(250 * 1024), '250 KB');
    expect(NoteDates.formatSize((3.4 * 1024 * 1024).round()), '3.4 MB');
  });

  test('older notes use the file\'s own date', () async {
    await saveNote('/Old');
    final dates = await NoteDates.of('/Old');
    expect(dates.created, isNotNull);
    expect(dates.updated, updated);
  });

  testGoldens('long pressing a note shows its dates', (tester) async {
    await tester.runAsync(() => saveNote('/Plans', createdAt: created));
    final selected = <String>[];
    await tester.pumpWidget(
      TranslationProvider(
        child: ScreenshotApp(
          device: GoldenScreenshotDevices.androidPhone.device,
          home: Scaffold(
            body: SizedBox(
              width: 300,
              height: 400,
              child: PreviewCard(
                filePath: '/Plans',
                toggleSelection: (path, on) =>
                    on ? selected.add(path) : selected.remove(path),
                selected: false,
                isAnythingSelected: false,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(NoteDatesInfo), findsNothing);

    await tester.longPress(find.byType(PreviewCard));
    // Reading the note's dates is real file access.
    for (
      var i = 0;
      i < 20 && find.textContaining('Created').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(selected, ['/Plans'], reason: 'still selects the note');
    expect(find.textContaining('Created Mar 4, 2026'), findsOneWidget);
    expect(find.textContaining('Updated Dec 17, 2026'), findsOneWidget);
    final size = find.textContaining(RegExp(r'^Size \d+ B$'));
    expect(size, findsOneWidget);
    expect(
      tester.getTopLeft(find.text('1 page')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(size).dy),
    );

    // Long pressing again unselects it and hides the dates.
    await tester.longPress(find.byType(PreviewCard));
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    expect(find.byType(NoteDatesInfo), findsNothing);
  });
}
