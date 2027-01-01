import 'package:saber/data/prefs.dart';
import 'package:saber/data/sync/pinned_notes_sync.dart';
import 'package:saber/pages/editor/editor.dart';

/// Notes pinned to the top of Recent notes, shared with other devices
/// through sync ([PinnedNotesSync]).
///
/// Paths are kept without their extension, newest pin first.
abstract class PinnedNotes {
  static List<String> get all => stows.pinnedNotes.value;

  static bool isPinned(String notePath) => all.contains(notePath);

  static void pin(Iterable<String> notePaths) {
    stows.pinnedNotes.value = {...notePaths, ...all}.toList();
    PinnedNotesSync.recordChange(pinned: notePaths);
  }

  static void unpin(Iterable<String> notePaths) {
    final paths = notePaths.toSet();
    if (!all.any(paths.contains)) return;
    stows.pinnedNotes.value = [
      for (final path in all)
        if (!paths.contains(path)) path,
    ];
    PinnedNotesSync.recordChange(unpinned: paths);
  }

  /// Keeps a note pinned when its file is renamed or moved.
  static void onFileRenamed(String fromFile, String toFile) {
    final from = _withoutExtension(fromFile), to = _withoutExtension(toFile);
    if (from == null || to == null || !isPinned(from)) return;
    stows.pinnedNotes.value = all
        .map((path) => path == from ? to : path)
        .toSet()
        .toList();
    PinnedNotesSync.recordChange(pinned: [to], unpinned: [from]);
  }

  /// Unpins a note whose file was deleted.
  static void onFileRemoved(String file) {
    // Not the old format's extension: that file is deleted when the note is
    // saved in the new one.
    if (!file.endsWith(Editor.extension)) return;
    unpin([_withoutExtension(file)!]);
  }

  /// Null if [file] isn't a note, e.g. it's a note's picture.
  static String? _withoutExtension(String file) {
    for (final extension in [Editor.extension, Editor.extensionOldJson]) {
      if (file.endsWith(extension)) {
        return file.substring(0, file.length - extension.length);
      }
    }
    return null;
  }
}
