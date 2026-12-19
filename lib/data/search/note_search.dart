import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/file_manager/note_archive.dart';
import 'package:saber/data/ocr/ocr_cache.dart';
import 'package:saber/pages/editor/editor.dart';

/// A line of searchable text in a note: a paragraph of a text box, or a
/// line recognised by OCR (handwriting, PDF text, text in pictures).
class const NoteTextLine(final int pageIndex, final String text);

/// The searchable text of one note.
class NoteText {
  new({required this.filePath, required this.modified, required this.lines});

  /// Without the extension, e.g. `/folder/My note`.
  final String filePath;
  final DateTime modified;
  final List<NoteTextLine> lines;

  String get name => p.basename(filePath);

  /// The text of [info], page by page; text boxes top to bottom and left
  /// to right, then the page's OCR lines.
  factory fromCoreInfo(EditorCoreInfo info, {required DateTime modified}) {
    final lines = <NoteTextLine>[];
    for (var pageIndex = 0; pageIndex < info.pages.length; pageIndex++) {
      final page = info.pages[pageIndex];
      final boxes = [...page.textBoxes]
        ..sort((a, b) {
          final byTop = a.rect.top.compareTo(b.rect.top);
          return byTop != 0 ? byTop : a.rect.left.compareTo(b.rect.left);
        });
      for (final box in boxes) {
        for (final line in box.quill.controller.document.toPlainText().split(
          '\n',
        )) {
          if (line.trim().isNotEmpty) {
            lines.add(NoteTextLine(pageIndex, line.trim()));
          }
        }
      }
      for (final line in page.ocr?.lines ?? const []) {
        if (line.text.trim().isNotEmpty) {
          lines.add(NoteTextLine(pageIndex, line.text.trim()));
        }
      }
    }
    return NoteText(filePath: info.filePath, modified: modified, lines: lines);
  }
}

/// Where a search was found in a line of a note.
class const NoteSearchHit(
  final int pageIndex,
  final String text,
  final int start,
  final int end,
);

/// The places a search was found in one note.
class NoteSearchResult {
  new({required this.note, required this.nameMatch, required this.hits});

  final NoteText note;

  /// Where the search is in the note's name; null if it isn't.
  final (int, int)? nameMatch;

  final List<NoteSearchHit> hits;
}

/// Finds text in all notes. Notes are read once and kept in memory until
/// they change, so searching again is quick.
abstract class NoteSearch {
  static final log = Logger('NoteSearch');

  static final _cache = <String, NoteText>{};

  /// Reads the text of every note (from the cache where it's up to date),
  /// giving the notes read so far after each one, for showing progress.
  /// [onTotal] is told how many notes there are before reading starts.
  /// Archived notes are left out unless [includeArchive].
  static Stream<List<NoteText>> loadAll({
    void Function(int total)? onTotal,
    bool includeArchive = false,
  }) async* {
    final allPaths = [
      for (final path in await FileManager.getAllFiles())
        if (!Editor.isReservedPath(path)) path,
    ];
    _cache.removeWhere((path, _) => !allPaths.contains(path));
    final paths = [
      for (final path in allPaths)
        if (includeArchive || !NoteArchive.contains(path)) path,
    ];
    onTotal?.call(paths.length);
    if (paths.isEmpty) yield const [];

    final notes = <NoteText>[];
    for (final path in paths) {
      final note = await _load(path);
      if (note != null) notes.add(note);
      yield List.unmodifiable(notes);
    }
  }

  static Future<NoteText?> _load(String path) async {
    var modified = FileManager.lastModified(path + Editor.extension);
    // Text recognised since the note was saved counts as a change too.
    final ocrModified = await OcrCache.lastModified(path);
    if (ocrModified != null && ocrModified.isAfter(modified)) {
      modified = ocrModified;
    }
    final cached = _cache[path];
    if (cached != null && cached.modified == modified) return cached;
    try {
      final info = await EditorCoreInfo.loadFromFilePath(path);
      await OcrCache.applyTo(info);
      final note = NoteText.fromCoreInfo(info, modified: modified);
      info.dispose();
      return _cache[path] = note;
    } catch (e, st) {
      log.warning('Could not read $path for search', e, st);
      return null;
    }
  }

  /// Notes whose name or text contains [query], ignoring case: those
  /// with the most matches first, then by name.
  static List<NoteSearchResult> search(List<NoteText> notes, String query) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return const [];
    final results = <NoteSearchResult>[];
    for (final note in notes) {
      final nameAt = note.name.toLowerCase().indexOf(needle);
      final hits = <NoteSearchHit>[];
      for (final line in note.lines) {
        final text = line.text.toLowerCase();
        var start = text.indexOf(needle);
        while (start >= 0) {
          hits.add(
            NoteSearchHit(
              line.pageIndex,
              line.text,
              start,
              start + needle.length,
            ),
          );
          start = text.indexOf(needle, start + needle.length);
        }
      }
      if (nameAt < 0 && hits.isEmpty) continue;
      results.add(
        NoteSearchResult(
          note: note,
          nameMatch: nameAt < 0 ? null : (nameAt, nameAt + needle.length),
          hits: hits,
        ),
      );
    }
    results.sort((a, b) {
      final byName = (b.nameMatch != null ? 1 : 0).compareTo(
        a.nameMatch != null ? 1 : 0,
      );
      if (byName != 0) return byName;
      final byHits = b.hits.length.compareTo(a.hits.length);
      if (byHits != 0) return byHits;
      return a.note.name.toLowerCase().compareTo(b.note.name.toLowerCase());
    });
    return results;
  }

  /// Forgets everything read, e.g. for tests.
  static void clearCache() => _cache.clear();
}
