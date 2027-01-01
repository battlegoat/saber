import 'package:flutter_test/flutter_test.dart';
import 'package:saber/data/file_manager/pinned_notes.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/nextcloud/saber_syncer.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/sync/google_drive_store.dart';
import 'package:saber/data/sync/pinned_notes_sync.dart';

import 'google_drive_sync_test.dart' show FakeDrive;
import 'utils/test_mock_channel_handlers.dart';

/// One device's pins, to switch between devices sharing one store.
typedef _Device = ({List<String> pinned, String changes});

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockFlutterSecureStorage();
    FlavorConfig.setup();
  });

  _Device save() => (
    pinned: stows.pinnedNotes.value,
    changes: stows.pinnedNotesChanges.value,
  );
  void use(_Device device) {
    stows.pinnedNotes.value = device.pinned;
    stows.pinnedNotesChanges.value = device.changes;
  }

  const fresh = (pinned: <String>[], changes: '');

  for (final encrypted in [false, true]) {
    test('pins are shared between devices (encrypted: $encrypted)', () async {
      final store = GoogleDriveStore(FakeDrive().api(), encrypted: encrypted);
      SaberSyncInterface.storeOverride = store;
      addTearDown(() => SaberSyncInterface.storeOverride = null);
      if (encrypted) {
        stows.encPassword.value = 'correct horse';
        await store.loadEncryptionKey();
      }

      // A pinned two notes before pins were shared; B pinned one.
      use((pinned: ['/Old A'], changes: ''));
      await PinnedNotesSync.sync();
      var a = save();
      use((pinned: ['/Old B'], changes: ''));
      await PinnedNotesSync.sync();
      var b = save();
      expect(b.pinned, unorderedEquals(['/Old A', '/Old B']));

      // A pins a note; B gets it.
      use(a);
      await PinnedNotesSync.sync(); // gets B's old pin
      expect(stows.pinnedNotes.value, unorderedEquals(['/Old A', '/Old B']));
      PinnedNotes.pin(['/Plans']);
      PinnedNotesSync.cancelPendingPush();
      await PinnedNotesSync.sync();
      a = save();
      use(b);
      await PinnedNotesSync.sync();
      expect(stows.pinnedNotes.value.first, '/Plans', reason: 'newest first');
      expect(stows.pinnedNotes.value, contains('/Old A'));

      // B unpins it later; A loses the pin too.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      PinnedNotes.unpin(['/Plans']);
      PinnedNotesSync.cancelPendingPush();
      await PinnedNotesSync.sync();
      b = save();
      use(a);
      await PinnedNotesSync.sync();
      expect(stows.pinnedNotes.value, isNot(contains('/Plans')));

      // A renames a pinned note; B follows.
      PinnedNotes.onFileRenamed('/Old A.sbn2', '/Archive/Old A.sbn2');
      PinnedNotesSync.cancelPendingPush();
      await PinnedNotesSync.sync();
      use(b);
      await PinnedNotesSync.sync();
      expect(stows.pinnedNotes.value, contains('/Archive/Old A'));
      expect(stows.pinnedNotes.value, isNot(contains('/Old A')));

      // A device without sync keeps its pins to itself.
      SaberSyncInterface.storeOverride = null;
      use(fresh);
      await PinnedNotesSync.sync();
      expect(stows.pinnedNotes.value, isEmpty);
    });
  }

  test('the later change to a note wins; old unpins are forgotten', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final merged = PinnedNotesSync.merge(
      {
        '/A': (pinned: true, at: now - 10),
        '/B': (pinned: false, at: now - 1),
        '/Old': (pinned: false, at: 10),
      },
      {'/A': (pinned: false, at: now - 5), '/B': (pinned: true, at: now - 5)},
    );
    expect(merged['/A']?.pinned, isFalse);
    expect(merged['/B']?.pinned, isFalse);
    expect(merged.containsKey('/Old'), isFalse);
  });
}
