import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:omi/utils/logger.dart';

/// The Keychain items the original Swift Myna app saved for Bee bracelets.
///
/// Myna (com.lightwave.myna) kept them as generic passwords with service
/// "com.lightwave.myna", kSecUseDataProtectionKeychain, and accounts
/// "bee.key.<deviceID>" (the 16-byte AES key) and "bee.token.<deviceID>" (the
/// full Bee key token), where deviceID is the bracelet's secure-id device id in
/// lower-case hex, or "default" when no bracelet was connected. This app has the
/// same bundle id and team, so it can read them with the same query. The native
/// side lives in ios/Runner/AppDelegate.swift (MynaBeeKeychain) and answers only
/// for bee.key.* and bee.token.* accounts.
abstract class MynaKeychainBackend {
  Future<Uint8List?> read(String account);
  Future<void> write(String account, Uint8List bytes);
  Future<void> delete(String account);

  /// Names of the bee.key.* and bee.token.* items present. No values.
  Future<List<String>> beeAccounts();
}

class MynaKeychain {
  static const String service = 'com.lightwave.myna';

  static String keyAccount(String deviceIdHex) => 'bee.key.${deviceIdHex.isEmpty ? 'default' : deviceIdHex}';

  static String tokenAccount(String deviceIdHex) => 'bee.token.${deviceIdHex.isEmpty ? 'default' : deviceIdHex}';

  static MynaKeychainBackend backend = _ChannelMynaKeychain();
}

class _ChannelMynaKeychain implements MynaKeychainBackend {
  static const _channel = MethodChannel('com.lightwave.myna/bee_keychain');

  bool get _available => !kIsWeb && Platform.isIOS;

  @override
  Future<Uint8List?> read(String account) async {
    if (!_available) return null;
    try {
      return await _channel.invokeMethod<Uint8List>('read', {'account': account});
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      Logger.debug('[Bee] Myna Keychain read failed: ${e.code}');
      return null;
    }
  }

  @override
  Future<void> write(String account, Uint8List bytes) async {
    if (!_available) return;
    await _channel.invokeMethod<void>('write', {'account': account, 'bytes': bytes});
  }

  @override
  Future<void> delete(String account) async {
    if (!_available) return;
    try {
      await _channel.invokeMethod<void>('delete', {'account': account});
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<List<String>> beeAccounts() async {
    if (!_available) return const [];
    try {
      final names = await _channel.invokeListMethod<String>('listBeeAccounts');
      return names ?? const [];
    } on MissingPluginException {
      return const [];
    } on PlatformException catch (e) {
      Logger.debug('[Bee] Myna Keychain list failed: ${e.code}');
      return const [];
    }
  }
}

/// For tests: a Keychain held in memory.
class InMemoryMynaKeychain implements MynaKeychainBackend {
  final Map<String, Uint8List> items = {};

  @override
  Future<Uint8List?> read(String account) async => items[account];

  @override
  Future<void> write(String account, Uint8List bytes) async {
    items[account] = bytes;
  }

  @override
  Future<void> delete(String account) async {
    items.remove(account);
  }

  @override
  Future<List<String>> beeAccounts() async =>
      items.keys.where((a) => a.startsWith('bee.key.') || a.startsWith('bee.token.')).toList();
}
