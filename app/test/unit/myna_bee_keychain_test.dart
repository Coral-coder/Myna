import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:omi/myna/myna_bee_key_store.dart';
import 'package:omi/services/devices/connectors/bee_protocol.dart';
import 'package:omi/services/devices/myna_keychain.dart';

// Continuity with the Swift Myna app: its Keychain items (bee.token.<id>,
// bee.key.<id>) are used before anything is asked of the user.
void main() {
  const deviceId = '0011223344556677';
  final token = Uint8List.fromList(List<int>.generate(108, (i) => (i * 7 + 3) & 0xff));
  final key = Uint8List.fromList(List<int>.generate(16, (i) => 0xa0 + i));

  late MynaInMemoryBeeSecureBackend own;
  late InMemoryMynaKeychain myna;

  setUp(() {
    own = MynaInMemoryBeeSecureBackend();
    myna = InMemoryMynaKeychain();
    MynaBeeKeyStore.backendForTesting = own;
    MynaBeeKeyStore.mynaKeychainForTesting = myna;
  });

  test('account names match Myna BeeKeyVault', () {
    expect(MynaKeychain.service, 'com.lightwave.myna');
    expect(MynaKeychain.keyAccount(deviceId), 'bee.key.$deviceId');
    expect(MynaKeychain.tokenAccount(deviceId), 'bee.token.$deviceId');
    expect(MynaKeychain.keyAccount(''), 'bee.key.default');
    expect(MynaKeychain.tokenAccount(''), 'bee.token.default');
  });

  test('uses the token Myna saved for this bracelet', () async {
    myna.items['bee.token.$deviceId'] = token;
    myna.items['bee.key.$deviceId'] = key;
    final material = await MynaBeeKeyStore.loadForDevice(deviceId);
    expect(material!.bytes, token);
    expect(material.isInstallable, isTrue);
    expect(MynaBeeKeyStore.hasKeyCached, isTrue);
  });

  test('falls back to the 16-byte key, then to the default items', () async {
    myna.items['bee.key.$deviceId'] = key;
    expect((await MynaBeeKeyStore.loadForDevice(deviceId))!.bytes, key);

    myna.items.clear();
    myna.items['bee.token.default'] = token;
    expect((await MynaBeeKeyStore.loadForDevice(deviceId))!.bytes, token);
  });

  test('ignores a bee.key item that is not 16 bytes, like Myna', () async {
    myna.items['bee.key.$deviceId'] = Uint8List(20);
    expect(await MynaBeeKeyStore.loadForDevice(deviceId), isNull);
  });

  test('a key imported in this app wins over Myna items', () async {
    myna.items['bee.token.$deviceId'] = token;
    await MynaBeeKeyStore.save(BeeKeyMaterial.fromBytes(key)!);
    expect((await MynaBeeKeyStore.loadForDevice(deviceId))!.bytes, key);
  });

  test('saving with a device id writes Myna format and clears the stale pair', () async {
    myna.items['bee.key.$deviceId'] = key;
    await MynaBeeKeyStore.save(BeeKeyMaterial.fromBytes(token)!, deviceIdHex: deviceId);
    expect(myna.items['bee.token.$deviceId'], token);
    expect(myna.items.containsKey('bee.key.$deviceId'), isFalse);
  });

  test('warmUp sees Myna items before the device id is known', () async {
    myna.items['bee.token.$deviceId'] = token;
    await MynaBeeKeyStore.warmUp();
    expect(MynaBeeKeyStore.hasKeyCached, isTrue);
  });

  test('clear removes this app\'s key and Myna items for the bracelet', () async {
    myna.items['bee.token.$deviceId'] = token;
    myna.items['bee.key.default'] = key;
    await MynaBeeKeyStore.save(BeeKeyMaterial.fromBytes(key)!);
    await MynaBeeKeyStore.clear(deviceIdHex: deviceId);
    expect(await MynaBeeKeyStore.loadForDevice(deviceId), isNull);
    expect(myna.items, isEmpty);
    expect(MynaBeeKeyStore.hasKeyCached, isFalse);
  });
}
