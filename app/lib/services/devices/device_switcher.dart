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
    this.failoverDelay = const Duration(seconds: 8),
  });

  final List<BtDevice> Function() remembered;
  final String Function() activeId;
  final Set<String> Function() inRangeIds;
  final bool Function(String deviceId) isConnected;
  final DeviceSetActive setActive;
  final DeviceConnect connect;
  final DeviceRelease release;
  final Duration failoverDelay;

  int _attempt = 0;
  Timer? _failover;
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
    if (DeviceSwitchPolicy.sameId(deviceId, activeId())) _failover?.cancel();
  }

  Future<bool> _failOver(String lostId, int attempt) async {
    if (_disposed || attempt != _attempt) return false;
    if (!DeviceSwitchPolicy.sameId(activeId(), lostId) || isConnected(lostId)) return false;
    final target = DeviceSwitchPolicy.failoverTarget(
      remembered: remembered(),
      lostId: lostId,
      inRangeIds: inRangeIds(),
    );
    if (target == null) return false;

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
      await release(lostId);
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
    unawaited(_changes.close());
  }
}
