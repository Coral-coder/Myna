import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/myna/myna_server_status.dart';

/// Tailscale inside Myna (native side: MynaTailnetBridge in AppDelegate.swift).
///
/// The phone's own node is the one the Swift Myna app signed in, kept in the
/// same place, so it needs no new sign-in. Each private-network (100.x) server
/// address gets a forwarder on 127.0.0.1 that carries HTTP and the /v4/listen
/// websocket to the home server over Tailscale. Dart talks to that local
/// address in place of the 100.x one.
class MynaTailnet {
  MynaTailnet._();
  static final MynaTailnet instance = MynaTailnet._();

  MethodChannel channel = const MethodChannel('com.lightwave.myna/tailnet');

  /// "off", "starting", "needsSignIn", "connected" or "failed".
  String state = 'off';
  String? signInUrl;
  Map<String, int> routes = const {};

  /// Runs once Tailscale reports it is connected after having not been.
  void Function()? onConnected;
  Timer? _watch;

  bool get isConnected => state == 'connected';
  bool get needsSignIn => state == 'needsSignIn' && signInUrl != null;

  /// Starts Tailscale and the forwarders for [pairing]'s private-network
  /// addresses. Does nothing when it has none or the native side is missing.
  Future<void> ensure(MynaPairing pairing) async {
    final targets = [
      for (final a in pairing.addresses)
        if (MynaPairing.isTailnetHost(a.host)) tailnetTarget(a),
    ];
    if (targets.isEmpty) return;
    try {
      final reply = await channel.invokeMethod<Object?>('start', {'targets': targets});
      _apply(reply);
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
    if (!isConnected) _watchUntilConnected();
  }

  void _apply(Object? reply) {
    if (reply is! Map) return;
    final wasConnected = isConnected;
    state = reply['state'] is String ? reply['state'] as String : state;
    signInUrl = reply['signInUrl'] is String ? reply['signInUrl'] as String : null;
    final raw = reply['routes'];
    if (raw is Map) {
      routes = {
        for (final entry in raw.entries)
          if (entry.key is String && entry.value is int) entry.key as String: entry.value as int,
      };
    }
    MynaServerStatus.instance.tailnetChanged();
    if (!wasConnected && isConnected) onConnected?.call();
  }

  /// Asks the node how it is doing every couple of seconds (for up to two
  /// minutes) until it is connected, then lets [onConnected] run.
  void _watchUntilConnected() {
    if (_watch != null) return;
    var left = 60;
    var asking = false;
    _watch = Timer.periodic(const Duration(seconds: 2), (timer) async {
      if (--left <= 0 || isConnected) {
        timer.cancel();
        _watch = null;
        return;
      }
      // One question at a time: never pile up calls the native side hasn't answered.
      if (asking) return;
      asking = true;
      try {
        _apply(await channel.invokeMethod<Object?>('status').timeout(const Duration(seconds: 10)));
      } on TimeoutException {
        // Still busy (Tailscale starting): ask again on a later tick.
      } on Object {
        timer.cancel();
        _watch = null;
      } finally {
        asking = false;
      }
    });
  }

  /// The address to actually use for [address]: its local forwarder when it
  /// is a private-network address that has one, else itself.
  Uri effective(Uri address) => mapTailnetAddress(address, routes);

  /// Whether [url] points at one of the local forwarders.
  bool isForwarder(Uri url) =>
      url.host == '127.0.0.1' && url.hasPort && routes.values.contains(url.port);

  @visibleForTesting
  void resetForTesting() {
    state = 'off';
    signInUrl = null;
    routes = const {};
    _watch?.cancel();
    _watch = null;
  }
}

/// "host:port" for a server address, the key the native forwarders use.
String tailnetTarget(Uri address) {
  final port = address.hasPort ? address.port : (address.scheme == 'https' ? 443 : 80);
  return '${address.host}:$port';
}

/// Maps a private-network address to its local forwarder, keeping the path.
Uri mapTailnetAddress(Uri address, Map<String, int> routes) {
  if (!MynaPairing.isTailnetHost(address.host)) return address;
  final port = routes[tailnetTarget(address)];
  if (port == null) return address;
  return Uri(scheme: 'http', host: '127.0.0.1', port: port, path: address.path.isEmpty ? '/' : address.path);
}
