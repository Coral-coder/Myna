import 'package:flutter_test/flutter_test.dart';

import 'package:omi/myna/bee_key_prompt.dart';
import 'package:omi/services/devices/connectors/bee_connection.dart';

void main() {
  test('a bracelet that connects with no key is reported once', () {
    final hits = BeeKeyPrompt.newlyBlocked({}, {'bee1': BeeEncryptionStatus.needsFullToken});
    expect(hits.single.key, 'bee1');
    expect(BeeKeyPrompt.newlyBlocked({'bee1': BeeEncryptionStatus.needsFullToken},
        {'bee1': BeeEncryptionStatus.needsFullToken}), isEmpty);
  });

  test('working audio is not reported', () {
    expect(BeeKeyPrompt.newlyBlocked({}, {'bee1': BeeEncryptionStatus.ready}), isEmpty);
    expect(BeeKeyPrompt.newlyBlocked({}, {'bee1': BeeEncryptionStatus.awaitingAudio}), isEmpty);
    expect(BeeKeyPrompt.newlyBlocked({}, {'bee1': BeeEncryptionStatus.keySaved}), isEmpty);
  });

  test('every status that stops audio is covered, and no other', () {
    for (final s in BeeEncryptionStatus.values) {
      final stopsAudio = !{
        BeeEncryptionStatus.ready,
        BeeEncryptionStatus.awaitingAudio,
        BeeEncryptionStatus.keySaved,
      }.contains(s);
      expect(BeeKeyPrompt.blocking.contains(s), stopsAudio, reason: s.name);
    }
  });

  test('the key statuses all stop audio', () {
    for (final s in BeeKeyPrompt.keyMissing) {
      expect(BeeKeyPrompt.blocking.contains(s), isTrue, reason: s.name);
    }
    expect(BeeKeyPrompt.keyMissing, contains(BeeEncryptionStatus.needsFullToken));
    expect(BeeKeyPrompt.keyMissing, contains(BeeEncryptionStatus.sealedNoKey));
  });
}
