import 'dart:async';

import 'package:omi/env/env.dart';
import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/myna/myna_tailnet.dart';

/// Points every API call and the /v4/listen socket at [address], one of the
/// paired Myna Server's addresses.
void useMynaServerAddress(Uri address) {
  final value = MynaTailnet.instance.effective(address).toString();
  if (Env.apiBaseUrl != value) Env.overrideApiBaseUrl(value);
}

/// Start-up: reads the saved pairing (the one the Swift Myna app made, if
/// any), points the app at its first address, then asks every address with
/// /health and switches to the one that answers. Waits at most [wait] for
/// that answer so a server that's off doesn't hold up the app. Returns
/// whether the phone is paired.
Future<bool> restoreMynaServer({Duration wait = const Duration(seconds: 4)}) async {
  final server = MynaServer.instance;
  final pairing = await server.load();
  if (pairing == null) {
    Env.clearApiBaseUrlOverride();
    return false;
  }
  // Once Tailscale connects (it can take a few seconds after launch), ask
  // the addresses again so the app can reach home from anywhere.
  MynaTailnet.instance.onConnected = () => unawaited(refreshMynaServerAddress());
  useMynaServerAddress(pairing.addresses.first);
  final check = refreshMynaServerAddress();
  await Future.any<void>([check, Future<void>.delayed(wait)]);
  return true;
}

/// Asks every paired address again (after the phone moves between home and
/// away, say) and uses the one that answers.
Future<void> refreshMynaServerAddress() async {
  MynaTailnet.instance.onConnected ??= () => unawaited(refreshMynaServerAddress());
  final found = await MynaServer.instance.checkAddresses();
  if (found != null) useMynaServerAddress(found);
}
