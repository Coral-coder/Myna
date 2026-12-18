import 'package:flutter_test/flutter_test.dart';

import 'package:omi/providers/device_provider.dart';

// Add a Device used to stop scanning as soon as any device was saved, so a second one could only
// be added after disconnecting the first.
void main() {
  test('Add a Device keeps scanning while another device is saved and connected', () {
    expect(DeviceProvider.discoveryAllowed(addingDevice: true, paired: true, connected: true), isTrue);
  });

  test('the background scan still stops once a device is saved', () {
    expect(DeviceProvider.discoveryAllowed(addingDevice: false, paired: true, connected: false), isFalse);
    expect(DeviceProvider.discoveryAllowed(addingDevice: false, paired: false, connected: true), isFalse);
    expect(DeviceProvider.discoveryAllowed(addingDevice: false, paired: false, connected: false), isTrue);
  });
}
