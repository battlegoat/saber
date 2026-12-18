import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/ocr/page_ocr.dart';

/// Text recognised in a note that hasn't been saved into the note yet.
///
/// Recognising text isn't an edit, so it doesn't save the note (which
/// would mark it as just updated, and sync it). It's kept here, on this
/// device, until the note is next saved for a real change.
abstract class OcrCache {
  static final log = Logger('OcrCache');

  @visibleForTesting
  static String? directoryOverride;

  static String? _directory;

  /// The cache's file for [notePath]; null if there's nowhere to keep it.
  static Future<File?> _fileFor(String notePath) async {
    try {
      _directory ??=
          directoryOverride ??
          '${(await getApplicationSupportDirectory()).path}/ocr_cache';
    } catch (e) {
      log.fine('No folder for recognised text: $e');
      return null;
    }
    return File('$_directory/${sha1.convert(utf8.encode(notePath))}.json');
  }

  /// When the cache for [notePath] last changed, or null if it has none.
  static Future<DateTime?> lastModified(String notePath) async {
    final file = await _fileFor(notePath);
    if (file == null || !file.existsSync()) return null;
    return file.lastModifiedSync();
  }

  /// Keeps the recognised text of [info]'s pages.
  static Future<void> save(EditorCoreInfo info) async {
    try {
      final file = await _fileFor(info.filePath);
      if (file == null) return;
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          'p': [for (final page in info.pages) page.ocr?.toJson()],
        }),
      );
    } catch (e, st) {
      log.warning('Could not keep recognised text: $e', e, st);
    }
  }

  /// Gives [info]'s pages the recognised text kept for them, where it's
  /// for the page as it is now and the note doesn't have it already.
  static Future<void> applyTo(EditorCoreInfo info) async {
    try {
      final file = await _fileFor(info.filePath);
      if (file == null || !file.existsSync()) return;
      final json = jsonDecode(await file.readAsString()) as Map;
      final pages = json['p'] as List;
      for (var i = 0; i < pages.length && i < info.pages.length; i++) {
        final saved = pages[i];
        if (saved is! Map) continue;
        final ocr = PageOcr.fromJson(saved.cast<String, dynamic>());
        final page = info.pages[i];
        if (page.ocr?.signature == ocr.signature) continue;
        if (PageOcr.signatureOf(page) != ocr.signature) continue;
        page.ocr = ocr;
      }
    } catch (e, st) {
      log.warning('Could not read recognised text: $e', e, st);
    }
  }

  /// Forgets [notePath]'s kept text, e.g. once it's saved in the note.
  static Future<void> forget(String notePath) async {
    try {
      final file = await _fileFor(notePath);
      if (file != null && file.existsSync()) await file.delete();
    } catch (_) {}
  }
}
