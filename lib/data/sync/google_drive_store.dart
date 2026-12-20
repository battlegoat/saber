import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis_auth/auth_io.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/sync/google_sign_in_flow.dart';
import 'package:saber/data/sync/remote_store.dart';
import 'package:url_launcher/url_launcher.dart';

/// Google Drive. Notes go in a `Saber` folder in My Drive. Saber can only
/// see files it made itself (the `drive.file` scope).
class GoogleDriveStore extends RemoteStore {
  new(this.api, {required this.encrypted});

  static final log = Logger('GoogleDriveStore');

  static const folderMimeType = 'application/vnd.google-apps.folder';

  /// How long a listing of all files is trusted for [stat], so checking
  /// many files doesn't ask Drive about each one.
  static const indexLifetime = Duration(seconds: 60);

  final drive.DriveApi api;

  @override
  final bool encrypted;

  /// Folder path (e.g. `Saber/Work`) → Drive file id.
  final _folders = <String, String>{};

  /// File path → Drive file id and details.
  final _files = <String, ({String id, RemoteFile file})>{};
  DateTime? _indexedAt;

  /// Keeps listing and uploading one at a time, so an upload isn't lost
  /// from the index (and then made twice) while files are being listed.
  Future<void> _lock = Future.value();
  Future<T> _locked<T>(Future<T> Function() action) {
    final result = _lock.then((_) => action());
    _lock = result.then((_) {}, onError: (_) {});
    return result;
  }

  @override
  Future<Set<RemoteFile>?> listFiles() => _locked(() async {
    try {
      await _reindex();
    } on SocketException catch (e, st) {
      log.warning('listFiles: Network error: $e', e, st);
      return null;
    } catch (e, st) {
      log.severe('listFiles: $e', e, st);
      return null;
    }
    return {for (final entry in _files.values) entry.file};
  });

  /// Lists every file Saber made in Drive and works out their paths.
  Future<void> _reindex() async {
    final all = <drive.File>[];
    String? pageToken;
    do {
      final page = await api.files.list(
        q: 'trashed = false',
        spaces: 'drive',
        pageSize: 1000,
        pageToken: pageToken,
        $fields:
            'nextPageToken, '
            'files(id, name, mimeType, parents, size, modifiedTime, createdTime)',
      );
      all.addAll(page.files ?? const []);
      pageToken = page.nextPageToken;
    } while (pageToken != null);

    final byId = {for (final file in all) file.id!: file};

    // The root is a `Saber` folder not inside another of our folders,
    // i.e. in My Drive. If there are several, the oldest.
    final roots =
        all
            .where(
              (f) =>
                  f.mimeType == folderMimeType &&
                  f.name == RemoteStore.root &&
                  !(f.parents ?? const []).any(byId.containsKey),
            )
            .toList()
          ..sort(
            (a, b) => (a.createdTime ?? DateTime(0)).compareTo(
              b.createdTime ?? DateTime(0),
            ),
          );

    _folders.clear();
    _files.clear();
    _indexedAt = DateTime.now();
    if (roots.isEmpty) return;
    final rootId = roots.first.id!;

    final pathCache = <String, String?>{rootId: RemoteStore.root};
    String? pathOf(String id, [int depth = 0]) {
      if (pathCache.containsKey(id)) return pathCache[id];
      final file = byId[id];
      final parentId = file?.parents?.firstOrNull;
      if (file == null || parentId == null || depth > 64) {
        return pathCache[id] = null;
      }
      final parentPath = pathOf(parentId, depth + 1);
      return pathCache[id] = parentPath == null
          ? null
          : '$parentPath/${file.name}';
    }

    for (final file in all) {
      final path = pathOf(file.id!);
      if (path == null) continue;
      if (file.mimeType == folderMimeType) {
        _folders.putIfAbsent(path, () => file.id!);
        continue;
      }
      final remoteFile = RemoteFile(
        path: path,
        size: int.tryParse(file.size ?? ''),
        lastModified: file.modifiedTime,
      );
      final existing = _files[path];
      // Duplicates (e.g. made on two devices at once): keep the newest.
      if (existing != null &&
          (existing.file.lastModified ?? DateTime(0)).isAfter(
            remoteFile.lastModified ?? DateTime(0),
          )) {
        continue;
      }
      _files[path] = (id: file.id!, file: remoteFile);
    }
  }

  Future<void> _reindexIfStale() async {
    final indexedAt = _indexedAt;
    if (indexedAt == null ||
        DateTime.now().difference(indexedAt) > indexLifetime) {
      await _locked(_reindex);
    }
  }

  @override
  Future<RemoteFile?> stat(String path, {bool fresh = false}) async {
    if (fresh) return _statFresh(path);
    try {
      await _reindexIfStale();
    } catch (e, st) {
      log.warning('stat: $e', e, st);
    }
    return _files[path]?.file;
  }

