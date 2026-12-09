import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:http/http.dart' as http;

import 'package:omi/myna/myna_tailnet.dart';

/// One Myna Server pairing: every address the server gave, and its token.
///
/// The link the server window shows is `myna://pair?url=…&url=…&token=…`,
/// the same link the Swift Myna app reads (Myna/Engine/HomeServer.swift).
@immutable
class MynaPairing {
  const MynaPairing({required this.addresses, required this.token});

  /// Normalized base addresses (http or https, with a trailing slash), in the
  /// order the server gave them.
  final List<Uri> addresses;
  final String token;

  static const int minTokenLength = 16;

  /// Reads a pairing link. Returns null for anything that isn't one, so a
  /// paste of the wrong thing is just "not a pairing link".
  static MynaPairing? parseLink(String input) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null) return null;
    final params = uri.queryParametersAll;
    final token = (params['token'] ?? const <String>[]).firstOrNull ?? '';
    if (token.length < minTokenLength) return null;
    final addresses = <Uri>[];
    for (final raw in params['url'] ?? const <String>[]) {
      final address = normalizeAddress(raw);
      if (address != null && !addresses.contains(address)) addresses.add(address);
    }
    if (addresses.isEmpty) return null;
    return MynaPairing(addresses: addresses, token: token);
  }

  /// Builds a pairing from what the Swift Myna app stored. Returns null when
  /// either half is missing, as HomeServer does.
  static MynaPairing? fromStored({required List<String> urls, required String token}) {
    if (token.isEmpty) return null;
    final addresses = <Uri>[];
    for (final raw in urls) {
      final address = normalizeAddress(raw);
      if (address != null && !addresses.contains(address)) addresses.add(address);
    }
    if (addresses.isEmpty) return null;
    return MynaPairing(addresses: addresses, token: token);
  }

  /// `http://host:port` or `https://host/path`, with a trailing slash, and no
  /// credentials, query or fragment. Anything else is not a server address.
  static Uri? normalizeAddress(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.host.isEmpty) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    if (uri.userInfo.isNotEmpty) return null;
    final path = uri.path.endsWith('/') ? uri.path : '${uri.path}/';
    return Uri(scheme: scheme, host: uri.host.toLowerCase(), port: uri.hasPort ? uri.port : null, path: path);
  }

  /// Whether [url] (http, https, ws or wss) is one of this server's addresses:
  /// the same host and port. Only these get the pairing token.
  bool isServerAuthority(Uri url) {
    final scheme = url.scheme.toLowerCase();
    final secure = scheme == 'https' || scheme == 'wss';
    if (!secure && scheme != 'http' && scheme != 'ws') return false;
    final host = url.host.toLowerCase();
    final port = url.hasPort ? url.port : (secure ? 443 : 80);
    for (final address in addresses) {
      final addressSecure = address.scheme == 'https';
      if (addressSecure != secure) continue;
      final addressPort = address.hasPort ? address.port : (addressSecure ? 443 : 80);
      if (address.host == host && addressPort == port) return true;
    }
    return false;
  }

  /// Whether any address is on the Tailscale private network (100.64.0.0/10).
  bool get hasPrivateNetworkAddress => addresses.any((a) => isTailnetHost(a.host));

  static bool isTailnetHost(String host) {
    final octets = host.split('.').map(int.tryParse).toList();
    if (octets.length != 4 || octets.any((o) => o == null)) return false;
    return octets[0] == 100 && octets[1]! >= 64 && octets[1]! <= 127;
  }

  @override
  bool operator ==(Object other) =>
      other is MynaPairing && other.token == token && listEquals(other.addresses, addresses);

  @override
  int get hashCode => Object.hash(token, Object.hashAll(addresses));
}

/// Where the pairing is kept: the iPhone Keychain and UserDefaults items the
/// Swift Myna app already uses, through a native channel. Tests swap in a fake.
abstract interface class MynaPairingStore {
  Future<MynaPairing?> read();
  Future<void> write(MynaPairing pairing);
  Future<void> clear();
}

class NativeMynaPairingStore implements MynaPairingStore {
  const NativeMynaPairingStore([this._channel = const MethodChannel('com.lightwave.myna/server_pairing')]);

  final MethodChannel _channel;

  @override
  Future<MynaPairing?> read() async {
    final Object? stored;
    try {
      stored = await _channel.invokeMethod<Object?>('read');
    } on MissingPluginException {
      return null;
    }
    if (stored is! Map) return null;
    final urls = (stored['urls'] as List?)?.whereType<String>().toList() ?? const <String>[];
    final token = stored['token'] is String ? stored['token'] as String : '';
    return MynaPairing.fromStored(urls: urls, token: token);
  }

  @override
  Future<void> write(MynaPairing pairing) => _channel.invokeMethod<void>('write', {
        'urls': [for (final a in pairing.addresses) _stripTrailingSlash(a.toString())],
        'token': pairing.token,
      });

  @override
  Future<void> clear() => _channel.invokeMethod<void>('clear');

  // HomeServer stores bare addresses, e.g. http://100.101.102.103.
  static String _stripTrailingSlash(String value) =>
      value.endsWith('/') ? value.substring(0, value.length - 1) : value;
}

