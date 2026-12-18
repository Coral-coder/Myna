import 'package:omi/backend/preferences.dart';
import 'package:omi/models/custom_stt_config.dart';
import 'package:omi/myna/myna_server_status.dart';
import 'package:omi/services/capture/phone_transcription_choice.dart';
import 'package:omi/utils/logger.dart';

/// Myna's own transcription: live audio goes to the paired Myna Server's /v4/listen, which this
/// app reaches at Env.apiBaseUrl. The Omi app calls that path "Omi cloud"; here it is Myna.
abstract final class MynaTranscription {
  static const name = 'Myna';

  static const description = 'Your Myna Server transcribes live and saves each conversation.';

  /// The source's status line on the Transcription page.
  static String statusLine(MynaServerStatus status) => switch (status.link) {
        MynaServerLink.connected => 'Connected to your Myna Server',
        MynaServerLink.checking => 'Connecting to your Myna Server',
        MynaServerLink.unreachable => "Can't reach your Myna Server right now",
        MynaServerLink.notPaired => 'Not paired with a Myna Server',
      };

  /// Whether this launch should move transcription back to Myna: once per install, when a phone
  /// or cloud-provider config left over from earlier is in use. A later choice in Settings stays.
  /// "parakeet" picks an engine on Omi's servers, which the Myna Server doesn't have.
  static bool shouldSwitchAtLaunch({required bool alreadyDone, required bool usingCustomStt, String model = ''}) =>
      !alreadyDone && (usingCustomStt || model == 'parakeet');

  /// Puts transcription on the Myna Server once, at launch, before anything starts capturing.
  /// Never throws: a failure leaves the setting as it was and retries next launch.
  static Future<void> useMynaAtLaunch() async {
    try {
      final prefs = SharedPreferencesUtil();
      if (shouldSwitchAtLaunch(alreadyDone: prefs.mynaTranscriptionDefaulted, usingCustomStt: prefs.useCustomStt, model: prefs.transcriptionModel)) {
        await PhoneTranscriptionChoice.release(prefs);
        prefs.phoneModelOnWifiPending = '';
        await prefs.saveCustomSttConfig(CustomSttConfig.defaultConfig);
        prefs.transcriptionModel = 'soniox';
        Logger.debug('Myna: transcription moved to the Myna Server');
      }
      prefs.mynaTranscriptionDefaulted = true;
    } catch (e) {
      Logger.debug('Myna: could not set transcription to the Myna Server: $e');
    }
  }

  /// Dec 2026 clean start: the Myna Server clears its old conversations and
  /// transcripts once; this clears the phone's saved copy of that list once,
  /// so the old ones don't show until the next refresh. Never throws.
  static void cleanStartOnce() {
    try {
      final prefs = SharedPreferencesUtil();
      if (prefs.mynaCleanStartDone) return;
      prefs.cachedConversations = const [];
      prefs.mynaCleanStartDone = true;
      Logger.debug('Myna: cleared the saved conversation list for the clean start');
    } catch (e) {
      Logger.debug('Myna: could not clear the saved conversation list: $e');
    }
  }
}
