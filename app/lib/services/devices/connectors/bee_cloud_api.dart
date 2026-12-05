import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import 'package:omi/services/devices/connectors/bee_protocol.dart';

// Fetches a Bee bracelet's sealed key token from Bee's own backend, the way
// Shellz's Myna app does it (Myna/Integrations/BeeCloud: BeeCloudAPI.swift,
// BeeAccountAuth.swift). Ported byte-for-byte: same hosts, paths, headers,
// request/response shapes, and the same passphrase -> proof/secret derivation.
// Nothing here goes beyond what Myna's code does, and it only ever READS a key
// token; it never uploads audio or notes.
//
// The bracelet only accepts a key sealed and ECDSA-signed by Bee for that one
// device, so "my own key" is impossible on stock firmware. Bee's app gets the
// blob from POST /ble/secure-key with the bracelet's device id; the AES-128-CTR
// key is bytes 12..<28 of it (or the whole blob when it is exactly 16 bytes).

/// An error from a Bee key fetch, with a message fit to show on the key page.
class BeeCloudException implements Exception {
  final String message;
  const BeeCloudException(this.message);
  @override
  String toString() => message;
}

/// Pulls the sealed token out of a /ble/secure-key response, whatever shape it
/// takes: raw bytes, or a JSON field holding the token as hex or base64. Picks
/// the shortest value that decodes to a plausible token (>= 28 bytes), so a
/// longer cert/chain field is not grabbed by mistake. Mirrors Myna's
/// BeeCloudAPI.braceletToken(fromResponse:).
Uint8List? beeBraceletTokenFromResponse(List<int> data) {
  Object? object;
  try {
    object = jsonDecode(utf8.decode(data));
  } catch (_) {
    object = null;
  }
  if (object != null) {
    Uint8List? best;
    void consider(String s) {
      final candidate = _hexBytes(s) ?? _base64Bytes(s);
      if (candidate == null || candidate.length < 28) return;
      if (best == null || candidate.length < best!.length) best = candidate;
    }

    void walk(Object? value) {
      if (value is String) {
        consider(value);
      } else if (value is Map) {
        value.values.forEach(walk);
      } else if (value is List) {
        value.forEach(walk);
      }
    }

    walk(object);
    if (best != null) return best;
  }
  // Raw-bytes response (octet-stream).
  if (data.length >= 28) return Uint8List.fromList(data);
  return null;
}

/// Finds the encrypted recovery blob inside Bee's /encryption/* response: the
/// longest base64 string that decodes to more than 28 bytes, else the raw body.
/// Mirrors Myna's BeeAccountAuth.extractBlob(from:).
Uint8List? beeRecoveryBlobFromResponse(List<int> data) {
  Object? object;
  try {
    object = jsonDecode(utf8.decode(data));
  } catch (_) {
    object = null;
  }
  if (object != null) {
    Uint8List? found;
    void consider(String s) {
      final b = _base64Bytes(s);
      if (b == null || b.length <= 28) return;
      if (found == null || b.length > found!.length) found = b;
    }

    void walk(Object? value) {
      if (value is String) {
        consider(value);
      } else if (value is Map) {
        value.values.forEach(walk);
      } else if (value is List) {
        value.forEach(walk);
      }
    }

    walk(object);
    if (found != null) return found;
  }
  return data.length > 28 ? Uint8List.fromList(data) : null;
}

Uint8List? _hexBytes(String string) {
  if (string.isEmpty || string.length.isOdd) return null;
  final out = Uint8List(string.length ~/ 2);
  for (var i = 0; i < string.length; i += 2) {
    final byte = int.tryParse(string.substring(i, i + 2), radix: 16);
    if (byte == null) return null;
    out[i ~/ 2] = byte;
  }
  return out;
}

Uint8List? _base64Bytes(String string) {
  final trimmed = string.trim().replaceAll('-', '+').replaceAll('_', '/');
  try {
    final data = base64.decode(base64.normalize(trimmed));
    return data.length >= 16 ? Uint8List.fromList(data) : null;
  } catch (_) {
    return null;
  }
}

/// Normalizes a recovery passphrase the way Myna does before PBKDF2: trim,
/// lowercase, collapse any run of spaces/tabs/newlines to single spaces.
String beeNormalizePassphrase(String passphrase) => passphrase
    .trim()
    .toLowerCase()
    .split(RegExp(r'[ \t\n]+'))
    .where((w) => w.isNotEmpty)
    .join(' ');

