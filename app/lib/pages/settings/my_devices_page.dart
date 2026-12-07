import 'dart:async';

import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/pages/capture/connect.dart';
import 'package:omi/pages/home/device.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:omi/services/devices/device_switcher.dart';
import 'package:omi/services/services.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/device.dart';
import 'package:omi/utils/other/temp.dart';

/// Every wearable Myna remembers (an Omi device, a Bee bracelet, ...), which
/// one is in use and whether it is connected. A tap moves Myna to another one,
/// opens the one in use, or forgets one; Add a Device pairs another without
/// forgetting these.
class MyDevicesPage extends StatefulWidget {
  const MyDevicesPage({super.key});

  @override
  State<MyDevicesPage> createState() => _MyDevicesPageState();
}

/// What a device's row says about it.
String myDeviceState({required bool active, required bool connected, required bool switching}) {
  if (switching) return 'Connecting';
  if (active && connected) return 'Connected';
  if (active) return 'In use, not connected';
  return 'Tap to use';
}

String myDeviceName(BtDevice device) {
  if (device.name.trim().isNotEmpty) return device.name.trim();
  return switch (device.type) {
    DeviceType.bee => 'Bee',
    DeviceType.omi => 'Omi',
    _ => device.type.name,
  };
}

class _MyDevicesPageState extends State<MyDevicesPage> {
  StreamSubscription<void>? _switching;

  @override
  void initState() {
    super.initState();
    _switching = context.read<DeviceProvider>().deviceSwitcher.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    unawaited(_switching?.cancel());
    super.dispose();
  }

  Future<void> _use(DeviceProvider provider, BtDevice device) async {
    final ok = await provider.switchToDevice(device);
    if (!mounted) return;
    setState(() {});
    if (!ok) {
      OmiFeedback.error(context, "Couldn't connect to ${myDeviceName(device)}. Make sure it's on and nearby.");
    }
  }

  Future<void> _forget(BtDevice device, {required bool active}) async {
    final confirmed = await showOmiConfirm(
      context,
      title: 'Forget ${myDeviceName(device)}?',
      message: 'Myna stops connecting to it. You can add it again from Add a Device.',
      confirmLabel: 'Forget',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    final provider = context.read<DeviceProvider>();
    if (active) {
      provider.markDisconnectIntentional(device.id);
      await ServiceManager.instance().device.disconnectDevice(device.id, userInitiated: true);
    }
    await SharedPreferencesUtil().btDeviceForget(device.id);
    if (mounted) setState(() {});
  }

  Future<void> _addDevice() async {
    await routeToPage(context, ConnectDevicePage(onConnected: () {
      if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
    }));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DeviceProvider>();
    final prefs = SharedPreferencesUtil();
    final activeId = prefs.btDevice.id;
    final devices = DeviceSwitchPolicy.alternatives(prefs.btDevices, '');
    final active = devices.where((d) => DeviceSwitchPolicy.sameId(d.id, activeId)).toList();
    final others = devices.where((d) => !DeviceSwitchPolicy.sameId(d.id, activeId)).toList();
    final ordered = [...active, ...others];
    final switching = provider.deviceSwitcher.switching;

    return Scaffold(
      key: const ValueKey('settings_page_my_devices'),
      appBar: AppBar(leading: const OmiBackButton(), title: const Text('My Devices')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(OmiSpacing.lg, OmiSpacing.lg, OmiSpacing.lg, OmiSpacing.xxl),
        children: [
          if (ordered.isNotEmpty)
            OmiSettingsGroup(
              footer: ordered.length > 1
                  ? 'Myna listens through one device at a time. Tap another to switch to it.'
                  : 'Add another device to switch between them.',
              children: [
                for (final device in ordered)
                  _row(
                    provider,
                    device,
                    active: DeviceSwitchPolicy.sameId(device.id, activeId),
                    connected: provider.isConnected &&
                        DeviceSwitchPolicy.sameId(provider.connectedDevice?.id ?? '', device.id),
                    switching: switching != null && DeviceSwitchPolicy.sameId(switching.id, device.id),
                  ),
              ],
            ),
          if (ordered.isNotEmpty) const SizedBox(height: OmiSpacing.xl),
          OmiSettingsGroup(
            children: [
              OmiSettingsRow(
                key: const ValueKey('my_devices_add'),
                leading: const FaIcon(FontAwesomeIcons.plus),
                title: 'Add a Device',
                onTap: _addDevice,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _row(DeviceProvider provider, BtDevice device,
      {required bool active, required bool connected, required bool switching}) {
    return OmiSettingsRow(
      key: ValueKey('my_devices_${device.id}'),
      leading: SizedBox(
        width: 28,
        height: 28,
        child: Image.asset(DeviceUtils.getDeviceImageFromBtDevice(device), fit: BoxFit.contain),
      ),
      title: myDeviceName(device),
      subtitle: myDeviceState(active: active, connected: connected, switching: switching),
      trailing: active && connected
          ? Icon(Icons.check_circle, color: OmiColors.success, size: 20)
          : switching
              ? const SizedBox(width: 18, height: 18, child: OmiSpinner())
              : null,
      onTap: () => showOmiRowMenu(
        context,
        title: myDeviceName(device),
        actions: [
          if (!(active && connected))
            OmiMenuAction(
              icon: Icons.swap_horiz_rounded,
              label: active ? 'Connect' : 'Use This One',
              onSelected: () => unawaited(_use(provider, device)),
            ),
          if (active)
            OmiMenuAction(
              icon: Icons.tune,
              label: 'Device Settings',
              onSelected: () => unawaited(routeToPage(context, const ConnectedDevice())),
            ),
          OmiMenuAction(
            icon: Icons.delete_outline,
            label: 'Forget',
            isDestructive: true,
            onSelected: () => unawaited(_forget(device, active: active)),
          ),
        ],
      ),
    );
  }
}
