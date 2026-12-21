import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/controller/home_page.dart';
import 'package:quickdesk_android/controller/host_page.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    L10n.locale = AppLocale.en;
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: HomePage()));
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('an iPhone gives support but has no Receive tab', (tester) async {
    await open(tester);
    expect(find.text('Receive'), findsNothing);
    expect(find.byType(HostPage, skipOffstage: false), findsNothing);

    await tester.tap(find.text(L10n.t('account.title')).last);
    await tester.pump();
    final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.selectedIndex, 2);
    expect(bar.destinations.length, 3);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('an Android device can also receive support', (tester) async {
    await open(tester);
    expect(find.text('Receive'), findsOneWidget);
    expect(find.byType(HostPage, skipOffstage: false), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
