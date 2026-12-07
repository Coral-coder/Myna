import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/myna/myna_startup_watchdog.dart';

void main() {
  tearDown(MynaStartupWatchdog.disarm);

  test('shows the stalled screen when start-up runs past the delay', () async {
    Widget? shown;
    MynaStartupWatchdog.arm(
      stage: () => 'myna_server',
      delay: const Duration(milliseconds: 20),
      show: (app) => shown = app,
    );
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(shown, isA<MynaStartupStalledApp>());
    expect((shown! as MynaStartupStalledApp).stage(), 'myna_server');
    expect(MynaStartupWatchdog.fired, isTrue);
  });

  test('shows nothing when start-up disarms it in time', () async {
    Widget? shown;
    MynaStartupWatchdog.arm(
      stage: () => 'boot',
      delay: const Duration(milliseconds: 40),
      show: (app) => shown = app,
    );
    MynaStartupWatchdog.disarm();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(shown, isNull);
    expect(MynaStartupWatchdog.fired, isFalse);
  });

  test('names the start-up steps in plain words', () {
    expect(describeStartupStage('myna_server'), 'finding your Myna Server');
    expect(describeStartupStage(null), 'getting ready');
    expect(describeStartupStage('something_new'), 'something_new');
  });
}
