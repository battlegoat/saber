import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/file_manager/pinned_notes.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/i18n/strings.g.dart';

/// Pins the selected notes to the top of Recent notes, or unpins them if
/// they're all pinned already.
class PinNoteButton extends HookWidget {
  const new({super.key, required this.notes, required this.unselectNotes});

  final List<String> notes;
  final VoidCallback unselectNotes;

  @override
  Widget build(BuildContext context) {
    useListenable(stows.pinnedNotes);
    final allPinned = notes.isNotEmpty && notes.every(PinnedNotes.isPinned);
    return IconButton(
      padding: .zero,
      tooltip: allPinned ? t.home.pinNote.unpin : t.home.pinNote.pin,
      onPressed: () {
        allPinned ? PinnedNotes.unpin(notes) : PinnedNotes.pin(notes);
        unselectNotes();
      },
      icon: Icon(allPinned ? Icons.push_pin : Icons.push_pin_outlined),
    );
  }
}
