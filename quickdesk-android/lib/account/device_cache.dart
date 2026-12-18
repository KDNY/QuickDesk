import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The last known device list of one account, so names still show without a
/// connection. Holds names and Device IDs only: never access codes, and no
/// presence, because a saved "online" would be a guess.
class DeviceCache {
  static const _fields = [
    'device_id',
    'device_name',
    'restaurant_name',
    'station_name',
    'remark',
  ];

  final Map<String, String> _written = {};

  static String _key(String server, String username) =>
      'device_cache_${sha256.convert(utf8.encode('$server\n$username'))}';

  static List<Map<String, dynamic>> _names(
    Iterable<Map<String, dynamic>> rows,
  ) =>
      [
        for (final row in rows)
          {
            for (final field in _fields)
              if (row[field] is String && row[field] != '') field: row[field],
          },
      ];

  Future<
      ({
        List<Map<String, dynamic>> devices,
        List<Map<String, dynamic>> favorites
      })?> read(String server, String username) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_key(server, username));
    if (saved == null) return null;
    try {
      final data = jsonDecode(saved) as Map<String, dynamic>;
      List<Map<String, dynamic>> rows(String name) => [
            for (final row in data[name] as List)
              Map<String, dynamic>.unmodifiable(row as Map<String, dynamic>),
          ];
      return (devices: rows('devices'), favorites: rows('favorites'));
    } catch (_) {
      return null;
    }
  }

  Future<void> write(
    String server,
    String username,
    Iterable<Map<String, dynamic>> devices,
    Iterable<Map<String, dynamic>> favorites,
  ) async {
    final key = _key(server, username);
    final data = jsonEncode({
      'devices': _names(devices),
      'favorites': _names(favorites),
    });
    if (_written[key] == data) return; // presence changes don't touch the names
    _written[key] = data;
    await (await SharedPreferences.getInstance()).setString(key, data);
  }

  Future<void> clear(String server, String username) async {
    final key = _key(server, username);
    _written.remove(key);
    await (await SharedPreferences.getInstance()).remove(key);
  }
}
