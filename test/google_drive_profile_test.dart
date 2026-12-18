import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/settings/google_drive_profile.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/i18n/strings.g.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  late Directory documents;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockFlutterSecureStorage();
    FlavorConfig.setup();
    documents = await Directory.systemTemp.createTemp('saber_gd_profile');
    await FileManager.init(
      documentsDirectory: documents.path,
      shouldWatchRootDirectory: false,
    );
  });

  tearDownAll(() => documents.delete(recursive: true));

  setUp(() {
    stows.username.value = '';
    stows.googleCredentials.value = '';
    stows.googleEmail.value = '';
    stows.googleDriveEncrypted.value = false;
    GoogleDriveProfile.forceConfigured = true;
    GoogleDriveProfile.signInOverride = null;
  });

  tearDown(() {
    GoogleDriveProfile.forceConfigured = null;
    GoogleDriveProfile.signInOverride = null;
    stows.googleCredentials.value = '';
  });

  Future<void> pumpProfile(WidgetTester tester) => tester.pumpWidget(
    TranslationProvider(
      child: const MaterialApp(home: Scaffold(body: GoogleDriveProfile())),
    ),
  );

  testWidgets('signs in and out', (tester) async {
    GoogleDriveProfile.signInOverride = () async {
      stows.googleCredentials.value = '{"fake": true}';
      stows.googleEmail.value = 'me@example.com';
    };
    await pumpProfile(tester);
    expect(find.text(t.googleDrive.tapToSignIn), findsOneWidget);

    await tester.tap(find.text(t.googleDrive.title));
    await tester.pumpAndSettle();
    expect(find.text('me@example.com'), findsOneWidget);
    expect(find.text(t.googleDrive.syncing), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
      reason: 'not encrypted unless asked',
    );

    await tester.tap(find.text(t.googleDrive.signOut));
    await tester.pumpAndSettle();
    expect(stows.googleCredentials.value, isEmpty);
    expect(find.text(t.googleDrive.tapToSignIn), findsOneWidget);

    // Let the sync started by signing in settle.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('waits for Nextcloud to be logged out', (tester) async {
    stows.username.value = 'someone';
    await pumpProfile(tester);
    expect(find.text(t.googleDrive.signOutOfNextcloud), findsOneWidget);
    expect(tester.widget<ListTile>(find.byType(ListTile)).enabled, isFalse);
  });

  testWidgets('says when this build has no Google client', (tester) async {
    GoogleDriveProfile.forceConfigured = false;
    await pumpProfile(tester);
    expect(find.text(t.googleDrive.notConfigured), findsOneWidget);
    expect(tester.widget<ListTile>(find.byType(ListTile)).enabled, isFalse);
  });
}
