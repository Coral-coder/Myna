import 'package:flutter_test/flutter_test.dart';

import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/myna/myna_tailnet.dart';

void main() {
  group('Myna Tailscale forwarding', () {
    tearDown(() => MynaTailnet.instance.resetForTesting());

    test('targets carry the port, defaulting to 80', () {
      expect(tailnetTarget(Uri.parse('http://100.101.2.3/')), '100.101.2.3:80');
      expect(tailnetTarget(Uri.parse('http://100.101.2.3:8789/')), '100.101.2.3:8789');
    });

    test('a private-network address maps to its local forwarder', () {
      final routes = {'100.101.2.3:80': 51234};
      expect(mapTailnetAddress(Uri.parse('http://100.101.2.3/'), routes), Uri.parse('http://127.0.0.1:51234/'));
    });

    test('home-network addresses and unrouted ones stay as they are', () {
      final routes = {'100.101.2.3:80': 51234};
      final lan = Uri.parse('http://192.168.1.20:8789/');
      final other = Uri.parse('http://100.99.9.9/');
      expect(mapTailnetAddress(lan, routes), lan);
      expect(mapTailnetAddress(other, routes), other);
    });

    test('the server link answers to the forwarder too, so it gets the token', () {
      final server = MynaServer.instance;
      server.resetForTesting(
        pairing: MynaPairing(addresses: [Uri.parse('http://100.101.2.3/')], token: 'abcdefghijklmnop'),
      );
      MynaTailnet.instance.routes = {'100.101.2.3:80': 51234};
      expect(server.isServerUrl('ws://127.0.0.1:51234/v4/listen'), isTrue);
      expect(server.isServerUrl('http://127.0.0.1:9999/health'), isFalse);
      server.resetForTesting();
    });
  });
}
