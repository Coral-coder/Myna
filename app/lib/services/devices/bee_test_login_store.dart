import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:omi/services/devices/bee_key_store.dart' show BeeSecureBackend;
import 'package:omi/utils/logger.dart';

/// Test builds only (--dart-define=MYNA_TEST_BUILD=true, which the TestFlight
/// workflow sets). Remembers the Bee account login a tester types on the Bee
/// audio key page (session token, recovery passphrase, and the proof/secret
/// alternative) so they enter it once and it prefills on the next launch.
///
/// The values are whatever the tester types. They live only in this device's
/// Keychain (first_unlock_this_device, never synced off the device): nothing is
/// put in source, in git, or in any build artifact, and nothing is routed
/// through a server or CI. A plain (non test) build sets no MYNA_TEST_BUILD, so
/// [enabled] is false and this store never reads or writes anything.
class BeeTestLoginStore {
  BeeTestLoginStore._();

  static const bool enabled = bool.fromEnvironment('MYNA_TEST_BUILD');

  static const String _prefix = 'bee_test_login_v1:';
  static const String _kToken = '${_prefix}session_token';
  static const String _kPassphrase = '${_prefix}passphrase';
  static const String _kProof = '${_prefix}proof';
  static const String _kSecret = '${_prefix}secret';

  static BeeSecureBackend _backend = _FlutterSecureBackend();

  static set backendForTesting(BeeSecureBackend backend) => _backend = backend;

  /// The remembered login, or blanks when disabled, empty or unreadable.
  static Future<BeeTestLogin> load() async {
    if (!enabled) return const BeeTestLogin();
    try {
      return BeeTestLogin(
        sessionToken: await _backend.read(_kToken) ?? '',
        passphrase: await _backend.read(_kPassphrase) ?? '',
        proof: await _backend.read(_kProof) ?? '',
        secret: await _backend.read(_kSecret) ?? '',
      );
    } catch (e) {
      Logger.debug('[Bee] could not read the stored test login: $e');
      return const BeeTestLogin();
    }
  }

  /// Remembers whatever is entered. A blank field clears that slot. No-op off a
  /// test build. Saved before the fetch runs, so it persists even when the
  /// fetch then fails (e.g. recovery not found).
  static Future<void> save({
    required String sessionToken,
    required String passphrase,
    required String proof,
    required String secret,
  }) async {
    if (!enabled) return;
    try {
      await _writeOrDelete(_kToken, sessionToken);
      await _writeOrDelete(_kPassphrase, passphrase);
      await _writeOrDelete(_kProof, proof);
      await _writeOrDelete(_kSecret, secret);
    } catch (e) {
      Logger.debug('[Bee] could not save the test login: $e');
    }
  }

  static Future<void> clear() async {
    try {
      await _backend.delete(_kToken);
      await _backend.delete(_kPassphrase);
      await _backend.delete(_kProof);
      await _backend.delete(_kSecret);
    } catch (_) {}
  }

  static Future<void> _writeOrDelete(String key, String value) {
    final v = value.trim();
    return v.isEmpty ? _backend.delete(key) : _backend.write(key, v);
  }
}

class BeeTestLogin {
  final String sessionToken;
  final String passphrase;
  final String proof;
  final String secret;

  const BeeTestLogin({
    this.sessionToken = '',
    this.passphrase = '',
    this.proof = '',
    this.secret = '',
  });
}

class _FlutterSecureBackend implements BeeSecureBackend {
  // Mirrors BeeKeyStore's own backend: first_unlock_this_device, never synced.
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}
