import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/nextcloud/errors.dart';
import 'package:saber/data/prefs.dart';

/// A file stored remotely, in a [RemoteStore].
class RemoteFile {
  const new({required this.path, this.size, this.lastModified});

  /// Its path in the store, e.g. `Saber/abc123.sbe` or
  /// `Saber/Work/Plans.sbn2`.
  final String path;

  /// In bytes. Saber marks a deleted note by uploading an empty file.
  final int? size;

  final DateTime? lastModified;

  @override
  bool operator ==(Object other) => other is RemoteFile && other.path == path;

  @override
  int get hashCode => path.hashCode;

  @override
  String toString() => 'RemoteFile($path, $size, $lastModified)';
}

/// Somewhere notes are synced to: Nextcloud or Google Drive.
abstract class RemoteStore {
  /// The folder everything is in, e.g. `Saber`.
  static const root = FileManager.appRootDirectoryPrefix;

  /// Holds the encryption key, encrypted with the encryption password.
  static const configFileName = 'config.sbc';
  static const configPath = '$root/$configFileName';

  /// Whether file names and contents are encrypted with the encryption
  /// password. Otherwise files keep their own names and folders, e.g.
  /// `Saber/Work/Plans.sbn2`.
  bool get encrypted;

  /// Every file in [root] and its folders, or null if they couldn't be
  /// listed (e.g. offline).
  Future<Set<RemoteFile>?> listFiles();

  /// The file at [path], or null if there isn't one.
  /// With [fresh], it's checked now rather than from a recent listing.
  Future<RemoteFile?> stat(String path, {bool fresh = false});

  /// The contents of the file at [path], or null if there isn't one.
  Future<Uint8List?> download(String path);

  /// Writes [bytes] to [path], making its folders if needed.
  Future<void> upload(String path, Uint8List bytes, {DateTime? lastModified});

  /// Sets [stows.key] and [stows.iv] from the config file, decrypting the
  /// key with the encryption password ([stows.encPassword]). If there's no
  /// config file and [generateKeyIfMissing], makes a new key and saves it.
  ///
  /// Throws [EncLoginFailure] if the password is wrong, or there's no key
  /// and [generateKeyIfMissing] is false.
  Future<void> loadEncryptionKey({bool generateKeyIfMissing = true}) async {
    final encrypter = SyncEncryption.encrypter;
    final config = await _getConfig();
    final encryptedKey = config[stows.key.key];
    final ivString = config[stows.iv.key];
    if (encryptedKey != null && ivString != null) {
      final iv = IV.fromBase64(ivString);
      try {
        stows.key.value = encrypter.decrypt64(encryptedKey, iv: iv);
        stows.iv.value = iv.base64;
        return;
      } catch (_) {
        throw EncLoginFailure();
      }
    }
    if (!generateKeyIfMissing) throw EncLoginFailure();

    final key = Key.fromSecureRandom(32);
    final iv = IV.fromSecureRandom(16);
    config[stows.key.key] = encrypter.encrypt(key.base64, iv: iv).base64;
    config[stows.iv.key] = iv.base64;
    await upload(configPath, utf8.encode(jsonEncode(config)));
    stows.key.value = key.base64;
    stows.iv.value = iv.base64;
  }

  Future<Map<String, String>> _getConfig() async {
    final bytes = await download(configPath);
    if (bytes == null || bytes.isEmpty) return {};
    final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    return (decoded as Map).cast<String, String>();
  }
}

abstract class SyncEncryption {
  /// Same as Nextcloud's, so both use one scheme.
  static const reproducibleSalt = r'8MnPs64@R&mF8XjWeLrD';

  /// Encrypts with the encryption password, [stows.encPassword].
  static Encrypter get encrypter {
    final hashed = sha256
        .convert(utf8.encode(stows.encPassword.value + reproducibleSalt))
        .bytes;
    return Encrypter(AES(Key(Uint8List.fromList(hashed))));
  }
}
