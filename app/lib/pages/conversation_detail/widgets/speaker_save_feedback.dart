import 'package:flutter/widgets.dart';

import 'package:omi/backend/http/api/recording_speakers.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// What to say when a speaker label didn't save: "check your connection" only when the phone
/// couldn't reach the server; when the server answered and refused, say the save failed instead.
String speakerSaveFailedMessage(BuildContext context) => lastSpeakerSaveWasConnection
    ? context.l10n.failedToSaveCheckConnection
    : context.l10n.speakerTagPromptAnswerFailed;
