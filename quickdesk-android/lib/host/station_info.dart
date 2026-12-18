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

  const StationInfo({this.restaurant = '', this.station = ''});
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
    if (mine.restaurant.isNotEmpty && mine.station.isNotEmpty) return mine;
    final auto = await fromDialPos();
    return StationInfo(
      restaurant: mine.restaurant.isNotEmpty ? mine.restaurant : auto.restaurant,
      station: mine.station.isNotEmpty ? mine.station : auto.station,
    );
  }
}
