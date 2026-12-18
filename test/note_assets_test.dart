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
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

/// Saving a note's pictures: each must stay in its own file, however they
/// are renumbered, and unchanged ones aren't written again.
void main() {
  late Directory documents;
  const notePath = '/Pictures';
  const filePath = '$notePath${Editor.extension}';

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockFlutterSecureStorage();
    FlavorConfig.setup();
  });

  setUp(() async {
    documents = await Directory.systemTemp.createTemp('saber_assets_test');
    await FileManager.init(
      documentsDirectory: documents.path,
      shouldWatchRootDirectory: false,
    );
  });

  tearDown(() async {
    await documents.delete(recursive: true);
  });

  /// A picture that can be told apart from the others by its [width].
  Uint8List picture(int width) =>
      img.encodePng(img.Image(width: width, height: 10));

  File asset(int i) => File('${documents.path}$filePath.$i');

  Future<void> save(EditorCoreInfo note) async {
    final (bson, assets) = note.saveToBinary(currentPageIndex: 0);
    await FileManager.writeNoteAssets(filePath, assets);
    await FileManager.writeFile(filePath, bson, awaitWrite: true);
  }

  /// Saves a note with pictures of these [widths], in order, and loads it
  /// back, so its pictures are read from their files.
  Future<EditorCoreInfo> savedNote(List<int> widths) async {
    final note = await EditorCoreInfo.loadFromFilePath(notePath);
    final page = EditorPage(size: const Size(1000, 1400));
    for (final width in widths) {
      page.images.add(
        PngEditorImage(
          id: note.nextImageId++,
          assetCache: note.assetCache,
          extension: '.png',
          imageProvider: MemoryImage(picture(width)),
          pageIndex: 0,
          pageSize: page.size,
          onMoveImage: null,
          onDeleteImage: null,
          onMiscChange: null,
          naturalSize: Size(width.toDouble(), 10),
          dstRect: Rect.fromLTWH(0, 0, width.toDouble(), 10),
        ),
      );
    }
    note.pages.add(page);
    await save(note);
    return EditorCoreInfo.loadFromFilePath(notePath);
  }

  void expectPictures(List<int> widths) {
    for (var i = 0; i < widths.length; i++) {
      expect(
        asset(i).readAsBytesSync(),
        picture(widths[i]),
        reason: 'file .$i',
      );
    }
    expect(asset(widths.length).existsSync(), isFalse);
  }

  testWidgets('deleting a picture moves the later ones down', (tester) async {
    await tester.runAsync(() async {
      final note = await savedNote([11, 12, 13, 14]);
      expectPictures([11, 12, 13, 14]);

      note.pages.first.images.removeAt(1);
      await save(note);

      expectPictures([11, 13, 14]);
    });
  });

  testWidgets('reordering pictures keeps each one whole', (tester) async {
    await tester.runAsync(() async {
      final note = await savedNote([11, 12, 13, 14, 15]);

      final images = note.pages.first.images;
      final reversed = images.reversed.toList();
      images
        ..clear()
        ..addAll(reversed);
      await save(note);

      expectPictures([15, 14, 13, 12, 11]);
    });
  });

  testWidgets('a missing picture doesn\'t stop the note saving', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final note = await savedNote([11, 12, 13]);
      asset(1).deleteSync();

      await save(note);

      expect(asset(0).readAsBytesSync(), picture(11));
      expect(asset(1).existsSync(), isFalse);
      expect(asset(2).readAsBytesSync(), picture(13));
    });
  });

  testWidgets('a missing picture leaves no other in its place', (tester) async {
    await tester.runAsync(() async {
      final note = await savedNote([11, 12, 13]);
      asset(0).deleteSync();
      // 12 moves to .0, and 11 (gone) to .1, where 12 was.
      final images = note.pages.first.images;
      images.insert(0, images.removeAt(1));

      await save(note);

      expect(asset(0).readAsBytesSync(), picture(12));
      expect(asset(1).existsSync(), isFalse);
      expect(asset(2).readAsBytesSync(), picture(13));
    });
  });

  testWidgets('unchanged pictures are not written again', (tester) async {
    await tester.runAsync(() async {
      final note = await savedNote([11, 12]);
      final longAgo = DateTime(2020);
      for (var i = 0; i < 2; i++) {
        asset(i).setLastModifiedSync(longAgo);
      }

      await save(note);

      for (var i = 0; i < 2; i++) {
        expect(asset(i).lastModifiedSync(), longAgo, reason: 'file .$i');
      }
      expectPictures([11, 12]);
    });
  });
}
