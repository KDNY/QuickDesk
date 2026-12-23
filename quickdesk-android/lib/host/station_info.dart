/// station_info.dart - which restaurant and station this device is.
///
/// Sent with every heartbeat so the support account's client list can show it. DialPOS supplies the names on
/// the Main POS (loopback `GET /station`); on other devices, or to correct a name, staff type them in HostPage.
library;

import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

class StationInfo {
  final String restaurant;
  final String station;

  /// Null when this device isn't a running Main POS that can take commands.
  final PosAddress? pos;

  const StationInfo({this.restaurant = '', this.station = '', this.pos});
}

/// Where the server can send a POS command: the ids go inside the signed command (docs/pos-commands.md).
class PosAddress {
  final String restaurantId;
  final String deviceId;

  /// The owner's switch on the POS.
  final bool remoteCommands;

  const PosAddress({required this.restaurantId, required this.deviceId, required this.remoteCommands});

  static PosAddress? fromJson(Map<dynamic, dynamic> json) {
    final restaurant = json['restaurantId'];
    final device = json['deviceId'];
    if (restaurant is! String || restaurant.isEmpty || device is! String || device.isEmpty) return null;
    return PosAddress(restaurantId: restaurant, deviceId: device, remoteCommands: json['remoteCommands'] == true);
  }

  Map<String, dynamic> toJson() =>
      {'restaurant_id': restaurantId, 'device_id': deviceId, 'remote_commands': remoteCommands};
}

class StationInfoStore {
  static const _kRestaurant = 'station_restaurant_name';
  static const _kStation = 'station_station_name';

  final Uri dialPos;

  StationInfoStore({Uri? dialPos})
      : dialPos = dialPos ?? Uri.parse('http://127.0.0.1:8770/station');

  /// Names typed on this device; blank = use DialPOS's.
  Future<StationInfo> typed() async {
    final prefs = await SharedPreferences.getInstance();
    return StationInfo(
      restaurant: prefs.getString(_kRestaurant) ?? '',
      station: prefs.getString(_kStation) ?? '',
    );
  }

  Future<void> saveTyped(StationInfo info) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kRestaurant, info.restaurant.trim());
    await prefs.setString(_kStation, info.station.trim());
  }

  /// Names from the DialPOS app on this device; blank when it isn't installed, not running or too old.
  Future<StationInfo> fromDialPos() async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 2)
      ..findProxy = (_) => 'DIRECT';
    try {
      return await (() async {
        final request = await client.getUrl(dialPos);
        final response = await request.close();
        if (response.statusCode != 200) return const StationInfo();
        final json = jsonDecode(await response.transform(utf8.decoder).join());
        if (json is! Map) return const StationInfo();
        String name(String key) => json[key] is String ? (json[key] as String).trim() : '';
        return StationInfo(
          restaurant: name('restaurantName'),
          station: name('stationName'),
          pos: PosAddress.fromJson(json),
        );
      })()
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      return const StationInfo();
    } finally {
      client.close(force: true);
    }
  }

  /// What the heartbeat sends: a typed name wins over DialPOS's, field by field.
  Future<StationInfo> load() async {
    final mine = await typed();
    final auto = await fromDialPos();
    return StationInfo(
      restaurant: mine.restaurant.isNotEmpty ? mine.restaurant : auto.restaurant,
      station: mine.station.isNotEmpty ? mine.station : auto.station,
      pos: auto.pos,
    );
  }
}
