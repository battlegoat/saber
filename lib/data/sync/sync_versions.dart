import 'dart:convert';

import 'package:saber/data/prefs.dart';

/// A file's last-modified time on this device and in the store, from
/// when the two were last the same.
class SyncVersion {
  const new(this.local, this.remote);

  final DateTime local;
  final DateTime remote;
}

/// Remembers the [SyncVersion] of each synced file, so sync can tell
/// whether a note changed here, in the store, or in both since they last
/// matched (a conflict, where neither copy should be overwritten).
abstract class SyncVersions {
  static Map<String, List<int>>? _cache;
  static Map<String, List<int>> get _map => _cache ??= _load();

  static Map<String, List<int>> _load() {
    try {
      final decoded =
          jsonDecode(stows.fileSyncVersions.value) as Map<String, dynamic>;
      return decoded.map((k, v) => MapEntry(k, (v as List).cast<int>()));
    } catch (_) {
      return {};
    }
  }

  static String _key(String relativePath) => relativePath.replaceAll(r'\', '/');

  static SyncVersion? of(String relativePath) {
    final times = _map[_key(relativePath)];
    if (times == null || times.length != 2) return null;
    return SyncVersion(
      DateTime.fromMillisecondsSinceEpoch(times[0], isUtc: true),
      DateTime.fromMillisecondsSinceEpoch(times[1], isUtc: true),
    );
  }

  static void record(
    String relativePath, {
    required DateTime local,
    required DateTime remote,
  }) {
    final times = [local.millisecondsSinceEpoch, remote.millisecondsSinceEpoch];
    final key = _key(relativePath);
    final old = _map[key];
    if (old != null &&
        old.length == 2 &&
        old[0] == times[0] &&
        old[1] == times[1]) {
      return;
    }
    _map[key] = times;
    _save();
  }

  static void forget(String relativePath) {
    if (_map.remove(_key(relativePath)) != null) _save();
  }

  /// Forgets everything, e.g. when syncing with a different store.
  static void clear() {
    _cache = {};
    _save();
  }

  static void _save() => stows.fileSyncVersions.value = jsonEncode(_map);
}
