import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/utils/debug_log_manager.dart';

class _Documents extends PathProviderPlatform {
  _Documents(this.path);

  final String path;

  @override
  Future<String> getApplicationDocumentsPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late PathProviderPlatform previousProvider;

  // The manager caches its file for the process lifetime, so share one temp
  // directory across these tests and await every operation before removing it.
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('debug-logs-');
    previousProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Documents(directory.path);
    SharedPreferences.setMockInitialValues({'devLogsToFileEnabled': true});
    await SharedPreferencesUtil.init();
  });

  tearDownAll(() async {
    PathProviderPlatform.instance = previousProvider;
    await directory.delete(recursive: true);
  });

  test('50 concurrent events initialize the file and preserve complete JSON lines in order', () async {
    // Do not pre-initialize the manager: the first append must also be queued.
    final payloads = List.generate(50, (i) => 'payload-$i-${'x' * (32 * 1024)}-end-$i');
    await Future.wait(
      List.generate(payloads.length, (i) => DebugLogManager.logEvent('concurrent', {'id': i, 'payload': payloads[i]})),
    );

    final file = (await DebugLogManager.getLogFile())!;
    final contents = await file.readAsString();
    expect(contents.endsWith('\n'), isTrue);
    final lines = const LineSplitter().convert(contents);
    expect(lines, hasLength(50));
    final records = lines.map((line) => jsonDecode(line) as Map<String, dynamic>).toList();
    expect(records.map((record) => record['id']), orderedEquals(List.generate(50, (i) => i)));
    for (var i = 0; i < records.length; i++) {
      expect(records[i]['payload'], payloads[i]);
      expect(records[i]['type'], 'concurrent');
      expect(records[i]['level'], 'EVENT');
      expect(records[i]['timestamp'], matches(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$'));
    }
    await DebugLogManager.clear();
  });

  test('rotation truncates a file over the 5MB cap before appending', () async {
    final file = (await DebugLogManager.getLogFile())!;
    await file.writeAsString('x' * (5 * 1024 * 1024 + 1));

    await Future.wait(List.generate(50, (i) => DebugLogManager.logEvent('after_rotation', {'id': i})));

    final lines = await file.readAsLines();
    expect(lines, hasLength(50));
    final records = lines.map((line) => jsonDecode(line) as Map<String, dynamic>).toList();
    expect(records.map((record) => record['id']), orderedEquals(List.generate(50, (i) => i)));
    expect(records.every((record) => record['type'] == 'after_rotation'), isTrue);
    await DebugLogManager.clear();
  });

  test('clear waits for earlier appends and precedes later appends', () async {
    await Future.wait([
      ...List.generate(50, (i) => DebugLogManager.logInfo('before-clear-$i')),
      DebugLogManager.clear(),
      DebugLogManager.logWarning('after-clear'),
    ]);

    final lines = await (await DebugLogManager.getLogFile())!.readAsLines();
    expect(lines, hasLength(1));
    expect((jsonDecode(lines.single) as Map<String, dynamic>)['message'], 'after-clear');
    await DebugLogManager.clear();
  });

  test('logError preserves a distinct exception alongside the message', () async {
    addTearDown(DebugLogManager.clear);
    final error = PlatformException(code: 'WrongArguments', message: 'Bluetooth is unauthorized');
    final stack = StackTrace.fromString('synthetic stack');
    await DebugLogManager.logError(error, stack, 'FlutterError', {'source': 'dfu'});
    await DebugLogManager.logError(error);
    await DebugLogManager.logError(error, null, error.toString());

    final lines = await (await DebugLogManager.getLogFile())!.readAsLines();
    final rows = lines.map((line) => jsonDecode(line) as Map<String, dynamic>).toList();
    expect(rows.first['message'], 'FlutterError');
    expect(rows.first['error'], error.toString());
    expect(rows.first['stack'], 'synthetic stack');
    expect(rows.first['extra'], {'source': 'dfu'});
    expect(rows.skip(1).map((row) => row['message']), everyElement(error.toString()));
    expect(rows.skip(1).map((row) => row.containsKey('error')), everyElement(false));
  });

  test('clear deletes native iOS lifecycle logs', () async {
    final log = File('${directory.path}/omi_debug_20200101_ios_lifecycle.log');
    await log.writeAsString('restore_launch');

    await DebugLogManager.clear();

    expect(await log.exists(), isFalse);
  });

  test('three-day pruning deletes old native iOS lifecycle logs and keeps recent ones', () async {
    final now = DateTime.now().toUtc();
    File lifecycleLog(int daysAgo) {
      final date = now.subtract(Duration(days: daysAgo)).toIso8601String().substring(0, 10).replaceAll('-', '');
      return File('${directory.path}/omi_debug_${date}_ios_lifecycle.log');
    }

    final old = lifecycleLog(4);
    final recent = lifecycleLog(3);
    addTearDown(DebugLogManager.clear);
    await old.writeAsString('old');
    await recent.writeAsString('recent');

    await DebugLogManager.setEnabled(true);

    expect(await old.exists(), isFalse);
    expect(await recent.readAsString(), 'recent');
  });

  test('disabled logging is a no-op', () async {
    await DebugLogManager.setEnabled(false);
    try {
      await DebugLogManager.logEvent('disabled', {'payload': 'ignored'});
      await DebugLogManager.logEvent('disabled_second', {'stage': 'apns'});
      expect(await (await DebugLogManager.getLogFile())!.readAsString(), isEmpty);
    } finally {
      await DebugLogManager.setEnabled(true);
    }
  });

  test('a failed file write is swallowed and subsequent writes still complete', () async {
    final file = (await DebugLogManager.getLogFile())!;
    await file.delete();
    final obstruction = await Directory(file.path).create();
    try {
      await DebugLogManager.logError(StateError('failed-write'));
      await DebugLogManager.logEvent('after_failure', {'result': 'accepted'});
    } finally {
      await obstruction.delete();
    }

    await DebugLogManager.logError(StateError('recovered'));
    final lines = await file.readAsLines();
    expect(lines, hasLength(1));
    expect((jsonDecode(lines.single) as Map<String, dynamic>)['message'], 'Bad state: recovered');
    await DebugLogManager.clear();
  });
}
