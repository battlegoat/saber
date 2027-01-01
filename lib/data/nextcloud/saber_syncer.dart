import 'dart:convert';
import 'dart:io';

import 'package:abstract_sync/abstract_sync.dart';
import 'package:collection/collection.dart';
import 'package:encrypt/encrypt.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:nextcloud/nextcloud.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/nextcloud/errors.dart';
import 'package:saber/data/nextcloud/nextcloud_client_extension.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/sync/google_drive_store.dart';
import 'package:saber/data/sync/inbox_importer.dart';
import 'package:saber/data/sync/pinned_notes_sync.dart';
import 'package:saber/data/sync/remote_store.dart';
import 'package:saber/data/sync/sync_versions.dart';
import 'package:saber/data/sync/webdav_store.dart';
import 'package:saber/pages/editor/editor.dart';
import 'package:worker_manager/worker_manager.dart';

final syncer = Syncer<SaberSyncInterface, SaberSyncFile, File, RemoteFile>(
  const SaberSyncInterface(),
  failureTimeout: const Duration(seconds: 4),
);

class const SaberSyncInterface()
    extends AbstractSyncInterface<SaberSyncFile, File, RemoteFile> {
  static final log = Logger('SaberSyncInterface');

  @override
  bool areRemoteFilesEqual(RemoteFile a, RemoteFile b) => a.path == b.path;

  @override
  bool areLocalFilesEqual(File a, File b) => a.path == b.path;

  @override
  Future<List<SaberSyncFile>> findLocalChanges() async {
    for (var tries = 0; tries < 10 && remoteFiles.isEmpty; ++tries) {
      // Wait for [findRemoteChanges] to populate [remoteFiles]
      await Future.delayed(const Duration(milliseconds: 200));
    }

    final syncFiles = <SaberSyncFile>[];
    await for (final localFile in FileManager.getRootDirectory().list(
      recursive: true,
    )) {
      if (localFile is! File) continue;

      final syncFile = await getSyncFileFromLocalFile(localFile);

      final bestFile = await getBestFile(
        syncFile,
        onLocalFileNotFound: .local,
        onEqualFiles: .remote,
      );
      switch (bestFile) {
        case .local:
          syncFiles.add(syncFile);
        case .remote:
          // Remote file is newer, do nothing
          break;
      }
    }
    return syncFiles;
  }

  @override
  Future<List<SaberSyncFile>> findRemoteChanges() async {
    if (store == null) return const [];

    // Files emailed to Saber become notebooks, which then upload as usual.
    final currentStore = store;
    if (currentStore is GoogleDriveStore) {
      try {
        await InboxImporter.run(currentStore);
      } catch (e, st) {
        log.warning('Failed to check the email inbox: $e', e, st);
      }
    }

    // Pins made on other devices, and this one's, shared.
    await PinnedNotesSync.sync();

    remoteFiles = await findRemoteFiles();
    if (remoteFiles.isEmpty) return const [];

    final List<SaberSyncFile> changedFiles = await Future.wait(
      remoteFiles.map((remoteFile) async {
        final SaberSyncFile syncFile;
        try {
          syncFile = await getSyncFileFromRemoteFile(remoteFile);
        } catch (e, st) {
          log.warning('Failed to get sync file from remote file: $e', e, st);
          return null;
        }

        final bestFile = await getBestFile(
          syncFile,
          onLocalFileNotFound: .remote,
          onEqualFiles: .local,
        );
        switch (bestFile) {
          case .local:
            // Local file is newer, do nothing
            return null;
          case .remote:
            // Remote file is newer or doesn't exist locally

            final remotelyDeleted = syncFile.remoteFile!.size! <= 0;
            final locallyDeleted = stows.fileSyncAlreadyDeleted.value.contains(
              syncFile.relativeLocalPath,
            );
            if (remotelyDeleted && locallyDeleted) break;

            return syncFile;
        }
      }),
    ).then((list) => list.nonNulls.toList());

    // Before anything is overwritten: notes changed both here and in the
    // store keep this device's copy as a separate note.
    for (final syncFile in changedFiles) {
      if ((syncFile.remoteFile?.size ?? 0) <= 0) continue;
      await keepConflictingCopy(syncFile.relativeLocalPath, uploading: false);
    }

    // Prioritize note.sbn2.p over note.sbn2 (so the preview is updated first)
    final previewSyncFiles = changedFiles
        .where((syncFile) => syncFile.localFile.path.endsWith('.p'))
        .toList(growable: false);
    for (final previewSyncFile in previewSyncFiles) {
      final previewSyncFileIndex = changedFiles.indexOf(previewSyncFile);
      final mainSyncFileIndex = changedFiles.indexWhere(
        (syncFile) =>
            syncFile.localFile.path ==
            previewSyncFile.localFile.path.substring(
              0,
              previewSyncFile.localFile.path.length - 2,
            ),
      );
      if (previewSyncFileIndex <= -1 || mainSyncFileIndex <= -1) continue;

      if (previewSyncFileIndex >= mainSyncFileIndex) {
        changedFiles
          ..removeAt(previewSyncFileIndex)
          ..insert(mainSyncFileIndex, previewSyncFile);
      } else {
        changedFiles
          ..removeAt(previewSyncFileIndex)
          ..insert(mainSyncFileIndex - 1, previewSyncFile);
      }
    }

    return changedFiles;
  }

  @override
  Future<SaberSyncFile> getSyncFileFromLocalFile(File localFile) async {
    final relativePath = localFile.path
        .substring(FileManager.documentsDirectory.length)
        // Compensate for Windows using backslashes
        .replaceAll(Platform.pathSeparator, '/');

    assert(relativePath.startsWith('/'));
    final remotePath = await remotePathOf(relativePath);

    final remoteFile = await getRemoteFile(remotePath);

    return SaberSyncFile(
      remoteFile: remoteFile,
      remotePath: remotePath,
      localFile: localFile,
    );
  }

  @override
  Future<SaberSyncFile> getSyncFileFromRemoteFile(RemoteFile remoteFile) async {
    final relativeLocalPath = await localPathOf(remoteFile.path);
    if (relativeLocalPath == null)
      throw Exception('Not a synced note: ${remoteFile.path}');
    final localFile = FileManager.getFile(relativeLocalPath);

    return SaberSyncFile(remoteFile: remoteFile, localFile: localFile);
  }

  @override
  Future<Uint8List> downloadRemoteFile(SaberSyncFile file) async {
    if (file.localFile.path.endsWith(RemoteStore.configFileName)) {
      // Config file changed
      try {
        await SaberSyncInterface.store?.loadEncryptionKey(
          generateKeyIfMissing: false,
        );
      } on EncLoginFailure {
        // enc password has changed since the user last logged in, so log out
        stows.encPassword.value = '';
        stows.key.value = '';
        stows.iv.value = '';
      }
      return Uint8List(0);
    } else if (file.remoteFile?.size == 0) {
      // Deleted file, handle in [writeLocalFile]
      return Uint8List(0);
    }

    final store = SaberSyncInterface.store;
    if (store == null)
      throw Exception('Tried to download file without being logged in');

    return await store.download(file.remotePath) ?? Uint8List(0);
  }

  @override
  Future<void> writeLocalFile(
    SaberSyncFile file,
    // ignore: avoid_renaming_method_parameters
    Uint8List encryptedBytes, {
    @visibleForTesting bool awaitWrite = false,
  }) async {
    if (file.localFile.path.endsWith(RemoteStore.configFileName)) {
      // Config file changed, already handled in [downloadRemoteFile]
      return;
    }

    if (encryptedBytes.isEmpty) {
      // Remote file was deleted
      await FileManager.deleteFile(file.relativeLocalPath, alsoUpload: false);
      SyncVersions.forget(file.relativeLocalPath);
      stows.fileSyncAlreadyDeleted.value.add(file.relativeLocalPath);
      stows.fileSyncAlreadyDeleted.notifyListeners();
      return;
    }

    final decryptedData = await decrypt(
      encryptedBytes,
      localPath: file.localFile.path,
    );
    assert(
      decryptedData.isNotEmpty,
      'Decrypted data is empty but encryptedBytes.length is ${encryptedBytes.length}',
    );
    await FileManager.writeFile(
      file.relativeLocalPath,
      decryptedData,
      awaitWrite: awaitWrite,
      alsoUpload: false,
      // Local file should have the same last modified date as remote
      lastModified: file.remoteFile?.lastModified,
    );
    final remoteTime = file.remoteFile?.lastModified;
    if (remoteTime != null) {
      SyncVersions.record(
        file.relativeLocalPath,
        local: remoteTime,
        remote: remoteTime,
      );
    }
  }

  /// [bytes] from the store, decrypted if the store is encrypted.
  /// [localPath] is where they go (its extension decides the format).
  static Future<Uint8List> decrypt(
    Uint8List bytes, {
    required String localPath,
  }) async {
    final store = SaberSyncInterface.store;
    if (store == null)
      throw Exception('Tried to decrypt file without being logged in');
    if (!store.encrypted) return bytes;

    final encrypter = SyncEncryption.encrypter;
    final iv = IV.fromBase64(stows.iv.value);
    return await workerManager.execute(
      localPath.endsWith(Editor.extensionOldJson)
          ? () async {
              final encrypted = utf8.decode(bytes.cast<int>());
              final decrypted = encrypter.decrypt64(encrypted, iv: iv);
              return utf8.encode(decrypted);
            }
          : () async {
              final encrypted = Encrypted(bytes);
              final decrypted = encrypter.decryptBytes(encrypted, iv: iv);
              return Uint8List.fromList(decrypted);
            },
      priority: WorkPriority.highRegular,
    );
  }

  @override
  Future<Uint8List> readLocalFile(SaberSyncFile file) async {
    final decryptedBytes = file.localFile.existsSync()
        ? await file.localFile.readAsBytes()
        : Uint8List(0);
    if (decryptedBytes.isEmpty) {
      // deleted file, handle in [uploadRemoteFile]
      return decryptedBytes;
    }

    final store = SaberSyncInterface.store;
    if (store == null)
      throw Exception('Tried to encrypt file without being logged in');
    if (!store.encrypted) return decryptedBytes;

    final encrypter = SyncEncryption.encrypter;
    final iv = IV.fromBase64(stows.iv.value);

    final encryptedData = await workerManager.execute(
      file.localFile.path.endsWith(Editor.extensionOldJson)
          ? () async {
              final decrypted = utf8.decode(decryptedBytes);
              final encrypted = encrypter.encrypt(decrypted, iv: iv);
              return utf8.encode(encrypted.base64);
            }
          : () async {
              final decrypted = decryptedBytes;
              final encrypted = encrypter.encryptBytes(decrypted, iv: iv);
              return encrypted.bytes;
            },
      priority: WorkPriority.highRegular,
    );

    return encryptedData;
  }

  @override
  Future<void> uploadRemoteFile(
    SaberSyncFile file,
    // ignore: avoid_renaming_method_parameters
    Uint8List encryptedBytes,
  ) async {
    DateTime lastModified;
    DateTime? localTime;
    try {
      lastModified = localTime = file.localFile.lastModifiedSync();
    } on FileSystemException {
      lastModified = DateTime.now();
    }
    if (lastModified.isBefore(stows.fileSyncResyncEverythingDate.value)) {
      lastModified = stows.fileSyncResyncEverythingDate.value;
    }

    final store = SaberSyncInterface.store;
    if (store == null)
      throw Exception('Tried to upload file without being logged in');

    // Before the store's copy is overwritten: if the note was changed
    // there too, keep that copy as a separate note.
    if (encryptedBytes.isNotEmpty) {
      await keepConflictingCopy(file.relativeLocalPath, uploading: true);
    }

    await store.upload(
      file.remotePath,
      encryptedBytes,
      lastModified: lastModified,
    );
    if (encryptedBytes.isEmpty || localTime == null) {
      SyncVersions.forget(file.relativeLocalPath);
    } else {
      SyncVersions.record(
        file.relativeLocalPath,
        local: localTime,
        remote: lastModified,
      );
    }
  }

  static NextcloudClient? _client;
  static NextcloudClient? get client {
    if (_client?.authentications?.isEmpty ?? true) {
      _client = NextcloudClientExtension.withSavedDetails();
    }
    return _client;
  }

  static WebDavStore? _webDavStore;

  /// For tests: syncs with this store instead.
  @visibleForTesting
  static RemoteStore? storeOverride;

  /// Where notes are synced to: Google Drive if signed in to Google,
  /// otherwise Nextcloud; null if neither.
  static RemoteStore? get store {
    if (storeOverride != null) return storeOverride;
    if (stows.googleCredentials.value.isNotEmpty) {
      return GoogleDriveAuth.store();
    }
    final client = SaberSyncInterface.client;
    if (client == null) return null;
    if (!identical(_webDavStore?.client, client)) {
      _webDavStore = WebDavStore(client);
    }
    return _webDavStore;
  }

  /// Forgets what's known about remote files, e.g. after signing in or
  /// out, or changing whether notes are encrypted.
  static void clearCaches() {
    remoteFiles = {};
    _encryptMap.clear();
    _decryptMap.clear();
    _checkedNotes.clear();
    SyncVersions.clear();
  }

  /// Times closer than this count as the same.
  static const _sameTime = Duration(milliseconds: 500);
  static bool _differ(DateTime a, DateTime b) =>
      a.difference(b).abs() >= _sameTime;

  /// The note that the file at [relativePath] belongs to: the file itself,
  /// or for an asset (`note.sbn2.0`, `note.sbn2.p`) its note.
  static String noteOf(String relativePath) {
    relativePath = relativePath.replaceAll(r'\', '/');
    if (!FileManager.assetFileRegex.hasMatch(relativePath)) return relativePath;
    return relativePath.substring(0, relativePath.lastIndexOf('.'));
  }

  static bool _isNote(String relativePath) =>
      relativePath.endsWith(Editor.extension) ||
      relativePath.endsWith(Editor.extensionOldJson);

  /// Notes already checked for a conflict, with the store's version that
  /// was checked, so each of a note's files doesn't check (and copy) again.
  static final _checkedNotes = <String, DateTime>{};

  /// Called before a file of a note is downloaded ([uploading] false) or
  /// uploaded: if the note changed both on this device and in the store
  /// since they last matched, the copy about to be overwritten is kept
  /// as a separate note, "(conflicted copy)", with its pictures.
  ///
  /// Without a record of when they last matched (e.g. the first sync on
  /// this device), it's a conflict if the two copies differ.
  @visibleForTesting
  static Future<void> keepConflictingCopy(
    String relativePath, {
    required bool uploading,
  }) async {
    final notePath = noteOf(relativePath);
    if (!_isNote(notePath)) return;
    final localNote = FileManager.getFile(notePath);
    if (!localNote.existsSync()) return;
    final remotePath = await remotePathOf(notePath);
    final RemoteFile? remoteNote;
    if (uploading) {
      // Check the store now: another device may have just changed it.
      try {
        remoteNote = await SaberSyncInterface.store?.stat(
          remotePath,
          fresh: true,
        );
      } catch (e, st) {
        log.warning('Could not check $remotePath for a conflict: $e', e, st);
        return;
      }
    } else {
      remoteNote = await _getRemoteFileStatic(remotePath);
    }
    final remoteTime = remoteNote?.lastModified;
    if (remoteNote == null || remoteTime == null || (remoteNote.size ?? 0) <= 0)
      return;

    final checked = _checkedNotes[notePath];
    if (checked != null && !_differ(checked, remoteTime)) return;
    _checkedNotes[notePath] = remoteTime;

    final localTime = localNote.lastModifiedSync();
    if (!_differ(localTime, remoteTime)) return;

    final base = SyncVersions.of(notePath);
    final bool conflict;
    if (base != null) {
      conflict =
          _differ(localTime, base.local) && _differ(remoteTime, base.remote);
    } else {
      final store = SaberSyncInterface.store;
      final remoteBytes = await store?.download(remoteNote.path);
      if (remoteBytes == null || remoteBytes.isEmpty) return;
      final decrypted = await decrypt(remoteBytes, localPath: notePath);
      conflict = !listEquals(decrypted, await localNote.readAsBytes());
    }
    if (!conflict) return;

    log.info(
      'Sync conflict on $notePath: keeping '
      '${uploading ? "the store's" : "this device's"} copy separately',
    );
    if (uploading) {
      await _keepRemoteCopy(notePath);
    } else {
      await _keepLocalCopy(notePath);
    }
  }

  /// Where a conflicted copy of [notePath] goes: a new name beside it.
  static Future<String> _conflictPathFor(String notePath) {
    final ext = notePath.endsWith(Editor.extension)
        ? Editor.extension
        : Editor.extensionOldJson;
    final name = notePath.substring(0, notePath.length - ext.length);
    return FileManager.suffixFilePathToMakeItUnique(
      '$name (conflicted copy)$ext',
    );
  }

  /// Whether [path] is [notePath] or one of its assets.
  static bool _isPartOf(String path, String notePath) =>
      path == notePath ||
      (path.startsWith('$notePath.') &&
          FileManager.assetFileRegex.hasMatch(path));

  /// Copies this device's [notePath] (and its assets) to a new name.
  static Future<void> _keepLocalCopy(String notePath) async {
    final copyPath = await _conflictPathFor(notePath);
    final dir = FileManager.getFile(notePath).parent;
    final parts = <String>[];
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final rel =
          notePath.substring(0, notePath.lastIndexOf('/') + 1) +
          entity.uri.pathSegments.last;
      if (_isPartOf(rel, notePath)) parts.add(rel);
    }
    // Assets first, so the note opens complete.
    parts.sort((a, b) => a == notePath ? 1 : (b == notePath ? -1 : 0));
    for (final part in parts) {
      final bytes = await FileManager.getFile(part).readAsBytes();
      if (bytes.isEmpty) continue;
      await FileManager.writeFile(
        copyPath + part.substring(notePath.length),
        bytes,
        awaitWrite: true,
      );
    }
  }

  /// Downloads the store's [notePath] (and its assets) to a new name.
  static Future<void> _keepRemoteCopy(String notePath) async {
    final store = SaberSyncInterface.store;
    if (store == null) return;
    final copyPath = await _conflictPathFor(notePath);
    final listed = await store.listFiles();
    if (listed != null) remoteFiles = listed;
    final parts = <(String, RemoteFile)>[];
    for (final remoteFile in remoteFiles) {
      if ((remoteFile.size ?? 0) <= 0) continue;
      final local = await localPathOf(remoteFile.path);
      if (local != null && _isPartOf(local, notePath)) {
        parts.add((local, remoteFile));
      }
    }
    // Assets first, so the note opens complete.
    parts.sort((a, b) => a.$1 == notePath ? 1 : (b.$1 == notePath ? -1 : 0));
    for (final (local, remoteFile) in parts) {
      final bytes = await store.download(remoteFile.path);
      if (bytes == null || bytes.isEmpty) continue;
      await FileManager.writeFile(
        copyPath + local.substring(notePath.length),
        await decrypt(bytes, localPath: local),
        awaitWrite: true,
      );
    }
  }

  /// Where the note (or asset) at [relativeLocalPath] goes in the store:
  /// under an encrypted name, or its own path.
  static Future<String> remotePathOf(String relativeLocalPath) async {
    final store = SaberSyncInterface.store;
    if (store != null && !store.encrypted) {
      return '${RemoteStore.root}$relativeLocalPath';
    }
    final encryptedName = await encryptPath(relativeLocalPath);
    return '${RemoteStore.root}/$encryptedName$encExtension';
  }

  /// The local path of the file at [remotePath] in the store, or null if
  /// it isn't a synced note (or asset).
  static Future<String?> localPathOf(String remotePath) async {
    final store = SaberSyncInterface.store;
    if (store != null && !store.encrypted) {
      const prefix = '${RemoteStore.root}/';
      if (!remotePath.startsWith(prefix)) return null;
      if (remotePath.endsWith(encExtension) ||
          remotePath == RemoteStore.configPath ||
          _ignoredFiles.any(remotePath.endsWith)) {
        return null;
      }
      return remotePath.substring(RemoteStore.root.length);
    }
    return decryptPath(remotePath);
  }

  /// A list of remote files from server,
  /// used to speed up [getSyncFileFromLocalFile].
  ///
  /// This is set in [findRemoteFiles], and may be empty
  /// or incomplete if [findRemoteFiles] has not been called recently.
  static var remoteFiles = <RemoteFile>{};

  /// A cache map to encrypt file paths.
  /// e.g. '/path/to/file.sbn2' -> 'L3BhdGgvdG8vZmlsZS5zYm4y'
  ///
  /// Use [encryptPath] to encrypt a path instead of accessing this directly.
  static final _encryptMap = <String, String>{};

  /// A cache map to decrypt file paths.
  /// e.g. 'L3BhdGgvdG8vZmlsZS5zYm4y' -> '/path/to/file.sbn2'
  ///
  /// Use [decryptPath] to decrypt a path instead of accessing this directly.
  static final _decryptMap = <String, String>{};

  static Future<Set<RemoteFile>> findRemoteFiles() async {
    final store = SaberSyncInterface.store;
    if (store == null) return {};
    return await store.listFiles() ?? {};
  }

  static Future<String> encryptPath(String path) async {
    if (_encryptMap.containsKey(path)) return _encryptMap[path]!;

    if (store == null)
      throw Exception('Tried to encrypt path without being logged in');

    final encrypter = SyncEncryption.encrypter;
    final iv = IV.fromBase64(stows.iv.value);

    final encrypted = await workerManager.execute(
      () => encrypter.encrypt(path, iv: iv).base16,
      priority: WorkPriority.veryHigh,
    );

    _encryptMap[path] = encrypted;
    _decryptMap[encrypted] = path;
    return encrypted;
  }

  static Future<String?> decryptPath(String path) async {
    // Ignore README.md and other ignored files
    if (_ignoredFiles.any(path.endsWith)) return null;

    final String encryptedName;
    if (path.endsWith(encExtension)) {
      // File name without extension
      encryptedName = path.substring(
        path.lastIndexOf('/') + 1,
        path.length - encExtension.length,
      );
    } else if (path.endsWith(RemoteStore.configPath)) {
      // Config file is a special case, it's not encrypted
      return '/${RemoteStore.configFileName}';
    } else {
      log.info('remote file not in recognised encrypted format: $path');
      return null;
    }

    if (_decryptMap.containsKey(encryptedName))
      return _decryptMap[encryptedName]!;

    if (store == null)
      throw Exception('Tried to decrypt path without being logged in');

    final encrypter = SyncEncryption.encrypter;
    final iv = IV.fromBase64(stows.iv.value);

    var decrypted = await workerManager.execute(
      () => encrypter.decrypt16(encryptedName, iv: iv),
      priority: WorkPriority.veryHigh,
    );

    // Mitigates a bug where files got imported starting with `null/` instead of `/`.
    if (decrypted.startsWith('null/')) {
      decrypted = decrypted.substring('null/'.length - 1);
    }

    _encryptMap[decrypted] = encryptedName;
    _decryptMap[encryptedName] = decrypted;
    return decrypted;
  }

  /// Returns the best file to keep, local or remote.
  ///
  /// If the local file doesn't exist, [onLocalFileNotFound] is returned.
  ///
  /// If the remote and local files have the same last modified date,
  /// [onEqualFiles] is returned.
  static Future<BestFile> getBestFile(
    SaberSyncFile file, {
    required BestFile onLocalFileNotFound,
    required BestFile onEqualFiles,
    bool preferCache = true,
  }) async {
    if (!file.localFile.existsSync()) {
      // We either have a new remote file or a deleted local file
      return onLocalFileNotFound;
    }

    // get remote file
    file.remoteFile = await _getRemoteFileStatic(
      file.remotePath,
      preferCache: preferCache,
    );
    if (file.remoteFile == null) {
      // Remote file doesn't exist, keep local
      return .local;
    }

    final lastModifiedRemote = file.remoteFile!.lastModified;
    if (lastModifiedRemote == null) {
      // Remote file doesn't exist, keep local
      return .local;
    } else if (lastModifiedRemote.isBefore(
      stows.fileSyncResyncEverythingDate.value,
    )) {
      // If we've prompted a full resync at [resyncEverythingDate],
      // keep the local file if it was modified before [resyncEverythingDate]
      return .local;
    }

    // File exists locally, check if it's newer than the remote file
    final lastModifiedLocal = file.localFile.lastModifiedSync();
    if (lastModifiedRemote.difference(lastModifiedLocal).abs() <
        const Duration(milliseconds: 500)) {
      SyncVersions.record(
        file.relativeLocalPath,
        local: lastModifiedLocal,
        remote: lastModifiedRemote,
      );
      return onEqualFiles;
    } else if (lastModifiedRemote.isAfter(lastModifiedLocal)) {
      return .remote;
    } else {
      return .local;
    }
  }

  Future<RemoteFile?> getRemoteFile(
    String remotePath, {
    bool preferCache = true,
  }) => _getRemoteFileStatic(remotePath, preferCache: preferCache);

  static Future<RemoteFile?> _getRemoteFileStatic(
    String remotePath, {
    bool preferCache = true,
  }) async {
    final cachedRemoteFile = remoteFiles.firstWhereOrNull(
      (remoteFile) => remoteFile.path == remotePath,
    );
    if (preferCache && cachedRemoteFile != null) return cachedRemoteFile;

    final webDavFile = await _getRemoteFileUncached(remotePath);
    if (webDavFile != null) {
      remoteFiles
        ..remove(cachedRemoteFile)
        ..add(webDavFile);
    }
    return webDavFile ?? cachedRemoteFile;
  }

  static Future<RemoteFile?> _getRemoteFileUncached(String remotePath) async {
    final store = SaberSyncInterface.store;
    if (store == null) return null;
    try {
      return await store.stat(remotePath);
    } catch (e, st) {
      log.fine('Remote file not found for $remotePath: $e', e, st);
      return null;
    }
  }

  /// the file extension of an encrypted base64 note
  static const encExtension = '.sbe';

  /// List of files to ignore on the server.
  /// Prefixed with a slash so we can use [filePath.endsWith]
  static const _ignoredFiles = <String>[
    '/Readme.md',
    '/${PinnedNotesSync.fileName}',
  ];
}

