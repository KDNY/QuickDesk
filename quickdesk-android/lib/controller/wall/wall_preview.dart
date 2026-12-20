/// A live, view-only picture of one device for the Screen Wall. Nothing in here
/// sends mouse, keyboard or text: control needs the remote page.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../account/account_scope.dart';
import '../../account/connection_log.dart';
import '../../api/signaling_api.dart';
import '../../core/app_settings.dart';
import '../../protocol/client_session.dart';
import '../remote/quality_sheet.dart';
import '../remote/remote_launcher.dart';

/// What the wall needs from a preview; tests use their own.
abstract class WallPreview extends ChangeNotifier {
  WallPreviewState get state;

  /// Why [state] is [WallPreviewState.failed]; see [connectFailureText].
  String get failure;

  /// Null until there is a session.
  RTCVideoRenderer? get renderer;

  Future<void> start(String accessCode);
}

enum WallPreviewState { verifying, connecting, waiting, live, failed }

class LiveWallPreview extends WallPreview {
  LiveWallPreview(this.deviceId);
  final String deviceId;

  /// Enough to see what a device is doing; leaves its upload free for work.
  static const _framesPerSecond = 5;
  static const _timeout = Duration(seconds: 45);

  final _renderer = RTCVideoRenderer();
  final List<StreamSubscription<Object?>> _subs = [];
  ClientSession? _session;
  ConnectionLogAttempt? _log;
  Timer? _timer;
  bool _disposed = false;

  @override
  WallPreviewState state = WallPreviewState.verifying;
  @override
  String failure = '';
  @override
  RTCVideoRenderer? get renderer =>
      _session != null && !_disposed ? _renderer : null;

  void _set(WallPreviewState next, [String reason = '']) {
    if (_disposed || state == WallPreviewState.failed) return;
    state = next;
    failure = reason;
    if (next == WallPreviewState.failed) {
      unawaited(_log?.finish(failureCode: reason));
      _close();
    }
    notifyListeners();
  }

  @override
  Future<void> start(String accessCode) async {
    _timer = Timer(_timeout, () {
      if (state != WallPreviewState.live) {
        _set(WallPreviewState.failed, 'TIMEOUT');
      }
    });
    try {
      final settings = await AppSettings.load();
      if (_disposed) return;
      _log = ConnectionLogAttempt.capture(
        account: AccountScope.current,
        signalingUrl: settings.signalingUrl,
        apiKey: settings.apiKeyOrNull,
        deviceId: deviceId,
      );
      await _renderer.initialize();
      final api = SignalingApi(
        settings.signalingUrl,
        apiKey: settings.apiKeyOrNull,
      );
      final access = await api.verifyAccessCode(deviceId, accessCode);
      if (!access.features.devicesView) {
        _set(WallPreviewState.failed, 'FEATURE_OFF');
        return;
      }
      final ice = await api.getIceServers();
      if (_disposed || state == WallPreviewState.failed) return;
      _set(WallPreviewState.connecting);
      _renderer.onFirstFrameRendered = () => _set(WallPreviewState.live);
      final session = _session = ClientSession(
        signalingUrl: settings.signalingUrl,
        iceServers: ice,
      );
      var capabilities = '';
      void slowDown() {
        // Android hosts have no frame rate control.
        if (session.dcHandler.controlReady &&
            canRequestDesktopQuality(capabilities)) {
          session.dcHandler.sendTargetFramerate(_framesPerSecond);
        }
      }

      _subs.addAll([
        session.onStateChange.listen((s) => _onState(session, s)),
        session.onRemoteStreamsChanged.listen((_) => _show(session)),
        session.dcHandler.onControlReady.listen((_) {
          session.dcHandler.sendCapabilities('');
          session.setAudioMuted(true);
          slowDown();
        }),
        session.dcHandler.onCapabilities.listen((value) {
          capabilities = value;
          slowDown();
        }),
      ]);
      session.setAudioMuted(true);
      await session.connect(deviceId, accessCode, access.token);
    } catch (error) {
      _set(WallPreviewState.failed, connectFailureCode(error));
    }
  }

  void _onState(ClientSession session, SessionState s) {
    switch (s) {
      case SessionState.connected:
        _log?.connected();
        if (state == WallPreviewState.connecting) {
          _set(WallPreviewState.waiting);
        }
      case SessionState.failed:
        _set(
          WallPreviewState.failed,
          session.failureReason ?? 'SESSION_FAILED',
        );
      case SessionState.closed:
        _set(
          WallPreviewState.failed,
          session.terminateReason == 'decline' ? 'DECLINED' : 'CONNECTION_LOST',
        );
      default:
    }
  }

  Future<void> _show(ClientSession session) async {
    final streams = session.remoteStreams.values.where(
      (stream) => stream.getVideoTracks().isNotEmpty,
    );
    if (_disposed || streams.isEmpty) return;
    try {
      await _renderer.setSrcObject(
        stream: streams.first,
        trackId: streams.first.getVideoTracks().first.id,
      );
      if (!_disposed) notifyListeners();
    } catch (_) {
      // The session ended meanwhile; its state says so.
    }
  }

  void _close() {
    _timer?.cancel();
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
    final session = _session;
    _session = null;
    if (session != null) {
      unawaited(
        session
            .disconnect()
            .catchError((Object _) {})
            .whenComplete(session.dispose),
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_log?.finish());
    _close();
    _renderer.dispose();
    super.dispose();
  }
}
