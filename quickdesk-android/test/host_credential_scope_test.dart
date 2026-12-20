import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:quickdesk_android/account/account_service.dart';
import 'package:quickdesk_android/api/business.dart';
import 'package:quickdesk_android/host/host_credential_store.dart';

class MemorySecrets implements AccountTokenStore {
  final values = <String, String>{};
  bool fail = false;
  @override
  Future<String?> read(String key) async {
    if (fail) throw StateError('Keystore unavailable');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (fail) throw StateError('Keystore unavailable');
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'host identity/secret/code are kept per canonical server, whatever the API key',
    () async {
      final secrets = MemorySecrets();
      HostCredentialStore store(String url, [String? key]) =>
          HostCredentialStore(signalingUrl: url, apiKey: key, secure: secrets);
      final a = store('wss://a.example/');
      final uuid = (await a.load()).deviceUuid;
      await a.saveProvision(deviceId: '123', deviceSecret: 'secret-A');
      await a.saveAccessCode('654321');
      final restored = await store('https://a.example').load();
      expect(restored.deviceUuid, uuid);
      expect(restored.deviceSecret, 'secret-A');
      expect(restored.accessCode, '654321');
      final newKey = await store('wss://a.example', 'other-key').load();
      expect(newKey.deviceUuid, uuid);
      expect(newKey.deviceSecret, 'secret-A');
      expect(newKey.accessCode, '654321');
      final other = await store('wss://b.example').load();
      expect(other.deviceUuid, isNot(uuid));
      expect(other.isProvisioned, isFalse);
      expect(other.deviceSecret, isNull);
      expect(other.accessCode, isNull);
    },
  );
  group('a device kept per API key', () {
    // host_v2_<sha256 of "https://a.example\nkey">
    const old =
        'host_v2_1f8bfced4920159f45703fd438612e168129800d87751f89bbc431cf1838a611';
    late MemorySecrets secrets;
    HostCredentialStore store([String key = 'key']) => HostCredentialStore(
          signalingUrl: 'wss://a.example/',
          apiKey: key,
          secure: secrets,
        );
    setUp(() {
      SharedPreferences.setMockInitialValues({
        '${old}_uuid': 'old-uuid',
        '${old}_id': '123',
      });
      secrets = MemorySecrets()
        ..values['${old}_secret'] = 'old-secret'
        ..values['${old}_access_code'] = '654321';
    });

    test('stays the same device after the update, then with a new key', () async {
      for (final key in ['key', 'new-key']) {
        final credentials = await store(key).load();
        expect(credentials.deviceUuid, 'old-uuid');
        expect(credentials.deviceId, '123');
        expect(credentials.deviceSecret, 'old-secret');
        expect(credentials.accessCode, '654321');
      }
    });

    test('is not given up when secure storage fails', () async {
      secrets.fail = true;
      await expectLater(store().load(), throwsA(isA<AccountException>()));
      secrets.fail = false;
      expect((await store().load()).deviceUuid, 'old-uuid');
    });
  });
  test('the switches are kept for a start without a network', () async {
    final store = HostCredentialStore(
      signalingUrl: 'https://a.example',
      secure: MemorySecrets(),
    );
    expect((await store.loadFeatures()).aiTools, isTrue);
    await store.saveFeatures(const DeviceFeatures(aiTools: false));
    expect((await store.loadFeatures()).aiTools, isFalse);
    expect((await store.loadFeatures()).clipboard, isTrue);
  });
  test('a code saved in plain preferences moves to secure storage', () async {
    final secrets = MemorySecrets();
    final store = HostCredentialStore(
      signalingUrl: 'https://a.example',
      secure: secrets,
    );
    final key = '${store.scope}_access_code';
    SharedPreferences.setMockInitialValues({key: '654321'});
    expect((await store.load()).accessCode, '654321');
    expect(secrets.values[key], '654321');
    expect((await SharedPreferences.getInstance()).containsKey(key), isFalse);
    expect((await store.load()).accessCode, '654321');
  });
  test('legacy unscoped identity and secret are never adopted', () async {
    SharedPreferences.setMockInitialValues({
      'host_device_uuid': 'legacy-uuid',
      'host_device_id': 'legacy-id',
      'host_access_code': 'legacy-code',
    });
    final secrets = MemorySecrets()
      ..values['host_device_secret'] = 'legacy-secret';
    final credentials = await HostCredentialStore(
      signalingUrl: 'https://a.example',
      secure: secrets,
    ).load();
    expect(credentials.deviceUuid, isNot('legacy-uuid'));
    expect(credentials.deviceId, isNull);
    expect(credentials.deviceSecret, isNull);
    expect(credentials.accessCode, isNull);
    expect(secrets.values, {'host_device_secret': 'legacy-secret'});
  });
  test(
    'secure storage read failure fails closed rather than reprovisioning',
    () async {
      final secrets = MemorySecrets()..fail = true;
      final store = HostCredentialStore(
        signalingUrl: 'https://a.example',
        secure: secrets,
      );
      await expectLater(store.load(), throwsA(isA<AccountException>()));
    },
  );
  test('failed secret write never publishes device ID', () async {
    final secrets = MemorySecrets()..fail = true;
    final store = HostCredentialStore(
      signalingUrl: 'https://a.example',
      secure: secrets,
    );
    await expectLater(
      store.saveProvision(deviceId: '123', deviceSecret: 'secret'),
      throwsStateError,
    );
    secrets.fail = false;
    expect((await store.load()).deviceId, isNull);
  });
}