/// Bee's modern mnemonic derivation: PBKDF2-HMAC-SHA512 (210000 iters, salt
/// "bee-mnemonic-seed-v2") -> HKDF-SHA256 (salt "bee-hkdf-salt-v2",
/// info "bee-aes-key-v2") -> 32-byte AES-256-GCM key. Mirrors Myna's
/// BeeAccountAuth.mnemonicAESKey(passphrase:).
Future<Uint8List> beeMnemonicAesKey(String passphrase) async {
  final normalized = beeNormalizePassphrase(passphrase);
  final pbkdf2 = Pbkdf2(macAlgorithm: Hmac.sha512(), iterations: 210000, bits: 512);
  final seed = await pbkdf2.deriveKey(
    secretKey: SecretKey(utf8.encode(normalized)),
    nonce: utf8.encode('bee-mnemonic-seed-v2'),
  );
  final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  final key = await hkdf.deriveKey(
    secretKey: SecretKey(await seed.extractBytes()),
    nonce: utf8.encode('bee-hkdf-salt-v2'),
    info: utf8.encode('bee-aes-key-v2'),
  );
  return Uint8List.fromList(await key.extractBytes());
}

/// AES-256-GCM: blob = [12-byte IV][ciphertext][16-byte tag]. Mirrors Myna's
/// BeeAccountAuth.gcmOpen(_:key:).
Future<Uint8List> beeGcmOpen(List<int> blob, List<int> key) async {
  if (blob.length <= 12 + 16) {
    throw const BeeCloudException('Your recovery passphrase did not decrypt the account key.');
  }
  final iv = blob.sublist(0, 12);
  final tag = blob.sublist(blob.length - 16);
  final ciphertext = blob.sublist(12, blob.length - 16);
  final algorithm = AesGcm.with256bits();
  try {
    final clear = await algorithm.decrypt(
      SecretBox(ciphertext, nonce: iv, mac: Mac(tag)),
      secretKey: SecretKey(key),
    );
    return Uint8List.fromList(clear);
  } catch (_) {
    throw const BeeCloudException('Your recovery passphrase did not decrypt the account key. Check the words and spacing.');
  }
}

/// recovery passphrase + encrypted recovery blob -> (proof, secret). The
/// decrypted blob is JSON carrying the account's proof and secret directly
/// (confirmed from Bee's MnemonicCryptoEngine). Mirrors Myna's
/// BeeAccountAuth.deriveProofSecret.
Future<({String proof, String secret})> beeDeriveProofSecret({
  required String passphrase,
  required List<int> recoveryBlob,
}) async {
  final aesKey = await beeMnemonicAesKey(passphrase);
  final plaintext = await beeGcmOpen(recoveryBlob, aesKey);
  Object? obj;
  try {
    obj = jsonDecode(utf8.decode(plaintext));
  } catch (_) {
    obj = null;
  }
  if (obj is Map) {
    final proof = (obj['x-bee-proof'] as String?)?.trim();
    final secret = (obj['x-bee-secret'] as String?)?.trim();
    if (proof != null && secret != null && proof.isNotEmpty && secret.isNotEmpty) {
      return (proof: proof, secret: secret);
    }
  }
  throw const BeeCloudException('Your recovery passphrase did not decrypt the account key. Check the words and spacing.');
}

/// The token returned by a successful fetch and the host it came from.
class BeeKeyFetchResult {
  final Uint8List keyToken;
  final String apiHost;
  const BeeKeyFetchResult(this.keyToken, this.apiHost);

  BeeKeyMaterial get material {
    final m = BeeKeyMaterial.fromBytes(keyToken);
    if (m == null) {
      throw BeeCloudException('Bee returned a ${keyToken.length}-byte token. Expected 108 (or a 16-byte key).');
    }
    return m;
  }
}

/// Reproduces the Bee app's own account auth so the key can be fetched the way
/// the app does it. Static, so the key page and tests can call it directly.
/// Mirrors Myna's BeeAccountAuth.
class BeeAccountAuth {
  static const String authHost = 'auth.beeai-services.com';
  // Confirmed from a live proxy capture of the Bee app: the main API (encryption,
  // key, recovery) is api-3.ce-beeai-services.com; auth.beeai-services.com handles
  // the session exchange. Try the API host first.
  static const List<String> apiHostCandidates = ['api-3.ce-beeai-services.com', 'auth.beeai-services.com'];
  static const List<String> recoveryPaths = [
    '/encryption/recovery',
    '/encryption/recovery-blob',
    '/users/me/recovery',
    '/encryption/recovery-key',
  ];

