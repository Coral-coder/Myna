import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/myna/myna_legacy_devices.dart';
import 'package:omi/services/devices/discovery/device_locator.dart';

const _beeId = '6F1C2B9A-0D3E-4A5B-8C7D-112233445566';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('beeToImport', () {
    test('turns the old app\'s identifier into a saved Bee', () {
      final bee = MynaLegacyDevices.beeToImport(legacyId: _beeId.toLowerCase(), saved: const []);
      expect(bee, isNotNull);
      expect(bee!.id, _beeId);
      expect(bee.type, DeviceType.bee);
      expect(bee.locator?.kind, TransportKind.bluetooth);
      expect(bee.locator?.bluetoothId, _beeId);
    });

    test('ignores a missing or malformed identifier', () {
      expect(MynaLegacyDevices.beeToImport(legacyId: null, saved: const []), isNull);
      expect(MynaLegacyDevices.beeToImport(legacyId: '', saved: const []), isNull);
      expect(MynaLegacyDevices.beeToImport(legacyId: 'not-a-uuid', saved: const []), isNull);
    });

    test('does not add a Bee that is already saved', () {
      final saved = [BtDevice(name: 'Bee', id: _beeId, type: DeviceType.bee, rssi: 0)];
      expect(MynaLegacyDevices.beeToImport(legacyId: _beeId.toLowerCase(), saved: saved), isNull);
    });
  });

  group('importAtLaunch', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await SharedPreferencesUtil.init();
    });

    test('makes the old Bee the active device when none is active, once', () async {
      await MynaLegacyDevices.importAtLaunch(readLegacyId: () async => _beeId);
      final prefs = SharedPreferencesUtil();
      expect(prefs.btDevice.id, _beeId);
      expect(prefs.btDevices.map((d) => d.id), [_beeId]);
      expect(prefs.mynaLegacyBeeImported, isTrue);

      // Forgotten later in the app: it must not come back on the next launch.
      await prefs.btDeviceForget(_beeId);
      await MynaLegacyDevices.importAtLaunch(readLegacyId: () async => _beeId);
      expect(prefs.btDevices, isEmpty);
    });

    test('keeps the active device and adds the Bee beside it', () async {
      final prefs = SharedPreferencesUtil();
      final omi = BtDevice(name: 'Omi', id: 'AAAAAAAA-0000-0000-0000-000000000001', type: DeviceType.omi, rssi: 0);
      await prefs.btDeviceSet(omi);
      await MynaLegacyDevices.importAtLaunch(readLegacyId: () async => _beeId);
      expect(prefs.btDevice.id, omi.id);
      expect(prefs.btDevices.map((d) => d.id), containsAll([omi.id, _beeId]));
    });

    test('a failed read is retried on the next launch', () async {
      await MynaLegacyDevices.importAtLaunch(readLegacyId: () async => throw Exception('channel'));
      final prefs = SharedPreferencesUtil();
      expect(prefs.mynaLegacyBeeImported, isFalse);
      expect(prefs.btDevices, isEmpty);
    });
  });
}
