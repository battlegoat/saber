import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/sync/note_versions.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/home/note_versions.dart';

/// Says which version of a note is being looked at, with a button that
/// saves it as a new note and closes the page with the new note's path.
class PreviousVersionBanner extends StatefulWidget {
  const new(this.version, {super.key});

  final OpenedNoteVersion version;

  @override
  State<PreviousVersionBanner> createState() => _PreviousVersionBannerState();
}

class _PreviousVersionBannerState extends State<PreviousVersionBanner> {
  static final log = Logger('PreviousVersionBanner');

  var _restoring = false;

  Future<void> _restore() async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _restoring = true);
    try {
      final path = await widget.version.restoreAsCopy();
      if (mounted) navigator.pop(path);
    } catch (e, st) {
      log.severe('Failed to restore a version: $e', e, st);
      messenger.showSnackBar(
        SnackBar(content: Text(t.home.versions.restoreFailed)),
      );
      if (mounted) setState(() => _restoring = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final missing = widget.version.missingAssets;
    final button = FilledButton.tonal(
      onPressed: _restoring ? null : _restore,
      child: Text(t.home.versions.restore),
    );
    return SafeArea(
      top: false,
      bottom: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 600;
          final tile = ListTile(
            leading: const Icon(Icons.history),
            title: Text(
              t.home.versions.from(
                date: formatVersionTime(context, widget.version.time),
              ),
            ),
            subtitle: Text(
              missing > 0
                  ? t.home.versions.missingPictures(n: missing)
                  : t.home.versions.readOnly,
            ),
            trailing: isWide ? button : null,
          );
          if (isWide) return tile;
          return Column(
            mainAxisSize: .min,
            crossAxisAlignment: .end,
            children: [
              tile,
              Padding(padding: const .fromLTRB(16, 0, 16, 8), child: button),
            ],
          );
        },
      ),
    );
  }
}
