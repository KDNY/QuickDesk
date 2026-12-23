import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/host/pos_command_carrier.dart';
import 'package:quickdesk_android/protocol/host_session.dart';

const _signed = '{"key_id":"k1","payload":"Zm9v","signature":"é✓"}';

Map<String, dynamic> _frame({Object? id = 'd-1', Object? body = _signed}) =>
    {'type': 'pos_command', 'id': id, 'body': body};

/// A stand-in for the POS. [reached] has what it was sent.
Future<(Uri, List<String>)> _pos(FutureOr<void> Function(HttpResponse response) answer) async {
  final reached = <String>[];
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((r) async {
    reached.add('${r.method} ${r.uri.path} ${await utf8.decodeStream(r)}');
    await answer(r.response);
  });
  return (Uri.parse('http://127.0.0.1:${server.port}/support/commands'), reached);
}

Future<void> _ok(HttpResponse r, [String body = '{"status":"SUCCEEDED","message":"1 × Café"}']) {
  r.headers.contentType = ContentType('application', 'json');
  r.add(utf8.encode(body));
  return r.close();
}

void main() {
  setUp(() => HttpOverrides.global = null); // flutter_test answers every request with 400

  test('the POS gets the command as it was signed, and its answer goes back unchanged', () async {
    final (pos, reached) = await _pos(_ok);
    final answer = await PosCommandCarrier(pos: pos).carry(_frame());
    expect(reached, ['POST /support/commands $_signed']);
    expect(answer, {
      'type': 'pos_command_result',
      'id': 'd-1',
      'body': '{"status":"SUCCEEDED","message":"1 × Café"}',
    });
  });

  test('says "not delivered" only when the POS cannot have run it', () async {
    final gone = PosCommandCarrier(pos: Uri.parse('http://127.0.0.1:1/support/commands'));
    expect((await gone.carry(_frame()))!['error'], 'NOT_DELIVERED');
    for (final (status, error) in [
      (404, 'NOT_DELIVERED'),
      (413, 'NOT_DELIVERED'),
      (500, 'NO_ANSWER'),
      (302, 'NO_ANSWER'),
    ]) {
      final (pos, reached) = await _pos((r) {
        r.statusCode = status;
        if (status == 302) r.headers.set('location', '/elsewhere');
        return r.close();
      });
      expect((await PosCommandCarrier(pos: pos).carry(_frame()))!['error'], error, reason: '$status');
      expect(reached.length, 1, reason: 'a redirect is not followed');
    }
  });

  test('a slow, broken or huge answer is not reported as "not delivered"', () async {
    final (slow, _) = await _pos((r) => Future.delayed(const Duration(seconds: 1), () => _ok(r)));
    final carrier = PosCommandCarrier(pos: slow, answerTimeout: const Duration(milliseconds: 200));
    expect((await carrier.carry(_frame()))!['error'], 'NO_ANSWER');

    final (broken, _) = await _pos((r) async => (await r.detachSocket(writeHeaders: false)).destroy());
    expect((await PosCommandCarrier(pos: broken).carry(_frame()))!['error'], 'NO_ANSWER');

    final (huge, _) = await _pos((r) => _ok(r, 'x' * (PosCommandCarrier.maxAnswer + 1)));
    expect((await PosCommandCarrier(pos: huge).carry(_frame()))!['error'], 'ANSWER_TOO_BIG');
  });

  test('a frame without an id or a command is ignored', () async {
    final (pos, reached) = await _pos(_ok);
    for (final frame in [_frame(id: null), _frame(id: ''), _frame(id: 7), _frame(body: null), _frame(body: {})]) {
      expect(await PosCommandCarrier(pos: pos).carry(frame), null);
    }
    expect(reached, isEmpty);
  });

  test("the host carries the server's commands and never a viewer's", () async {
    final (pos, reached) = await _pos(_ok);
    final answers = StreamController<Map<String, dynamic>>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final ws = await WebSocketTransformer.upgrade(request);
      Map<String, dynamic> signed(String id, String session) => {..._frame(id: id), 'session_id': session};
      final raw = jsonEncode(signed('viewer', 'sig_viewer'));
      ws.add(jsonEncode(signed('too-early', 'sig_host')));
      ws.listen((data) {
        final frame = jsonDecode(data as String) as Map<String, dynamic>;
        if (frame['type'] != 'auth') return answers.add(frame);
        ws
          ..add(jsonEncode({'type': 'auth_ok', 'session_id': 'sig_host'}))
          // What the server makes of a viewer's frame.
          ..add(jsonEncode({..._frame(id: 'viewer'), 'client_id': 'cli_1'}))
          ..add(jsonEncode(_frame(id: 'viewer')))
          ..add(jsonEncode({'client_id': 'cli_1', 'payload': raw}))
          // The server passes on anything that doesn't start with "{" as it is.
          ..add('\uFEFF$raw')
          ..add(' $raw')
          ..add('\uFEFF${jsonEncode({'type': 'auth_ok', 'session_id': 'sig_viewer'})}')
          ..add('\uFEFF$raw')
          ..add(jsonEncode(signed('server', 'sig_host')));
      });
    });
    final session = HostSession(
      signalingUrl: 'ws://127.0.0.1:${server.port}',
      deviceId: '123456789',
      sharedSecretHash: Uint8List(32),
      hostCertificate: '',
      screenStreamProvider: () => throw StateError('No capture expected'),
      screenWidth: 1,
      screenHeight: 1,
      onPosCommand: PosCommandCarrier(pos: pos).carry,
    );
    addTearDown(() async {
      await session.stop();
      session.dispose();
      await server.close(force: true);
    });
    await session.listen('token');

    final answer = await answers.stream.first.timeout(const Duration(seconds: 5));
    expect(answer['id'], 'server');
    expect(answer.containsKey('client_id'), false);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(reached.length, 1);
  });
}
