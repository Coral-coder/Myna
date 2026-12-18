import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/services/devices/discovery/device_locator.dart';
import 'package:omi/utils/logger.dart';

/// Brings the Bee bracelet that the Swift Myna app paired into this app's saved
/// devices, once, so it shows in Settings and Home connects to it without a
/// new pairing. The Swift app kept the bracelet's CoreBluetooth identifier in
/// UserDefaults "myna.bee.peripheralID"; its keys are already read from the
/// Keychain by MynaKeychain.
class MynaLegacyDevices {
  static const MethodChannel _channel = MethodChannel('com.lightwave.myna/bee_keychain');

  static final RegExp _uuid = RegExp(r'^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$');

  /// The Bee to add, or null when there is none or it is already saved.
  @visibleForTesting
  static BtDevice? beeToImport({required String? legacyId, required Iterable<BtDevice> saved}) {
    final id = (legacyId ?? '').trim().toUpperCase();
    if (!_uuid.hasMatch(id)) return null;
    if (saved.any((device) => device.id.toUpperCase() == id)) return null;
    return BtDevice(
      name: 'Bee',
      id: id,
      type: DeviceType.bee,
      rssi: 0,
      locator: DeviceLocator.bluetooth(deviceId: id),
    );
  }

  /// Runs once per install, after SharedPreferencesUtil.init. The Bee becomes
  /// the active device only when no device is active yet.
  static Future<void> importAtLaunch({Future<String?> Function()? readLegacyId}) async {
    try {
      await _import(readLegacyId);
    } catch (e) {
      // Never hold up launch over this; the next launch tries again.
      Logger.debug('[Myna] could not bring back the old Bee: $e');
    }
  }

  static Future<void> _import(Future<String?> Function()? readLegacyId) async {
    final prefs = SharedPreferencesUtil();
    if (prefs.mynaLegacyBeeImported) return;
    if (readLegacyId == null && (kIsWeb || !Platform.isIOS)) return;
    String? legacyId;
    try {
      legacyId = await (readLegacyId ?? _readLegacyId)().timeout(const Duration(seconds: 3));
    } catch (e) {
      Logger.debug('[Myna] old Bee pairing unreadable: $e');
      return; // Try again next launch.
    }
    final bee = beeToImport(legacyId: legacyId, saved: [...prefs.btDevices, prefs.btDevice]);
    if (bee != null) {
      if (prefs.btDevice.id.isEmpty) {
        await prefs.btDeviceSet(bee);
      } else {
        await prefs.btDeviceRemember(bee);
      }
      Logger.debug('[Myna] brought back the Bee paired in the old app');
    }
    prefs.mynaLegacyBeeImported = true;
  }

  static Future<String?> _readLegacyId() async {
    try {
      return await _channel.invokeMethod<String>('legacyBeePeripheral');
    } on MissingPluginException {
      return null;
    }
  }
}
