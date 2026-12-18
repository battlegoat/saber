import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:saber/components/canvas/image/editor_image.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/editor_exporter.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/sync/google_drive_store.dart';
import 'package:saber/pages/editor/editor.dart';

/// Turns files emailed to Saber into notebooks.
///
/// An email worker puts each emailed file in a `Saber Inbox` folder in
/// Google Drive (see [GoogleDriveStore.listInbox]). On each sync, every
/// file there becomes a notebook and is removed from the inbox:
/// - a PDF becomes a notebook with one page per PDF page;
/// - a picture is centred on the first page;
/// - a `.sba` or `.sbn2` is imported as it is;
/// - a `.txt` (the text of an email with no attachment) becomes a text box.
///
/// The notebook is named after the email's subject, which can name folders
/// (`Work/Plans`), or else after the file.
abstract class InboxImporter {
  static final log = Logger('InboxImporter');

  static const pictureExtensions = {
    '.png', '.jpg', '.jpeg', '.gif', '.bmp', '.webp', //
  };
  static const noteExtensions = {'.sba', '.sbn2', '.sbn'};

  static Future<int>? _running;

  /// Inbox files that can't be imported, so aren't downloaded again
  /// until Saber restarts. They stay in the inbox.
  static final _skipped = <String>{};

  /// Imports every file in the inbox. Returns how many were imported.
  static Future<int> run(GoogleDriveStore store) =>
      _running ??= _run(store).whenComplete(() => _running = null);

  static Future<int> _run(GoogleDriveStore store) async {
    final files = await store.listInbox();
    var imported = 0;
    for (final file in files) {
      if (_skipped.contains(file.id)) continue;
      try {
        final bytes = await store.downloadById(file.id);
        final path = await importBytes(file.name, bytes, title: file.title);
        if (path == null) {
          log.warning('Left ${file.name} in the inbox: Saber can\'t import it');
          _skipped.add(file.id);
          continue;
        }
        await store.deleteById(file.id);
        imported++;
        log.info('Imported ${file.name} from the inbox as $path');
      } catch (e, st) {
        log.warning('Failed to import ${file.name} from the inbox', e, st);
      }
    }
    return imported;
  }

  /// Makes a notebook from [bytes], a file called [fileName].
  /// Returns the new notebook's path, or null if it isn't a kind of file
  /// Saber can import.
  static Future<String?> importBytes(
    String fileName,
    Uint8List bytes, {
    String? title,
  }) async {
    final extension = p.extension(fileName).toLowerCase();
    final target = targetPath(title, p.basenameWithoutExtension(fileName));

    if (noteExtensions.contains(extension)) {
      return _importNoteFile(target, extension, bytes);
    }

    final EditorCoreInfo? coreInfo;
    final path = await FileManager.suffixFilePathToMakeItUnique(
      target,
      intendedExtension: Editor.extension,
    );
    if (extension == '.pdf') {
      coreInfo = await _fromPdf(path, bytes);
    } else if (pictureExtensions.contains(extension)) {
      coreInfo = await _fromPicture(path, bytes, extension);
    } else if (extension == '.txt') {
      coreInfo = await _fromText(
        path,
        utf8.decode(bytes, allowMalformed: true),
      );
    } else {
      return null;
    }
    if (coreInfo == null) return null;

    try {
      await _save(coreInfo);
    } finally {
      coreInfo.dispose();
    }
    return path;
  }

