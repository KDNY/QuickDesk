import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/controller/remote/session_bar.dart';
import 'package:quickdesk_android/controller/remote/session_policy.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';

void main() {
  setUp(() => L10n.locale = AppLocale.en);

  test('retries network failures, never refusals', () {
    for (final code in [
      null,
      'NETWORK_ERROR',
      'TIMEOUT',
      'HOST_OFFLINE',
      'CONNECTION_LOST',
      'PEER_DISCONNECTED',
    ]) {
      expect(canRetry(code), isTrue, reason: '$code');
    }
    for (final code in [
      'INVALID_CODE',
      'DEVICE_NOT_FOUND',
      'FORBIDDEN',
      'TOO_MANY_ATTEMPTS',
      'AUTH_REJECTED',
    ]) {
      expect(canRetry(code), isFalse, reason: code);
    }
  });

  test('staff ending the session is not undone by a reconnect', () {
    for (final reason in [null, 'success', 'decline', 'cancel', 'expired']) {
      expect(endedOnPurpose(reason), isTrue, reason: '$reason');
    }
    expect(endedOnPurpose('general-error'), isFalse);
    expect(endedOnPurpose('connectivity-error'), isFalse);
  });

  test('reconnecting starts at once and gives up after about two minutes', () {
    expect(reconnectDelays.first, 0);
    final total = reconnectDelays.reduce((a, b) => a + b);
    expect(total, inInclusiveRange(100, 140));
  });

  test('link quality', () {
    LinkQuality q(int rtt, [int lost = 0]) =>
        linkQuality(rttMs: rtt, lostPerSecond: lost);
    expect(q(0), LinkQuality.unknown);
    expect(q(40), LinkQuality.good);
    expect(q(40, 8), LinkQuality.fair);
    expect(q(200), LinkQuality.fair);
    expect(q(500), LinkQuality.poor);
    expect(q(40, 50), LinkQuality.poor);
  });

  for (final (width, scale) in [(320.0, 2.0), (844.0, 1.0)]) {
    testWidgets('session bar fits $width at text scale $scale', (tester) async {
      tester.view.physicalSize = Size(width, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var left = 0;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Column(
              children: [
                SessionBar(
                  title: 'PURE Thai Cookhouse · Main POS',
                  quality: LinkQuality.good,
                  rttMs: 42,
                  interrupted: false,
                  onFullScreen: () {},
                  onDisconnect: () => left++,
                  // The real toolbar scrolls sideways.
                  toolbar: const SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(width: 480, height: 48),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Good · 42 ms'), findsOneWidget);
      await tester.tap(find.byTooltip('Disconnect'));
      expect(left, 1);
    });
  }

  testWidgets('the full screen button can be moved and still works', (
    tester,
  ) async {
    var exits = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [ExitFullScreenButton(onPressed: () => exits++)],
          ),
        ),
      ),
    );
    final button = find.byTooltip('Exit full screen');
    final before = tester.getCenter(button);
    await tester.drag(button, const Offset(-200, 150));
    await tester.pump();
    expect(tester.getCenter(button).dx, lessThan(before.dx - 100));
    expect(exits, 0);
    await tester.tap(button);
    expect(exits, 1);
  });
}
