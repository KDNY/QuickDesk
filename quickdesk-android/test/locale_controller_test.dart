import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:quickdesk_android/l10n/locale_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('the app follows the device language until one is chosen', (tester) async {
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    for (final (device, chosen, shown) in [
      (const Locale('en', 'US'), null, AppLocale.en),
      (const Locale('zh', 'CN'), null, AppLocale.zh),
      (const Locale('es', 'US'), null, AppLocale.en),
      (const Locale('en', 'US'), 'zh', AppLocale.zh),
      (const Locale('zh', 'CN'), 'en', AppLocale.en),
    ]) {
      tester.platformDispatcher.localeTestValue = device;
      SharedPreferences.setMockInitialValues({if (chosen != null) 'app_locale': chosen});
      await LocaleController.instance.load();
      expect(LocaleController.instance.locale.value, shown);
    }
  });
}
