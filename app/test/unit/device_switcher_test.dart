import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/services/devices/device_switcher.dart';

BtDevice _device(String id, DeviceType type) => BtDevice(name: id, id: id, type: type, rssi: -50);

class _Rig {
  _Rig({this.connectResult = true}) {
    switcher = DeviceSwitcher(
      remembered: () => remembered,
      activeId: () => active.id,
      inRangeIds: () => inRange,
      isConnected: (id) => connected.contains(id),
      setActive: (device) async {
        log.add('active:${device.id}');
        active = device;
      },
      release: (id) async {
        log.add('release:$id');
        connected.remove(id);
      },
      connect: (device) async {
        log.add('connect:${device.id}');
        final ok = await (connectGate?.future ?? Future.value(connectResult));
        if (ok) connected.add(device.id);
        return ok;
      },
      scan: () async {
        scans++;
        inRange = Set.of(nextScan ?? inRange);
      },
    );
  }

  final omi = _device('OMI-1', DeviceType.omi);
  final bee = _device('BEE-1', DeviceType.bee);
  late List<BtDevice> remembered = [omi, bee];
  late BtDevice active = omi;
  Set<String> inRange = {};
  final Set<String> connected = {};
  final List<String> log = [];
  bool connectResult;
  Completer<bool>? connectGate;
  int scans = 0;
  Set<String>? nextScan;
  late final DeviceSwitcher switcher;
}

