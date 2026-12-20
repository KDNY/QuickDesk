import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/host/skill_bridge.dart';
import 'package:quickdesk_android/protocol/proto/protobuf_messages.dart';

class _FakeDevice implements SkillDevice {
  String tools = '[{"name":"get_ui_tree"}]';
  String reply = '{"result":{"content":[{"type":"text","text":"{}"}],"isError":false}}';
  final calls = <List<String>>[];

  @override
  Future<String> listTools() async => tools;

  @override
  Future<String> call(String clientId, String tool, String argsJson) async {
    calls.add([clientId, tool, argsJson]);
    return reply;
  }
}

void main() {
  group('ExtensionMessage (ControlMessage field 9)', () {
    test('round trip', () {
      final bytes = encodeControlMessage(
        extensionMessage: const ExtensionMessageMsg(type: 'qd-skill-bridge', data: '{"id":"x"}'),
      );
      final decoded = decodeControlMessage(bytes);
      expect(decoded.extensionMessage?.type, 'qd-skill-bridge');
      expect(decoded.extensionMessage?.data, '{"id":"x"}');
    });

    test('field 9 sits next to the other control fields', () {
      final bytes = encodeControlMessage(
        capabilities: 'a b',
        extensionMessage: const ExtensionMessageMsg(type: 't', data: 'd'),
      );
      final decoded = decodeControlMessage(bytes);
      expect(decoded.capabilities, 'a b');
      expect(decoded.extensionMessage?.type, 't');
    });
  });

  group('SkillBridge', () {
    late _FakeDevice device;
    late SkillBridge bridge;

    setUp(() {
      device = _FakeDevice();
      bridge = SkillBridge(device);
    });

    Future<Map<String, dynamic>> send(Object msg) async =>
        jsonDecode((await bridge.handle('client-1', jsonEncode(msg)))!) as Map<String, dynamic>;

    test('listTools answers with the tools', () async {
      final r = await send({'id': '1', 'type': 'listTools'});
      expect(r['id'], '1');
      expect(r['type'], 'toolResult');
      expect(r['tools'], [
        {'name': 'get_ui_tree'},
      ]);
    });

    test('toolCall passes tool, args and client id to the device', () async {
      final r = await send({
        'id': '2',
        'type': 'toolCall',
        'tool': 'tap_xy',
        'args': {'x': 10, 'y': 20},
      });
      expect(r['type'], 'toolResult');
      expect(r['result']['isError'], false);
      expect(device.calls.single, ['client-1', 'tap_xy', '{"x":10,"y":20}']);
    });

    test('a device error becomes toolError', () async {
      device.reply = '{"error":"refused: payment screen in front (x)"}';
      final r = await send({'id': '3', 'type': 'toolCall', 'tool': 'tap_xy', 'args': {}});
      expect(r['type'], 'toolError');
      expect(r['error'], contains('payment screen'));
    });

    test('bad requests', () async {
      expect(await bridge.handle('c', 'not json'), isNull);
      expect(await bridge.handle('c', '{"type":"listTools"}'), isNull); // no id
      expect((await send({'id': '4', 'type': 'toolCall'}))['type'], 'toolError');
      expect((await send({'id': '5', 'type': 'nope'}))['error'], contains('unknown'));
    });

    test('calls are answered in order', () async {
      final a = bridge.handle('c', jsonEncode({'id': 'a', 'type': 'toolCall', 'tool': 't1', 'args': {}}));
      final b = bridge.handle('c', jsonEncode({'id': 'b', 'type': 'toolCall', 'tool': 't2', 'args': {}}));
      await Future.wait([a, b]);
      expect(device.calls.map((c) => c[1]), ['t1', 't2']);
    });

    test('AI tools turned off: no tools, and no call reaches the device', () async {
      Future<Map<String, dynamic>> off(Object msg) async => jsonDecode(
            (await bridge.handle('c', jsonEncode(msg), allowed: false))!,
          ) as Map<String, dynamic>;
      expect((await off({'id': '1', 'type': 'listTools'}))['tools'], isEmpty);
      final r = await off({'id': '2', 'type': 'toolCall', 'tool': 'get_ui_tree'});
      expect(r['type'], 'toolError');
      expect(device.calls, isEmpty);
    });
  });
}
