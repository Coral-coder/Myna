import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/models/custom_stt_config.dart';
import 'package:omi/models/stt_provider.dart';
import 'package:omi/myna/myna_server_status.dart';
import 'package:omi/myna/myna_transcription.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('shouldSwitchAtLaunch', () {
    test('moves a leftover phone or provider setting to Myna once', () {
      expect(MynaTranscription.shouldSwitchAtLaunch(alreadyDone: false, usingCustomStt: true), isTrue);
      expect(MynaTranscription.shouldSwitchAtLaunch(alreadyDone: false, usingCustomStt: false, model: 'parakeet'), isTrue);
    });

    test('leaves Myna, and any choice made after the first launch, alone', () {
      expect(MynaTranscription.shouldSwitchAtLaunch(alreadyDone: false, usingCustomStt: false), isFalse);
      expect(MynaTranscription.shouldSwitchAtLaunch(alreadyDone: true, usingCustomStt: true), isFalse);
    });
  });

  group('useMynaAtLaunch', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await SharedPreferencesUtil.init();
    });

    test('turns off a saved custom setting and remembers it did', () async {
      final prefs = SharedPreferencesUtil();
      await prefs.saveCustomSttConfig(const CustomSttConfig(provider: SttProvider.openai));
      prefs.transcriptionModel = 'parakeet';
      expect(prefs.useCustomStt, isTrue);

      await MynaTranscription.useMynaAtLaunch();

      expect(prefs.useCustomStt, isFalse);
      expect(prefs.transcriptionModel, 'soniox');
      expect(prefs.mynaTranscriptionDefaulted, isTrue);
    });

    test('a choice made later in Settings survives the next launch', () async {
      final prefs = SharedPreferencesUtil();
      await MynaTranscription.useMynaAtLaunch();
      await prefs.saveCustomSttConfig(const CustomSttConfig(provider: SttProvider.openai));

      await MynaTranscription.useMynaAtLaunch();

      expect(prefs.useCustomStt, isTrue);
    });
  });

  test('status line follows the server link', () {
    final status = MynaServerStatus.instance;
    status.link = MynaServerLink.connected;
    expect(MynaTranscription.statusLine(status), 'Connected to your Myna Server');
    status.link = MynaServerLink.unreachable;
    expect(MynaTranscription.statusLine(status), "Can't reach your Myna Server right now");
  });
}
