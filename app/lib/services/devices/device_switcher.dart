import 'dart:async';

import 'package:omi/backend/schema/bt_device/bt_device.dart';

/// Which remembered device Myna can switch to, and which to fall back to.
///
/// Myna remembers every wearable it has paired (an Omi device and a Bee
/// bracelet, say). One of them is active: it is the one Myna listens through
/// and reconnects to. These rules pick the others.
class DeviceSwitchPolicy {
  const DeviceSwitchPolicy._();

  static bool sameId(String a, String b) => a.isNotEmpty && a.toUpperCase() == b.toUpperCase();

  /// The remembered devices other than [activeId], one per id, in the order
  /// they were saved.
  static List<BtDevice> alternatives(List<BtDevice> remembered, String activeId) {
    final seen = <String>{};
    final result = <BtDevice>[];
    for (final device in remembered) {
      final key = device.id.toUpperCase();
      if (device.id.isEmpty || sameId(device.id, activeId) || !seen.add(key)) continue;
      result.add(device);
    }
    return result;
  }

  /// When [lostId] drops, the device to try instead: one the last scan saw
  /// first, otherwise none. A device that is not in range is never tried, so
  /// a pendant left at home doesn't take the active slot from the one that
  /// just dropped for a moment.
  static BtDevice? failoverTarget({
    required List<BtDevice> remembered,
    required String lostId,
    required Set<String> inRangeIds,
  }) {
    final inRange = inRangeIds.map((id) => id.toUpperCase()).toSet();
    for (final device in alternatives(remembered, lostId)) {
      if (inRange.contains(device.id.toUpperCase())) return device;
    }
    return null;
  }
}

typedef DeviceConnect = Future<bool> Function(BtDevice device);
typedef DeviceRelease = Future<void> Function(String deviceId);
typedef DeviceSetActive = Future<void> Function(BtDevice device);

/// Switches the active device in one step, and falls back to another
/// remembered device when the active one drops and stays down.
///
/// Every call starts a new attempt, so a second tap while the first is still
/// connecting wins, and a late answer from the first changes nothing.
class DeviceSwitcher {
  DeviceSwitcher({
    required this.remembered,
    required this.activeId,
    required this.inRangeIds,
    required this.isConnected,
    required this.setActive,
    required this.connect,
    required this.release,
    this.scan,
    this.failoverDelay = const Duration(seconds: 8),
    this.lookEvery = const Duration(seconds: 30),
    this.lookEveryLater = const Duration(minutes: 2),
    this.quickLooks = 10,
  });

  final List<BtDevice> Function() remembered;
  final String Function() activeId;
  final Set<String> Function() inRangeIds;
  final bool Function(String deviceId) isConnected;
  final DeviceSetActive setActive;
  final DeviceConnect connect;
  final DeviceRelease release;

  /// A short Bluetooth scan that refreshes [inRangeIds]. Without it Myna only
  /// knows what the last scan saw, which is often nothing.
  final Future<void> Function()? scan;
  final Duration failoverDelay;

  /// While no remembered device is connected, how often Myna looks for one:
  /// every [lookEvery] for the first [quickLooks] looks, then every
  /// [lookEveryLater] to spare the battery.
  final Duration lookEvery;
  final Duration lookEveryLater;
  final int quickLooks;

  int _attempt = 0;
  Timer? _failover;
  Timer? _look;
  int _looks = 0;
  bool _looking = false;
  bool _disposed = false;

  /// The device a switch is connecting to right now, if any.
  BtDevice? switching;

  final _changes = StreamController<void>.broadcast(sync: true);

  /// Fires when [switching] changes.
  Stream<void> get changes => _changes.stream;

  List<BtDevice> get alternatives => DeviceSwitchPolicy.alternatives(remembered(), activeId());

  /// Makes [target] the active device and connects it. The device it
  /// replaces is let go, so Myna stops reconnecting to it until it is picked
  /// again. Returns whether [target] ended up connected and still active.
  Future<bool> switchTo(BtDevice target) async {
    if (_disposed || target.id.isEmpty) return false;
    _failover?.cancel();
    final attempt = ++_attempt;
    final previous = activeId();
    if (DeviceSwitchPolicy.sameId(previous, target.id) && isConnected(target.id)) return true;

    _setSwitching(target);
    try {
      // Active first: the reconnect logic follows the active device, so the
      // old one is not brought back while the new one connects.
      await setActive(target);
      if (previous.isNotEmpty && !DeviceSwitchPolicy.sameId(previous, target.id)) {
        await release(previous);
      }
      if (!_isCurrent(attempt)) return false;
      final ok = await connect(target);
      return ok && _isCurrent(attempt);
    } finally {
      if (_isCurrent(attempt)) _setSwitching(null);
    }
  }

