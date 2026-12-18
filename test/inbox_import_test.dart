import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:saber/components/canvas/image/editor_image.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/sync/google_drive_store.dart';
import 'package:saber/data/sync/inbox_importer.dart';
import 'package:saber/pages/editor/editor.dart';

import 'google_drive_sync_test.dart' show FakeDrive;
import 'utils/test_mock_channel_handlers.dart';

void main() {
  late Directory documents;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockFlutterSecureStorage();
    FlavorConfig.setup();
    EditorImage.shouldLoadOutImmediately = true;
  });

  setUp(() async {
    documents = await Directory.systemTemp.createTemp('saber_inbox_test');
    await FileManager.init(
      documentsDirectory: documents.path,
      shouldWatchRootDirectory: false,
    );
  });

  tearDown(() async {
    await documents.delete(recursive: true);
  });

  bool exists(String notePath) =>
      File('${documents.path}$notePath${Editor.extension}').existsSync();

  group('naming', () {
    test('uses the subject, which can name folders', () {
      expect(InboxImporter.targetPath('Plans', 'scan'), '/Plans');
      expect(InboxImporter.targetPath('Work / Plans', 'scan'), '/Work/Plans');
      expect(InboxImporter.targetPath('a: b?', 'scan'), '/a_ b_');
    });

    test('falls back to the file name', () {
      expect(InboxImporter.targetPath(null, 'scan'), '/scan');
      expect(InboxImporter.targetPath('  ', 'scan'), '/scan');
      expect(InboxImporter.targetPath(null, ''), '/Emailed note');
    });

    test('pictures shrink to fit the page, keeping their shape', () {
      const page = Size(1000, 1400);
      expect(
        InboxImporter.fitInside(const Size(100, 50), page),
        const Size(100, 50),
      );
      expect(
        InboxImporter.fitInside(const Size(2000, 1000), page),
        const Size(1000, 500),
      );
      expect(
        InboxImporter.fitInside(const Size(1000, 2800), page),
        const Size(500, 1400),
      );
    });
  });

  testWidgets('text becomes a text box', (tester) async {
    final path = await tester.runAsync(
      () => InboxImporter.importBytes(
        'Shopping.txt',
        utf8.encode('Milk\r\nEggs\r\n'),
        title: 'Lists/Shopping',
      ),
    );
    expect(path, '/Lists/Shopping');
    final note = (await tester.runAsync(
      () => EditorCoreInfo.loadFromFilePath(path!),
    ))!;
    expect(note.created, isNotNull);
    final text = note.pages.first.textBoxes.single.quill.controller.document
        .toPlainText();
    expect(text, 'Milk\nEggs\n');
  });

  testWidgets('a picture is centred on the first page', (tester) async {
    final png = img.encodePng(img.Image(width: 200, height: 100));
    final path = await tester.runAsync(
      () => InboxImporter.importBytes('photo.png', png),
    );
    expect(path, '/photo');
    final note = (await tester.runAsync(
      () => EditorCoreInfo.loadFromFilePath(path!),
    ))!;
    final page = note.pages.first;
    final image = page.images.single;
    expect(image.naturalSize, const Size(200, 100));
    expect(image.dstRect.size, const Size(200, 100));
    expect(image.dstRect.center, page.size.center(Offset.zero));
    expect(
      File('${documents.path}/photo${Editor.extension}.0').existsSync(),
      isTrue,
    );
  });

  testWidgets('a Saber note keeps its contents and takes the subject', (
    tester,
  ) async {
    final original = EditorCoreInfo(filePath: '/x')
      ..pages.add(EditorPage(width: 500, height: 700));
    final (bson, _) = original.saveToBinary(currentPageIndex: 0);
    final path = await tester.runAsync(
      () => InboxImporter.importBytes('x.sbn2', bson, title: 'From email'),
    );
    expect(path, '/From email');
    final note = (await tester.runAsync(
      () => EditorCoreInfo.loadFromFilePath(path!),
    ))!;
    expect(note.pages.first.size, const Size(500, 700));
  });

  testWidgets('a second note with the same name gets its own', (tester) async {
    for (var i = 0; i < 2; i++) {
      await tester.runAsync(
        () => InboxImporter.importBytes(
          'a.txt',
          utf8.encode('$i'),
          title: 'Note',
        ),
      );
    }
    expect(exists('/Note'), isTrue);
    expect(exists('/Note (2)'), isTrue);
  });

  testWidgets('a PDF gets a page for each of its pages', (tester) async {
    final path = await tester.runAsync(
      () => InboxImporter.importBytes('scan.pdf', _twoPagePdf()),
    );
    expect(path, '/scan');
    final note = (await tester.runAsync(
      () => EditorCoreInfo.loadFromFilePath(path!),
    ))!;
    final pdfPages = note.pages.where((page) => page.backgroundImage != null);
    expect(pdfPages, hasLength(2));
    // A landscape page stays landscape.
    expect(pdfPages.last.size.width, greaterThan(pdfPages.last.size.height));
    // Both pages share one copy of the PDF.
    expect(
      File('${documents.path}/scan${Editor.extension}.0').existsSync(),
      isTrue,
    );
    expect(
      File('${documents.path}/scan${Editor.extension}.1').existsSync(),
      isFalse,
    );
  });

  testWidgets('files of other kinds are left alone', (tester) async {
    final path = await tester.runAsync(
      () => InboxImporter.importBytes('a.docx', Uint8List(10)),
    );
    expect(path, isNull);
    expect(Directory(documents.path).listSync(recursive: true), isEmpty);
  });

  testWidgets('the Drive inbox is emptied of what was imported', (
    tester,
  ) async {
    final fake = FakeDrive();
    final store = GoogleDriveStore(fake.api(), encrypted: false);
    final inbox = fake.add(
      name: 'Saber Inbox',
      mimeType: GoogleDriveStore.folderMimeType,
    );
    final text = fake.add(
      name: 'Plans.txt',
      parent: inbox['id'] as String,
      content: utf8.encode('Ship it'),
      appProperties: {GoogleDriveStore.inboxKey: '1', 'title': 'Work/Plans'},
    );
    final unknown = fake.add(
      name: 'report.docx',
      parent: inbox['id'] as String,
      content: [1, 2, 3],
      appProperties: {GoogleDriveStore.inboxKey: '1'},
    );
    // A file Saber synced, not emailed.
    fake.add(name: 'other.txt', content: utf8.encode('not emailed'));

    final imported = await tester.runAsync(() => InboxImporter.run(store));

    expect(imported, 1);
    expect(exists('/Work/Plans'), isTrue);
    expect(exists('/other'), isFalse);
    expect(fake.files.containsKey(text['id']), isFalse);
    expect(fake.files.containsKey(unknown['id']), isTrue);
    // Emailed files are never synced as they are.
    expect(
      (await tester.runAsync(store.listFiles))!.map((f) => f.path),
      isNot(contains(endsWith('Plans.txt'))),
    );
  });
}

/// A PDF with a portrait page and a landscape page.
Uint8List _twoPagePdf() {
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 792 612] >>',
  ];
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    out.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return ascii.encode(out.toString());
}
