import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/protocol/auth/spake2_authenticator.dart';
import 'package:quickdesk_android/protocol/host_session.dart';
import 'package:quickdesk_android/protocol/signaling/jingle.dart';
import 'package:xml/xml.dart';

/// Chromium's IqSender ignores a reply whose `from` is not the JID it sent the
/// request to. The host must therefore acknowledge session-initiate from its
/// own JID, or the desktop client ends the session when the request times out.
void main() {
  test('session-initiate is acknowledged from the host JID', () async {
    const deviceId = '123456789';
    const hostJid = '$deviceId@quickdesk.local/chromoting_ftl_quickdesk_host';
    const clientId = 'cli_test';

    final client = JingleBuilder()
      ..localJid = 'user@quickdesk.local/chromoting_ftl_desktop_1'
      ..remoteJid = hostJid;
    final initiate = client.buildSessionInitiate(
      null,
      AuthMessage(supportedMethods: 'spake2_curve25519'),
    );
    final initiateId =
        XmlDocument.parse(initiate).rootElement.getAttribute('id');

    final hostFrames = StreamController<Map<String, dynamic>>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final ws = await WebSocketTransformer.upgrade(request);
      ws.listen((data) {
        final frame = jsonDecode(data as String) as Map<String, dynamic>;
        if (frame['type'] == 'auth') {
          ws.add(jsonEncode({'type': 'auth_ok', 'session_id': 'sig_test'}));
          ws.add(jsonEncode({'client_id': clientId, 'payload': initiate}));
          return;
        }
        hostFrames.add(frame);
      });
    });

    final session = HostSession(
      signalingUrl: 'ws://127.0.0.1:${server.port}',
      deviceId: deviceId,
      sharedSecretHash: Uint8List(32),
      hostCertificate: '',
      screenStreamProvider: () => throw StateError('No capture expected'),
      screenWidth: 1,
      screenHeight: 1,
    );
    addTearDown(() async {
      await session.stop();
      session.dispose();
      await server.close(force: true);
    });

    await session.listen('token');

    final ack = await hostFrames.stream
        .map((frame) => frame['payload'] as String)
        .map((payload) => XmlDocument.parse(payload).rootElement)
        .firstWhere((iq) => iq.getAttribute('type') == 'result')
        .timeout(const Duration(seconds: 5));

    expect(ack.getAttribute('id'), initiateId);
    expect(ack.getAttribute('from'), hostJid);
    expect(ack.getAttribute('to'), client.localJid);
  });
}
