import 'dart:ui' show PlatformDispatcher;

import 'package:omi/backend/preferences.dart';

/// Myna's first launch on a phone paired with your Myna Server.
///
/// Omi's first-run steps (AI consent, permission screens, language, pairing a
/// pendant, name, "how did you find us", paywall) are for an account on Omi's
/// cloud. With your own server none of them applies, and the language step
/// waited on the server before going on. So they are answered here, on the
/// phone, with no network call, and the app opens on Home. Your Omi device or
/// Bee bracelet connects from Home with the device switcher; Home asks for
/// notifications and location the first time it needs them.
void presetMynaFirstLaunch({String? deviceLanguage}) {
  final prefs = SharedPreferencesUtil();
  // It's your own server, so there's nobody else's AI processing to agree to.
  if (!prefs.aiConsentGiven) prefs.aiConsentGiven = true;
  if (!prefs.hasSetPrimaryLanguage) {
    prefs.userPrimaryLanguage = mynaDefaultLanguage(deviceLanguage ?? PlatformDispatcher.instance.locale.languageCode);
    prefs.hasSetPrimaryLanguage = true;
  }
  if (!prefs.onboardingCompleted) prefs.onboardingCompleted = true;
  if (!prefs.deviceOnboardingCompleted) prefs.deviceOnboardingCompleted = true;
}

/// The phone's language as a two-letter code, English when it has none.
String mynaDefaultLanguage(String? languageCode) {
  final code = (languageCode ?? '').trim().toLowerCase();
  return RegExp(r'^[a-z]{2,3}$').hasMatch(code) ? code : 'en';
}
