import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:omi/services/devices/connectors/bee_protocol.dart';
import 'package:omi/services/devices/myna_keychain.dart';
import 'package:omi/utils/logger.dart';

/// Where the key store keeps its one value. Swappable so tests need no plugin.
abstract class MynaBeeSecureBackend {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class _MynaFlutterSecureBackend implements MynaBeeSecureBackend {
  // first_unlock_this_device matches Myna's Keychain class
  // (AfterFirstUnlockThisDeviceOnly): readable by a background BLE session while
  // the phone is locked, never synced off the device.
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

class MynaInMemoryBeeSecureBackend implements MynaBeeSecureBackend {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

/// Holds the Bee bracelet's audio key (or full Bee key token) in secure storage.
///
/// Two places are read, in this order:
/// 1. this app's own slot (what you imported or fetched here), then
/// 2. the Keychain items the Swift Myna app saved for this bracelet's device id
///    (bee.token.<id>, then bee.key.<id>), then Myna's "default" items.
/// So a bracelet Myna already set up keeps working with no prompt. Saving with a
/// known device id also writes Myna's items, in Myna's format, so both stay in step.
class MynaBeeKeyStore {
  static const String storageKey = 'bee_audio_key_material_v1';

  static MynaBeeSecureBackend _backend = _MynaFlutterSecureBackend();
  static bool _hasKeyCached = false;

  /// Sync view for UI gates (the firmware warning). Kept fresh by [warmUp],
  /// [load], [loadForDevice], [save] and [clear].
  static bool get hasKeyCached => _hasKeyCached;

  static set backendForTesting(MynaBeeSecureBackend backend) {
    _backend = backend;
    _hasKeyCached = false;
  }

  static set mynaKeychainForTesting(MynaKeychainBackend backend) {
    MynaKeychain.backend = backend;
    _hasKeyCached = false;
  }

  /// Before the bracelet's device id is known: is there a key here or in Myna's Keychain?
  static Future<void> warmUp() async {
    if (await load() != null) return;
    try {
      final names = await MynaKeychain.backend.beeAccounts();
      if (names.isNotEmpty) _hasKeyCached = true;
    } catch (e) {
      Logger.debug('[Bee] could not list Myna Keychain items: $e');
    }
  }

  /// This app's own slot only.
  static Future<BeeKeyMaterial?> load() async {
    try {
      final hex = await _backend.read(storageKey);
      final material = hex == null ? null : BeeKeyMaterial.parse(hex);
      _hasKeyCached = material != null;
      return material;
    } catch (e) {
      Logger.debug('[Bee] could not read the stored key: $e');
      return null;
    }
  }

  /// The key for the bracelet with this secure-id device id: this app's slot, then
  /// Myna's Keychain items for that id, then Myna's "default" items.
  static Future<BeeKeyMaterial?> loadForDevice(String? deviceIdHex) async {
    final own = await load();
    if (own != null) return own;
    final ids = <String>[
      if (deviceIdHex != null && deviceIdHex.isNotEmpty) deviceIdHex.toLowerCase(),
      '',
    ];
    for (final id in ids) {
      final material = await _readMyna(id);
      if (material != null) {
        Logger.debug(
            '[Bee] using the ${material.isToken ? 'Bee key token' : '16-byte audio key'} Myna saved for ${id.isEmpty ? 'default' : 'this bracelet'}');
        _hasKeyCached = true;
        return material;
      }
    }
    return null;
  }

  static Future<BeeKeyMaterial?> _readMyna(String deviceIdHex) async {
    try {
      final token = await MynaKeychain.backend.read(MynaKeychain.tokenAccount(deviceIdHex));
      if (token != null) {
        final material = BeeKeyMaterial.fromBytes(token);
        if (material != null) return material;
      }
      final key = await MynaKeychain.backend.read(MynaKeychain.keyAccount(deviceIdHex));
      // Myna only trusts a 16-byte value in bee.key.*.
      if (key != null && key.length == beeKeyLength) return BeeKeyMaterial.fromBytes(key);
    } catch (e) {
      Logger.debug('[Bee] could not read Myna\'s Keychain: $e');
    }
    return null;
  }

  static Future<void> save(BeeKeyMaterial material, {String? deviceIdHex}) async {
    await _backend.write(storageKey, material.hex);
    _hasKeyCached = true;
    if (deviceIdHex == null || deviceIdHex.isEmpty) return;
    final id = deviceIdHex.toLowerCase();
    try {
      // Same as Myna's BeeKeyVault: clear the stale pair, then store what we have.
      await MynaKeychain.backend.delete(MynaKeychain.keyAccount(id));
      await MynaKeychain.backend.delete(MynaKeychain.tokenAccount(id));
      if (material.isToken) {
        await MynaKeychain.backend.write(MynaKeychain.tokenAccount(id), material.bytes);
      } else {
        await MynaKeychain.backend.write(MynaKeychain.keyAccount(id), material.bytes);
      }
    } catch (e) {
      Logger.debug('[Bee] could not write Myna\'s Keychain: $e');
    }
  }

  /// Forgets this app's key and Myna's items for this bracelet (and Myna's
  /// "default" items), so the next connection asks again.
  static Future<void> clear({String? deviceIdHex}) async {
    await _backend.delete(storageKey);
    final ids = <String>[
      if (deviceIdHex != null && deviceIdHex.isNotEmpty) deviceIdHex.toLowerCase(),
      '',
    ];
    for (final id in ids) {
      try {
        await MynaKeychain.backend.delete(MynaKeychain.keyAccount(id));
        await MynaKeychain.backend.delete(MynaKeychain.tokenAccount(id));
      } catch (e) {
        Logger.debug('[Bee] could not clear Myna\'s Keychain: $e');
      }
    }
    _hasKeyCached = false;
  }
}
