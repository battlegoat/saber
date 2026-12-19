import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/nextcloud/errors.dart';
import 'package:saber/data/nextcloud/saber_syncer.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/sync/google_drive_store.dart';
import 'package:saber/i18n/strings.g.dart';

/// Signing in to Google Drive to sync notes there, in Settings.
class const GoogleDriveProfile({super.key}) extends HookWidget {
  static final log = Logger('GoogleDriveProfile');

  /// For tests: whether this build can sign in to Google.
  @visibleForTesting
  static bool? forceConfigured;

  /// For tests: replaces signing in through the browser.
  @visibleForTesting
  static Future<void> Function()? signInOverride;

  static bool get _configured => forceConfigured ?? GoogleDriveAuth.configured;

  @override
  Widget build(BuildContext context) {
    final credentials = useValueListenable(stows.googleCredentials);
    final email = useValueListenable(stows.googleEmail);
    final encrypted = useValueListenable(stows.googleDriveEncrypted);
    useValueListenable(stows.username);
    useValueListenable(stows.key);
    final signedIn = credentials.isNotEmpty;

    const icon = Icon(Icons.add_to_drive, size: 32);
    if (!signedIn) {
      final ncInUse = stows.username.value.isNotEmpty;
      return ListTile(
        leading: icon,
        title: Text(t.googleDrive.title),
        subtitle: Text(
          !_configured
              ? t.googleDrive.notConfigured
              : ncInUse
              ? t.googleDrive.signOutOfNextcloud
              : t.googleDrive.tapToSignIn,
        ),
        enabled: _configured && !ncInUse,
        onTap: () => _signIn(context),
      );
    }

    return Column(
      mainAxisSize: .min,
      children: [
        ListTile(
          leading: icon,
          title: Text(email.isEmpty ? t.googleDrive.title : email),
          subtitle: Text(
            stows.googleLoggedIn
                ? t.googleDrive.syncing
                : t.googleDrive.needsPassword,
          ),
          onTap: stows.googleLoggedIn ? null : () => _askForPassword(context),
          trailing: Row(
            mainAxisSize: .min,
            children: [
              IconButton(
                icon: const Icon(Icons.cloud_upload),
                tooltip: t.settings.resyncEverything,
                onPressed: stows.googleLoggedIn ? resyncEverything : null,
              ),
              TextButton(
                onPressed: () {
                  GoogleDriveAuth.signOut();
                  SaberSyncInterface.clearCaches();
                },
                child: Text(t.googleDrive.signOut),
              ),
            ],
          ),
        ),
        SwitchListTile.adaptive(
          secondary: const SizedBox(width: 32),
          title: Text(t.googleDrive.encrypt),
          subtitle: Text(t.googleDrive.encryptSubtitle),
          value: encrypted,
          onChanged: (value) =>
              value ? _askForPassword(context) : _stopEncrypting(),
        ),
      ],
    );
  }

  /// Uploads every note again, e.g. after changing how they're stored.
  static Future<void> resyncEverything() async {
    stows.fileSyncResyncEverythingDate.value = DateTime.now();
    final allFiles = await FileManager.getAllFiles(
      includeExtensions: true,
      includeAssets: true,
    );
    for (final file in allFiles) {
      syncer.uploader.enqueueRel(file);
    }
  }

  static void _startSyncing() {
    SaberSyncInterface.clearCaches();
    syncer.downloader.refresh();
    syncer.uploader.refresh();
  }

  Future<void> _signIn(BuildContext context) async {
    var cancelled = false;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(t.googleDrive.title),
        content: Row(
          spacing: 16,
          children: [
            const CircularProgressIndicator(),
            Expanded(child: Text(t.googleDrive.waiting)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              cancelled = true;
              Navigator.of(context).pop();
            },
            child: Text(t.googleDrive.cancel),
          ),
        ],
      ),
    );
    try {
      await (signInOverride ?? GoogleDriveAuth.signIn)();
      if (cancelled) {
        GoogleDriveAuth.signOut();
        return;
      }
      navigator.pop();
      _startSyncing();
    } catch (e, st) {
      log.warning('Google sign-in failed: $e', e, st);
      if (cancelled) return;
      navigator.pop();
      messenger.showSnackBar(
        SnackBar(content: Text(t.googleDrive.signInFailed(error: '$e'))),
      );
    }
  }

  Future<void> _askForPassword(BuildContext context) async {
    final password = await showDialog<String>(
      context: context,
      builder: (context) => const _PasswordDialog(),
    );
    if (password == null || password.isEmpty) return;

    final previous = (
      encrypted: stows.googleDriveEncrypted.value,
      password: stows.encPassword.value,
      key: stows.key.value,
      iv: stows.iv.value,
    );
    stows.encPassword.value = password;
    stows.googleDriveEncrypted.value = true;
    try {
      await GoogleDriveAuth.store()!.loadEncryptionKey();
    } catch (e, st) {
      stows.googleDriveEncrypted.value = previous.encrypted;
      stows.encPassword.value = previous.password;
      stows.key.value = previous.key;
      stows.iv.value = previous.iv;
      if (!context.mounted) return;
      if (e is! EncLoginFailure) log.warning('Encryption setup failed', e, st);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is EncLoginFailure
                ? t.googleDrive.wrongPassword
                : t.googleDrive.signInFailed(error: '$e'),
          ),
        ),
      );
      return;
    }
    _startSyncing();
    if (!previous.encrypted) await resyncEverything();
  }

  Future<void> _stopEncrypting() async {
    stows.googleDriveEncrypted.value = false;
    stows.encPassword.value = '';
    stows.key.value = '';
    stows.iv.value = '';
    _startSyncing();
    await resyncEverything();
  }
}

class _PasswordDialog extends StatefulWidget {
  const new();

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    void submit() => Navigator.of(context).pop(_controller.text);
    return AlertDialog(
      title: Text(t.googleDrive.encryptionPassword),
      content: Column(
        mainAxisSize: .min,
        crossAxisAlignment: .start,
        spacing: 16,
        children: [
          Text(t.googleDrive.encryptionPasswordInfo),
          TextField(
            controller: _controller,
            autofocus: true,
            obscureText: true,
            decoration: InputDecoration(
              labelText: t.googleDrive.encryptionPassword,
            ),
            onSubmitted: (_) => submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t.googleDrive.cancel),
        ),
        TextButton(onPressed: submit, child: Text(t.googleDrive.ok)),
      ],
    );
  }
}
