import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/core/app_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('a fresh install uses our server, with no key built in', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await AppSettings.load();
    expect(settings.signalingUrl, 'wss://desk.dialpos.com');
    expect(settings.apiKeyOrNull, isNull);
  });

  test('a saved public QuickDesk server moves to ours, any other server is kept', () async {
    for (final (saved, loaded) in [
      ('ws://qdsignaling.quickcoder.cc:8060', kDefaultSignalingUrl),
      ('wss://qdsignaling.quickcoder.cc', kDefaultSignalingUrl),
      ('wss://support.example.com', 'wss://support.example.com'),
      (kDefaultSignalingUrl, kDefaultSignalingUrl),
    ]) {
      SharedPreferences.setMockInitialValues({'signaling_url': saved, 'api_key': 'k1'});
      final settings = await AppSettings.load();
      expect(settings.signalingUrl, loaded);
      expect(settings.apiKey, 'k1');
    }
  });

  test('cleanApiKey strips NULs, spaces and line breaks', () {
    expect(AppSettings.cleanApiKey(' abc123\u0000\u0000\r\n'), 'abc123');
    expect(AppSettings.cleanApiKey('abc 123'), 'abc123');
    expect(AppSettings.cleanApiKey(''), '');
  });

  test('a key saved with NUL padding loads clean, and a new save stores it clean', () async {
    SharedPreferences.setMockInitialValues({'api_key': 'k1\u0000\u0000'});
    expect((await AppSettings.load()).apiKey, 'k1');
    await AppSettings.save(signalingUrl: 'wss://x', apiKey: 'k2\u0000\t');
    expect((await SharedPreferences.getInstance()).getString('api_key'), 'k2');
  });

  test('a fresh install uses the DialPOS server; a chosen one is kept', () async {
    SharedPreferences.setMockInitialValues({});
    expect((await AppSettings.load()).signalingUrl, 'wss://desk.dialpos.com');
    SharedPreferences.setMockInitialValues({'signaling_url': 'wss://own.example'});
    expect((await AppSettings.load()).signalingUrl, 'wss://own.example');
  });
}
