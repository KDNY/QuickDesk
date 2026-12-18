/// The rows every client list shows, built from the account's records and keyed
/// by Device ID. Same rules as the Windows app (QuickDesk/qml/util/ClientRows.js).
library;

import 'device_sort.dart';

/// [unknown]: live presence can't be verified right now (no connection to the
/// server), or the device is a favorite that the account has not added.
enum ClientStatus { online, offline, unknown }

class ClientRow {
  final String deviceId;
  final String restaurant;
  final String station;
  final bool online;

  /// This device: never connect to it.
  final bool own;

  /// False: a favorite the account has not added.
  final bool registered;

  /// False: signed out on the device, so ask for its access code.
  final bool signedIn;

  /// Saved with the favorite by another client; never written by this app.
  final String password;

  const ClientRow({
    required this.deviceId,
    this.restaurant = '',
    this.station = '',
    this.online = false,
    this.own = false,
    this.registered = true,
    this.signedIn = true,
    this.password = '',
  });

  factory ClientRow.from(
    Map<String, dynamic> row,
    String ownDeviceId, {
    bool registered = true,
  }) {
    final id = cleanText(row['device_id']);
    return ClientRow(
      deviceId: id,
      restaurant: cleanText(row['restaurant_name']),
      station: [
        for (final key in ['station_name', 'remark', 'device_name'])
          cleanText(row[key]),
      ].firstWhere((name) => name.isNotEmpty, orElse: () => ''),
      online: registered && row['online'] == true,
      own: id.isNotEmpty && id == ownDeviceId,
      registered: registered,
      signedIn: row['logged_in'] != false,
      password: registered ? '' : cleanText(row['access_password']),
    );
  }

  /// "Restaurant · Station", or the Device ID when it has no names.
  String get title {
    final names = [restaurant, station].where((name) => name.isNotEmpty);
    return names.isEmpty ? deviceId : names.join(' · ');
  }

  ClientStatus status({required bool live}) => !live || !registered
      ? ClientStatus.unknown
      : online
          ? ClientStatus.online
          : ClientStatus.offline;

  ClientRow _withFavorite(ClientRow favorite, String password) => ClientRow(
        deviceId: deviceId,
        restaurant: restaurant,
        station: station.isEmpty ? favorite.station : station,
        online: online,
        own: own,
        registered: registered,
        signedIn: signedIn,
        password: password,
      );
}

// Online first, then restaurant (unnamed last), then station.
int _compare(ClientRow a, ClientRow b) {
  for (final order in [
    (b.online ? 1 : 0) - (a.online ? 1 : 0),
    _compareRestaurants(a.restaurant, b.restaurant),
    naturalCompare(a.station, b.station),
  ]) {
    if (order != 0) return order;
  }
  return a.deviceId.compareTo(b.deviceId);
}

int _compareRestaurants(String a, String b) {
  final unnamed = (a.isEmpty ? 1 : 0) - (b.isEmpty ? 1 : 0);
  return unnamed != 0 ? unnamed : naturalCompare(a, b);
}

Map<String, ClientRow> _byId(
  Iterable<Map<String, dynamic>> devices,
  String ownDeviceId,
) =>
    {
      for (final row in devices.map((d) => ClientRow.from(d, ownDeviceId)))
        if (row.deviceId.isNotEmpty) row.deviceId: row,
    };

/// Every registered device except this one.
List<ClientRow> clientRows(
  Iterable<Map<String, dynamic>> devices, {
  String ownDeviceId = '',
}) =>
    _byId(devices, ownDeviceId).values.where((row) => !row.own).toList()
      ..sort(_compare);

/// Names and status come from the registered device; a favorite that is not
/// registered only has its own names and no status.
List<ClientRow> favoriteRows(
  Iterable<Map<String, dynamic>> favorites,
  Iterable<Map<String, dynamic>> devices, {
  String ownDeviceId = '',
}) {
  final registered = _byId(devices, ownDeviceId);
  final rows = <String, ClientRow>{};
  for (final favorite in favorites) {
    final row = ClientRow.from(favorite, ownDeviceId, registered: false);
    if (row.deviceId.isEmpty) continue;
    rows[row.deviceId] =
        registered[row.deviceId]?._withFavorite(row, row.password) ?? row;
  }
  return rows.values.toList()..sort(_compare);
}

/// Every word of [query] must occur in the restaurant, station or Device ID.
List<ClientRow> searchRows(List<ClientRow> rows, String query) {
  final words = query
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty);
  return rows.where((row) {
    final text =
        '${row.restaurant}\n${row.station}\n${row.deviceId}'.toLowerCase();
    return words.every(text.contains);
  }).toList();
}

/// Rows per restaurant: restaurants in natural order, unnamed last.
List<(String, List<ClientRow>)> groupByRestaurant(List<ClientRow> rows) {
  final groups = <String, List<ClientRow>>{};
  for (final row in rows) {
    (groups[row.restaurant] ??= []).add(row);
  }
  return groups.entries.map((group) => (group.key, group.value)).toList()
    ..sort((a, b) => _compareRestaurants(a.$1, b.$1));
}
