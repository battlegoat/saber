import 'package:saber/data/prefs.dart';
import 'package:saber/pages/editor/editor.dart';

/// Notes pinned to the top of Recent notes, on this device.
///
/// Paths are kept without their extension, newest pin first.
abstract class PinnedNotes {
  static List<String> get all => stows.pinnedNotes.value;

  static bool isPinned(String notePath) => all.contains(notePath);

  static void pin(Iterable<String> notePaths) =>
      stows.pinnedNotes.value = {...notePaths, ...all}.toList();

  static void unpin(Iterable<String> notePaths) {
    final paths = notePaths.toSet();
    if (!all.any(paths.contains)) return;
    stows.pinnedNotes.value = [
      for (final path in all)
        if (!paths.contains(path)) path,
    ];
  }

  /// Keeps a note pinned when its file is renamed or moved.
  static void onFileRenamed(String fromFile, String toFile) {
    final from = _withoutExtension(fromFile), to = _withoutExtension(toFile);
    if (from == null || to == null || !isPinned(from)) return;
    stows.pinnedNotes.value = all
        .map((path) => path == from ? to : path)
        .toSet()
        .toList();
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