  /// Asks Drive about the file at [path] now: just that file if it's
  /// known, otherwise by listing everything again.
  Future<RemoteFile?> _statFresh(String path) async {
    final known = _files[path];
    if (known == null) {
      await _locked(_reindex);
      return _files[path]?.file;
    }
    final file = await api.files.get(
      known.id,
      $fields: 'id, size, modifiedTime, trashed',
    ) as drive.File;
    if (file.trashed ?? false) {
      _files.remove(path);
      return null;
    }
    final remoteFile = RemoteFile(
      path: path,
      size: int.tryParse(file.size ?? ''),
      lastModified: file.modifiedTime,
    );
    _files[path] = (id: known.id, file: remoteFile);
    return remoteFile;
  }

  @override
  Future<Uint8List?> download(String path) async {
    await _reindexIfStale();
    var entry = _files[path];
    if (entry == null) {
      await _locked(_reindex);
      entry = _files[path];
      if (entry == null) return null;
    }
    return downloadById(entry.id);
  }

  /// The contents of the Drive file with this [id].
  Future<Uint8List> downloadById(String id) async {
    final media = await api.files.get(
      id,
      downloadOptions: drive.DownloadOptions.fullMedia,
    ) as drive.Media;
    final builder = BytesBuilder(copy: false);
    await media.stream.forEach(builder.add);
    return builder.takeBytes();
  }

