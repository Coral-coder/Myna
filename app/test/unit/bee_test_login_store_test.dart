import 'package:flutter_test/flutter_test.dart';
import 'package:omi/services/devices/bee_key_store.dart' show InMemoryBeeSecureBackend;
import 'package:omi/services/devices/bee_test_login_store.dart';

// Run with: flutter test --dart-define=MYNA_TEST_BUILD=true
// (the store gates on that define, as the TestFlight build sets it).
void main() {
  late InMemoryBeeSecureBackend backend;

  setUp(() {
    backend = InMemoryBeeSecureBackend();
    BeeTestLoginStore.backendForTesting = backend;
  });

  test('remembers the login and prefills it back', () async {
    if (!BeeTestLoginStore.enabled) {
      // Only meaningful in a MYNA_TEST_BUILD; skip otherwise.
      return;
    }
    await BeeTestLoginStore.save(
      sessionToken: 'tok',
      passphrase: 'pass',
      proof: 'pr',
      secret: 'se',
    );

    final login = await BeeTestLoginStore.load();
    expect(login.sessionToken, 'tok');
    expect(login.passphrase, 'pass');
    expect(login.proof, 'pr');
    expect(login.secret, 'se');
  });

  test('a blank field clears that slot, others stay', () async {
    if (!BeeTestLoginStore.enabled) return;
    await BeeTestLoginStore.save(sessionToken: 'tok', passphrase: 'pass', proof: '', secret: '');
    await BeeTestLoginStore.save(sessionToken: 'tok2', passphrase: '', proof: '', secret: '');

    final login = await BeeTestLoginStore.load();
    expect(login.sessionToken, 'tok2');
    expect(login.passphrase, '', reason: 'a blank passphrase clears its slot');
  });

  test('clear empties every slot', () async {
    if (!BeeTestLoginStore.enabled) return;
    await BeeTestLoginStore.save(sessionToken: 'tok', passphrase: 'pass', proof: 'pr', secret: 'se');
    await BeeTestLoginStore.clear();

    final login = await BeeTestLoginStore.load();
    expect(login.sessionToken, '');
    expect(login.passphrase, '');
    expect(login.proof, '');
    expect(login.secret, '');
  });
}
