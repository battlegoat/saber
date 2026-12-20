import 'dart:io';

import 'package:bson/bson.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/home/note_versions_button.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/nextcloud/saber_syncer.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/sync/google_drive_store.dart';
import 'package:saber/data/sync/note_versions.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';
import 'package:saber/pages/home/note_versions.dart';

import 'google_drive_sync_test.dart' show FakeDrive;
import 'utils/test_mock_channel_handlers.dart';

void main() {
  late Directory documents;
  late FakeDrive fake;
  late Uint8List red, blue;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockPrinting();
    setupMockFlutterSecureStorage();
    // Leaving the editor leaves fullscreen.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          (_) async => null,
        );
    FlavorConfig.setup();
    // Any two different pictures.
    red = await File('assets/icon/icon.png').readAsBytes();
    blue = Uint8List.fromList([...red, 0]);
  });

  Future<void> useStore({required bool encrypted}) async {
    fake = FakeDrive();
    final store = GoogleDriveStore(fake.api(), encrypted: encrypted);
    SaberSyncInterface.storeOverride = store;
    if (encrypted) {
      stows.encPassword.value = 'correct horse';
      await store.loadEncryptionKey();
    }
  }

  setUp(() async {
    documents = await Directory.systemTemp.createTemp('saber_versions_test');
    await FileManager.init(
      documentsDirectory: documents.path,
      shouldWatchRootDirectory: false,
    );
    FileManager.previousVersionsDirectory = '${documents.path}-previous';
    SaberSyncInterface.clearCaches();
    stows.recentFiles.value = [];
  });
  tearDown(() async {
    await NoteVersions.deleteDownloads();
    SaberSyncInterface.storeOverride = null;
    SaberSyncInterface.clearCaches();
    stows.encPassword.value = '';
    stows.key.value = '';
    stows.iv.value = '';
    await documents.delete(recursive: true);
  });

  /// A note with this many pictures, whose line height tells it apart.
  Uint8List note(int lineHeight, {int pictures = 0}) => BsonCodec.serialize({
    'v': 19,
    'l': lineHeight,
    'z': [
      {
        'w': 1000.0,
        'h': 1400.0,
        'i': [
          for (var i = 0; i < pictures; i++)
            {
              'id': i, 'a': i, 'e': '.png', 'i': 0, 'v': true, 'f': 1, //
              'x': 100.0, 'y': 300.0 * i, 'w': 200.0, 'h': 200.0,
            },
        ],
      },
    ],
  }).byteList;

  /// Saves the file here, and syncs it at [time].
  Future<void> sync(String path, List<int> bytes, DateTime time) async {
    final file = FileManager.getFile(path);
    if (bytes.isEmpty) {
      if (file.existsSync()) await file.delete();
    } else {
      await file.create(recursive: true);
      await file.writeAsBytes(bytes);
    }
    fake.clock = time;
    const interface = SaberSyncInterface();
    final syncFile = await interface.getSyncFileFromLocalFile(file);
    await interface.uploadRemoteFile(
      syncFile,
      await interface.readLocalFile(syncFile),
    );
  }

  final start = DateTime(2026, 12, 17, 9, 30);
  DateTime at(int minutes, [int seconds = 0]) =>
      start.add(Duration(minutes: minutes, seconds: seconds));

  /// Version 1 has a red and a blue picture. In version 2 the red one was
  /// deleted, so the blue one took its number. Version 3 only has writing.
  Future<void> syncThreeVersions() async {
    await sync('/Work/Plans.sbn2', note(41, pictures: 2), at(0));
    // Pictures may finish uploading after the note, or before it.
    await sync('/Work/Plans.sbn2.0', red, at(0, 5));
    await sync('/Work/Plans.sbn2.1', blue, at(0, 9));
    await sync('/Work/Plans.sbn2.0', blue, at(9, 57));
    await sync('/Work/Plans.sbn2', note(42, pictures: 1), at(10));
    await sync('/Work/Plans.sbn2.1', [], at(10, 3));
    await sync('/Work/Plans.sbn2', note(43, pictures: 1), at(20));
  }

  Future<Uint8List> read(String path) =>
      FileManager.getFile(path).readAsBytes();

  for (final encrypted in [false, true]) {
    test('opens each version with its own pictures, '
        '${encrypted ? '' : 'not '}encrypted', () async {
      await useStore(encrypted: encrypted);
      await syncThreeVersions();

      final versions = await NoteVersions.of('/Work/Plans');
      final [third, second, first] = versions.newestFirst;
      expect(first.time.isAtSameMomentAs(at(0)), isTrue);
      expect(third.time.isAtSameMomentAs(at(20)), isTrue);

      var opened = await versions.open(first);
      expect(await read('${opened.path}.sbn2'), note(41, pictures: 2));
      expect(await read('${opened.path}.sbn2.0'), red);
      expect(await read('${opened.path}.sbn2.1'), blue);
      expect(opened.missingAssets, 0);
      final firstFile = FileManager.getFile('${opened.path}.sbn2');

      opened = await versions.open(second);
      expect(firstFile.existsSync(), isFalse, reason: 'cleared');
      expect(await read('${opened.path}.sbn2'), note(42, pictures: 1));
      expect(await read('${opened.path}.sbn2.0'), blue);
      expect(
        FileManager.getFile('${opened.path}.sbn2.1').existsSync(),
        isFalse,
      );

      opened = await versions.open(third);
      expect(await read('${opened.path}.sbn2.0'), blue);

      // None of that is in the notes folder, or changed the note.
      expect((await FileManager.getAllFiles()), ['/Work/Plans']);
      expect(await read('/Work/Plans.sbn2'), note(43, pictures: 1));
    });
  }

  test('restores a version as a new note', () async {
    await useStore(encrypted: false);
    await syncThreeVersions();
    final versions = await NoteVersions.of('/Work/Plans');
    final opened = await versions.open(versions.newestFirst.last);

    expect(await opened.restoreAsCopy(), '/Work/Plans (Dec 17)');
    expect(await read('/Work/Plans (Dec 17).sbn2'), note(41, pictures: 2));
    expect(await read('/Work/Plans (Dec 17).sbn2.0'), red);
    expect(await read('/Work/Plans (Dec 17).sbn2.1'), blue);
    expect(await read('/Work/Plans.sbn2'), note(43, pictures: 1));

    expect(await opened.restoreAsCopy(), '/Work/Plans (Dec 17) (2)');
  });

  test('a note that was never synced has no versions', () async {
    await useStore(encrypted: false);
    expect((await NoteVersions.of('/New')).newestFirst, isEmpty);
  });

  group('matchRevision', () {
    DriveRevision revision(DateTime time, {int size = 9, String? type}) =>
        DriveRevision(
          fileId: 'f',
          id: '$time',
          time: time,
          size: size,
          mimeType: type,
        );
    DriveRevision? match(
      List<DriveRevision> revisions,
      int index, {
      String extension = '.png',
    }) => NoteVersions.matchRevision(
      revisions,
      noteTimes: [at(0), at(10), at(20)],
      index: index,
      extension: extension,
    );

    test('skips where the picture was deleted', () {
      final picture = revision(at(0));
      final deleted = revision(at(10), size: 0);
      expect(match([picture, deleted], 2), picture);
      expect(match([deleted], 2), isNull);
    });

    test('a slow first upload still counts', () {
      final late = revision(at(8));
      expect(match([late], 0), late);
    });

    test('a PDF is not taken for a picture', () {
      final picture = revision(at(0), type: 'image/png');
      final pdf = revision(at(10), type: 'application/pdf');
      expect(match([picture, pdf], 2), picture);
      expect(match([picture, pdf], 2, extension: '.pdf'), pdf);
      expect(match([picture], 2, extension: '.pdf'), isNull);
    });
  });

  testWidgets('looking at a version and restoring it', (tester) async {
    await tester.runAsync(() async {
      await useStore(encrypted: false);
      await sync('/Plans.sbn2', note(41), at(0));
      await sync('/Plans.sbn2', note(42), at(10));
      await sync('/Plans.sbn2', note(43), at(60 * 24));
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    addTearDown(tester.view.reset);

    Future<void> settle() async {
      for (var i = 0; i < 25; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: NoteVersionsButton(
              notes: const ['/Plans'],
              unselectNotes: () {},
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(NoteVersionsButton));
    await settle();
    expect(find.byType(NoteVersionsPage), findsOneWidget);
    expect(find.text('Dec 18, 2026'), findsOneWidget);
    expect(find.text('Dec 17, 2026'), findsOneWidget);
    expect(find.byType(ListTile), findsNWidgets(3));
    expect(find.textContaining(t.home.versions.latest), findsOneWidget);

    await tester.tap(find.byType(ListTile).last);
    await settle();
    final editor = tester.state<EditorState>(find.byType(Editor));
    expect(editor.coreInfo.lineHeight, 41);
    expect(editor.coreInfo.readOnly, isTrue);
    expect(find.textContaining('Version from Dec 17, 2026'), findsOneWidget);
    expect(find.text(t.home.versions.readOnly), findsOneWidget);
    expect(find.text('Plans'), findsOneWidget);
    expect(find.byType(TextFormField), findsNothing, reason: 'no renaming');
    expect(tester.takeException(), isNull);

    await tester.tap(find.text(t.home.versions.restore));
    await settle();
    expect(find.byType(Editor), findsNothing);
    expect(find.byType(NoteVersionsPage), findsNothing);
    expect(
      find.text(t.home.versions.restored(name: 'Plans (Dec 17)')),
      findsOneWidget,
    );
    final files = (await tester.runAsync(FileManager.getAllFiles))!;
    expect(files.toSet(), {'/Plans', '/Plans (Dec 17)'});
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('the button needs Google Drive and one note', (tester) async {
    Future<void> show(List<String> notes) => tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: NoteVersionsButton(notes: notes, unselectNotes: () {}),
          ),
        ),
      ),
    );
    SaberSyncInterface.storeOverride = null;
    await show(const ['/A']);
    expect(find.byType(IconButton), findsNothing);

    await tester.runAsync(() => useStore(encrypted: false));
    await show(const ['/A', '/B']);
    expect(
      tester.widget<IconButton>(find.byType(IconButton)).onPressed,
      isNull,
    );
  });
}
