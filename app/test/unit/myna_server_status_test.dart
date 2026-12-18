import 'package:flutter_test/flutter_test.dart';

import 'package:omi/myna/myna_server_status.dart';
import 'package:omi/myna/myna_tailnet.dart';

void main() {
  final status = MynaServerStatus.instance;

  setUp(() {
    status.resetForTesting();
    MynaTailnet.instance.resetForTesting();
  });

  test('says connected only when an address answered, and how', () {
    status.checked(Uri.parse('http://100.101.102.103'), paired: true);
    expect(status.link, MynaServerLink.connected);
    expect(status.viaTailscale, isTrue);
    expect(status.detail, contains('Through Tailscale'));

    status.checked(Uri.parse('http://192.168.1.20:47823'), paired: true);
    expect(status.viaTailscale, isFalse);
    expect(status.detail, contains('home network'));
  });

  test('nothing answering reads as unreachable, never connected', () {
    status.checked(null, paired: true);
    expect(status.link, MynaServerLink.unreachable);
    expect(status.isConnected, isFalse);
    expect(status.headline, "Can't reach your Myna Server");
  });

  test('a new check keeps a working connection shown until it fails', () {
    status.checked(Uri.parse('http://100.101.102.103'), paired: true);
    status.checking(paired: true);
    expect(status.link, MynaServerLink.connected);

    status.checked(null, paired: true);
    status.checking(paired: true);
    expect(status.link, MynaServerLink.checking);
  });

  test('not paired is its own state', () {
    status.checked(null, paired: false);
    expect(status.link, MynaServerLink.notPaired);
  });

  test('explains Tailscale while the server is not answering', () {
    MynaTailnet.instance.state = 'needsSignIn';
    MynaTailnet.instance.signInUrl = 'https://login.tailscale.com/a/abc';
    status.checked(null, paired: true);
    expect(status.tailscaleNeedsSignIn, isTrue);
    expect(status.detail, contains('sign in'));

    MynaTailnet.instance.state = 'connected';
    expect(status.detail, contains('Myna Server is running'));
  });

  test('notifies listeners on every change', () {
    var calls = 0;
    void listener() => calls++;
    status.addListener(listener);
    status.checked(null, paired: true);
    status.tailnetChanged();
    status.removeListener(listener);
    expect(calls, 2);
  });
}
