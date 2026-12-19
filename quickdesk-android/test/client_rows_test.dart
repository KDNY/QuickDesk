import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/account/client_rows.dart';

Map<String, dynamic> device(
  String id, {
  String restaurant = '',
  String station = '',
  bool online = false,
  Map<String, dynamic> more = const {},
}) =>
    {
      'device_id': id,
      'restaurant_name': restaurant,
      'station_name': station,
      'online': online,
      ...more,
    };

void main() {
  List<String> ids(List<ClientRow> rows) => [for (final r in rows) r.deviceId];

  test('online first, then restaurant, unnamed last, then station', () {
    final rows = clientRows([
      device('1', station: 'A', online: true),
      device('2', restaurant: 'Thai 10', station: 'POS', online: true),
      device('3', restaurant: 'thai 2', station: 'POS 10', online: true),
      device('4', restaurant: 'Thai 2', station: 'POS 9', online: true),
      device('5', restaurant: 'Alpha'),
      device('own', restaurant: 'Alpha', online: true),
    ], ownDeviceId: 'own');
    expect(ids(rows), ['4', '3', '2', '1', '5']);
  });

  test('station falls back to the label, then the reported name', () {
    final rows = clientRows([
      device('1', more: {'remark': 'Label', 'device_name': 'SM-X230'}),
      device('2', more: {'device_name': 'SM-X230'}),
    ]);
    expect([for (final r in rows) r.station], ['Label', 'SM-X230']);
    expect(const ClientRow(deviceId: '9').title, '9');
    expect(
      const ClientRow(deviceId: '9', restaurant: 'R', station: 'S').title,
      'R · S',
    );
  });

  test('status is unknown without a live connection or registration', () {
    final row = clientRows([device('1', online: true)]).single;
    expect(row.status(live: true), ClientStatus.online);
    expect(row.status(live: false), ClientStatus.unknown);
    final favorite = favoriteRows([device('2', online: true)], []).single;
    expect(favorite.registered, isFalse);
    expect(favorite.status(live: true), ClientStatus.unknown);
  });

  test('a favorite takes names and status from the registered device', () {
    final row = favoriteRows(
      [
        {
          'device_id': '1',
          'device_name': 'Old name',
          'access_password': 'saved',
        },
      ],
      [
        device(
          '1',
          restaurant: 'Thai',
          station: 'Main',
          online: true,
          more: {'logged_in': false},
        ),
      ],
    ).single;
    expect(row.title, 'Thai · Main');
    expect((row.online, row.registered, row.signedIn), (true, true, false));
    expect(row.password, 'saved');
  });

  test('search needs every word, in any field', () {
    final rows = clientRows([
      device('864000149', restaurant: 'PURE Thai', station: 'Main POS'),
      device('100000002', restaurant: 'PURE Thai', station: 'Kitchen'),
    ]);
    expect(ids(searchRows(rows, ' main  thai')), ['864000149']);
    expect(ids(searchRows(rows, '0002')), ['100000002']);
    expect(searchRows(rows, 'main kitchen'), isEmpty);
    expect(searchRows(rows, '  '), hasLength(2));
  });

  test('groups are alphabetical whoever is online, unnamed last', () {
    final groups = groupByRestaurant(
      clientRows([
        device('1', online: true),
        device('2', restaurant: 'Zen', online: true),
        device('3', restaurant: 'Alpha'),
        device('4', restaurant: 'Zen'),
      ]),
    );
    expect([for (final g in groups) g.$1], ['Alpha', 'Zen', '']);
    expect(ids(groups[1].$2), ['2', '4']);
  });
}
