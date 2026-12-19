import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/file_manager/pinned_notes.dart';
import 'package:saber/pages/editor/editor.dart';

/// The folder for notes that are kept but out of the way: they aren't in
/// Recent notes, and are only searched when asked for.
abstract class NoteArchive {
  static const folder = '/Archive';

  /// Whether [path] is in the archive, or a folder inside it.
  static bool contains(String path) =>
      // Windows treats "archive" as the same folder.
      path.toLowerCase().startsWith('${folder.toLowerCase()}/');

  /// Moves the note at [notePath] (without extension) to the archive,
  /// renaming it if there's already one with its name.
  static Future<void> add(String notePath) async {
    if (contains(notePath)) return;
    final extension = FileManager.doesFileExist('$notePath${Editor.extension}')
        ? Editor.extension
        : Editor.extensionOldJson;
    final name = notePath.substring(notePath.lastIndexOf('/') + 1);
    PinnedNotes.unpin([notePath]);
    await FileManager.moveFile(
      '$notePath$extension',
      '$folder/$name$extension',
    );
  }
}
