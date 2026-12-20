import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:quickdesk_android/api/business.dart';
import 'package:quickdesk_android/controller/remote/remote_launcher.dart';
import 'package:quickdesk_android/controller/remote/remote_toolbar.dart';
import 'package:quickdesk_android/controller/remote/session_policy.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:quickdesk_android/protocol/datachannel_handler.dart';

class _EventChannel implements RTCDataChannel {
  int sent = 0;
  @override
  String? get label => 'event';
  @override
  RTCDataChannelState? get state => RTCDataChannelState.RTCDataChannelOpen;
  @override
  Future<void> send(RTCDataChannelMessage message) async => sent++;
  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _pumpToolbar(WidgetTester tester, DeviceFeatures features) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: RemoteToolbar(
          displays: const [],
          activeDisplayIndex: 0,
          landscape: false,
          zoomed: false,
          keyboardVisible: false,
          statsVisible: false,
          supportsFileTransfer: true,
          features: features,
          onSelectDisplay: (_) {},
          onToggleOrientation: () {},
          onResetZoom: () {},
          onToggleKeyboard: () {},
          onSendClipboard: () async {},
          onToggleStats: () {},
          onUpload: () {},
          onDownload: () {},
          onTransfers: () {},
          onDisconnect: () {},
          onHelp: () {},
          onLeftClick: () {},
          onRightClick: () {},
          onToggleDrag: () {},
          dragArmed: false,
          onControlKey: (_) {},
        ),
      ),
    ),
  );
  expect(tester.takeException(), isNull);
}

void main() {
  test('a switch the server does not name is on', () {
    for (final json in [null, 'x', <String, dynamic>{}]) {
      expect(DeviceFeatures.fromJson(json).toJson().values, everyElement(true));
    }
    final some = DeviceFeatures.fromJson({'clipboard': false, 'new': false});
    expect(some.clipboard, isFalse);
    expect(some.remoteControl, isTrue);
    expect(
      DeviceFeatures.fromJson(jsonDecode(jsonEncode(some.toJson()))).clipboard,
      isFalse,
    );
  });

  test('a refused key is known by its reason, other errors by their code', () {
    expect(problemCode({'code': 'FORBIDDEN', 'reason': 'KEY_OFF'}, ''), 'KEY_OFF');
    expect(problemCode({'code': 'FORBIDDEN', 'reason': 'x'}, ''), 'FORBIDDEN');
    expect(problemCode({'code': 'INVALID_CODE', 'reason': 'KEY_OFF'}, ''),
        'INVALID_CODE');
    expect(problemCode({}, 'UNKNOWN'), 'UNKNOWN');
  });

  test('every refusal has its own text, in both languages', () {
    final previous = L10n.locale;
    addTearDown(() => L10n.locale = previous);
    const codes = [
      'KEY_INVALID',
      'KEY_OFF',
      'BUSINESS_OFF',
      'DEVICE_LIMIT_REACHED',
      'DEVICE_OTHER_BUSINESS',
      'FEATURE_OFF',
    ];
    for (final locale in AppLocale.values) {
      L10n.locale = locale;
      final texts = codes.map(connectFailureText).toSet();
      expect(texts, hasLength(codes.length));
      expect(texts.any((t) => t.startsWith('refused.')), isFalse);
    }
    expect(refusalText('INVALID_CODE'), isNull);
    for (final code in codes.take(3)) {
      expect(canRetry(code), isFalse);
    }
  });

  test('view only sends no input', () {
    final channel = _EventChannel();
    final handler = DataChannelHandler()..handleDataChannel(channel);
    handler.sendTextEvent('a');
    expect(channel.sent, 1);
    handler.viewOnly = true;
    handler.sendTextEvent('b');
    expect(channel.sent, 1);
  });

  testWidgets('the toolbar leaves out what is turned off', (tester) async {
    await _pumpToolbar(tester, const DeviceFeatures());
    expect(find.byIcon(Icons.keyboard), findsOneWidget);
    expect(find.text(L10n.t('remote.viewOnly')), findsNothing);
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('Esc'), findsOneWidget);
    expect(find.text(L10n.t('remote.sendClipboard')), findsOneWidget);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();

    await _pumpToolbar(
      tester,
      const DeviceFeatures(
          remoteControl: false, clipboard: false, fileTransfer: false),
    );
    expect(find.byIcon(Icons.keyboard), findsNothing);
    expect(find.byIcon(Icons.mouse), findsNothing);
    expect(find.text(L10n.t('remote.viewOnly')), findsOneWidget);
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('Esc'), findsNothing);
    expect(find.text(L10n.t('remote.sendClipboard')), findsNothing);
    expect(find.text(L10n.t('remote.disconnect')), findsAny);
  });
}