  /// Where a notebook titled [title] goes, e.g. `/Work/Plans`.
  /// Without a title, it's named [fallback].
  @visibleForTesting
  static String targetPath(String? title, String fallback) {
    final parts = (title ?? '')
        .split('/')
        .map(_cleanName)
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) {
      final name = _cleanName(fallback);
      parts.add(name.isEmpty ? 'Emailed note' : name);
    }
    return '/${parts.join('/')}';
  }

  /// [name] without characters that can't be in a file name.
  static String _cleanName(String name) => name
      .replaceAll(RegExp(r'[\\:*?"<>|\x00-\x1f]'), '_')
      .trim()
      .replaceAll(RegExp(r'^\.+|\.+$'), '')
      .trim();

  /// Imports a Saber note or archive, named after [target].
  static Future<String?> _importNoteFile(
    String target,
    String extension,
    Uint8List bytes,
  ) async {
    final slash = target.lastIndexOf('/');
    final parentDir = target.substring(0, slash + 1);
    final tempDir = await Directory.systemTemp.createTemp('saber_inbox');
    try {
      final tempFile = File(
        p.join(tempDir.path, target.substring(slash + 1) + extension),
      );
      await tempFile.writeAsBytes(bytes);
      return await FileManager.importFile(tempFile.path, parentDir);
    } finally {
      await tempDir.delete(recursive: true);
    }
  }

  static Future<EditorCoreInfo?> _fromPdf(String path, Uint8List bytes) async {
    final document = await PdfDocument.openData(bytes);
    try {
      if (document.pages.isEmpty) return null;
      final coreInfo = await EditorCoreInfo.loadFromFilePath(path);
      for (final pdfPage in document.pages) {
        final size = EditorPage.normalizePageSize(
          pdfPage.width,
          pdfPage.height,
        );
        final pageIndex = coreInfo.pages.length;
        coreInfo.pages.add(
          EditorPage(
            size: size,
            backgroundImage: PdfEditorImage(
              id: coreInfo.nextImageId++,
              assetCache: coreInfo.assetCache,
              pdfBytes: bytes,
              pdfFile: null,
              pdfPage: pdfPage.pageNumber - 1,
              pageIndex: pageIndex,
              pageSize: size,
              naturalSize: pdfPage.size,
              onMoveImage: null,
              onDeleteImage: null,
              onMiscChange: null,
            ),
          ),
        );
      }
      return coreInfo;
    } finally {
      await document.dispose();
    }
  }

  static Future<EditorCoreInfo?> _fromPicture(
    String path,
    Uint8List bytes,
    String extension,
  ) async {
    final Size naturalSize;
    try {
      // Measured as the editor measures pictures.
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      naturalSize = Size(
        descriptor.width.toDouble(),
        descriptor.height.toDouble(),
      );
      descriptor.dispose();
      buffer.dispose();
    } catch (e) {
      log.warning('Not a picture Saber can read: $path', e);
      return null;
    }
    if (naturalSize.isEmpty) return null;

    const pageSize = EditorPage.defaultSize;
    final coreInfo = await EditorCoreInfo.loadFromFilePath(path);
    coreInfo.pages.add(
      EditorPage(
        size: pageSize,
        images: [
          PngEditorImage(
            id: coreInfo.nextImageId++,
            assetCache: coreInfo.assetCache,
            extension: extension,
            imageProvider: MemoryImage(bytes),
            pageIndex: 0,
            pageSize: pageSize,
            onMoveImage: null,
            onDeleteImage: null,
            onMiscChange: null,
            naturalSize: naturalSize,
            srcRect: Offset.zero & naturalSize,
            dstRect: Alignment.center.inscribe(
              fitInside(naturalSize, pageSize),
              Offset.zero & pageSize,
            ),
          ),
        ],
      ),
    );
    return coreInfo;
  }

  /// [size] shrunk, if needed, to fit inside [max], keeping its shape.
  @visibleForTesting
  static Size fitInside(Size size, Size max) {
    final scale = [
      1.0,
      max.width / size.width,
      max.height / size.height,
    ].reduce((a, b) => a < b ? a : b);
    return size * scale;
  }

  static Future<EditorCoreInfo> _fromText(String path, String text) async {
    text = text.replaceAll('\r\n', '\n').trimRight();
    const pageSize = EditorPage.defaultSize;
    final coreInfo = await EditorCoreInfo.loadFromFilePath(path);
    coreInfo.pages.add(
      EditorPage(
        size: pageSize,
        textBoxes: [
          EditorTextBox.fromLegacyPageText(
            [
              {'insert': '$text\n'},
            ],
            pageIndex: 0,
            pageSize: pageSize,
          ),
        ],
      ),
    );
    return coreInfo;
  }

  /// Saves [coreInfo] as the editor does, with a thumbnail if one can be
  /// made. Assets are written first, so a synced note is never missing them.
  static Future<void> _save(EditorCoreInfo coreInfo) async {
    coreInfo.created = DateTime.now();
    final filePath = coreInfo.filePath + Editor.extension;
    final (bson, assets) = coreInfo.saveToBinary(currentPageIndex: 0);
    await FileManager.writeNoteAssets(filePath, assets);
    await FileManager.writeFile(filePath, bson, awaitWrite: true);

    try {
      final page = coreInfo.pages.first;
      final previewHeight = page.previewHeight(lineHeight: coreInfo.lineHeight);
      final thumbnail = await EditorExporter.screenshotPage(
        coreInfo: coreInfo,
        pageIndex: 0,
        rasterizeAllStrokes: true,
        targetSize: Size(720, 720 * previewHeight / page.size.width),
        cropHeight: previewHeight,
        pixelRatio: 1,
      ).timeout(const Duration(seconds: 20));
      final png = await thumbnail.toByteData(format: .png);
      thumbnail.dispose();
      if (png != null) {
        await FileManager.writeFile(
          '$filePath.p',
          png.buffer.asUint8List(),
          awaitWrite: true,
        );
      }
    } catch (e, st) {
      // The editor makes one the next time the note is saved.
      log.info('No thumbnail for ${coreInfo.filePath}', e, st);
    }
  }
}
