import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Myna test builds only: lets the Bee key fetch use the phone's own proxy
/// setting, so a debugging proxy on the network can see that traffic.
///
/// Dart's HttpClient reads proxy settings only from environment variables,
/// which an iOS app doesn't have, so on its own it always connects directly.
/// The native side (ios/Runner/AppDelegate.swift, MynaSystemProxy) reads the
/// phone's setting for one address. Off unless the build passes
/// --dart-define=MYNA_TEST_BUILD=true (the TestFlight workflow does).
class BeeSystemProxy {
  static const bool enabled = bool.fromEnvironment('MYNA_TEST_BUILD');
  static const MethodChannel _channel = MethodChannel('com.lightwave.myna/system_proxy');

  /// The HttpClient findProxy answer for [url] ("PROXY host:port"), or null to
  /// connect directly. [note] gets one line saying which was used (host and
  /// port only).
  static Future<String?> forUrl(Uri url, {void Function(String)? note}) async {
    if (!enabled || kIsWeb || !Platform.isIOS) return null;
    try {
      final answer = await _channel.invokeMapMethod<String, dynamic>('proxyFor', {'url': url.toString()});
      if (answer == null) {
        note?.call('phone proxy: none, connecting directly');
        return null;
      }
      if (answer['pac'] == true) {
        note?.call('phone proxy: uses a proxy script, not followed; connecting directly');
        return null;
      }
      final host = answer['host'];
      final port = answer['port'];
      if (host is! String || host.isEmpty || port is! int || port <= 0) return null;
      final hostPart = host.contains(':') ? '[$host]' : host;
      note?.call('phone proxy: $hostPart:$port');
      return 'PROXY $hostPart:$port';
    } catch (e) {
      note?.call('phone proxy: could not read ($e); connecting directly');
      return null;
    }
  }
}
