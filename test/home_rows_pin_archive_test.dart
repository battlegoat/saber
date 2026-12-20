import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/home/archive_note_button.dart';
import 'package:saber/components/home/export_note_button.dart';
import 'package:saber/components/home/home_layout_button.dart';
import 'package:saber/components/home/note_versions_button.dart';
import 'package:saber/components/home/pin_note_button.dart';
import 'package:saber/components/home/preview_card.dart';
import 'package:saber/components/home/rename_note_button.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/file_manager/note_archive.dart';
import 'package:saber/data/file_manager/pinned_notes.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/nextcloud/saber_syncer.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/search/note_search.dart';
import 'package:saber/data/sync/google_drive_store.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';
import 'package:saber/pages/home/recent_notes.dart';
import 'package:saber/pages/home/search_notes.dart';

import 'google_drive_sync_test.dart' show FakeDrive;
import 'utils/test_mock_channel_handlers.dart';

void main() {
  late Directory documents;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    FlavorConfig.setup();
  });

  setUp(() async {
    documents = await Directory.systemTemp.createTemp('saber_home_test');
    await FileManager.init(
      documentsDirectory: documents.path,
      shouldWatchRootDirectory: false,
    );
    stows.recentFiles.value = [];
    stows.pinnedNotes.value = [];
    stows.homeLayout.value = .rows;
    NoteSearch.clearCache();
  });
  tearDown(() async {
    stows.homeLayout.value = .masonryGrid;
    await documents.delete(recursive: true);
  });

  Future<void> saveNote(String path) async {
    final info = EditorCoreInfo(filePath: path)
      ..pages.add(EditorPage())
      ..created = DateTime(2026, 3, 4, 9, 30);
    final (bson, _) = info.saveToBinary(currentPageIndex: 0);
    await FileManager.writeFile(
      path + Editor.extension,
      bson,
      awaitWrite: true,
      alsoUpload: false,
      lastModified: DateTime(2026, 12, 17, 21, 1),
    );
  }

  bool exists(String path) =>
      FileManager.doesFileExist(path + Editor.extension);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> pumpRecent(WidgetTester tester) async {
    // A narrow phone, where the buttons and text have the least room.
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/home/recent',
      routes: [
        GoRoute(path: '/home/recent', builder: (_, _) => const RecentPage()),
      ],
    );
    await tester.pumpWidget(
      TranslationProvider(child: MaterialApp.router(routerConfig: router)),
    );
    await settle(tester);
  }

  List<String> shown(WidgetTester tester) {
    final cards = find.byType(PreviewCard).evaluate().toList()
      ..sort(
        (a, b) => tester
            .getTopLeft(find.byWidget(a.widget))
            .dy
            .compareTo(tester.getTopLeft(find.byWidget(b.widget)).dy),
      );
    return [for (final card in cards) (card.widget as PreviewCard).filePath];
  }

  testWidgets('rows show the name, dates and size beside the thumbnail', (
    tester,
  ) async {
    await tester.runAsync(() => saveNote('/Plans'));
    await pumpRecent(tester);
    final card = tester.getRect(find.byType(PreviewCard));
    expect(card.height, lessThan(110));
    expect(card.width, greaterThan(300));
    final name = tester.getRect(find.text('Plans'));
    expect(name.left, greaterThan(card.left + 60));
    final created = find.textContaining('Created Mar 4, 2026');
    expect(tester.getTopLeft(created).dy, greaterThanOrEqualTo(name.bottom));
    // The dates are on one line, and the size and pages on the next.
    final updated = find.textContaining('Updated Dec 17, 2026');
    final size = find.textContaining(RegExp(r'^Size \d+ B$'));
    final pages = find.text('1 page');
    expect(tester.getCenter(updated).dy, tester.getCenter(created).dy);
    expect(tester.getRect(updated).right, lessThan(card.right));
    expect(
      tester.getTopLeft(size).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(created).dy),
    );
    expect(tester.getCenter(pages).dy, tester.getCenter(size).dy);
    expect(
      tester.getTopLeft(pages).dx,
      greaterThan(tester.getTopRight(size).dx),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Rows can be chosen from the layout button', (tester) async {
    stows.homeLayout.value = .simpleGrid;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp.router(
          routerConfig: GoRouter(
            routes: [
              GoRoute(
                path: '/',
                builder: (_, _) => const Scaffold(body: HomeLayoutButton()),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byType(HomeLayoutButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.home.layout.rows));
    await tester.pumpAndSettle();
    expect(stows.homeLayout.value, HomeLayout.rows);
  });

  testWidgets('a pinned note goes to the top of Recent', (tester) async {
    await tester.runAsync(() async {
      for (final path in ['/Old', '/Middle', '/New']) {
        await saveNote(path);
      }
    });
    await pumpRecent(tester);
    expect(shown(tester), ['/New', '/Middle', '/Old']);

    await tester.longPress(find.text('Old'));
    await settle(tester);
    final buttons = [PinNoteButton, ArchiveNoteButton].map(find.byType);
    expect(
      tester.getCenter(buttons.first).dy,
      tester.getCenter(buttons.last).dy,
      reason: 'the buttons fit on one line',
    );
    await tester.tap(find.byType(PinNoteButton));
    await settle(tester);
    expect(shown(tester), ['/Old', '/New', '/Middle']);
    expect(find.byIcon(Icons.push_pin), findsOneWidget);
    expect(find.byType(PinNoteButton), findsNothing, reason: 'unselected');

    // Editing another note doesn't move it above the pin.
    await tester.runAsync(() => saveNote('/Middle'));
    await settle(tester);
    expect(shown(tester), ['/Old', '/Middle', '/New']);

    await tester.longPress(find.text('Old'));
    await settle(tester);
    await tester.tap(find.byType(PinNoteButton));
    await settle(tester);
    expect(shown(tester), ['/Middle', '/New', '/Old']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('all the buttons fit on a narrow phone', (tester) async {
    SaberSyncInterface.storeOverride = GoogleDriveStore(
      FakeDrive().api(),
      encrypted: false,
    );
    addTearDown(() => SaberSyncInterface.storeOverride = null);
    await tester.runAsync(() => saveNote('/Plans'));
    await pumpRecent(tester);
    await tester.longPress(find.text('Plans'));
    await settle(tester);

    final versions = tester.getRect(find.byType(NoteVersionsButton));
    final first = tester.getRect(find.byType(RenameNoteButton));
    final last = tester.getRect(find.byType(ExportNoteButton));
    expect(versions.center.dy, closeTo(first.center.dy, 1));
    expect(last.center.dy, closeTo(first.center.dy, 1));
    expect(first.left, greaterThanOrEqualTo(0));
    expect(last.right, lessThanOrEqualTo(360));
    expect(tester.takeException(), isNull);
  });

  test('a pin follows its note', () async {
    await saveNote('/A');
    PinnedNotes.pin(['/A']);
    await FileManager.moveFile(
      '/A${Editor.extension}',
      '/Folder/B${Editor.extension}',
    );
    expect(PinnedNotes.all, ['/Folder/B']);
    await saveNote('/Folder/B');
    expect(PinnedNotes.all, ['/Folder/B'], reason: 'saving keeps the pin');
    await FileManager.renameDirectory('/Folder', 'Other');
    expect(PinnedNotes.all, ['/Other/B']);
    await FileManager.deleteFile('/Other/B${Editor.extension}');
    expect(PinnedNotes.all, isEmpty);
  });

  testWidgets('archiving moves the note out of Recent', (tester) async {
    await tester.runAsync(() async {
      await saveNote('/Work/Plans');
      await saveNote('/Stay');
      // Its name is already taken in the archive.
      await saveNote('/Archive/Plans');
    });
    PinnedNotes.pin(['/Work/Plans']);
    await pumpRecent(tester);
    expect(shown(tester), ['/Work/Plans', '/Stay']);

    await tester.longPress(find.text('Plans'));
    await settle(tester);
    await tester.tap(find.byType(ArchiveNoteButton));
    await settle(tester);
    expect(shown(tester), ['/Stay']);
    expect(exists('/Work/Plans'), isFalse);
    expect(exists('/Archive/Plans'), isTrue);
    expect(exists('/Archive/Plans (2)'), isTrue);
    expect(PinnedNotes.all, isEmpty);
    expect(find.text(t.home.archiveNote.archived), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('archive paths', () {
    expect(NoteArchive.contains('/Archive/Plans'), isTrue);
    expect(NoteArchive.contains('/archive/Sub/Plans'), isTrue);
    expect(NoteArchive.contains('/Archived'), isFalse);
    expect(NoteArchive.contains('/Work/Archive/Plans'), isFalse);
  });

  testWidgets('search leaves out the archive unless asked', (tester) async {
    await tester.runAsync(() async {
      await saveNote('/Apple tart');
      await saveNote('/Archive/Apple pie');
    });
    await tester.pumpWidget(
      TranslationProvider(child: const MaterialApp(home: SearchNotesPage())),
    );
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'apple');
    await tester.pump();
    Finder note(String name) => find.text(name, findRichText: true);
    expect(note('Apple tart'), findsOneWidget);
    expect(note('Apple pie'), findsNothing);

    await tester.tap(find.byType(Checkbox));
    await settle(tester);
    expect(note('Apple tart'), findsOneWidget);
    expect(note('Apple pie'), findsOneWidget);

    await tester.tap(find.byType(Checkbox));
    await settle(tester);
    expect(note('Apple pie'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
