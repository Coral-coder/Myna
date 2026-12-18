import 'package:flutter_test/flutter_test.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/pages/settings/my_devices_page.dart';

void main() {
  test('each device row says where it stands', () {
    expect(myDeviceState(active: true, connected: true, switching: false), 'Connected');
    expect(myDeviceState(active: true, connected: false, switching: false), 'In use, not connected');
    expect(myDeviceState(active: false, connected: false, switching: false), 'Tap to use');
    expect(myDeviceState(active: false, connected: false, switching: true), 'Connecting');
  });

  test('a device with no advertised name is named by its kind', () {
    expect(myDeviceName(BtDevice(name: '', id: 'A', type: DeviceType.bee, rssi: 0)), 'Bee');
    expect(myDeviceName(BtDevice(name: ' ', id: 'B', type: DeviceType.omi, rssi: 0)), 'Omi');
    expect(myDeviceName(BtDevice(name: 'Omi DevKit 2', id: 'C', type: DeviceType.omi, rssi: 0)), 'Omi DevKit 2');
  });
}
