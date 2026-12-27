import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/controller/home_page.dart';
import 'package:quickdesk_android/controller/host_page.dart';
import 'package:quickdesk_android/core/platform_support.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Needs --dart-define=SUPPORT_ONLY=true, like the Google Play build; skipped otherwise.
void main() {
  testWidgets('the Google Play app gives support only', (tester) async {
    SharedPreferences.setMockInitialValues({});
    L10n.locale = AppLocale.en;
    await tester.pumpWidget(const MaterialApp(home: HomePage()));
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('Receive'), findsNothing);
    expect(find.byType(HostPage, skipOffstage: false), findsNothing);
    expect(canCreateAccount, isFalse);
  },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
      skip: !supportOnly);
}
