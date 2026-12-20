import 'dart:convert';

import 'package:flutter/services.dart';

/// The device side of the skills (MethodChannel quickdesk/skills, see SkillRegistry.kt).
abstract class SkillDevice {
  /// JSON array of MCP Tool objects; "[]" while AI tools are switched off.
  Future<String> listTools();

  /// JSON {"result": CallToolResult} or {"error": message}.
  Future<String> call(String clientId, String tool, String argsJson);
}

class ChannelSkillDevice implements SkillDevice {
  static const _channel = MethodChannel('quickdesk/skills');

  @override
  Future<String> listTools() async =>
      await _channel.invokeMethod<String>('listTools') ?? '[]';

  @override
  Future<String> call(String clientId, String tool, String argsJson) async =>
      await _channel.invokeMethod<String>('call', {
        'clientId': clientId,
        'tool': tool,
        'args': argsJson,
      }) ??
      '{"error":"no reply"}';

  static Future<bool> isEnabled() async =>
      await _channel.invokeMethod<bool>('isEnabled') ?? false;

  static Future<void> setEnabled(bool enabled) =>
      _channel.invokeMethod('setEnabled', {'enabled': enabled});

  /// M4: QuickDesk is Device Owner (set over ADB on a freshly reset device).
  static Future<bool> isDeviceOwner() async =>
      await _channel.invokeMethod<bool>('isDeviceOwner') ?? false;

  /// Gives up Device Owner and switches "Allow updates and restart" off.
  static Future<void> clearDeviceOwner() =>
      _channel.invokeMethod('clearDeviceOwner');

  static Future<bool> isDeviceToolsEnabled() async =>
      await _channel.invokeMethod<bool>('isDeviceToolsEnabled') ?? false;

  static Future<void> setDeviceToolsEnabled(bool enabled) =>
      _channel.invokeMethod('setDeviceToolsEnabled', {'enabled': enabled});
}

/// Answers "qd-skill-bridge" extension messages the way quickdesk-skill-host does:
///   {"id","type":"listTools"}            → {"id","type":"toolResult","tools":[...]}
///   {"id","type":"toolCall","tool","args"} → {"id","type":"toolResult","result":CallToolResult}
///   failure                               → {"id","type":"toolError","error":"..."}
class SkillBridge {
  SkillBridge(this._device);

  static final SkillBridge instance = SkillBridge(ChannelSkillDevice());

  final SkillDevice _device;

  /// Calls are answered one at a time, in arrival order (one gesture at a time on the device).
  Future<void> _tail = Future.value();

  /// [allowed] false: the device's business has AI tools turned off.
  Future<String?> handle(String clientId, String data, {bool allowed = true}) {
    final next = _tail.then((_) => _handle(clientId, data, allowed));
    _tail = next.then((_) {}, onError: (_) {});
    return next;
  }

  Future<String?> _handle(String clientId, String data, bool allowed) async {
    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map<String, dynamic>) return null;
      msg = decoded;
    } catch (_) {
      return null;
    }
    final id = msg['id'];
    if (id is! String || id.isEmpty) return null;

    try {
      switch (msg['type']) {
        case 'listTools':
          final tools = allowed ? jsonDecode(await _device.listTools()) : const [];
          return jsonEncode({'id': id, 'type': 'toolResult', 'tools': tools});
        case 'toolCall':
          if (!allowed) return _error(id, 'AI tools are turned off for this business');
          final tool = msg['tool'];
          if (tool is! String || tool.isEmpty) return _error(id, 'tool is required');
          final args = msg['args'] ?? const <String, dynamic>{};
          if (args is! Map) return _error(id, 'args must be an object');
          final reply = jsonDecode(await _device.call(clientId, tool, jsonEncode(args)));
          if (reply is Map && reply['error'] != null) {
            return _error(id, reply['error'].toString());
          }
          if (reply is! Map || reply['result'] == null) return _error(id, 'no result');
          return jsonEncode({'id': id, 'type': 'toolResult', 'result': reply['result']});
        default:
          return _error(id, 'unknown message type: ${msg['type']}');
      }
    } catch (e) {
      return _error(id, 'skill bridge failed: $e');
    }
  }

  static String _error(String id, String message) =>
      jsonEncode({'id': id, 'type': 'toolError', 'error': message});
}
