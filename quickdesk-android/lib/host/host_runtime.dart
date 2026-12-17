/// host_runtime.dart - the one host of this app, independent of any screen.
///
/// The host must keep running with no Activity (started by HostService after a reboot or an update), so it
/// can't live in HostPage's State. HostRuntime owns the HostController for the current server settings,
/// starts it by itself when hosting was switched on, and reconnects after a dropped connection. HostPage
/// only shows its status and calls start/stop.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/app_settings.dart';
import '../l10n/app_strings.dart';
import 'host_controller.dart';
import 'host_credential_store.dart';

class HostRuntime {
  HostRuntime._();
  static final instance = HostRuntime._();

  static const _service = MethodChannel('quickdesk/host_service');

  /// The controller for the current server settings (null while it is being replaced).
  final controller = ValueNotifier<HostController?>(null);
  final status = ValueNotifier<HostStatus>(HostStatus(stage: HostStage.idle));

  /// True while a configuration change or start/stop is in progress.
  final busy = ValueNotifier<bool>(true);

  bool _wantOnline = false;
  String? _scope;
  Future<void> _work = Future<void>.value();
  StreamSubscription<HostStatus>? _sub;
  Timer? _retry;
  int _attempt = 0;
  bool _initialized = false;

  bool get wantOnline => _wantOnline;

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    _service.setMethodCallHandler((call) async {
      if (call.method == 'disconnectAll') {
        await controller.value?.disconnectAll();
      }
      return null;
    });
    try {
      _wantOnline = await _service.invokeMethod<bool>('getAutostart') ?? false;
    } catch (_) {}
    AppSettings.changes.addListener(_configure);
    await _configure();
  }

  /// Switch hosting on: also after reboots and updates, until [stop].
  Future<void> start() => _serial(() async {
        _wantOnline = true;
        _attempt = 0;
        try {
          await _service.invokeMethod('setAutostart', {'enabled': true});
          await _service.invokeMethod('requestBatteryExemption');
        } catch (_) {}
        await controller.value?.start();
      });

  /// Switch hosting off (and the start after reboot).
  Future<void> stop() => _serial(() async {
        _wantOnline = false;
        _retry?.cancel();
        try {
          await _service.invokeMethod('setAutostart', {'enabled': false});
        } catch (_) {}
        await controller.value?.stop();
      });

  Future<void> _serial(Future<void> Function() work) {
    busy.value = true;
    final next = _work.catchError((Object _) {}).then((_) => work());
    _work = next.whenComplete(() => busy.value = false);
    return _work;
  }

  /// (Re)creates the controller when the server address or API key changes.
  Future<void> _configure() => _serial(() async {
        try {
          final settings = await AppSettings.load();
          final scope = HostCredentialStore.scopeFor(
            settings.signalingUrl,
            settings.apiKeyOrNull,
          );
          if (scope == _scope && controller.value != null) return;
          _retry?.cancel();
          final old = controller.value;
          controller.value = null;
          await _sub?.cancel();
          await old?.stop();
          old?.dispose();

          final next = HostController(
            signalingUrl: settings.signalingUrl,
            apiKey: settings.apiKeyOrNull,
          );
          _scope = scope;
          _sub = next.onStatus.listen((s) => _onStatus(next, s));
          final creds = await next.loadCredentials();
          status.value = HostStatus(
            stage: HostStage.idle,
            deviceId: creds.deviceId,
            accessCode: creds.accessCode,
          );
          controller.value = next;
          if (_wantOnline) unawaited(next.start());
        } catch (_) {
          status.value = HostStatus(
            stage: HostStage.error,
            message: L10n.t('account.storageFailed'),
          );
        }
      });

  void _onStatus(HostController source, HostStatus s) {
    if (!identical(controller.value, source)) return;
    status.value = s;
    if (s.stage == HostStage.online) {
      _attempt = 0;
    } else if (s.stage == HostStage.error && _wantOnline) {
      _scheduleRetry(source);
    }
  }

  /// Reconnect with backoff (1 s → 15 s), keeping an allowed screen capture. The cap is short so a POS
  /// is reachable again soon after its Wi-Fi returns.
  void _scheduleRetry(HostController source) {
    if (_retry?.isActive ?? false) return;
    final seconds = math.min(15, 1 << math.min(_attempt, 4));
    _attempt++;
    _retry = Timer(Duration(seconds: seconds), () async {
      if (!_wantOnline || !identical(controller.value, source)) return;
      await source.stop(releaseCapture: false);
      if (_wantOnline && identical(controller.value, source)) {
        await source.start();
      }
    });
  }

  /// Unattended-mode helpers for the host screen.
  Future<bool> canDrawOverlays() async =>
      await _service.invokeMethod<bool>('canDrawOverlays') ?? false;

  Future<bool> isSharePromptSkipped() async =>
      await _service.invokeMethod<bool>('isSharePromptSkipped') ?? false;
  Future<void> openOverlaySettings() =>
      _service.invokeMethod('openOverlaySettings');
  Future<bool> isBatteryExempt() async =>
      await _service.invokeMethod<bool>('isBatteryExempt') ?? false;
  Future<void> requestBatteryExemption() =>
      _service.invokeMethod('requestBatteryExemption');
}