  /// The main in-app path. Full chain: durable session token + recovery
  /// passphrase + device id -> the sealed key token. Self-verifies against Bee's
  /// /encryption/verify before the final fetch.
  static Future<BeeKeyFetchResult> fetchBraceletKeyWithPassphrase({
    required String sessionToken,
    required String passphrase,
    required String deviceIdHex,
    http.Client? client,
  }) async {
    final c = client ?? http.Client();
    try {
      final ephemeral = await _mintEphemeral(sessionToken: sessionToken, client: c);
      Object lastError = const BeeCloudException("Couldn't find your recovery blob on Bee's server.");
      for (final apiHost in apiHostCandidates) {
        try {
          final blob = await _fetchRecoveryBlob(apiHost: apiHost, ephemeral: ephemeral, client: c);
          final ps = await beeDeriveProofSecret(passphrase: passphrase, recoveryBlob: blob);
          final ok = await _verify(apiHost: apiHost, ephemeral: ephemeral, proof: ps.proof, secret: ps.secret, client: c);
          if (!ok) {
            throw const BeeCloudException('Derived the account keys, but Bee rejected them. The passphrase or recovery format may differ.');
          }
          final token = await _fetchKeyToken(
            apiHost: apiHost,
            ephemeral: ephemeral,
            proof: ps.proof,
            secret: ps.secret,
            deviceIdHex: deviceIdHex,
            client: c,
          );
          return BeeKeyFetchResult(token, apiHost);
        } catch (e) {
          lastError = e is Exception ? e : BeeCloudException('$e');
        }
      }
      throw lastError;
    } finally {
      if (client == null) c.close();
    }
  }

  /// Same fetch with proof/secret captured directly (no recovery passphrase).
  /// Still mints a fresh ephemeral from the durable session token each time, so
  /// the stored credentials never expire.
  static Future<BeeKeyFetchResult> fetchBraceletKeyWithProofSecret({
    required String sessionToken,
    required String proof,
    required String secret,
    required String deviceIdHex,
    http.Client? client,
  }) async {
    final c = client ?? http.Client();
    try {
      final ephemeral = await _mintEphemeral(sessionToken: sessionToken, client: c);
      Object lastError = const BeeCloudException('Bee secure-key request failed.');
      for (final apiHost in apiHostCandidates) {
        try {
          final token = await _fetchKeyToken(
            apiHost: apiHost,
            ephemeral: ephemeral,
            proof: proof,
            secret: secret,
            deviceIdHex: deviceIdHex,
            client: c,
          );
          return BeeKeyFetchResult(token, apiHost);
        } catch (e) {
          lastError = e is Exception ? e : BeeCloudException('$e');
        }
      }
      throw lastError;
    } finally {
      if (client == null) c.close();
    }
  }

  /// POST {auth}/users/sessions/token (header x-bee-token) -> ephemeral token.
  static Future<String> _mintEphemeral({required String sessionToken, required http.Client client}) async {
    final response = await client.post(
      Uri.parse('https://$authHost/users/sessions/token'),
      headers: {'Content-Type': 'application/json', 'x-bee-token': sessionToken.trim()},
      body: '{}',
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw BeeCloudException('Bee session exchange returned HTTP ${response.statusCode}.');
    }
    final obj = _tryJsonMap(response.bodyBytes);
    final token = obj?['token'] as String?;
    if (token == null || token.isEmpty) {
      throw const BeeCloudException("Couldn't mint a session token. The captured token may be expired. Grab a fresh one.");
    }
    return token;
  }

  /// GET {api}/encryption/<recovery> (ephemeral-authed) -> encrypted blob.
  static Future<Uint8List> _fetchRecoveryBlob({
    required String apiHost,
    required String ephemeral,
    required http.Client client,
  }) async {
    for (final path in recoveryPaths) {
      try {
        final response = await client.get(
          Uri.parse('https://$apiHost$path'),
          headers: {'Accept': 'application/json', 'x-bee-ephemeral-token': ephemeral},
        );
        if (response.statusCode < 200 || response.statusCode >= 300) continue;
        final blob = beeRecoveryBlobFromResponse(response.bodyBytes);
        if (blob != null) return blob;
      } catch (_) {
        continue;
      }
    }
    throw const BeeCloudException("Couldn't find your recovery blob on Bee's server. Set up a recovery passphrase in the Bee app first.");
  }

