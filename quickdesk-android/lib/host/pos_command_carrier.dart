/// pos_command_carrier.dart - carries a signed command from the support server to the DialPOS app on this device.
///
/// The app doesn't open, check or change a command: only the POS can (it holds the server's public key). See
/// docs/pos-commands.md.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../protocol/signaling/websocket_transport.dart';

class PosCommandCarrier {
  /// The POS did not get the command, so it did not run.
  static const notDelivered = 'NOT_DELIVERED';

  /// No usable answer came: it may have run, or still be running. The server asks with a `status` request.
  static const noAnswer = 'NO_ANSWER';

  /// The POS answered with more than [maxAnswer] bytes.
  static const answerTooBig = 'ANSWER_TOO_BIG';

  /// Small enough not to hold up the connection's own keep-alive on a slow network.
  static const maxAnswer = 256 * 1024;

  final Uri pos;
  final Duration answerTimeout;

  PosCommandCarrier({
    Uri? pos,
    this.answerTimeout = const Duration(seconds: 30),
  }) : pos = pos ?? Uri.parse('http://127.0.0.1:8770/support/commands');

  /// The frame to send back, or null when the server's frame is not a command.
  Future<Map<String, dynamic>?> carry(Map<String, dynamic> frame) async {
    final id = frame['id'];
    final body = frame['body'];
    if (frame['type'] != posCommandType || id is! String || id.isEmpty || body is! String) return null;
    return {'type': posCommandResultType, 'id': id, ...await _ask(body)};
  }

  Future<Map<String, String>> _ask(String body) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 3)
      ..findProxy = (_) => 'DIRECT';
    try {
      final HttpClientRequest request;
      try {
        request = await client.postUrl(pos);
      } catch (_) {
        return {'error': notDelivered}; // DialPOS isn't running
      }
      return await _exchange(request, body).timeout(answerTimeout);
    } catch (_) {
      return {'error': noAnswer};
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, String>> _exchange(HttpClientRequest request, String body) async {
    request
      ..followRedirects = false
      ..headers.contentType = ContentType.json
      ..add(utf8.encode(body));
    final response = await request.close();
    switch (response.statusCode) {
      case HttpStatus.ok:
        break;
      case HttpStatus.notFound || HttpStatus.requestEntityTooLarge: // an older DialPOS, or a command that is too long
        return {'error': notDelivered};
      default:
        return {'error': noAnswer};
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      bytes.add(chunk);
      if (bytes.length > maxAnswer) return {'error': answerTooBig};
    }
    return {'body': utf8.decode(bytes.takeBytes())};
  }
}
