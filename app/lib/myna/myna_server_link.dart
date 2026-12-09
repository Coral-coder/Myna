import 'dart:async';

import 'package:omi/env/env.dart';
import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/myna/myna_server_status.dart';
import 'package:omi/myna/myna_tailnet.dart';

/// Points every API call and the /v4/listen socket at [address], one of the
/// paired Myna Server's addresses.
void useMynaServerAddress(Uri address) {
  final value = MynaTailnet.instance.effective(address).toString();
  if (Env.apiBaseUrl != value) Env.overrideApiBaseUrl(value);
}

/// The address to use before any address has answered: the private-network
/// (Tailscale) one when there is one, since it works at home and away, else
/// the first.
Uri preferredMynaServerAddress(MynaPairing pairing) =>
    pairing.addresses.firstWhere((a) => MynaPairing.isTailnetHost(a.host), orElse: () => pairing.addresses.first);

/// Start-up: reads the saved pairing (the one the Swift Myna app made, if
/// any), starts Tailscale and its local forwarders, points the app at the
/// Tailscale address, then asks every address with /health and switches to
/// the one that answers (the home network's, at home). Waits at most [wait]
/// for that answer so a server that's off doesn't hold up the app. Returns
/// whether the phone is paired.
Future<bool> restoreMynaServer({Duration wait = const Duration(seconds: 4)}) async {
  final server = MynaServer.instance;
  final pairing = await server.load();
  if (pairing == null) {
    Env.clearApiBaseUrlOverride();
    MynaServerStatus.instance.checked(null, paired: false);
    return false;
  }
  // Once Tailscale connects (it can take a few seconds after launch), ask
  // the addresses again so the app can reach home from anywhere.
  MynaTailnet.instance.onConnected = () => unawaited(refreshMynaServerAddress());
  final preferred = preferredMynaServerAddress(pairing);
  useMynaServerAddress(preferred);
  Future<void> check() async {
    // The forwarders exist as soon as Tailscale has started, before it has
    // connected: point at the local forwarder right away so no request goes
    // to a 100.x address the phone can't reach by itself.
    if (pairing.hasPrivateNetworkAddress) {
      await MynaTailnet.instance.ensure(pairing);
      if (identical(server.pairing, pairing)) useMynaServerAddress(server.answeredAddress ?? preferred);
    }
    await refreshMynaServerAddress();
  }

  await Future.any<void>([check(), Future<void>.delayed(wait)]);
  return true;
}

/// Asks every paired address again (after the phone moves between home and
/// away, say) and uses the one that answers. While nothing answers it asks
/// again every [mynaServerRetryEvery], so the app finds the server on its own
/// once the PC or Tailscale comes back.
Future<void> refreshMynaServerAddress() => _refreshing ??= _refresh().whenComplete(() => _refreshing = null);

const Duration mynaServerRetryEvery = Duration(seconds: 20);
Future<void>? _refreshing;
Timer? _retry;

Future<void> _refresh() async {
  MynaTailnet.instance.onConnected ??= () => unawaited(refreshMynaServerAddress());
  final server = MynaServer.instance;
  final status = MynaServerStatus.instance;
  status.checking(paired: server.isPaired);
  Uri? found;
  try {
    found = await server.checkAddresses();
  } on Object {
    found = null;
  }
  status.checked(found, paired: server.isPaired);
  if (found != null) {
    _retry?.cancel();
    _retry = null;
    useMynaServerAddress(found);
    final paired = server.pairing;
    if (paired != null) {
      unawaited(fetchMynaWriterTest(MynaTailnet.instance.effective(found), paired.token).then(status.writerTested));
    }
    return;
  }
  // Nothing answered yet: keep the Tailscale forwarder in use (it carries
  // requests once Tailscale connects), never a raw 100.x address.
  final pairing = server.pairing;
  if (pairing == null) return;
  useMynaServerAddress(server.answeredAddress ?? preferredMynaServerAddress(pairing));
  _retry ??= Timer(mynaServerRetryEvery, () {
    _retry = null;
    unawaited(refreshMynaServerAddress());
  });
}
