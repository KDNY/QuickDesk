/// host_credential_store.dart - 被控端设备凭据本地持久化
///
/// device_secret 仅在 provision 时返回一次，必须落盘复用；device_id 展示给
/// 主控方输入；access_code 由用户设置并同步到服务器。
///
/// 敏感度分级：
///   - device_secret / access_code：高敏感 → flutter_secure_storage（Keystore 加密）
///   - device_uuid / device_id：低敏感 → shared_preferences
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../account/account_service.dart';
import '../api/business.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';

import '../core/rand_id.dart';

class HostCredentials {
  final String deviceUuid;
  final String? deviceId;
  final String? deviceSecret;
  final String? accessCode;

  HostCredentials({
    required this.deviceUuid,
    this.deviceId,
    this.deviceSecret,
    this.accessCode,
  });

  bool get isProvisioned =>
      deviceId != null &&
      deviceId!.isNotEmpty &&
      deviceSecret != null &&
      deviceSecret!.isNotEmpty;
}

class HostCredentialStore {
  final AccountTokenStore secure;
  final String scope;

  /// Where versions before business keys kept this device.
  final String _oldScope;
  static final changes = ValueNotifier<int>(0);

  HostCredentialStore({
    required String signalingUrl,
    String? apiKey,
    AccountTokenStore? secure,
  }) : secure = secure ?? const SecureAccountTokenStore(),
       scope = scopeFor(signalingUrl),
       _oldScope = _scope('host_v2', '${_base(signalingUrl)}\n${apiKey ?? ''}');

  /// No migration: legacy host credentials have no trustworthy server origin.
  /// A fresh UUID prevents provisioning the old device on another server.
  /// The API key is not part of it: with a new key the device stays the same.
  static String scopeFor(String url) => _scope('host_v3', _base(url));

  static String _scope(String prefix, String of) =>
      '${prefix}_${sha256.convert(utf8.encode(of))}';

  static String _base(String url) {
    final uri = Uri.parse(url.trim());
    return uri
        .replace(
          scheme: uri.scheme == 'wss'
              ? 'https'
              : uri.scheme == 'ws'
              ? 'http'
              : uri.scheme,
        )
        .toString()
        .replaceFirst(RegExp(r'/+$'), '');
  }

  String get _kUuid => '${scope}_uuid';
  String get _kDeviceId => '${scope}_id';
  String get _kDeviceSecret => '${scope}_secret';
  String get _kAccessCode => '${scope}_access_code';
  String get _kFeatures => '${scope}_features';

  Future<HostCredentials> load() async {
    final prefs = await SharedPreferences.getInstance();
    await _adoptOldScope(prefs);
    var uuid = prefs.getString(_kUuid);
    if (uuid == null || uuid.isEmpty) {
      uuid = generateUuidV4();
      await prefs.setString(_kUuid, uuid);
    }

    // Fail closed: a Keystore error must not silently reprovision an existing host.
    String? secret;
    String? accessCode;
    try {
      secret = await secure.read(_kDeviceSecret);
      accessCode = await secure.read(_kAccessCode);
    } catch (_) {
      throw const AccountException(
        0,
        'SECURE_STORAGE',
        'Unable to read host credentials securely.',
      );
    }
    // Older versions kept the code in plain preferences.
    final plain = prefs.getString(_kAccessCode);
    if (plain != null) {
      accessCode ??= plain;
      try {
        await secure.write(_kAccessCode, accessCode);
        await prefs.remove(_kAccessCode);
      } catch (_) {
        // An unattended device must stay reachable: move it on the next start.
      }
    }

    return HostCredentials(
      deviceUuid: uuid,
      deviceId: prefs.getString(_kDeviceId),
      deviceSecret: secret,
      accessCode: accessCode,
    );
  }

  /// Copies a device that was kept per API key. The UUID comes last, so a copy
  /// that was cut off starts over; the old entries stay for a downgrade.
  Future<void> _adoptOldScope(SharedPreferences prefs) async {
    final uuid = prefs.getString('${_oldScope}_uuid');
    if (prefs.containsKey(_kUuid) || uuid == null) return;
    try {
      for (final name in const ['_secret', '_access_code']) {
        final value = await secure.read('$_oldScope$name');
        if (value != null) await secure.write('$scope$name', value);
      }
    } catch (_) {
      throw const AccountException(
        0,
        'SECURE_STORAGE',
        'Unable to read host credentials securely.',
      );
    }
    for (final name in const ['_id', '_access_code', '_uuid']) {
      final value = prefs.getString('$_oldScope$name');
      if (value != null) await prefs.setString('$scope$name', value);
    }
  }

  /// The switches last received, for a start without a network.
  Future<DeviceFeatures> loadFeatures() async {
    final saved = (await SharedPreferences.getInstance()).getString(_kFeatures);
    return DeviceFeatures.fromJson(saved == null ? null : jsonDecode(saved));
  }

  Future<void> saveFeatures(DeviceFeatures features) async =>
      (await SharedPreferences.getInstance()).setString(
        _kFeatures,
        jsonEncode(features.toJson()),
      );

  Future<void> saveProvision({
    required String deviceId,
    required String deviceSecret,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await secure.write(_kDeviceSecret, deviceSecret);
    await prefs.setString(_kDeviceId, deviceId);
    changes.value++;
  }

  Future<void> saveAccessCode(String accessCode) async {
    await secure.write(_kAccessCode, accessCode);
    changes.value++;
  }

  /// 生成一个随机 6 位数字访问码
  static String generateAccessCode() => randomDigits(6);
}