  /// Call when the active device's link drops by itself (not a switch or a
  /// tap on Disconnect). After [failoverDelay], if it is still down and
  /// another remembered device is in range, Myna moves to that one.
  void onActiveLost(String lostId) {
    if (_disposed || lostId.isEmpty) return;
    _failover?.cancel();
    final attempt = _attempt;
    _failover = Timer(failoverDelay, () => unawaited(_failOver(lostId, attempt)));
  }

  /// Call whenever a device connects: a reconnect of the active one ends any
  /// pending fallback.
  void onConnected(String deviceId) {
    if (DeviceSwitchPolicy.sameId(deviceId, activeId())) {
      _failover?.cancel();
      _stopLooking();
    }
  }

  /// Whether Myna is looking for another remembered device to switch to.
  bool get lookingForAnother => _look != null;

  /// Call at launch and whenever Myna tries to reach the active device: if
  /// it isn't connected after [failoverDelay] and another remembered device
  /// is around, Myna switches to that one, and keeps looking until one of
  /// them connects. With only one remembered device this does nothing; the
  /// usual reconnect brings that one back.
  void watchForAnotherDevice() {
    if (_disposed || alternatives.isEmpty || _look != null) return;
    _looks = 0;
    _look = Timer(failoverDelay, _lookOnce);
  }

  /// Stops looking for another device, after a tap on Disconnect say.
  void stopLooking() => _stopLooking();

  void _stopLooking() {
    _look?.cancel();
    _look = null;
    _looks = 0;
  }

  void _scheduleNextLook() {
    if (_disposed) return;
    _looks++;
    _look = Timer(_looks < quickLooks ? lookEvery : lookEveryLater, _lookOnce);
  }

  void _lookOnce() {
    if (_disposed || _looking) return;
    final active = activeId();
    if (alternatives.isEmpty || (active.isNotEmpty && isConnected(active))) {
      _stopLooking();
      return;
    }
    if (switching != null) {
      _scheduleNextLook();
      return;
    }
    _looking = true;
    unawaited(_lookForAnother(active).whenComplete(() {
      _looking = false;
      if (_disposed) return;
      final now = activeId();
      if (now.isNotEmpty && isConnected(now)) {
        _stopLooking();
      } else {
        _scheduleNextLook();
      }
    }));
  }

  Future<bool> _lookForAnother(String lostId) async {
    try {
      await scan?.call();
    } catch (_) {
      return false;
    }
    if (_disposed) return false;
    if (lostId.isNotEmpty && isConnected(lostId)) return false;
    return _moveTo(lostId, DeviceSwitchPolicy.failoverTarget(
      remembered: remembered(),
      lostId: lostId,
      inRangeIds: inRangeIds(),
    ));
  }

  Future<bool> _failOver(String lostId, int attempt) async {
    if (_disposed || attempt != _attempt) return false;
    if (!DeviceSwitchPolicy.sameId(activeId(), lostId) || isConnected(lostId)) return false;
    var target = DeviceSwitchPolicy.failoverTarget(
      remembered: remembered(),
      lostId: lostId,
      inRangeIds: inRangeIds(),
    );
    if (target == null && scan != null) {
      // The last scan is usually old: look now before giving up.
      try {
        await scan!();
      } catch (_) {}
      if (_disposed || attempt != _attempt) return false;
      if (!DeviceSwitchPolicy.sameId(activeId(), lostId) || isConnected(lostId)) return false;
      target = DeviceSwitchPolicy.failoverTarget(
        remembered: remembered(),
        lostId: lostId,
        inRangeIds: inRangeIds(),
      );
    }
    if (target == null) {
      // Nothing else around yet: keep looking, so whichever device comes on
      // first (the one that dropped or another) is picked up.
      watchForAnotherDevice();
      return false;
    }
    return _moveTo(lostId, target);
  }

  Future<bool> _moveTo(String lostId, BtDevice? target) async {
    if (_disposed || target == null) return false;

    final mine = ++_attempt;
    _setSwitching(target);
    try {
      await setActive(target);
      final ok = await connect(target);
      if (!_isCurrent(mine)) return false;
      if (!ok) {
        // Nothing better connected: keep reconnecting to the one that dropped.
        await setActive(remembered().firstWhere(
          (d) => DeviceSwitchPolicy.sameId(d.id, lostId),
          orElse: () => target,
        ));
        return false;
      }
      if (lostId.isNotEmpty) await release(lostId);
      return true;
    } finally {
      if (_isCurrent(mine)) _setSwitching(null);
    }
  }

  bool _isCurrent(int attempt) => !_disposed && attempt == _attempt;

  void _setSwitching(BtDevice? device) {
    if (identical(switching, device)) return;
    switching = device;
    if (!_changes.isClosed) _changes.add(null);
  }

  void dispose() {
    _disposed = true;
    _failover?.cancel();
    _look?.cancel();
    unawaited(_changes.close());
  }
}
