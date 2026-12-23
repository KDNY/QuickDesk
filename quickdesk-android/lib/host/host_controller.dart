/// host_controller.dart - 被控端总控
///
/// 串起：设备注册(provision) → 访问码同步 → 屏幕采集 → 申请 host signal_token
/// → 连接信令监听(HostSession) → 心跳保活；并把收到的输入事件转交注入层。
///
/// 状态机对上层 UI 暴露 HostStatus 流。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaStream;

import '../api/business.dart';
import '../api/host_api.dart';
import '../api/signaling_api.dart' show SignalingApiException;
import '../l10n/app_strings.dart';
import '../protocol/auth/spake2.dart' as spake2;
import '../protocol/host_session.dart';
import 'host_credential_store.dart';
import 'input_injector.dart';
import 'pos_command_carrier.dart';
import 'screen_capture.dart';
import 'skill_bridge.dart';
import 'station_info.dart';

enum HostStage {
  idle,
  provisioning,
  needAccessibility, // 无障碍未开启，等待用户授权
  requestingCapture, // 等待屏幕采集授权
  connecting, // 连接信令
  online, // 已上线待命/被控中
  error,
}

class HostStatus {
  final HostStage stage;
  final String? deviceId;
  final String? accessCode;
  final int peerCount;
  final List<ConnectedHostClient> clients;
  final String? message;

  HostStatus({
    required this.stage,
    this.deviceId,
    this.accessCode,
    this.peerCount = 0,
    this.clients = const [],
    this.message,
  });
}

class HostController {
  static const _identityChannel = MethodChannel('quickdesk/host_identity');
  static const _serviceChannel = MethodChannel('quickdesk/host_service');

  /// How long a viewer waits for the staff to open the app and allow screen sharing.
  static const consentTimeout = Duration(seconds: 90);

  final String signalingUrl;
  final String? apiKey;

  final HostCredentialStore? _providedStore;
  final HostApi? _providedApi;
  late final HostCredentialStore _store = _providedStore ??
      HostCredentialStore(signalingUrl: signalingUrl, apiKey: apiKey);
  final ScreenCapture _capture;
  final InputInjector _injector;
  late final HostApi _api =
      _providedApi ?? HostApi(signalingUrl, apiKey: apiKey);

  Future<void>? _starting;
  Future<void>? _stopping;
  int _generation = 0;
  bool _disposed = false;

  HostCredentials? _creds;
  HostSession? _session;
  final StationInfoStore _stationInfo;
  final _posCommands = PosCommandCarrier();
  Timer? _heartbeatTimer;
  DeviceFeatures _features = const DeviceFeatures();
  Timer? _featuresTimer;
  final List<StreamSubscription> _subs = [];
  Future<MediaStream>? _captureWork;

  final _statusCtrl = StreamController<HostStatus>.broadcast();
  Stream<HostStatus> get onStatus => _statusCtrl.stream;

  HostStage _stage = HostStage.idle;
  int _peerCount = 0;
  bool _updatingAccessCode = false;

  HostController({
    required this.signalingUrl,
    this.apiKey,
    HostCredentialStore? credentialStore,
    HostApi? api,
    ScreenCapture? capture,
    InputInjector? injector,
    StationInfoStore? stationInfo,
  })  : _stationInfo = stationInfo ?? StationInfoStore(),
        _providedStore = credentialStore,
        _providedApi = api,
        _capture = capture ?? ScreenCapture(),
        _injector = injector ?? InputInjector();

  String? get deviceId => _creds?.deviceId;
  String? get accessCode => _creds?.accessCode;

  Future<HostCredentials> loadCredentials() async {
    _creds = await _store.load();
    return _creds!;
  }

  /// 启动被控：完整流程。调用前应确保无障碍已开启（否则会停在 needAccessibility）。
  Future<void> start() async {
    if (_disposed ||
        _starting != null ||
        _stopping != null ||
        _session != null ||
        _updatingAccessCode) {
      return;
    }
    final generation = ++_generation;
    final work = _start(generation);
    _starting = work;
    try {
      await work;
    } finally {
      _starting = null;
    }
  }

