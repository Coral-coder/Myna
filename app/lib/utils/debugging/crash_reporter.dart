import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:omi/utils/debug_log_manager.dart';

/// Myna keeps crash reports on the phone: no Firebase, no Crashlytics, nothing
/// sent anywhere. Errors go to the debug log (Settings > Developer, when the
/// file log is on) and to the console.
class CrashReporter {
  static final CrashReporter _instance = CrashReporter._internal();
  static CrashReporter get instance => _instance;

  CrashReporter._internal();

  factory CrashReporter() => _instance;

  static Future<void> init() async {}

  void identifyUser(String email, String name, String userId) {}

  void logInfo(String message) => debugPrint(message);

  void logError(String message) => debugPrint('ERROR: $message');

  void logWarn(String message) => debugPrint('WARN: $message');

  void logDebug(String message) => debugPrint('DEBUG: $message');

  void logVerbose(String message) => debugPrint('VERBOSE: $message');

  void setUserAttribute(String key, String value) {}

  void setEnabled(bool isEnabled) {}

  Future<void> reportCrash(
    Object exception,
    StackTrace stackTrace, {
    Map<String, String>? userAttributes,
  }) async {
    _record(exception, stackTrace, 'crash');
  }

  Future<void> reportNonFatal(
    Object exception,
    StackTrace stackTrace, {
    Map<String, String> userAttributes = const {},
  }) async {
    _record(exception, stackTrace, 'non_fatal');
  }

  void _record(Object exception, StackTrace stackTrace, String kind) {
    try {
      debugPrint('$kind: $exception');
      DebugLogManager.logError(exception, stackTrace, kind);
    } catch (_) {
      // Diagnostics must not create a recursive uncaught-error report.
    }
  }

  NavigatorObserver? getNavigatorObserver() => null;

  bool get isSupported => true;
}
