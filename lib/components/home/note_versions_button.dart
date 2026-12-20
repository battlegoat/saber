import 'package:material_ui/material_ui.dart';
import 'package:saber/data/sync/note_versions.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/home/note_versions.dart';

/// Shows the previous versions of the selected note. Only there if notes
/// are synced to Google Drive.
class NoteVersionsButton extends StatelessWidget {
  const new({super.key, required this.notes, required this.unselectNotes});

  final List<String> notes;
  final VoidCallback unselectNotes;

  @override
  Widget build(BuildContext context) {
    if (!NoteVersions.available) return const SizedBox.shrink();
    return IconButton(
      padding: .zero,
      tooltip: t.home.versions.title,
      onPressed: notes.length == 1
          ? () {
              final notePath = notes.single;
              unselectNotes();
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (context) => NoteVersionsPage(notePath: notePath),
                ),
              );
            }
          : null,
      icon: const Icon(Icons.history),
    );
  }
}
