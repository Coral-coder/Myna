import 'dart:async';

import 'package:flutter/material.dart';

/// Never leave Myna on its launch picture.
///
/// iOS keeps the launch picture up until Flutter draws its first frame, and
/// Flutter draws nothing until start-up calls runApp. If any start-up step
/// waits on something that never answers, the phone shows the launch picture
/// forever and nobody can tell which step it is. The watchdog is armed when
/// start-up begins and disarmed just before start-up shows its first screen.
/// If it fires first, it shows a screen that names the step start-up is
/// waiting on. Start-up keeps going underneath, and the app replaces this
/// screen as soon as it is ready.
class MynaStartupWatchdog {
  MynaStartupWatchdog._();

  static const Duration defaultDelay = Duration(seconds: 15);

  static Timer? _timer;

  /// True after the watchdog has shown its screen during this start-up.
  static bool fired = false;

  static void arm({
    required String? Function() stage,
    Duration delay = defaultDelay,
    void Function(Widget app) show = runApp,
  }) {
    disarm();
    fired = false;
    _timer = Timer(delay, () {
      _timer = null;
      fired = true;
      show(MynaStartupStalledApp(stage: stage));
    });
  }

  static void disarm() {
    _timer?.cancel();
    _timer = null;
  }

  static bool get armed => _timer != null;
}

/// Plain words for the start-up steps that can wait on something outside the app.
String describeStartupStage(String? stage) => switch (stage) {
      null || 'before_stages' || 'boot' => 'getting ready',
      'myna_server' => 'finding your Myna Server',
      'notification_service' => 'setting up notifications',
      'shared_preferences' => 'reading saved settings',
      'myna_legacy_devices' => 'bringing back your Bee',
      'myna_transcription' => 'setting up transcription',
      'platform_services' => 'reading phone details',
      'service_manager_init' => 'checking the network',
      'resolve_auth' => 'reading your pairing',
      'restore_onboarding' => 'reading setup state',
      'bind_owner' => 'checking your account',
      'opus_load' => 'loading the audio codec',
      'ble_setup' => 'setting up Bluetooth',
      'service_manager_start' => 'starting device and recording services',
      _ => stage ?? 'getting ready',
    };

/// The screen the watchdog shows. It reads the current step every second.
class MynaStartupStalledApp extends StatefulWidget {
  const MynaStartupStalledApp({super.key, required this.stage});

  final String? Function() stage;

  @override
  State<MynaStartupStalledApp> createState() => _MynaStartupStalledAppState();
}

class _MynaStartupStalledAppState extends State<MynaStartupStalledApp> {
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final stage = widget.stage();
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: const Color(0xFF111111),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Myna is taking longer than it should to start.',
                  style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 16),
                Text(
                  'Still waiting on: ${describeStartupStage(stage)}',
                  style: const TextStyle(color: Colors.white70, fontSize: 17),
                ),
                const SizedBox(height: 8),
                Text(
                  'Step: ${stage ?? 'before_stages'}',
                  style: const TextStyle(color: Colors.white38, fontSize: 13),
                ),
                const SizedBox(height: 24),
                const Text(
                  'It opens by itself as soon as that finishes. If it stays here, send a screenshot of this screen.',
                  style: TextStyle(color: Colors.white54, fontSize: 15),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