class SaberSyncFile extends AbstractSyncFile<File, RemoteFile> {
  late final relativeLocalPath = localFile.path.substring(
    FileManager.documentsDirectory.length,
  );

  late String remotePath;

  new({required super.remoteFile, String? remotePath, required super.localFile})
    : assert(
        remotePath != null || remoteFile != null,
        'At least one of remotePath or remoteFile must be provided',
      ) {
    this.remotePath = remotePath ?? remoteFile!.path;
  }

  static Future<SaberSyncFile> relative(String relativeFilePath) {
    final localFile = FileManager.getFile(relativeFilePath);
    return const SaberSyncInterface().getSyncFileFromLocalFile(localFile);
  }

  @override
  String toString() =>
      'SaberSyncFile(local: $relativeLocalPath, remote: $remotePath)';

  @override
  bool operator ==(Object other) =>
      other is SaberSyncFile && other.localFile.path == localFile.path;

  @override
  int get hashCode => localFile.path.hashCode;
}

extension SaberSyncerComponent on SyncerComponent {
  Future<bool> enqueueRel(String relativeFilePath) async {
    if (!stows.loggedIn) return false;

    final syncFile = await SaberSyncFile.relative(relativeFilePath);
    return enqueue(syncFile: syncFile);
  }
}

enum BestFile { local, remote }
