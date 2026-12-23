import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:quickdesk_android/controller/host_page.dart';
import 'package:quickdesk_android/host/station_info.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<StationInfoStore> _dialPos(int status, String body) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((r) async {
    r.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(body);
    await r.response.close();
  });
  return StationInfoStore(
    dialPos: Uri.parse('http://127.0.0.1:${server.port}/station'),
  );
}

class _FakeStore extends StationInfoStore {
  StationInfo saved = const StationInfo();
  @override
  Future<StationInfo> typed() async => saved;
  @override
  Future<void> saveTyped(StationInfo info) async => saved = info;
  @override
  Future<StationInfo> fromDialPos() async => const StationInfo(
        restaurant: 'PURE Thai Cookhouse',
        station: 'Main POS',
      );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = null; // flutter_test answers every request with 400
  });

  final names = jsonEncode({
    'restaurantName': ' PURE Thai Cookhouse ',
    'stationName': 'Main POS',
  });

  test('uses the names from DialPOS', () async {
    final info = await (await _dialPos(200, names)).load();
    expect(info.restaurant, 'PURE Thai Cookhouse');
    expect(info.station, 'Main POS');
  });

  test('a typed name wins, field by field, and can be cleared', () async {
    final store = await _dialPos(200, names);
    await store.saveTyped(const StationInfo(station: ' Bar POS '));
    var info = await store.load();
    expect(info.restaurant, 'PURE Thai Cookhouse');
    expect(info.station, 'Bar POS');

    await store.saveTyped(const StationInfo());
    info = await store.load();
    expect(info.station, 'Main POS');
  });

  test('an old, broken or missing DialPOS gives blank names, never an error',
      () async {
    for (final (status, body) in [(404, ''), (200, 'oops'), (200, '[]'), (200, '{"stationName":7}')]) {
      final info = await (await _dialPos(status, body)).load();
      expect(info.restaurant + info.station, '', reason: '$status $body');
    }
    final gone = StationInfoStore(dialPos: Uri.parse('http://127.0.0.1:1/station'));
    expect((await gone.load()).station, '');
  });

  test('a Main POS says where commands can go, also when both names are typed', () async {
    final body = {
      'stationName': 'Main POS',
      'restaurantId': 'r-1',
      'deviceId': 'pos-1',
      'remoteCommands': true,
    };
    final store = await _dialPos(200, jsonEncode(body));
    await store.saveTyped(const StationInfo(restaurant: 'Mine', station: 'Bar POS'));
    final info = await store.load();
    expect(info.station, 'Bar POS');
    expect(info.pos?.toJson(), {'restaurant_id': 'r-1', 'device_id': 'pos-1', 'remote_commands': true});

    final off = await (await _dialPos(200, jsonEncode({...body}..remove('remoteCommands')))).load();
    expect(off.pos?.remoteCommands, false);
    final notMain = await (await _dialPos(200, jsonEncode({...body}..remove('deviceId')))).load();
    expect(notMain.pos, null);
  });

  testWidgets('the card shows DialPOS names as hints and saves typed ones',
      (tester) async {
    L10n.locale = AppLocale.en;
    final store = _FakeStore();
    var sent = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StationNamesCard(store: store, onSaved: () async => sent++),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('PURE Thai Cookhouse'), findsOneWidget);
    expect(find.text('Business Name'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'Bar POS');
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(store.saved.station, 'Bar POS');
    expect(store.saved.restaurant, '');
    expect(sent, 1);
  });
}
