/// Starts a remote session: the access code is checked by the server first, and
/// again end to end by the device, whoever is signed in.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../account/account_scope.dart';
import '../../account/connection_log.dart';
import '../../api/business.dart';
import '../../api/signaling_api.dart';
import '../../core/app_settings.dart';
import '../../l10n/app_strings.dart';
import 'remote_page.dart';

/// Opens a session and returns when it is over. [authorized] is checked during
/// the session, each time [authority] changes: when it turns false (signed out,
/// device removed from the account) the session ends.
typedef RemoteOpener = Future<void> Function(
  BuildContext context, {
  required String deviceId,
  required String accessCode,
  required String title,
  Listenable? authority,
  bool Function()? authorized,
});

Future<void> openRemoteSession(
  BuildContext context, {
  required String deviceId,
  required String accessCode,
  required String title,
  Listenable? authority,
  bool Function()? authorized,
}) async {
  final settings = await AppSettings.load();
  ConnectionLogAttempt? newLog() => ConnectionLogAttempt.capture(
        account: AccountScope.current,
        signalingUrl: settings.signalingUrl,
        apiKey: settings.apiKeyOrNull,
        deviceId: deviceId,
      );
  final attempt = newLog();
  try {
    final api = SignalingApi(
      settings.signalingUrl,
      apiKey: settings.apiKeyOrNull,
    );
    final access = await api.verifyAccessCode(deviceId, accessCode);
    final ice = await api.getIceServers();
    if (!context.mounted || authorized?.call() == false) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RemotePage(
          signalingUrl: settings.signalingUrl,
          apiKey: settings.apiKeyOrNull,
          deviceId: deviceId,
          title: title,
          accessCode: accessCode,
          signalToken: access.token,
          features: access.features,
          iceServers: ice,
          connectionLog: attempt,
          newConnectionLog: newLog,
          authority: authority,
          authorized: authorized,
        ),
      ),
    );
  } catch (error) {
    await attempt?.finish(failureCode: connectFailureCode(error));
    rethrow;
  } finally {
    await attempt?.finish();
  }
}

/// A code that is safe to show and to log: never a raw error or an address.
String connectFailureCode(Object error) => switch (error) {
      SignalingApiException(:final code, :final statusCode) =>
        statusCode == 429 ? 'TOO_MANY_ATTEMPTS' : code,
      TimeoutException() => 'TIMEOUT',
      _ => 'NETWORK_ERROR',
    };

String connectFailureText(String code) => switch (code) {
      'DEVICE_NOT_FOUND' => L10n.t('connect.errDeviceNotFound'),
      'HOST_OFFLINE' => L10n.t('connect.errHostOffline'),
      'INVALID_CODE' => L10n.t('connect.errInvalidCode'),
      'TOO_MANY_ATTEMPTS' => L10n.t('connect.errTooManyAttempts'),
      'NETWORK_ERROR' || 'TIMEOUT' => L10n.t('connect.errNetwork'),
      'CANCELLED' => L10n.t('connect.cancelled'),
      'CONNECTION_LOST' => L10n.t('connect.errLost'),
      'DECLINED' => L10n.t('connect.errDeclined'),
      'AUTH_REJECTED' => L10n.t('connect.errInvalidCode'),
      'SESSION_FAILED' => L10n.t('connect.errSession'),
      _ => refusalText(code) ?? L10n.t('connect.errGeneric', {'code': code}),
    };