/// Asks one address whether the server is there. True on a 2xx from /health.
/// The server answers /health only to a paired phone, so the probe carries the
/// pairing [token] (as the Swift Myna app's HomeServer.probe did). Without it
/// every address answered 401 and none was ever used.
typedef MynaHealthProbe = Future<bool> Function(Uri address, String token);

Future<bool> defaultMynaHealthProbe(Uri address, String token) async {
  final client = http.Client();
  try {
    final response = await client
        .get(address.resolve('health'), headers: {'Authorization': 'Bearer $token'})
        .timeout(const Duration(seconds: 4));
    return response.statusCode >= 200 && response.statusCode < 300;
  } on Object {
    return false;
  } finally {
    client.close();
  }
}

/// The server's own one-line result of its writing-model test on the PC
/// (how fast it read and wrote, how long a note took), from /health. Empty
/// until the server has run the test, or when the server doesn't answer.
Future<String> fetchMynaWriterTest(Uri address, String token) async {
  final client = http.Client();
  try {
    final response = await client
        .get(address.resolve('health'), headers: {'Authorization': 'Bearer $token'})
        .timeout(const Duration(seconds: 4));
    if (response.statusCode < 200 || response.statusCode >= 300) return '';
    final body = jsonDecode(response.body);
    final line = body is Map ? body['writer_test'] : null;
    return line is String ? line : '';
  } on Object {
    return '';
  } finally {
    client.close();
  }
}

/// Asks every address at once and returns the first that answers, as
/// HomeServer.check does: the home network at home, the private network
/// elsewhere. Null when none answers.
Future<Uri?> findAnsweringAddress(List<Uri> addresses,
    {required String token, MynaHealthProbe probe = defaultMynaHealthProbe}) async {
  if (addresses.isEmpty) return null;
  final found = Completer<Uri?>();
  var pending = addresses.length;
  for (final address in addresses) {
    unawaited(probe(address, token).then((ok) => ok, onError: (_) => false).then((ok) {
      if (found.isCompleted) return;
      if (ok) {
        found.complete(address);
      } else if (--pending == 0) {
        found.complete(null);
      }
    }));
  }
  return found.future;
}

/// The app's one pairing, read once at launch and changed only by pairing or
/// signing out. Everything that talks to the server asks here for the address
/// and token.
class MynaServer {
  MynaServer._();

  static final MynaServer instance = MynaServer._();

  MynaPairingStore store = const NativeMynaPairingStore();
  MynaHealthProbe probe = defaultMynaHealthProbe;

  MynaPairing? _pairing;
  Uri? _activeAddress;
  final _changes = StreamController<MynaPairing?>.broadcast(sync: true);

  MynaPairing? get pairing => _pairing;
  bool get isPaired => _pairing != null;
  String? get token => _pairing?.token;

  /// The address that answered last, or the first one before any check.
  Uri? get activeAddress => _activeAddress ?? _pairing?.addresses.firstOrNull;

  /// The address that answered last, or null before any has.
  Uri? get answeredAddress => _activeAddress;

  /// Fires with the new pairing (null after signing out).
  Stream<MynaPairing?> get changes => _changes.stream;

  /// Reads the stored pairing. Call once at launch.
  Future<MynaPairing?> load() async {
    _setPairing(await store.read(), notify: false);
    return _pairing;
  }

  /// Saves a pairing from the server's link and makes it the active one.
  Future<void> pair(MynaPairing pairing) async {
    await store.write(pairing);
    _setPairing(pairing);
  }

  Future<void> unpair() async {
    await store.clear();
    _setPairing(null);
  }

  /// Tries every address with /health and uses the one that answers. Returns
  /// it, or null when the server didn't answer anywhere.
  Future<Uri?> checkAddresses() async {
    final current = _pairing;
    if (current == null) return null;
    if (current.hasPrivateNetworkAddress) await MynaTailnet.instance.ensure(current);
    // A private-network address is asked through its local Tailscale forwarder.
    final byProbe = {for (final a in current.addresses) MynaTailnet.instance.effective(a): a};
    final answered = await findAnsweringAddress(byProbe.keys.toList(), token: current.token, probe: probe);
    final found = answered == null ? null : byProbe[answered];
    if (found != null && identical(current, _pairing)) _activeAddress = found;
    return found;
  }

  bool isServerUrl(String url) {
    final current = _pairing;
    final uri = Uri.tryParse(url);
    if (current == null || uri == null || uri.host.isEmpty) return false;
    return current.isServerAuthority(uri) || MynaTailnet.instance.isForwarder(uri);
  }

  void _setPairing(MynaPairing? pairing, {bool notify = true}) {
    _pairing = pairing;
    _activeAddress = null;
    if (notify) _changes.add(pairing);
  }

  @visibleForTesting
  void resetForTesting({MynaPairing? pairing}) {
    _pairing = pairing;
    _activeAddress = null;
  }
}

/// True on platforms where the native pairing channel exists.
bool get mynaPairingSupported => !kIsWeb && (Platform.isIOS || Platform.isMacOS);

/// Who is signed in: with Myna, the one person whose phone is paired with the
/// Myna Server. The server's account id is always "myna" (omi_api.py).
@immutable
class MynaUser {
  const MynaUser({required this.uid, this.email, this.displayName});

  static const String serverUid = 'myna';

  final String uid;
  final String? email;
  final String? displayName;

  /// There are no guest accounts; kept so screens written for Omi's accounts
  /// read the same.
  bool get isAnonymous => false;
}
