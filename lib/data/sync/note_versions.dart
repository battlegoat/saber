import 'dart:io';
import 'dart:typed_data';

import 'package:bson/bson.dart';
import 'package:crypto/crypto.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:path_provider/path_provider.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/nextcloud/saber_syncer.dart';
import 'package:saber/data/sync/google_drive_store.dart';
import 'package:saber/pages/editor/editor.dart';
import 'package:worker_manager/worker_manager.dart';

/// The versions of a note that Google Drive has kept.
///
/// Sync updates a note's file in place, so Drive keeps its older versions
/// by itself, for about 30 days or 100 versions. They don't count towards
/// the account's storage.
class NoteVersions {
  new _(this.notePath, this._revisions);

  static final log = Logger('NoteVersions');

  /// Without the extension.
  final String notePath;

  /// Oldest first, without those where the note was deleted.
  final List<DriveRevision> _revisions;

  static GoogleDriveStore? get _store => switch (SaberSyncInterface.store) {
    final GoogleDriveStore store => store,
    _ => null,
  };

  /// Whether notes are synced to Google Drive.
  static bool get available => _store != null;

  /// Newest first.
  late final List<DriveRevision> newestFirst = _revisions.reversed.toList();

  /// Asks Drive for the versions of the note at [notePath] (without its
  /// extension).
  static Future<NoteVersions> of(String notePath) async =>
      NoteVersions._(notePath, [
        for (final revision in await _revisionsOf(notePath + Editor.extension))
          if (revision.size > 0) revision,
      ]);

  static Future<List<DriveRevision>> _revisionsOf(String localPath) async {
    final store = _store;
    if (store == null) throw StateError('Not signed in to Google Drive');
    return store.revisions(await SaberSyncInterface.remotePathOf(localPath));
  }

  /// Downloads [version] with its pictures and PDFs, to look at.
  Future<OpenedNoteVersion> open(DriveRevision version) async {
    await deleteDownloads();
    final name = notePath.substring(notePath.lastIndexOf('/') + 1);
    final path =
        '${FileManager.previousVersionsPrefix}'
        '/${DateTime.now().microsecondsSinceEpoch}/$name';
    final filePath = path + Editor.extension;

    final note = await _download(version, localPath: filePath);
    final assets = note.length > 2 * 1024 * 1024
        ? await workerManager.execute(() => assetsIn(note))
        : assetsIn(note);

    final noteTimes = [for (final revision in _revisions) revision.time];
    final index = _revisions.indexOf(version);
    var missing = 0;

    Future<void> fetch(String suffix, String? extension) async {
      final localPath = '$notePath${Editor.extension}.$suffix';
      final match = matchRevision(
        await _revisionsOf(localPath),
        noteTimes: noteTimes,
        index: index,
        extension: extension,
      );
      if (match == null) {
        if (extension != null) missing++;
        return;
      }
      final bytes =
          await _localCopy(localPath, match) ??
          await _download(match, localPath: localPath);
      await _write('$filePath.$suffix', bytes);
    }

    final toFetch = [
      for (final MapEntry(:key, :value) in assets.entries) ('$key', value),
      // Its thumbnail
      ('p', null),
    ];
    const atOnce = 4;
    for (var i = 0; i < toFetch.length; i += atOnce) {
      await Future.wait([
        for (final (suffix, extension) in toFetch.skip(i).take(atOnce))
          fetch(suffix, extension),
      ]);
    }
    await _write(filePath, note);

    return OpenedNoteVersion(
      notePath: notePath,
      path: path,
      time: version.time,
      assetCount: assets.length,
      missingAssets: missing,
    );
  }

  static Future<Uint8List> _download(
    DriveRevision revision, {
    required String localPath,
  }) async {
    final store = _store;
    if (store == null) throw StateError('Not signed in to Google Drive');
    return SaberSyncInterface.decrypt(
      await store.downloadRevision(revision),
      localPath: localPath,
    );
  }

  /// The file at [localPath] on this device if it's the same as
  /// [revision], which saves downloading it.
  static Future<Uint8List?> _localCopy(
    String localPath,
    DriveRevision revision,
  ) async {
    if (revision.md5 == null) return null;
    final file = FileManager.getFile(localPath);
    try {
      if (await file.length() != revision.size) return null;
      final bytes = await file.readAsBytes();
      return md5.convert(bytes).toString() == revision.md5 ? bytes : null;
    } on FileSystemException {
      return null;
    }
  }

  static Future<void> _write(String path, Uint8List bytes) async {
    final file = FileManager.getFile(path);
    await file.create(recursive: true);
    await file.writeAsBytes(bytes);
  }

