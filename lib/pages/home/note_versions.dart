import 'dart:async';

import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/file_manager/note_dates.dart';
import 'package:saber/data/sync/google_drive_store.dart';
import 'package:saber/data/sync/note_versions.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

/// [time] in the user's time zone and language, e.g. `Dec 17, 2026 5:45 PM`,
/// or only its day or time.
String formatVersionTime(
  BuildContext context,
  DateTime time, {
  bool day = true,
  bool clock = true,
}) {
  String format(String? locale) => [
    if (day) DateFormat.yMMMd(locale).format(time.toLocal()),
    if (clock) DateFormat.jm(locale).format(time.toLocal()),
  ].join(' ');
  try {
    return format(Localizations.localeOf(context).toLanguageTag());
  } catch (_) {
    // That language's date formats aren't loaded.
    return format(null);
  }
}

/// Lists the versions of a note that Google Drive has kept, to look at and
/// restore as copies.
class NoteVersionsPage extends StatefulWidget {
  const new({super.key, required this.notePath});

  /// Without the extension.
  final String notePath;

  @override
  State<NoteVersionsPage> createState() => _NoteVersionsPageState();
}

class _NoteVersionsPageState extends State<NoteVersionsPage> {
  static final log = Logger('NoteVersionsPage');

  NoteVersions? _versions;
  var _failed = false;

  /// The version being downloaded.
  DriveRevision? _opening;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(NoteVersions.deleteDownloads());
    super.dispose();
  }

  Future<void> _load() async {
    if (_failed) setState(() => _failed = false);
    try {
      final versions = await NoteVersions.of(widget.notePath);
      if (mounted) setState(() => _versions = versions);
    } catch (e, st) {
      log.warning('Failed to list versions: $e', e, st);
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _open(DriveRevision revision) async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _opening = revision);
    final OpenedNoteVersion opened;
    try {
      opened = await _versions!.open(revision);
    } catch (e, st) {
      log.warning('Failed to open a version: $e', e, st);
      messenger.showSnackBar(
        SnackBar(content: Text(t.home.versions.openFailed)),
      );
      return;
    } finally {
      if (mounted) setState(() => _opening = null);
    }
    if (!mounted) return;

    final copyPath = await navigator.push(
      MaterialPageRoute<String>(
        builder: (context) => Editor(
          path: opened.path,
          customTitle: _nameOf(widget.notePath),
          previousVersion: opened,
        ),
      ),
    );
    if (copyPath == null) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(t.home.versions.restored(name: _nameOf(copyPath))),
      ),
    );
    if (mounted) navigator.pop();
  }

  static String _nameOf(String path) =>
      path.substring(path.lastIndexOf('/') + 1);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: .start,
          children: [
            Text(t.home.versions.title),
            Text(
              _nameOf(widget.notePath),
              style: TextTheme.of(context).bodySmall,
              maxLines: 1,
              overflow: .ellipsis,
            ),
          ],
        ),
      ),
      body: SafeArea(child: _body(context)),
    );
  }

  Widget _body(BuildContext context) {
    final revisions = _versions?.newestFirst;
    if (_failed) {
      return _Message(
        t.home.versions.failed,
        action: TextButton(
          onPressed: _load,
          child: Text(t.home.versions.retry),
        ),
      );
    }
    if (revisions == null) {
      return const Center(child: CircularProgressIndicator());
    }
    // The only one is the current version.
    if (revisions.length < 2) return _Message(t.home.versions.none);

    String dayOf(DriveRevision revision) =>
        formatVersionTime(context, revision.time, clock: false);

    return ListView.builder(
      itemCount: revisions.length,
      itemBuilder: (context, index) {
        final revision = revisions[index];
        final isLatest = index == 0;
        final startsDay =
            isLatest || dayOf(revision) != dayOf(revisions[index - 1]);
        return Column(
          crossAxisAlignment: .start,
          children: [
            if (startsDay)
              Padding(
                padding: const .fromLTRB(16, 16, 16, 4),
                child: Text(
                  dayOf(revision),
                  style: TextTheme.of(context).titleSmall,
                ),
              ),
            ListTile(
              enabled: !isLatest && _opening == null,
              leading: const Icon(Icons.history),
              title: Text(
                formatVersionTime(context, revision.time, day: false),
              ),
              subtitle: Text(
                [
                  if (isLatest) t.home.versions.latest,
                  NoteDates.formatSize(revision.size),
                ].join(' · '),
              ),
              trailing: identical(revision, _opening)
                  ? const SizedBox.square(
                      dimension: 24,
                      child: CircularProgressIndicator(strokeWidth: 3),
                    )
                  : null,
              onTap: () => _open(revision),
            ),
          ],
        );
      },
    );
  }
}

class _Message extends StatelessWidget {
  const new(this.text, {this.action});

  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const .all(32),
      child: Column(
        mainAxisSize: .min,
        spacing: 16,
        children: [
          Text(text, textAlign: .center),
          ?action,
        ],
      ),
    ),
  );
}
