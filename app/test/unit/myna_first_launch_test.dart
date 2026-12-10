import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/myna/myna_first_launch.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  test('a paired phone skips Omi onboarding and keeps the phone language', () {
    presetMynaFirstLaunch(deviceLanguage: 'de');
    final prefs = SharedPreferencesUtil();
    expect(prefs.aiConsentGiven, isTrue);
    expect(prefs.onboardingCompleted, isTrue);
    expect(prefs.deviceOnboardingCompleted, isTrue);
    expect(prefs.hasSetPrimaryLanguage, isTrue);
    expect(prefs.userPrimaryLanguage, 'de');
  });

  test('a language chosen before is kept', () {
    SharedPreferencesUtil().userPrimaryLanguage = 'en';
    SharedPreferencesUtil().hasSetPrimaryLanguage = true;
    presetMynaFirstLaunch(deviceLanguage: 'fr');
    expect(SharedPreferencesUtil().userPrimaryLanguage, 'en');
  });

  test('falls back to English without a usable phone language', () {
    expect(mynaDefaultLanguage(null), 'en');
    expect(mynaDefaultLanguage(''), 'en');
    expect(mynaDefaultLanguage('und-x'), 'en');
    expect(mynaDefaultLanguage('EN'), 'en');
  });
}