  /// Deletes any versions downloaded to look at.
  static Future<void> deleteDownloads() async {
    final directory = Directory(
      FileManager.previousVersionsDirectory ??=
          '${(await getTemporaryDirectory()).path}/saber_previous_versions',
    );
    try {
      if (directory.existsSync()) await directory.delete(recursive: true);
    } on FileSystemException catch (e) {
      // One may still be in use: it goes next time.
      log.info('Could not delete the previous versions: $e');
    }
  }

  /// The numbers of the pictures and PDFs that a [note] file refers to
  /// (see [FileManager.writeNoteAssets]), and their extensions.
  @visibleForTesting
  static Map<int, String> assetsIn(Uint8List note) {
    final json = BsonCodec.deserialize(BsonBinary.from(note));
    // Before version 19, pictures were inside the note's file.
    if (json['a'] != null) return const {};
    final assets = <int, String>{};
    void add(Object? image) {
      if (image is! Map) return;
      final number = image['a'];
      if (number is int) assets[number] = image['e'] as String? ?? '.jpg';
    }

    (json['i'] as List?)?.forEach(add);
    for (final page in json['z'] as List? ?? const []) {
      if (page is! Map) continue;
      (page['i'] as List?)?.forEach(add);
      add(page['b']);
    }
    return assets;
  }

  /// Which of a picture's (or PDF's) [revisions] belongs to the note's
  /// version number [index], of those uploaded at [noteTimes].
  /// Both are oldest first.
  ///
  /// A picture's file is named by its place in the note, so it can hold
  /// another picture in another version. A note and its pictures are
  /// uploaded at about the same time, in any order, so each of [revisions]
  /// is taken to be from the version nearest to it. If the picture wasn't
  /// changed in this version, it's the last one from before.
  @visibleForTesting
  static DriveRevision? matchRevision(
    List<DriveRevision> revisions, {
    required List<DateTime> noteTimes,
    required int index,
    required String? extension,
  }) {
    bool rightKind(DriveRevision revision) {
      final mimeType = revision.mimeType ?? '';
      if (extension == '.pdf') return !mimeType.startsWith('image/');
      return mimeType != 'application/pdf';
    }

    int versionOf(DriveRevision revision) {
      var nearest = 0;
      for (var i = 1; i < noteTimes.length; ++i) {
        if (revision.time.difference(noteTimes[i]).abs() <=
            revision.time.difference(noteTimes[nearest]).abs()) {
          nearest = i;
        }
      }
      return nearest;
    }

    final candidates = [
      for (final revision in revisions)
        if (revision.size > 0 && rightKind(revision)) revision,
    ];
    return candidates
            .where((revision) => versionOf(revision) <= index)
            .lastOrNull ??
        // A big one can finish uploading after the next version.
        candidates.firstOrNull;
  }
}

/// A version of a note that has been downloaded to look at.
class OpenedNoteVersion {
  const new({
    required this.notePath,
    required this.path,
    required this.time,
    required this.assetCount,
    required this.missingAssets,
  });

  /// The note it's a version of, without its extension.
  final String notePath;

  /// Where this version is, without its extension. It's only there until
  /// [NoteVersions.deleteDownloads].
  final String path;

  final DateTime time;

  /// How many pictures and PDFs it has, and how many Drive no longer has.
  final int assetCount, missingAssets;

  /// Saves this version as a new note beside the original, e.g.
  /// `Houses 2025 (Dec 17)`. Returns its path, without the extension.
  Future<String> restoreAsCopy() async {
    final copyPath = await FileManager.suffixFilePathToMakeItUnique(
      '$notePath (${_day(time.toLocal())})',
    );
    final files = FileManager.getFile(path + Editor.extension).parent
        .listSync()
        .whereType<File>()
        .toList();
    final noteName = path.substring(path.lastIndexOf('/') + 1);
    final mainName = noteName + Editor.extension;
    String nameOf(File file) => file.uri.pathSegments.last;
    // Pictures first, so the note is complete when it appears.
    files.sort(
      (a, b) =>
          (nameOf(a) == mainName ? 1 : 0) - (nameOf(b) == mainName ? 1 : 0),
    );
    for (final file in files) {
      await FileManager.writeFile(
        copyPath + nameOf(file).substring(noteName.length),
        await file.readAsBytes(),
        awaitWrite: true,
      );
    }
    return copyPath;
  }

  static String _day(DateTime time) => DateFormat.MMMd('en_US').format(time);
}