  void _check(int generation) {
    if (_disposed || generation != _generation) throw const _HostCancelled();
  }

  Future<void> _start(int generation) async {
    try {
      _creds ??= await _store.load();
      _check(generation);

      // 0. 无障碍开关检查（输入注入前提）
      _emit(HostStage.requestingCapture, message: L10n.t('host.msgCheckA11y'));
      final a11y = await _injector.isAccessibilityEnabled();
      _check(generation);
      if (!a11y) {
        _emit(HostStage.needAccessibility, message: L10n.t('host.msgNeedA11y'));
        return;
      }

      // 1. 设备注册（幂等：已注册则复用本地凭据）
      if (!_creds!.isProvisioned) {
        _emit(HostStage.provisioning, message: L10n.t('host.msgProvisioning'));
        final result = await _api.provision(deviceUuid: _creds!.deviceUuid);
        // Persist the one-time secret even if stop was requested in flight.
        await _store.saveProvision(
          deviceId: result.deviceId,
          deviceSecret: result.deviceSecret,
        );
        _check(generation);
        _creds = await _store.load();
        _check(generation);
      }

      // 2. 访问码（无则生成并上报）
      var accessCode = _creds!.accessCode;
      if (accessCode == null || accessCode.isEmpty) {
        accessCode = HostCredentialStore.generateAccessCode();
        await _api.setAccessCode(
          deviceId: _creds!.deviceId!,
          deviceSecret: _creds!.deviceSecret!,
          accessCode: accessCode,
        );
        await _store.saveAccessCode(accessCode);
        _creds = await _store.load();
        _check(generation);
      }

      // 3. Screen size only: capture waits for the first viewer (_ensureCapture), so the host can come
      //    online unattended (after a reboot) without the staff's screen-sharing consent.
      // 旋转/分辨率变化 → 更新会话屏幕尺寸并向所有客户端重发 VideoLayout
      _capture.onSizeChanged = (w, h) => _session?.updateScreenSize(w, h);
      final (screenWidth, screenHeight) = await _capture.screenSize();
      _check(generation);

      // 4. ICE 配置 + host signal_token
      _emit(HostStage.connecting, message: L10n.t('host.msgConnecting'));
      final iceServers = await _api.getIceServers(
        deviceSecret: _creds!.deviceSecret!,
      );
      _check(generation);
      final signalToken = await _api.issueSignalToken(
        deviceId: _creds!.deviceId!,
        deviceSecret: _creds!.deviceSecret!,
      );

      _check(generation);

      _features = await _store.loadFeatures();
      await _refreshFeatures();
      _check(generation);

      // 5. Host 身份证书 + SPAKE2 共享密钥哈希。
      final hostCertificate = await _identityChannel.invokeMethod<String>(
        'getCertificate',
      );
      _check(generation);
      if (hostCertificate == null || hostCertificate.isEmpty) {
        throw StateError('Android host certificate is unavailable');
      }
      final deviceId = _creds!.deviceId!;
      final sharedSecretHash = spake2.getSharedSecretHash(
        deviceId,
        deviceId + accessCode,
      );

      // 6. 建立 HostSession
      final session = HostSession(
        signalingUrl: signalingUrl,
        deviceId: deviceId,
        sharedSecretHash: sharedSecretHash,
        hostCertificate: hostCertificate,
        screenStreamProvider: _ensureCapture,
        screenWidth: screenWidth,
        screenHeight: screenHeight,
        iceServers: iceServers,
        capabilities: '',
        onInput: (event) {
          if (_features.remoteControl) _injector.inject(event);
        },
        onSkillMessage: (clientId, data) => SkillBridge.instance
            .handle(clientId, data, allowed: _features.aiTools),
        onPosCommand: _posCommands.carry,
      );
      _session = session;

      _subs.add(
        session.onPeerCountChange.listen((n) {
          if (_disposed ||
              generation != _generation ||
              !identical(_session, session)) {
            return;
          }
          _peerCount = n;
          _capture.hasViewers = n > 0;
          _emit(HostStage.online);
        }),
      );
      _subs.add(
        session.onStateChange.listen((s) {
          if (_disposed ||
              generation != _generation ||
              !identical(_session, session)) {
            return;
          }
          if (s == HostSessionState.failed) {
            _emit(HostStage.error, message: L10n.t('host.msgSignalDropped'));
          }
        }),
      );

      await session.listen(signalToken);
      _check(generation);

      // 7. 心跳保活
      _startHeartbeat();
      _emit(HostStage.online, message: L10n.t('host.msgOnline'));
    } on _HostCancelled {
      // stop() waits for startup to settle, then releases capture/session.
      return;
    } on SignalingApiException catch (e) {
      if (generation != _generation || _disposed) {
        return;
      }
      _emit(
        HostStage.error,
        message: refusalText(e.code) ??
            (e.code == 'FORBIDDEN'
                ? L10n.t('host.msgApiKey')
                : L10n.t('host.msgServerError', {'code': e.code})),
      );
      await _cleanup(releaseCapture: false);
    } catch (e) {
      if (generation != _generation || _disposed) {
        return;
      }
      _emit(
        HostStage.error,
        message: L10n.t('host.msgStartFailed', {'e': 'HOST_START_FAILED'}),
      );
      await _cleanup(releaseCapture: false);
    }
  }

