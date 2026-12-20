import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/nextcloud/errors.dart';
import 'package:saber/data/nextcloud/saber_syncer.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/sync/google_drive_store.dart';
import 'package:saber/data/sync/remote_store.dart';

import 'utils/test_mock_channel_handlers.dart';

/// Just enough of the Drive v3 REST API for [GoogleDriveStore].
class FakeDrive {
  final files = <String, Map<String, dynamic>>{};
  var _nextId = 0;
  var listCalls = 0;

  /// The time on Google's servers, for tests of file versions.
  DateTime? clock;

  /// File id → its versions, oldest first.
  final revisions = <String, List<Map<String, dynamic>>>{};

  void _keepRevision(Map<String, dynamic> file) {
    final content = file['content'] as List<int>;
    final versions = revisions.putIfAbsent(file['id'] as String, () => []);
    versions.add({
      'id': 'r${versions.length}',
      'modifiedTime': (clock ?? DateTime.now()).toUtc().toIso8601String(),
      'size': '${content.length}',
      'mimeType': 'application/octet-stream',
      'md5Checksum': '${md5.convert(content)}',
      'content': content,
    });
  }

  late final client = MockClient(_handle);

  drive.DriveApi api() => drive.DriveApi(client);

  /// The file at [path] (e.g. `Saber/Work/Plans.sbn2`), from `root`.
  Map<String, dynamic>? at(String path) {
    var parent = 'root';
    Map<String, dynamic>? found;
    for (final name in path.split('/')) {
      found = files.values
          .where(
            (f) => f['name'] == name && (f['parents'] as List).contains(parent),
          )
          .firstOrNull;
      if (found == null) return null;
      parent = found['id'] as String;
    }
    return found;
  }

  Map<String, dynamic> add({
    required String name,
    String parent = 'root',
    String? mimeType,
    List<int>? content,
    DateTime? modifiedTime,
    Map<String, String>? appProperties,
  }) {
    final id = 'id${_nextId++}';
    final now = DateTime.now().toUtc();
    return files[id] = {
      'id': id,
      'name': name,
      'parents': [parent],
      'mimeType': mimeType ?? 'application/octet-stream',
      'createdTime': now.toIso8601String(),
      'modifiedTime': (modifiedTime ?? now).toIso8601String(),
      if (content != null) 'size': '${content.length}',
      'appProperties': ?appProperties,
      'content': content,
    };
  }

  static Map<String, dynamic> _public(Map<String, dynamic> file) =>
      Map.of(file)..remove('content');

  Future<http.Response> _handle(http.Request request) async {
    final path = request.url.path;
    final json = {'content-type': 'application/json'};
    if (request.method == 'GET' && path == '/drive/v3/files') {
      listCalls++;
      return http.Response(
        jsonEncode({'files': files.values.map(_public).toList()}),
        200,
        headers: json,
      );
    }
    if (request.method == 'GET' && path.contains('/revisions')) {
      final segments = request.url.pathSegments;
      final versions =
          revisions[segments[segments.indexOf('revisions') - 1]] ?? const [];
      if (segments.last == 'revisions') {
        return http.Response(
          jsonEncode({'revisions': versions.map(_public).toList()}),
          200,
          headers: json,
        );
      }
      final version = versions.singleWhere((v) => v['id'] == segments.last);
      return http.Response.bytes(
        version['content'] as List<int>,
        200,
        headers: {'content-type': 'application/octet-stream'},
      );
    }
    if (request.method == 'GET' && path.startsWith('/drive/v3/files/')) {
      final file = files[path.split('/').last];
      if (file == null) return http.Response('', 404);
      if (request.url.queryParameters['alt'] == 'media') {
        return http.Response.bytes(
          file['content'] as List<int>,
          200,
          headers: {'content-type': 'application/octet-stream'},
        );
      }
      return http.Response(jsonEncode(_public(file)), 200, headers: json);
    }
    if (request.method == 'DELETE' && path.startsWith('/drive/v3/files/')) {
      final removed = files.remove(path.split('/').last);
      return http.Response('', removed == null ? 404 : 204);
    }
    if (request.method == 'POST' && path == '/drive/v3/files') {
      final meta = jsonDecode(request.body) as Map<String, dynamic>;
      final file = add(
        name: meta['name'] as String,
        parent: (meta['parents'] as List?)?.first as String? ?? 'root',
        mimeType: meta['mimeType'] as String?,
      );
      return http.Response(jsonEncode(_public(file)), 200, headers: json);
    }
    if (path.startsWith('/upload/drive/v3/files')) {
      final (meta, content) = _parseMultipart(request.body);
      final modified = meta['modifiedTime'] == null
          ? null
          : DateTime.parse(meta['modifiedTime'] as String);
      final Map<String, dynamic> file;
      if (request.method == 'POST') {
        file = add(
          name: meta['name'] as String,
          parent: (meta['parents'] as List).first as String,
          content: content,
          modifiedTime: modified,
        );
      } else {
        file = files[path.split('/').last]!;
        file['content'] = content;
        file['size'] = '${content.length}';
        file['modifiedTime'] = (modified ?? DateTime.now().toUtc())
            .toIso8601String();
      }
      _keepRevision(file);
      return http.Response(jsonEncode(_public(file)), 200, headers: json);
    }
    return http.Response('Not faked: ${request.method} $path', 501);
  }

