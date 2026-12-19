import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../remote/remote_launcher.dart';

/// The account's recent remote sessions, from any of its computers or phones.
class ConnectionLogList extends StatelessWidget {
  const ConnectionLogList({
    super.key,
    required this.connections,
    required this.names,
  });
  final List<Map<String, dynamic>> connections;

  /// Device ID → restaurant and station.
  final Map<String, String> names;

  static const _shown = 50;

  static String when(String value) {
    final time = DateTime.tryParse(value)?.toLocal();
    if (time == null) return value;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }

  static String duration(int seconds) =>
      seconds < 60 ? '$seconds s' : '${seconds ~/ 60} min ${seconds % 60} s';

  static String _result(Map<String, dynamic> row) {
    final error = row['error_msg'] as String? ?? '';
    final seconds = (row['duration'] as num?)?.toInt() ?? 0;
    return [
      row['status'] == 'success'
          ? L10n.t('account.success')
          : error.isEmpty
              ? L10n.t('account.failed')
              : connectFailureText(error),
      if (seconds > 0) duration(seconds),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    if (connections.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: Text(L10n.t('account.noHistory'), textAlign: TextAlign.center),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Column(
        children: [
          for (final row in connections.take(_shown))
            ListTile(
              leading: row['status'] == 'success'
                  ? Icon(Icons.check_circle_outline, color: scheme.primary)
                  : Icon(Icons.error_outline, color: scheme.error),
              title: Text(
                names[row['device_id']] ?? row['device_id'] as String? ?? '',
              ),
              subtitle: Text(
                [
                  if (row['created_at'] is String)
                    when(row['created_at'] as String),
                  _result(row),
                ].join(' · '),
              ),
            ),
        ],
      ),
    );
  }
}