  /// The screen stream for a viewer. Screen sharing needs the staff's consent in a visible app screen, so
  /// the first viewer after a (re)start brings the app up (or posts a notification) and waits for it. The
  /// capture is kept for later viewers until hosting is stopped.
  Future<MediaStream> _ensureCapture() {
    final existing = _capture.stream;
    if (existing != null) return Future.value(existing);
    return _captureWork ??= _acquireCapture().whenComplete(
      () => _captureWork = null,
    );
  }

  Future<MediaStream> _acquireCapture() async {
    final generation = _generation;
    var broughtUp = false;
    if (!await _hasActivity()) {
      broughtUp = true;
      _emit(_stage, message: L10n.t('host.msgWaitingConsent'));
      await _serviceChannel.invokeMethod<bool>('requestForeground');
      final deadline = DateTime.now().add(consentTimeout);
      while (!await _hasActivity()) {
        _check(generation);
        if (DateTime.now().isAfter(deadline)) {
          throw TimeoutException('screen sharing was not allowed in time');
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
    try {
      await _serviceChannel.invokeMethod<bool>('consentDone');
      _check(generation);
      final result = await _capture.start();
      if (_disposed || generation != _generation) {
        await _capture.stop();
        throw const _HostCancelled();
      }
      _session?.updateScreenSize(result.width, result.height);
      _emit(_stage, message: L10n.t('host.msgOnline'));
      return result.stream;
    } finally {
      // Give the POS screen back to the staff, also when sharing was declined; capture keeps running.
      if (broughtUp) await _serviceChannel.invokeMethod<bool>('moveToBack');
    }
  }

  Future<bool> _hasActivity() async =>
      await _serviceChannel.invokeMethod<bool>('hasActivity') ?? false;

  /// Ends every remote session (the notification's Disconnect button); hosting stays on.
  Future<void> disconnectAll() async {
    final session = _session;
    if (session == null) return;
    for (final client in session.connectedClients) {
      await session.disconnectClient(
        client.clientId,
        connectedAt: client.connectedAt,
      );
    }
  }

  Future<void> disconnectClient(
    String clientId, {
    DateTime? connectedAt,
  }) async {
    await _session?.disconnectClient(clientId, connectedAt: connectedAt);
  }

  /// 用户手动重设访问码
  Future<void> regenerateAccessCode() async {
    if (_disposed || _starting != null || _stopping != null) return;
    final generation = _generation;
    if (_stage != HostStage.idle && _stage != HostStage.error) {
      throw StateError('Stop hosting before changing the access code');
    }
    if (_session != null) throw StateError('Host session is still active');
    if (_creds == null || !_creds!.isProvisioned) return;
    if (_updatingAccessCode) return;
    _updatingAccessCode = true;
    try {
      final code = HostCredentialStore.generateAccessCode();
      await _api.setAccessCode(
        deviceId: _creds!.deviceId!,
        deviceSecret: _creds!.deviceSecret!,
        accessCode: code,
      );
      await _store.saveAccessCode(code);
      _creds = await _store.load();
      if (!_disposed && generation == _generation) _emit(_stage);
    } finally {
      _updatingAccessCode = false;
    }
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => sendHeartbeat(),
    );
    _featuresTimer?.cancel();
    _featuresTimer = Timer.periodic(
      featuresRefresh,
      (_) => _refreshFeatures(),
    );
    // The server shows the device online only after a heartbeat: don't wait 30 s for the first.
    unawaited(sendHeartbeat());
  }

  /// Offline or an older server: the switches stay as they were.
  Future<void> _refreshFeatures() async {
    try {
      final features = await _api.features();
      _features = features;
      await _store.saveFeatures(features);
    } catch (_) {}
  }

  /// One heartbeat with the restaurant and station name. Also sent right after staff edit the names.
  Future<void> sendHeartbeat() async {
    final creds = _creds;
    if (_heartbeatTimer == null || creds == null || !creds.isProvisioned) {
      return;
    }
    try {
      final info = await _stationInfo.load();
      if (_heartbeatTimer == null) return; // hosting stopped meanwhile
      await _api.heartbeat(
        deviceId: creds.deviceId!,
        deviceSecret: creds.deviceSecret!,
        restaurantName: info.restaurant,
        stationName: info.station,
        pos: info.pos,
      );
    } on SignalingApiException catch (e) {
      // The key or the business was turned off: end the running sessions too.
      // HostRuntime keeps trying, so the device comes back by itself.
      final reason = refusalText(e.code);
      if (reason == null ||
          _heartbeatTimer == null ||
          _starting != null ||
          _stopping != null) {
        return;
      }
      _emit(HostStage.error, message: reason);
      await stop(releaseCapture: false);
    } catch (_) {
      // 单次心跳失败忽略；连接状态由信令 WS 反映
    }
  }

  /// Stops hosting. [releaseCapture] false keeps an allowed screen capture for a reconnect, so the staff
  /// isn't asked again when only the signaling connection dropped.
  Future<void> stop({bool releaseCapture = true}) {
    ++_generation;
    return _stopping ??= _stop(
      releaseCapture,
    ).whenComplete(() => _stopping = null);
  }

  Future<void> _stop(bool releaseCapture) async {
    await _starting;
    await _cleanup(releaseCapture: releaseCapture);
  }

  Future<void> _cleanup({bool releaseCapture = true}) async {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _featuresTimer?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _session?.stop();
    _session?.dispose();
    _session = null;
    if (releaseCapture) await _capture.stop();
    _peerCount = 0;
    if (_stage != HostStage.error) {
      _emit(HostStage.idle);
    }
  }

  Future<void> openAccessibilitySettings() =>
      _injector.openAccessibilitySettings();

  void _emit(HostStage stage, {String? message}) {
    _stage = stage;
    if (_disposed || _statusCtrl.isClosed) {
      return;
    }
    _statusCtrl.add(
      HostStatus(
        stage: stage,
        deviceId: _creds?.deviceId,
        accessCode: _creds?.accessCode,
        peerCount: _peerCount,
        clients: _session?.connectedClients ?? const [],
        message: message,
      ),
    );
  }

  void dispose() {
    _disposed = true;
    unawaited(stop().whenComplete(_statusCtrl.close));
  }
}

class _HostCancelled implements Exception {
  const _HostCancelled();
}