  /// POST {api}/encryption/verify with proof/secret -> true when accepted.
  static Future<bool> _verify({
    required String apiHost,
    required String ephemeral,
    required String proof,
    required String secret,
    required http.Client client,
  }) async {
    try {
      final response = await client.post(
        Uri.parse('https://$apiHost/encryption/verify'),
        headers: {
          'Content-Type': 'application/json',
          'x-bee-ephemeral-token': ephemeral,
          'x-bee-proof': proof,
          'x-bee-secret': secret,
        },
        body: '{}',
      );
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  /// POST {api}/ble/secure-key with the self-derived account auth headers.
  static Future<Uint8List> _fetchKeyToken({
    required String apiHost,
    required String ephemeral,
    required String proof,
    required String secret,
    required String deviceIdHex,
    required http.Client client,
  }) async {
    final response = await client.post(
      Uri.parse('https://$apiHost/ble/secure-key'),
      headers: {
        'Content-Type': 'application/json; charset=utf-8',
        'x-bee-ephemeral-token': ephemeral,
        'x-bee-proof': proof,
        'x-bee-secret': secret,
      },
      body: jsonEncode({'deviceId': deviceIdHex}),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw BeeCloudException('Bee secure-key returned HTTP ${response.statusCode}.');
    }
    final token = beeBraceletTokenFromResponse(response.bodyBytes);
    if (token == null) throw const BeeCloudException("Bee's secure-key response was unreadable.");
    return token;
  }

  static Map<String, dynamic>? _tryJsonMap(List<int> data) {
    try {
      final obj = jsonDecode(utf8.decode(data));
      return obj is Map<String, dynamic> ? obj : null;
    } catch (_) {
      return null;
    }
  }
}

/// Masquerades as the Bee app to fetch the sealed key with account headers
/// captured once from any authenticated Bee request. Mirrors Myna's
/// BeeCloudAPI.fetchBraceletToken and secureKeyToken.
class BeeCloudApi {
  /// Hosts that serve /ble/secure-key (Bee's account/services backend, NOT the
  /// developer API api.developer.bee.amazon.dev which has no key endpoint).
  static const List<String> keyHosts = ['api-3.ce-beeai-services.com', 'auth.beeai-services.com'];
  static const String developerBase = 'https://api.developer.bee.amazon.dev';

  /// POST https://<host>/ble/secure-key with x-bee-proof, x-bee-secret and a
  /// session token (an x-bee-ephemeral-token, or an Authorization Bearer token),
  /// and an optional x-amazon-access-token.
  static Future<Uint8List> fetchBraceletToken({
    required String host,
    required String deviceIdHex,
    required String proof,
    required String secret,
    required String sessionToken,
    String? amazonToken,
    http.Client? client,
  }) async {
    final cleanHost = host
        .trim()
        .replaceAll('https://', '')
        .replaceAll('http://', '')
        .replaceAll(RegExp(r'^/+|/+$'), '');
    final c = client ?? http.Client();
    try {
      final t = sessionToken.trim();
      final headers = <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
        'Accept': 'application/json',
        'x-bee-proof': proof.trim(),
        'x-bee-secret': secret.trim(),
      };
      if (t.toLowerCase().startsWith('bearer ')) {
        headers['Authorization'] = t;
      } else {
        headers['x-bee-ephemeral-token'] = t;
      }
      final amazon = amazonToken?.trim();
      if (amazon != null && amazon.isNotEmpty) headers['x-amazon-access-token'] = amazon;

      final response = await c.post(
        Uri.parse('https://$cleanHost/ble/secure-key'),
        headers: headers,
        body: jsonEncode({'deviceId': deviceIdHex}),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw BeeCloudException('Bee key endpoint on $cleanHost returned HTTP ${response.statusCode}.');
      }
      final token = beeBraceletTokenFromResponse(response.bodyBytes);
      if (token == null) throw const BeeCloudException("Bee sent something Myna couldn't read.");
      return token;
    } finally {
      if (client == null) c.close();
    }
  }

  /// POST /ble/secure-key with a developer-API Bearer token, trying each key
  /// host. Mirrors Myna's BeeCloudAPI.secureKeyToken(deviceIDHex:).
  static Future<Uint8List> secureKeyToken({
    required String deviceIdHex,
    required String bearerToken,
    http.Client? client,
  }) async {
    final c = client ?? http.Client();
    try {
      Object lastError = const BeeCloudException("Bee sent something Myna couldn't read.");
      for (final host in keyHosts) {
        try {
          final response = await c.post(
            Uri.parse('https://$host/ble/secure-key'),
            headers: {
              'Authorization': 'Bearer $bearerToken',
              'Content-Type': 'application/json; charset=utf-8',
              'Accept': 'application/json',
            },
            body: jsonEncode({'deviceId': deviceIdHex}),
          );
          if (response.statusCode < 200 || response.statusCode >= 300) {
            throw BeeCloudException('Bee key endpoint on $host returned HTTP ${response.statusCode}.');
          }
          final contentType = (response.headers['content-type'] ?? '').toLowerCase();
          if (contentType.contains('application/octet-stream')) {
            return Uint8List.fromList(response.bodyBytes);
          }
          final token = beeBraceletTokenFromResponse(response.bodyBytes);
          if (token == null) throw const BeeCloudException("Bee sent something Myna couldn't read.");
          return token;
        } catch (e) {
          lastError = e is Exception ? e : BeeCloudException('$e');
        }
      }
      throw lastError;
    } finally {
      if (client == null) c.close();
    }
  }
}