void main() {
  group('DeviceSwitchPolicy', () {
    final omi = _device('OMI-1', DeviceType.omi);
    final bee = _device('BEE-1', DeviceType.bee);

    test('alternatives are every other remembered device, once each', () {
      final dup = _device('bee-1', DeviceType.bee);
      expect(DeviceSwitchPolicy.alternatives([omi, bee, dup, BtDevice.empty()], 'omi-1'), [bee]);
      expect(DeviceSwitchPolicy.alternatives([omi], 'OMI-1'), isEmpty);
    });

    test('failover only picks a device in range', () {
      expect(DeviceSwitchPolicy.failoverTarget(remembered: [omi, bee], lostId: 'OMI-1', inRangeIds: {}), isNull);
      expect(DeviceSwitchPolicy.failoverTarget(remembered: [omi, bee], lostId: 'OMI-1', inRangeIds: {'bee-1'}), bee);
    });
  });

  group('DeviceSwitcher.switchTo', () {
    test('sets the new device active, lets the old one go, then connects', () async {
      final rig = _Rig()..connected.add('OMI-1');
      expect(await rig.switcher.switchTo(rig.bee), isTrue);
      expect(rig.log, ['active:BEE-1', 'release:OMI-1', 'connect:BEE-1']);
      expect(rig.active, rig.bee);
      expect(rig.switcher.switching, isNull);
    });

    test('switching to the connected active device does nothing', () async {
      final rig = _Rig()..connected.add('OMI-1');
      expect(await rig.switcher.switchTo(rig.omi), isTrue);
      expect(rig.log, isEmpty);
    });

    test('a second tap wins over a first that is still connecting', () async {
      final rig = _Rig()..connectGate = Completer<bool>();
      final first = rig.switcher.switchTo(rig.bee);
      await Future<void>.delayed(Duration.zero);
      expect(rig.switcher.switching, rig.bee);
      rig.connectGate = null;
      final second = rig.switcher.switchTo(rig.omi);
      expect(await second, isTrue);
      expect(rig.active, rig.omi);
      expect(await first.timeout(const Duration(milliseconds: 10), onTimeout: () => false), isFalse);
    });
  });

  group('DeviceSwitcher failover', () {
    test('moves to the other device in range when the active one stays down', () {
      fakeAsync((async) {
        final rig = _Rig()..inRange = {'BEE-1'};
        rig.switcher.onActiveLost('OMI-1');
        async.elapse(const Duration(seconds: 7));
        expect(rig.log, isEmpty);
        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(rig.log, ['active:BEE-1', 'connect:BEE-1', 'release:OMI-1']);
        expect(rig.active, rig.bee);
      });
    });

    test('a reconnect of the active device cancels the fallback', () {
      fakeAsync((async) {
        final rig = _Rig()..inRange = {'BEE-1'};
        rig.switcher.onActiveLost('OMI-1');
        rig.switcher.onConnected('OMI-1');
        async.elapse(const Duration(seconds: 10));
        expect(rig.log, isEmpty);
      });
    });

    test('nothing in range: the active device stays as it is', () {
      fakeAsync((async) {
        final rig = _Rig();
        rig.switcher.onActiveLost('OMI-1');
        async.elapse(const Duration(seconds: 10));
        expect(rig.log, isEmpty);
        expect(rig.active, rig.omi);
      });
    });

    test('a fallback that fails to connect gives the active slot back', () {
      fakeAsync((async) {
        final rig = _Rig(connectResult: false)..inRange = {'BEE-1'};
        rig.switcher.onActiveLost('OMI-1');
        async.elapse(const Duration(seconds: 9));
        async.flushMicrotasks();
        expect(rig.log, ['active:BEE-1', 'connect:BEE-1', 'active:OMI-1']);
        expect(rig.active, rig.omi);
      });
    });
  });

  group('using whichever device is on', () {
    test('a drop with no recent scan looks before giving up, and finds the Bee', () {
      fakeAsync((async) {
        final rig = _Rig()..nextScan = {'BEE-1'};
        rig.switcher.onActiveLost('OMI-1');
        async.elapse(const Duration(seconds: 9));
        async.flushMicrotasks();
        expect(rig.scans, 1);
        expect(rig.log, ['active:BEE-1', 'connect:BEE-1', 'release:OMI-1']);
      });
    });

    test('at launch, an Omi that is off gives way to a Bee that is on', () {
      fakeAsync((async) {
        final rig = _Rig()..nextScan = {'BEE-1'};
        rig.switcher.watchForAnotherDevice();
        async.elapse(const Duration(seconds: 7));
        expect(rig.log, isEmpty);
        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(rig.log, ['active:BEE-1', 'connect:BEE-1', 'release:OMI-1']);
        expect(rig.active, rig.bee);
        expect(rig.switcher.lookingForAnother, isFalse);
      });
    });

    test('keeps looking until a device comes on, then stops', () {
      fakeAsync((async) {
        final rig = _Rig()..nextScan = {};
        rig.switcher.watchForAnotherDevice();
        async.elapse(const Duration(seconds: 9));
        async.flushMicrotasks();
        expect(rig.log, isEmpty);
        expect(rig.switcher.lookingForAnother, isTrue);
        rig.nextScan = {'BEE-1'};
        async.elapse(const Duration(seconds: 31));
        async.flushMicrotasks();
        expect(rig.active, rig.bee);
        expect(rig.switcher.lookingForAnother, isFalse);
        final scans = rig.scans;
        async.elapse(const Duration(minutes: 5));
        expect(rig.scans, scans);
      });
    });

    test('the active device coming back on its own ends the search', () {
      fakeAsync((async) {
        final rig = _Rig()..nextScan = {};
        rig.switcher.watchForAnotherDevice();
        async.elapse(const Duration(seconds: 9));
        async.flushMicrotasks();
        rig.connected.add('OMI-1');
        rig.switcher.onConnected('OMI-1');
        expect(rig.switcher.lookingForAnother, isFalse);
        async.elapse(const Duration(minutes: 5));
        expect(rig.log, isEmpty);
      });
    });

    test('looks less often after a while, to spare the battery', () {
      fakeAsync((async) {
        final rig = _Rig()..nextScan = {};
        rig.switcher.watchForAnotherDevice();
        async.elapse(const Duration(seconds: 8) + const Duration(seconds: 30) * 9);
        async.flushMicrotasks();
        expect(rig.scans, 10);
        async.elapse(const Duration(seconds: 60));
        expect(rig.scans, 10);
        async.elapse(const Duration(seconds: 61));
        expect(rig.scans, 11);
      });
    });

    test('with only one remembered device there is nothing to look for', () {
      fakeAsync((async) {
        final rig = _Rig()..remembered = [_device('OMI-1', DeviceType.omi)];
        rig.switcher.watchForAnotherDevice();
        expect(rig.switcher.lookingForAnother, isFalse);
        async.elapse(const Duration(minutes: 3));
        expect(rig.scans, 0);
      });
    });

    test('a tap on Disconnect stops the search', () {
      fakeAsync((async) {
        final rig = _Rig()..nextScan = {};
        rig.switcher.watchForAnotherDevice();
        rig.switcher.stopLooking();
        async.elapse(const Duration(minutes: 3));
        expect(rig.scans, 0);
      });
    });
  });
}
