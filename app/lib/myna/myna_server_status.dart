import 'package:flutter/foundation.dart';

import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/myna/myna_tailnet.dart';

enum MynaServerLink { notPaired, checking, connected, unreachable }

/// Whether the phone can reach the Myna Server right now, from the last
/// /health check, plus Tailscale's own state. Home's status button and
/// Settings > Account read it; it changes only when a check finishes or
/// Tailscale reports something new.
class MynaServerStatus extends ChangeNotifier {
  MynaServerStatus._();

  static final MynaServerStatus instance = MynaServerStatus._();

  MynaServerLink link = MynaServerLink.checking;

  /// The paired address that answered the last check, or null.
  Uri? address;
  DateTime? lastChecked;

  /// The server's writing-model test on the PC, in one line, or empty.
  String writerTest = '';

  /// A new writer-test line arrived from /health.
  void writerTested(String line) {
    if (line == writerTest) return;
    writerTest = line;
    notifyListeners();
  }

  bool get isConnected => link == MynaServerLink.connected;
  bool get viaTailscale => address != null && MynaPairing.isTailnetHost(address!.host);

  String get tailnetState => MynaTailnet.instance.state;
  bool get tailscaleNeedsSignIn => MynaTailnet.instance.needsSignIn;
  String? get tailscaleSignInUrl => MynaTailnet.instance.signInUrl;

  /// A check is starting. A connection that already answered stays shown as
  /// connected until the check says otherwise, so the button doesn't flicker.
  void checking({required bool paired}) {
    final next = !paired ? MynaServerLink.notPaired : (isConnected ? MynaServerLink.connected : MynaServerLink.checking);
    if (next == link) return;
    link = next;
    notifyListeners();
  }

  /// A check finished: [found] is the address that answered, or null.
  void checked(Uri? found, {required bool paired, DateTime? at}) {
    lastChecked = at ?? DateTime.now();
    address = found;
    link = !paired
        ? MynaServerLink.notPaired
        : (found != null ? MynaServerLink.connected : MynaServerLink.unreachable);
    notifyListeners();
  }

  /// Tailscale's state or sign-in link changed.
  void tailnetChanged() => notifyListeners();

  /// One line for the status button and sheet.
  String get headline => switch (link) {
        MynaServerLink.notPaired => 'Not paired with a Myna Server',
        MynaServerLink.checking => 'Looking for your Myna Server',
        MynaServerLink.connected => 'Connected to your Myna Server',
        MynaServerLink.unreachable => "Can't reach your Myna Server",
      };

  /// What the user can do about it, or how it is connected.
  String get detail {
    switch (link) {
      case MynaServerLink.notPaired:
        return 'Open the pairing link from Myna Server on your PC.';
      case MynaServerLink.connected:
        final where = viaTailscale ? 'Through Tailscale' : 'On your home network';
        return '$where, at ${address!.host}.';
      case MynaServerLink.checking:
        return tailnetLine;
      case MynaServerLink.unreachable:
        return tailnetLine;
    }
  }

  /// Tailscale's part of the story while the server isn't answering.
  String get tailnetLine => switch (tailnetState) {
        'needsSignIn' => 'Tailscale on this phone needs you to sign in.',
        'starting' => 'Tailscale is still starting.',
        'failed' => "Tailscale didn't start on this phone.",
        'connected' => 'Tailscale is connected, but the server did not answer. Check that Myna Server is running on your PC.',
        _ => 'Tailscale is off, so only your home network is tried.',
      };

  @visibleForTesting
  void resetForTesting() {
    link = MynaServerLink.checking;
    address = null;
    lastChecked = null;
    writerTest = '';
  }
}
