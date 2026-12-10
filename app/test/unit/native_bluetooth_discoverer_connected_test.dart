import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/services/devices/discovery/native_bluetooth_discoverer.dart';

// iOS reports a device that is already linked to the phone (it no longer advertises) with the
// service it matched, written as CoreBluetooth prints it: upper case, 16-bit ids short.
void main() {
  test('an Omi already connected to the phone is listed as an Omi', () {
    final p = BlePeripheral(
      uuid: 'A1B2C3D4-0000-1111-2222-333344445555',
      name: 'Omi',
      rssi: 0,
      serviceUuids: ['19B10000-E8F2-537E-4F6C-D104768A1214'],
    );
    expect(NativeBluetoothDiscoverer.isSupportedPeripheral(p), isTrue);
    expect(NativeBluetoothDiscoverer.peripheralToDevice(p).type, DeviceType.omi);
  });

  test('a Bee already connected to the phone is listed as a Bee', () {
    final p = BlePeripheral(uuid: 'B1', name: 'Bee', rssi: 0, serviceUuids: ['D5C4']);
    expect(NativeBluetoothDiscoverer.isSupportedPeripheral(p), isTrue);
    expect(NativeBluetoothDiscoverer.peripheralToDevice(p).type, DeviceType.bee);
  });
}
