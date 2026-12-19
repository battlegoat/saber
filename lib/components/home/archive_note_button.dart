import 'package:material_ui/material_ui.dart';
import 'package:saber/data/file_manager/note_archive.dart';
import 'package:saber/i18n/strings.g.dart';

/// Moves the selected notes to the archive folder. Disabled if they're all
/// there already.
class ArchiveNoteButton extends StatelessWidget {
  const new({super.key, required this.notes, required this.unselectNotes});

  final List<String> notes;
  final VoidCallback unselectNotes;

  Future<void> _archive(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final toArchive = [
      for (final note in notes)
        if (!NoteArchive.contains(note)) note,
    ];
    unselectNotes();
    for (final note in toArchive) {
      await NoteArchive.add(note);
    }
    messenger.showSnackBar(
      SnackBar(content: Text(t.home.archiveNote.archived)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      padding: .zero,
      tooltip: t.home.archiveNote.archive,
      onPressed: notes.every(NoteArchive.contains)
          ? null
          : () => _archive(context),
      icon: const Icon(Icons.archive_outlined),
    );
  }
}