  /// The versions Drive has kept of the file at [path], oldest first; the
  /// last is the current one. Empty if there's no such file.
  Future<List<DriveRevision>> revisions(String path) async {
    await _reindexIfStale();
    final entry = _files[path];
    if (entry == null) return const [];
    final revisions = <DriveRevision>[];
    String? pageToken;
    do {
      final page = await api.revisions.list(
        entry.id,
        pageSize: 200,
        pageToken: pageToken,
        $fields:
            'nextPageToken, '
            'revisions(id, modifiedTime, size, mimeType, md5Checksum)',
      );
      for (final revision in page.revisions ?? const <drive.Revision>[]) {
        final time = revision.modifiedTime;
        if (revision.id == null || time == null) continue;
        revisions.add(
          DriveRevision(
            fileId: entry.id,
            id: revision.id!,
            time: time,
            size: int.tryParse(revision.size ?? '') ?? 0,
            mimeType: revision.mimeType,
            md5: revision.md5Checksum,
          ),
        );
      }
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return revisions..sort((a, b) => a.time.compareTo(b.time));
  }

  /// The contents of the file as it was in [revision].
  Future<Uint8List> downloadRevision(DriveRevision revision) async {
    final media = await api.revisions.get(
      revision.fileId,
      revision.id,
      downloadOptions: drive.DownloadOptions.fullMedia,
    ) as drive.Media;
    final builder = BytesBuilder(copy: false);
    await media.stream.forEach(builder.add);
    return builder.takeBytes();
  }

  /// The app property that marks files emailed to Saber.
  static const inboxKey = 'saberInbox';

  /// Files emailed to Saber, oldest first.
  ///
  /// An email worker, signed in with Saber's own Google client, puts them
  /// in a `Saber Inbox` folder (outside the `Saber` folder, so they're
  /// never synced as they are) with the app properties `saberInbox: 1`
  /// and, if the email had a subject, `title`.
  Future<List<InboxFile>> listInbox() async {
    final inbox = <InboxFile>[];
    String? pageToken;
    do {
      final page = await api.files.list(
        q:
            "appProperties has { key='$inboxKey' and value='1' } "
            'and trashed = false',
        spaces: 'drive',
        pageSize: 100,
        pageToken: pageToken,
        $fields:
            'nextPageToken, '
            'files(id, name, mimeType, appProperties, createdTime)',
      );
      for (final file in page.files ?? const <drive.File>[]) {
        if (file.mimeType == folderMimeType) continue;
        if (file.appProperties?[inboxKey] != '1') continue;
        inbox.add(
          InboxFile(
            id: file.id!,
            name: file.name ?? '',
            title: file.appProperties?['title'],
            created: file.createdTime,
          ),
        );
      }
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    inbox.sort(
      (a, b) => (a.created ?? DateTime(0)).compareTo(b.created ?? DateTime(0)),
    );
    return inbox;
  }

  /// Deletes the Drive file with this [id] for good.
  Future<void> deleteById(String id) => api.files.delete(id);

  @override
  Future<void> upload(String path, Uint8List bytes, {DateTime? lastModified}) =>
      _locked(() async {
        if (_indexedAt == null) await _reindex();
        final modified = (lastModified ?? DateTime.now()).toUtc();
        final media = drive.Media(Stream.value(bytes), bytes.length);
        const fields = 'id, size, modifiedTime';
        final existing = _files[path];
        final drive.File saved;
        if (existing != null) {
          saved = await api.files.update(
            drive.File(modifiedTime: modified),
            existing.id,
            uploadMedia: media,
            $fields: fields,
          );
        } else {
          final slash = path.lastIndexOf('/');
          final parentId = await _ensureFolder(path.substring(0, slash));
          saved = await api.files.create(
            drive.File(
              name: path.substring(slash + 1),
              parents: [parentId],
              modifiedTime: modified,
            ),
            uploadMedia: media,
            $fields: fields,
          );
        }
        _files[path] = (
          id: saved.id ?? existing!.id,
          file: RemoteFile(
            path: path,
            size: int.tryParse(saved.size ?? '') ?? bytes.length,
            lastModified: saved.modifiedTime ?? modified,
          ),
        );
      });

  /// The id of the folder at [path], making it (and its parents) if needed.
  Future<String> _ensureFolder(String path) async {
    final known = _folders[path];
    if (known != null) return known;
    final slash = path.lastIndexOf('/');
    final parents = slash < 0
        ? null // the root folder goes in My Drive
        : [await _ensureFolder(path.substring(0, slash))];
    final folder = await api.files.create(
      drive.File(
        name: path.substring(slash + 1),
        mimeType: folderMimeType,
        parents: parents,
      ),
      $fields: 'id',
    );
    return _folders[path] = folder.id!;
  }
}

/// One version of a file in Drive.
class DriveRevision {
  const new({
    required this.fileId,
    required this.id,
    required this.time,
    required this.size,
    this.mimeType,
    this.md5,
  });

  final String fileId;
  final String id;

  /// When it was uploaded.
  final DateTime time;

  /// In bytes; 0 if the file was deleted (see [RemoteFile.size]).
  final int size;

  /// Worked out by Drive from the contents, unless they're encrypted.
  final String? mimeType;
  final String? md5;
}

/// A file emailed to Saber, waiting in the Drive inbox.
class InboxFile {
  const new({required this.id, required this.name, this.title, this.created});

  final String id;

  /// The file's name, e.g. `scan.pdf`.
  final String name;

  /// The email's subject, if it had one.
  final String? title;

  final DateTime? created;
}

/// Signing in to Google, with the OAuth client given at build time:
/// `--dart-define-from-file=google_oauth.json`, holding
/// `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` (a Desktop app client).
abstract class GoogleDriveAuth {
  static final log = Logger('GoogleDriveAuth');

  static const _clientId = String.fromEnvironment('GOOGLE_CLIENT_ID');
  static const _clientSecret = String.fromEnvironment('GOOGLE_CLIENT_SECRET');

  /// Whether this build can sign in to Google.
  static bool get configured => _clientId.isNotEmpty;

  static final clientId = ClientId(_clientId, _clientSecret);
  static const scopes = [drive.DriveApi.driveFileScope];

  static AutoRefreshingAuthClient? _client;
  static GoogleDriveStore? _store;

  /// Signs in through the browser: Google's page opens, and when the user
  /// allows access it sends them back to Saber (on this device). Saves
  /// the login, and the account's email in [stows.googleEmail].
  static Future<void> signIn() async {
    final base = http.Client();
    try {
      final credentials = await GoogleSignInFlow(
        clientId: clientId,
        scopes: scopes,
        client: base,
        openBrowser: (url) => launchUrl(url, mode: .externalApplication),
      ).run();
      stows.googleCredentials.value = jsonEncode(credentials.toJson());
      _closeClient();
      final api = drive.DriveApi(client()!);
      final about = await api.about.get($fields: 'user(emailAddress)');
      stows.googleEmail.value = about.user?.emailAddress ?? '';
    } finally {
      base.close();
    }
  }

  static void signOut() {
    _closeClient();
    stows.googleCredentials.value = '';
    stows.googleEmail.value = '';
    stows.googleDriveEncrypted.value = false;
    stows.encPassword.value = '';
    stows.key.value = '';
    stows.iv.value = '';
  }

  /// An HTTP client that signs requests, renewing the login as needed;
  /// null if not signed in.
  static AutoRefreshingAuthClient? client() {
    if (_client != null) return _client;
    final saved = stows.googleCredentials.value;
    if (saved.isEmpty) return null;
    final AccessCredentials credentials;
    try {
      credentials = AccessCredentials.fromJson(
        (jsonDecode(saved) as Map).cast<String, dynamic>(),
      );
    } catch (e, st) {
      log.warning('Saved Google login is unreadable', e, st);
      return null;
    }
    final client = autoRefreshingClient(clientId, credentials, http.Client());
    client.credentialUpdates.listen((updated) {
      if (identical(_client, client)) {
        stows.googleCredentials.value = jsonEncode(updated.toJson());
      }
    });
    return _client = client;
  }

  /// The store for the signed-in account, or null if not signed in.
  static GoogleDriveStore? store() {
    final encrypted = stows.googleDriveEncrypted.value;
    final store = _store;
    if (store != null && store.encrypted == encrypted && _client != null) {
      return store;
    }
    final client = GoogleDriveAuth.client();
    if (client == null) return null;
    return _store = GoogleDriveStore(
      drive.DriveApi(client),
      encrypted: encrypted,
    );
  }

  static void _closeClient() {
    _client?.close();
    _client = null;
    _store = null;
  }
}
