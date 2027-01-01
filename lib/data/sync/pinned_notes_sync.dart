import 'dart:async';
import 'dart:convert';

import 'package:encrypt/encrypt.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:saber/data/nextcloud/saber_syncer.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/sync/remote_store.dart';

/// Shares pinned notes between devices, through a small file next to the
/// synced notes (encrypted when they are).
///
/// Every pin and unpin is kept with when it happened, by note. Merging two
/// devices' pins keeps the latest change to each note, so pinning on one
/// device and unpinning on another ends the way it was done last.
abstract class PinnedNotesSync {
  static const fileName = 'pinned_notes.json';
  static const path = '${RemoteStore.root}/$fileName';

  static final log = Logger('PinnedNotesSync');

  /// Unpins older than this are forgotten.
  static const _forgetUnpinsAfter = Duration(days: 180);

  /// Records that [pinned] were pinned and [unpinned] unpinned, now, and
  /// shares that soon.
  static void recordChange({
    Iterable<String> pinned = const [],
    Iterable<String> unpinned = const [],
  }) {
    final changes = _read();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final path in unpinned) {
      changes[path] = (pinned: false, at: now);
    }
    for (final path in pinned) {
      changes[path] = (pinned: true, at: now);
    }
    _write(changes);
    // Without sync, kept for when it's set up: the first sync shares them.
    if (SaberSyncInterface.store == null) return;
    _pushTimer?.cancel();
    _pushTimer = Timer(const Duration(seconds: 2), () => unawaited(sync()));
  }

  static Timer? _pushTimer;
  static Future<void>? _syncing;

  /// Merges this device's pins with the store's: applies other devices'
  /// changes here, and uploads this device's if the store lacks them.
  static Future<void> sync() =>
      _syncing ??= _sync().whenComplete(() => _syncing = null);

  static Future<void> _sync() async {
    final store = SaberSyncInterface.store;
    if (store == null) return;
    try {
      final local = _read();
      final bytes = await store.download(path);
      final remote = bytes == null || bytes.isEmpty
          ? <String, PinChange>{}
          : _decode(_decrypt(bytes, store.encrypted));

      final merged = merge(local, remote);
      if (!mapEquals(merged, local)) _write(merged, apply: true);
      if (!mapEquals(merged, remote)) {
        await store.upload(path, _encrypt(_encode(merged), store.encrypted));
      }
    } catch (e, st) {
      log.warning('Failed to sync pinned notes: $e', e, st);
    }
  }

  /// The latest change to each note, from either side.
  @visibleForTesting
  static Map<String, PinChange> merge(
    Map<String, PinChange> a,
    Map<String, PinChange> b,
  ) {
    final merged = {...a};
    b.forEach((path, change) {
      final mine = merged[path];
      if (mine == null || change.at > mine.at) merged[path] = change;
    });
    final forgetBefore = DateTime.now()
        .subtract(_forgetUnpinsAfter)
        .millisecondsSinceEpoch;
    merged.removeWhere(
      (_, change) => !change.pinned && change.at < forgetBefore,
    );
    return merged;
  }

  /// This device's changes, including pins made before they were shared
  /// (as if made long ago, so any other device's change wins).
  static Map<String, PinChange> _read() {
    final changes = <String, PinChange>{};
    try {
      final json = stows.pinnedNotesChanges.value;
      if (json.isNotEmpty) changes.addAll(_decode(utf8.encode(json)));
    } catch (e, st) {
      log.warning('Failed to read pinned notes changes: $e', e, st);
    }
    for (final path in stows.pinnedNotes.value) {
      changes.putIfAbsent(path, () => (pinned: true, at: 0));
    }
    return changes;
  }

  /// Saves [changes]; with [apply], also pins and unpins notes to match,
  /// newest pin first.
  static void _write(Map<String, PinChange> changes, {bool apply = false}) {
    stows.pinnedNotesChanges.value = utf8.decode(_encode(changes));
    if (!apply) return;
    final pinned = changes.entries.where((entry) => entry.value.pinned).toList()
      ..sort((a, b) => b.value.at.compareTo(a.value.at));
    // Keeps this device's order where times are equal (e.g. old pins).
    final order = stows.pinnedNotes.value;
    pinned.sort((a, b) {
      final byTime = b.value.at.compareTo(a.value.at);
      if (byTime != 0) return byTime;
      return order.indexOf(a.key).compareTo(order.indexOf(b.key));
    });
    stows.pinnedNotes.value = [for (final entry in pinned) entry.key];
  }

  static Uint8List _encode(Map<String, PinChange> changes) => utf8.encode(
    jsonEncode({
      'v': 1,
      'pins': {
        for (final MapEntry(key: path, value: change) in changes.entries)
          path: [if (change.pinned) 1 else 0, change.at],
      },
    }),
  );

  static Map<String, PinChange> _decode(List<int> bytes) {
    final json = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    final pins = (json as Map)['pins'] as Map? ?? const {};
    return {
      for (final MapEntry(:key, :value) in pins.entries)
        if (key is String && value is List && value.length >= 2)
          key: (pinned: value[0] == 1, at: (value[1] as num).toInt()),
    };
  }

  static Uint8List _encrypt(Uint8List bytes, bool encrypted) {
    if (!encrypted) return bytes;
    final iv = IV.fromBase64(stows.iv.value);
    return SyncEncryption.encrypter.encryptBytes(bytes, iv: iv).bytes;
  }

  static List<int> _decrypt(Uint8List bytes, bool encrypted) {
    if (!encrypted) return bytes;
    final iv = IV.fromBase64(stows.iv.value);
    return SyncEncryption.encrypter.decryptBytes(Encrypted(bytes), iv: iv);
  }

  @visibleForTesting
  static void cancelPendingPush() => _pushTimer?.cancel();
}

/// A pin or unpin of a note, and when (milliseconds since the epoch).
typedef PinChange = ({bool pinned, int at});
