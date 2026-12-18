import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:nextcloud/nextcloud.dart';
import 'package:nextcloud/webdav.dart';
import 'package:saber/data/nextcloud/nextcloud_client_extension.dart';
import 'package:saber/data/sync/remote_store.dart';

/// Nextcloud, over WebDAV. Always encrypted.
class WebDavStore extends RemoteStore {
  new(this.client);

  static final log = Logger('WebDavStore');

  final NextcloudClient client;

  @override
  bool get encrypted => true;

  static const _props = WebDavPropWithoutValues.fromBools(
    davGetcontentlength: true,
    davGetlastmodified: true,
  );

  static RemoteFile _toRemoteFile(WebDavFile file) => RemoteFile(
    path: file.path.path,
    size: file.size,
    lastModified: file.lastModified,
  );

  @override
  Future<Set<RemoteFile>?> listFiles() async {
    try {
      final multistatus = await client.webdav.propfind(
        PathUri.parse(RemoteStore.root),
        prop: _props,
      );
      return multistatus
          .toWebDavFiles()
          // ignore the root directory itself
          .where((file) => file.path.path != '${RemoteStore.root}/')
          .map(_toRemoteFile)
          .toSet();
    } on DynamiteStatusCodeException catch (e, st) {
      if (e.statusCode == HttpStatus.notFound) {
        log.info('listFiles: Creating app directory', e, st);
        await client.webdav.mkcol(PathUri.parse(RemoteStore.root));
        log.info('listFiles: Generating config');
        await client
            .getConfig()
            .then((config) => client.generateConfig(config: config))
            .then((config) => client.setConfig(config));
        return {};
      }
      log.severe('Failed to get list of remote files: $e', e, st);
      if (kDebugMode) rethrow;
      return null;
    } on SocketException catch (e, st) {
      log.warning('listFiles: Network error: $e', e, st);
      return null;
    } catch (e, st) {
      log.severe('listFiles: Unknown error: $e', e, st);
      if (kDebugMode) rethrow;
      return null;
    }
  }

  @override
  Future<RemoteFile?> stat(String path, {bool fresh = false}) async {
    try {
      final multistatus = await client.webdav.propfind(
        PathUri.parse(path),
        prop: _props,
      );
      return _toRemoteFile(multistatus.toWebDavFiles().first);
    } catch (e, st) {
      log.fine('Remote file not found for $path: $e', e, st);
      return null;
    }
  }

  @override
  Future<Uint8List?> download(String path) async {
    try {
      return await client.webdav.get(PathUri.parse(path));
    } on DynamiteStatusCodeException catch (e) {
      if (e.statusCode == HttpStatus.notFound) return null;
      rethrow;
    }
  }

  @override
  Future<void> upload(
    String path,
    Uint8List bytes, {
    DateTime? lastModified,
  }) async {
    await client.webdav.put(
      bytes,
      PathUri.parse(path),
      lastModified: lastModified,
    );
  }

  @override
  Future<void> loadEncryptionKey({bool generateKeyIfMissing = true}) =>
      client.loadEncryptionKey(generateKeyIfMissing: generateKeyIfMissing);
}
