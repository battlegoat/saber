import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/pages/editor/editor.dart';

/// When a note was made and last changed, and how big it is.
abstract class NoteDates {
  /// When the file at [filePath] (with its extension) was made, as near as
  /// this device can tell: Windows knows; elsewhere it's the earliest
  /// time the file system kept. Null if there's no such file.
  static DateTime? fileCreated(String filePath) {
    final file = FileManager.getFile(filePath);
    if (!file.existsSync()) return null;
    final stat = file.statSync();
    // On Windows, [FileStat.changed] is when the file was made.
    if (Platform.isWindows) return stat.changed;
    return stat.changed.isBefore(stat.modified) ? stat.changed : stat.modified;
  }

  /// The bytes the note at [notePath] (without extension) takes up:
  /// the note, its pictures and PDFs, and its thumbnail.
  static int sizeOf(String notePath) {
    final file = FileManager.getFile(notePath + Editor.extension);
    final name = p.basename(file.path);
    final parts = RegExp('^${RegExp.escape(name)}(\\.(\\d+|p))?\$');
    var size = 0;
    try {
      for (final entry in file.parent.listSync()) {
        if (entry is! File || !parts.hasMatch(p.basename(entry.path))) continue;
        size += entry.lengthSync();
      }
    } on FileSystemException {
      // Gone, or can't be read: count what was.
    }
    return size;
  }

  /// [bytes] for people to read, e.g. `3.4 MB`.
  static String formatSize(int bytes) {
    const units = ['KB', 'MB', 'GB'];
    if (bytes < 1024) return '$bytes B';
    var size = bytes / 1024;
    var unit = 0;
    while (size >= 1024 && unit < units.length - 1) {
      size /= 1024;
      unit++;
    }
    return '${size.toStringAsFixed(size < 10 ? 1 : 0)} ${units[unit]}';
  }

  /// For each note read: when it had last been changed, and when it was
  /// made. Kept because reading a big note is slow.
  static final _created = <String, (DateTime, DateTime?)>{};

  /// When the note at [notePath] (without extension) was made and last
  /// changed, and its [sizeOf]. A date is null if it isn't known.
  static Future<({DateTime? created, DateTime? updated, int size})> of(
    String notePath,
  ) async {
    final filePath = notePath + Editor.extension;
    if (!FileManager.doesFileExist(filePath)) {
      return (created: null, updated: null, size: 0);
    }
    final modified = FileManager.lastModified(filePath);
    DateTime? created;
    if (_created[notePath] case (final at, final date) when at == modified) {
      created = date;
    } else {
      try {
        final info = await EditorCoreInfo.loadFromFilePath(
          notePath,
          onlyFirstPage: true,
        );
        created = info.created;
        info.dispose();
        _created[notePath] = (modified, created);
      } catch (_) {}
    }
    return (
      created: created ?? fileCreated(filePath),
      updated: FileManager.lastModified(filePath),
      size: sizeOf(notePath),
    );
  }
}
