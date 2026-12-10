import 'package:flutter_test/flutter_test.dart';

import 'package:omi/myna/myna_pairing.dart';

class _MemoryStore implements MynaPairingStore {
  MynaPairing? value;

  @override
  Future<MynaPairing?> read() async => value;

  @override
  Future<void> write(MynaPairing pairing) async => value = pairing;

  @override
  Future<void> clear() async => value = null;
}

void main() {
  const token = 'abcdefghijklmnopqrstuvwx';

  group('MynaPairing.parseLink', () {
    test('reads every address and the token from the server window link', () {
      final pairing = MynaPairing.parseLink(
        'myna://pair?url=http%3A%2F%2F192.168.1.20%3A8789&url=http%3A%2F%2F100.101.2.3&token=$token',
      );
      expect(pairing, isNotNull);
      expect(pairing!.token, token);
      expect(pairing.addresses.map((a) => a.toString()), ['http://192.168.1.20:8789/', 'http://100.101.2.3/']);
      expect(pairing.hasPrivateNetworkAddress, isTrue);
    });

    test('refuses a short token, no address, or something that is not a link', () {
      expect(MynaPairing.parseLink('myna://pair?url=http%3A%2F%2F100.101.2.3&token=short'), isNull);
      expect(MynaPairing.parseLink('myna://pair?token=$token'), isNull);
      expect(MynaPairing.parseLink('hello'), isNull);
    });

    test('drops duplicate, credentialed and non-http addresses', () {
      final pairing = MynaPairing.parseLink(
        'myna://pair?url=http%3A%2F%2F100.101.2.3&url=HTTP%3A%2F%2F100.101.2.3%2F'
        '&url=ftp%3A%2F%2Fx&url=http%3A%2F%2Fu%3Ap%40h&token=$token',
      );
      expect(pairing!.addresses, hasLength(1));
    });
  });

  test('fromStored mirrors the Swift app: both halves or nothing', () {
    expect(MynaPairing.fromStored(urls: const ['http://100.101.2.3'], token: ''), isNull);
    expect(MynaPairing.fromStored(urls: const [], token: token), isNull);
    expect(MynaPairing.fromStored(urls: const ['http://100.101.2.3'], token: token)!.addresses.single.toString(),
        'http://100.101.2.3/');
  });

  test('the token goes only to the paired server, by host and port', () {
    final pairing = MynaPairing.fromStored(urls: const ['http://100.101.2.3', 'http://192.168.1.20:8789'], token: token)!;
    expect(pairing.isServerAuthority(Uri.parse('http://100.101.2.3/v1/conversations')), isTrue);
    expect(pairing.isServerAuthority(Uri.parse('ws://100.101.2.3/v4/listen')), isTrue);
    expect(pairing.isServerAuthority(Uri.parse('http://192.168.1.20:8789/health')), isTrue);
    expect(pairing.isServerAuthority(Uri.parse('http://192.168.1.20/health')), isFalse);
    expect(pairing.isServerAuthority(Uri.parse('https://100.101.2.3/')), isFalse);
    expect(pairing.isServerAuthority(Uri.parse('https://example.com/')), isFalse);
  });

  test('isTailnetHost covers 100.64.0.0/10 only', () {
    expect(MynaPairing.isTailnetHost('100.64.0.1'), isTrue);
    expect(MynaPairing.isTailnetHost('100.127.255.255'), isTrue);
    expect(MynaPairing.isTailnetHost('100.128.0.1'), isFalse);
    expect(MynaPairing.isTailnetHost('myna-server'), isFalse);
  });

  group('findAnsweringAddress', () {
    final home = Uri.parse('http://192.168.1.20:8789/');
    final tailnet = Uri.parse('http://100.101.2.3/');

    test('returns whichever address answers', () async {
      expect(await findAnsweringAddress([home, tailnet], token: 't', probe: (a, _) async => a == tailnet), tailnet);
    });

    test('asks each address with the pairing token', () async {
      final seen = <String>[];
      await findAnsweringAddress([home, tailnet], token: 'secret', probe: (a, t) async {
        seen.add(t);
        return false;
      });
      expect(seen, ['secret', 'secret']);
    });

    test('returns null when none answers or a probe throws', () async {
      expect(await findAnsweringAddress([home, tailnet], token: 't', probe: (a, _) async => throw StateError('down')), isNull);
      expect(await findAnsweringAddress(const [], token: 't', probe: (a, _) async => true), isNull);
    });
  });

  test('MynaServer pairs, checks addresses and signs out', () async {
    final server = MynaServer.instance;
    final store = _MemoryStore();
    server.store = store;
    final pairing = MynaPairing.fromStored(urls: const ['http://192.168.1.20:8789', 'http://100.101.2.3'], token: token)!;
    server.probe = (a, t) async => a.host == '100.101.2.3' && t == token;
    addTearDown(() => server.resetForTesting());

    await server.pair(pairing);
    expect(store.value, pairing);
    expect(server.isPaired, isTrue);
    expect(await server.checkAddresses(), Uri.parse('http://100.101.2.3/'));
    expect(server.activeAddress, Uri.parse('http://100.101.2.3/'));
    expect(server.isServerUrl('http://100.101.2.3/v1/users/onboarding'), isTrue);

    await server.unpair();
    expect(store.value, isNull);
    expect(server.isPaired, isFalse);
    expect(await server.load(), isNull);
  });
}
