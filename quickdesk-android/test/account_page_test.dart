import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:quickdesk_android/account/account_hub.dart';
import 'package:quickdesk_android/account/account_page.dart';
import 'package:quickdesk_android/account/account_service.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';

class _Account extends AccountService {
  _Account() : super(signalingUrl: 'https://example.test') {
    registerEnabled = true;
    featuresLoaded = true;
  }
  @override
  Future<void> initialize() async {}
  int loginCalls = 0;
  int registerCalls = 0;
  Completer<void>? pending;
  @override
  Future<void> login(String identifier, String password) async {
    loginCalls++;
    await pending?.future;
  }

  @override
  Future<void> register({
    required String username,
    required String password,
    String phone = '',
    String email = '',
    String smsCode = '',
  }) async {
    registerCalls++;
  }
}

class _NoTokens implements AccountTokenStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
}

void main() {
  setUp(() {
    L10n.locale = AppLocale.en;
    SharedPreferences.setMockInitialValues({});
  });
  Future<void> mount(
    WidgetTester tester,
    _Account account, {
    Future<void> Function()? onAuthenticated,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AccountLoginForm(
              account: account,
              onAuthenticated: onAuthenticated ?? () async {},
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('signed out, the privacy policy opens in the browser', (
    tester,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final opened = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'launch') opened.add((call.arguments as Map)['url']);
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final account = _Account();
    final hub = AccountHub(account: account);
    addTearDown(account.dispose);
    addTearDown(hub.dispose);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: AccountPage(hub: hub))),
    );
    await tester.pumpAndSettle();

    final link = find.byKey(const Key('account-privacy'));
    await tester.scrollUntilVisible(
      link,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(link);
    await tester.pumpAndSettle();
    expect(opened, ['https://dialpos.com/privacy']);
  });

  for (final (status, body, message) in [
    (403, '{"code":"FORBIDDEN"}', 'The API key is missing or wrong.'),
    (500, '{"code":"INTERNAL"}', 'Unable to load account data.'),
  ]) {
    testWidgets('server answer $status at start: "$message"', (tester) async {
      final account = AccountService(
        signalingUrl: 'https://example.test',
        client: MockClient((_) async => http.Response(body, status)),
        tokenStore: _NoTokens(),
      );
      final hub = AccountHub(account: account);
      addTearDown(account.dispose);
      addTearDown(hub.dispose);
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: AccountPage(hub: hub))),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining(message), findsOneWidget);
      // The same answer to a sign-in attempt.
      await tester.enterText(find.byKey(const Key('account-username')), 'alice');
      await tester.enterText(
        find.byKey(const Key('account-password')),
        'password1',
      );
      await tester.ensureVisible(find.byKey(const Key('account-submit')));
      await tester.tap(find.byKey(const Key('account-submit')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AccountLoginForm),
          matching: find.textContaining('The API key is missing or wrong.'),
        ),
        status == 403 ? findsOneWidget : findsNothing,
      );
    });
  }

  testWidgets('validation, repeated submit, failed login and retry', (
    tester,
  ) async {
    final account = _Account();
    addTearDown(account.dispose);
    await mount(tester, account);
    await tester.tap(find.byKey(const Key('account-submit')));
    await tester.pump();
    expect(account.loginCalls, 0);
    await tester.enterText(find.byKey(const Key('account-username')), 'alice');
    await tester.enterText(
      find.byKey(const Key('account-password')),
      'wrongpass',
    );
    account.pending = Completer<void>();
    await tester.tap(find.byKey(const Key('account-submit')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('account-submit')));
    expect(account.loginCalls, 1);
    account.pending!.completeError(
      const AccountException(401, 'INVALID_CREDENTIALS', 'Invalid credentials'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Invalid username or password'), findsOneWidget);
    account.pending = null;
    await tester.tap(find.byKey(const Key('account-submit')));
    await tester.pumpAndSettle();
    expect(account.loginCalls, 2);
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('account-password')))
          .controller!
          .text,
      isEmpty,
    );
  });

  testWidgets(
    'registration requires password, permits Unicode and feature gates SMS',
    (tester) async {
      final account = _Account();
      addTearDown(account.dispose);
      await mount(tester, account);
      expect(find.text('SMS sign-in'), findsNothing);
      await tester.tap(find.text('Register'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('account-username')),
        'alice',
      );
      await tester.enterText(find.byKey(const Key('account-password')), '');
      await tester.ensureVisible(find.byKey(const Key('account-submit')));
      await tester.tap(find.byKey(const Key('account-submit')));
      await tester.pump();
      expect(account.registerCalls, 0);
      await tester.enterText(
        find.byKey(const Key('account-password')),
        '中文密码123',
      );
      await tester.ensureVisible(find.byKey(const Key('account-submit')));
      await tester.tap(find.byKey(const Key('account-submit')));
      await tester.pumpAndSettle();
      expect(account.registerCalls, 1);
    },
  );

  testWidgets('no new accounts on an iPhone, sign-in stays', (tester) async {
    final account = _Account();
    addTearDown(account.dispose);
    await mount(tester, account);
    expect(find.byKey(const Key('account-submit')), findsOneWidget);
    expect(find.text('Register'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('narrow large-text form remains scrollable without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final account = _Account()..smsEnabled = true;
    addTearDown(account.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Scaffold(
            body: SingleChildScrollView(
              child: AccountLoginForm(
                account: account,
                onAuthenticated: () async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Register'));
    await tester.tap(find.text('Register'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('account-submit')));
    expect(tester.takeException(), isNull);
  });
}