  /// The metadata and content of a googleapis multipart upload.
  static (Map<String, dynamic>, Uint8List) _parseMultipart(String body) {
    final parts = body.split('--314159265358979323846');
    String partBody(String part) =>
        part.substring(part.indexOf('\r\n\r\n') + 4);
    final meta = jsonDecode(partBody(parts[1])) as Map<String, dynamic>;
    final media = partBody(parts[2]).trim();
    return (meta, base64Decode(media));
  }
}

void main() {
  late Directory documents;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockFlutterSecureStorage();
    FlavorConfig.setup();
  });

  setUp(() async {
    documents = await Directory.systemTemp.createTemp('saber_drive_test');
    await FileManager.init(
      documentsDirectory: documents.path,
      shouldWatchRootDirectory: false,
    );
    SaberSyncInterface.clearCaches();
    stows.encPassword.value = '';
    stows.key.value = '';
    stows.iv.value = '';
  });

  tearDown(() async {
    SaberSyncInterface.storeOverride = null;
    SaberSyncInterface.clearCaches();
    await documents.delete(recursive: true);
  });

  group('GoogleDriveStore', () {
    test('uploads into folders under Saber and lists them back', () async {
      final fake = FakeDrive();
      final store = GoogleDriveStore(fake.api(), encrypted: false);
      final modified = DateTime.utc(2026, 1, 2, 3, 4, 5);

      await store.upload(
        'Saber/Work/Plans.sbn2',
        utf8.encode('plans'),
        lastModified: modified,
      );
      await store.upload('Saber/Top.sbn2', utf8.encode('top'));

      expect(fake.at('Saber')?['mimeType'], GoogleDriveStore.folderMimeType);
      expect(
        fake.at('Saber/Work')?['mimeType'],
        GoogleDriveStore.folderMimeType,
      );
      expect(
        fake.at('Saber/Work/Plans.sbn2')?['content'],
        utf8.encode('plans'),
      );

      // A second device sees the same files, with their dates.
      final other = GoogleDriveStore(fake.api(), encrypted: false);
      final listed = await other.listFiles();
      expect(listed!.map((f) => f.path).toSet(), {
        'Saber/Work/Plans.sbn2',
        'Saber/Top.sbn2',
      });
      final plans = listed.firstWhere((f) => f.path == 'Saber/Work/Plans.sbn2');
      expect(plans.lastModified, modified);
      expect(plans.size, 5);
      expect(
        await other.download('Saber/Work/Plans.sbn2'),
        utf8.encode('plans'),
      );
      expect(await other.download('Saber/Missing.sbn2'), isNull);
    });

    test('updates a file in place rather than adding another', () async {
      final fake = FakeDrive();
      final store = GoogleDriveStore(fake.api(), encrypted: false);
      await store.upload('Saber/A.sbn2', utf8.encode('one'));
      await store.upload('Saber/A.sbn2', utf8.encode('two!'));
      // Another device updating it too.
      final other = GoogleDriveStore(fake.api(), encrypted: false);
      await other.upload('Saber/A.sbn2', utf8.encode('three'));

      final named = fake.files.values.where((f) => f['name'] == 'A.sbn2');
      expect(named, hasLength(1));
      expect(named.single['content'], utf8.encode('three'));
      // Only one Saber folder too.
      expect(
        fake.files.values.where((f) => f['name'] == 'Saber'),
        hasLength(1),
      );
    });

    test('ignores files outside the Saber folder', () async {
      final fake = FakeDrive();
      fake.add(name: 'Elsewhere.sbn2', content: utf8.encode('x'));
      final other = fake.add(
        name: 'Other',
        mimeType: GoogleDriveStore.folderMimeType,
      );
      fake.add(
        name: 'Saber.sbn2',
        parent: other['id'] as String,
        content: utf8.encode('x'),
      );
      final store = GoogleDriveStore(fake.api(), encrypted: false);
      await store.upload('Saber/In.sbn2', utf8.encode('in'));
      expect(
        (await GoogleDriveStore(
          fake.api(),
          encrypted: false,
        ).listFiles())!.map((f) => f.path),
        ['Saber/In.sbn2'],
      );
    });

    test('checks single files from one listing', () async {
      final fake = FakeDrive();
      final store = GoogleDriveStore(fake.api(), encrypted: false);
      await store.upload('Saber/A.sbn2', utf8.encode('a'));
      final calls = fake.listCalls;
      expect((await store.stat('Saber/A.sbn2'))?.size, 1);
      expect(await store.stat('Saber/B.sbn2'), isNull);
      expect(await store.stat('Saber/C.sbn2'), isNull);
      expect(fake.listCalls, calls, reason: 'answered from the listing');
    });
  });

  group('syncing with Google Drive', () {
    Future<void> roundTrip({required bool encrypted}) async {
      final fake = FakeDrive();
      final store = GoogleDriveStore(fake.api(), encrypted: encrypted);
      SaberSyncInterface.storeOverride = store;
      if (encrypted) {
        stows.encPassword.value = 'correct horse';
        await store.loadEncryptionKey();
      }

      const interface = SaberSyncInterface();
      const content = 'Hello, Drive!';
      final localFile = FileManager.getFile('/Work/Plans.sbn2');
      await localFile.create(recursive: true);
      await localFile.writeAsString(content);

      final syncFile = await interface.getSyncFileFromLocalFile(localFile);
      if (encrypted) {
        expect(syncFile.remotePath, matches(RegExp(r'^Saber/[0-9a-f]+\.sbe$')));
      } else {
        expect(syncFile.remotePath, 'Saber/Work/Plans.sbn2');
      }
      final upBytes = await interface.readLocalFile(syncFile);
      await interface.uploadRemoteFile(syncFile, upBytes);
      final stored = fake.at(syncFile.remotePath)!['content'] as List<int>;
      if (encrypted) {
        expect(utf8.decode(stored, allowMalformed: true), isNot(content));
      } else {
        expect(utf8.decode(stored), content);
      }

      // On another device: find the note in Drive and download it.
      await localFile.delete();
      SaberSyncInterface.clearCaches();
      SaberSyncInterface.storeOverride = GoogleDriveStore(
        fake.api(),
        encrypted: encrypted,
      );
      final changes = await interface.findRemoteChanges();
      final found = changes.singleWhere(
        (f) => f.relativeLocalPath.replaceAll(r'\', '/') == '/Work/Plans.sbn2',
      );
      final downBytes = await interface.downloadRemoteFile(found);
      await interface.writeLocalFile(found, downBytes, awaitWrite: true);
      expect(await localFile.readAsString(), content);
    }

    test('without encryption, notes keep their names', () async {
      await roundTrip(encrypted: false);
    });

    test('with encryption, names and contents are scrambled', () async {
      await roundTrip(encrypted: true);
    });

    test('a wrong encryption password is refused', () async {
      final fake = FakeDrive();
      stows.encPassword.value = 'right';
      await GoogleDriveStore(fake.api(), encrypted: true).loadEncryptionKey();
      expect(fake.at(RemoteStore.configPath), isNotNull);
      final key = stows.key.value;

      stows.encPassword.value = 'wrong';
      stows.key.value = '';
      await expectLater(
        GoogleDriveStore(fake.api(), encrypted: true).loadEncryptionKey(),
        throwsA(isA<EncLoginFailure>()),
      );

      stows.encPassword.value = 'right';
      await GoogleDriveStore(fake.api(), encrypted: true).loadEncryptionKey();
      expect(stows.key.value, key, reason: 'same key on every device');
    });
  });

  group('when a note changes on two devices', () {
    const interface = SaberSyncInterface();
    final t0 = DateTime.utc(2026, 12, 17, 17, 46);
    late FakeDrive fake;

    setUp(() {
      fake = FakeDrive();
      SaberSyncInterface.storeOverride = GoogleDriveStore(
        fake.api(),
        encrypted: false,
      );
    });

    Future<void> writeLocal(String path, String content, DateTime time) async {
      final file = FileManager.getFile(path);
      await file.create(recursive: true);
      await file.writeAsString(content);
      await file.setLastModified(time);
    }

    String? readLocal(String path) {
      final file = FileManager.getFile(path);
      return file.existsSync() ? file.readAsStringSync() : null;
    }

    Future<void> upload(String path) async {
      final syncFile = await interface.getSyncFileFromLocalFile(
        FileManager.getFile(path),
      );
      await interface.uploadRemoteFile(
        syncFile,
        await interface.readLocalFile(syncFile),
      );
    }

    /// Another device saving [content] to [path] in Drive.
    Future<void> otherDeviceSaves(String path, String content, DateTime time) =>
        GoogleDriveStore(
          fake.api(),
          encrypted: false,
        ).upload('Saber$path', utf8.encode(content), lastModified: time);

    Future<void> downloadChanges() async {
      for (final change in await interface.findRemoteChanges()) {
        await interface.writeLocalFile(
          change,
          await interface.downloadRemoteFile(change),
          awaitWrite: true,
        );
      }
    }

    String? remote(String path) {
      final content = fake.at('Saber$path')?['content'] as List<int>?;
      return content == null ? null : utf8.decode(content);
    }

    const copy = '/Note (conflicted copy).sbn2';

    test('keeps this device\'s copy when downloading the other', () async {
      await writeLocal('/Note.sbn2', 'v1', t0);
      await writeLocal('/Note.sbn2.0', 'picture 1', t0);
      await upload('/Note.sbn2.0');
      await upload('/Note.sbn2');

      await otherDeviceSaves('/Note.sbn2.0', 'picture 2', t0.add(_min(2)));
      await otherDeviceSaves('/Note.sbn2', 'v2 there', t0.add(_min(2)));
      await writeLocal('/Note.sbn2', 'v2 here', t0.add(_min(1)));

      await downloadChanges();
      expect(readLocal('/Note.sbn2'), 'v2 there');
      expect(readLocal('/Note.sbn2.0'), 'picture 2');
      expect(readLocal(copy), 'v2 here');
      expect(readLocal('$copy.0'), 'picture 1');
    });

    test('keeps the other copy when uploading this one', () async {
      await writeLocal('/Note.sbn2', 'v1', t0);
      await upload('/Note.sbn2');

      await otherDeviceSaves('/Note.sbn2', 'v2 there', t0.add(_min(1)));
      await otherDeviceSaves('/Note.sbn2.0', 'their picture', t0.add(_min(1)));
      await writeLocal('/Note.sbn2', 'v2 here', t0.add(_min(2)));

      await upload('/Note.sbn2');
      expect(remote('/Note.sbn2'), 'v2 here');
      expect(readLocal(copy), 'v2 there');
      expect(readLocal('$copy.0'), 'their picture');
    });

    test('two new notes with the same name are both kept', () async {
      // This device never synced the note; the other device has its own.
      await otherDeviceSaves('/Note.sbn2', 'from the phone', t0.add(_min(2)));
      await writeLocal('/Note.sbn2', 'from Windows', t0);

      await downloadChanges();
      expect(readLocal('/Note.sbn2'), 'from the phone');
      expect(readLocal(copy), 'from Windows');
    });

    test('and the same the other way round', () async {
      await otherDeviceSaves('/Note.sbn2', 'from Windows', t0);
      await writeLocal('/Note.sbn2', 'from the phone', t0.add(_min(2)));

      await upload('/Note.sbn2');
      expect(remote('/Note.sbn2'), 'from the phone');
      expect(readLocal(copy), 'from Windows');
    });

    test('no copy when only one side changed', () async {
      await writeLocal('/Note.sbn2', 'v1', t0);
      await upload('/Note.sbn2');
      await otherDeviceSaves('/Note.sbn2', 'v2 there', t0.add(_min(1)));
      await downloadChanges();
      expect(readLocal('/Note.sbn2'), 'v2 there');

      await writeLocal('/Note.sbn2', 'v3 here', t0.add(_min(2)));
      await upload('/Note.sbn2');
      expect(remote('/Note.sbn2'), 'v3 here');
      expect(readLocal(copy), isNull);
    });

    test('no copy when unsynced copies are the same', () async {
      await otherDeviceSaves('/Note.sbn2', 'same', t0.add(_min(2)));
      await writeLocal('/Note.sbn2', 'same', t0);
      await downloadChanges();
      expect(readLocal(copy), isNull);
    });
  });
}

Duration _min(int minutes) => Duration(minutes: minutes);
