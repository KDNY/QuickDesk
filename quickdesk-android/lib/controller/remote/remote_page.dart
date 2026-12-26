/// remote_page.dart - 远程桌面页
///
/// 视频渲染（RTCVideoRenderer）+ 触控板输入 + 虚拟键盘；
/// 工具条 / 统计面板 / 文件传输弹层见同目录组件。
library;

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../api/business.dart';
import '../../api/signaling_api.dart';
import '../../account/connection_log.dart';
import '../../core/geometry.dart';
import '../../l10n/app_strings.dart';
import '../../protocol/client_session.dart';
import '../../protocol/file_transfer.dart';
import '../../protocol/proto/protobuf_messages.dart';
import '../clipboard_sync.dart';
import '../connection_store.dart';
import '../keycode_mapper.dart';
import '../touch_input.dart';
import '../touch_pointer_router.dart';
import '../remote_text_input.dart';
import '../video_stats.dart';
import 'cursor_painter.dart';
import 'remote_toolbar.dart';
import 'remote_keyboard.dart';
import 'quality_sheet.dart';
import 'remote_launcher.dart';
import 'session_bar.dart';
import 'session_policy.dart';
import 'stats_panel.dart';
import 'transfer_sheet.dart';

class RemotePage extends StatefulWidget {
  final String signalingUrl;
  final String? apiKey;
  final String deviceId;

  /// Restaurant and station, or the Device ID.
  final String title;
  final String accessCode;
  final String signalToken;
  final List<IceServerEntry> iceServers;
  final DeviceFeatures features;
  final ConnectionLogAttempt? connectionLog;

  /// A new log entry for a retry by hand: the first one is written by then.
  final ConnectionLogAttempt? Function()? newConnectionLog;

  /// See [RemoteOpener].
  final Listenable? authority;
  final bool Function()? authorized;

  const RemotePage({
    super.key,
    required this.signalingUrl,
    this.apiKey,
    required this.deviceId,
    String? title,
    required this.accessCode,
    required this.signalToken,
    required this.iceServers,
    this.features = const DeviceFeatures(),
    this.connectionLog,
    this.newConnectionLog,
    this.authority,
    this.authorized,
  }) : title = title ?? deviceId;

  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> with WidgetsBindingObserver {
  late ClientSession _session;
  late final TouchInputController _touch;
  late final TouchPointerRouter _pointerRouter;
  final _renderer = RTCVideoRenderer();

  SessionState _state = SessionState.idle;
  late ConnectionLogAttempt? _log = widget.connectionLog;

  /// Set when the session is over for good; the page then offers a retry.
  String? _failure;
  bool _reconnecting = false;
  bool _leaving = false;
  bool _everConnected = false;
  int _attempt = 0;
  DateTime? _connectedAt;
  Timer? _retryTimer;
  Timer? _graceTimer;
  late DeviceFeatures _features = widget.features;
  late final Timer _featuresTimer;

  DateTime _lastActivity = DateTime.now();
  late final Timer _idleTimer;
  bool _idleWarning = false;

  bool _fullScreen = false;
  LinkQuality _quality = LinkQuality.unknown;
  int _lost = 0;
  bool _rendererReady = false;
  final _textInputCtrl = TextEditingController();
  late final RemoteTextInputRelay _textRelay;
  final _textFocus = FocusNode();
  bool _keyboardVisible = false;
  bool _imeWasVisible = false;

  /// Listeners of the current [_session].
  final List<StreamSubscription> _subs = [];

  // 多显示器
  List<VideoTrackLayout> _displays = [];
  int _activeDisplayIndex = 0;
  String? _selectedStreamId;

  // 剪贴板同步
  ClipboardSync? _clipboard;
  final ConnectionStore _history = ConnectionStore();
  bool _historyRecorded = false;

  // 性能统计
  late final VideoStatsCollector _stats;
  VideoStatsData? _statsData;
  bool _statsVisible = false;

  // 文件传输
  FileTransferManager? _fileTransfer;
  String _hostCaps = '';

  bool _firstFrame = false;
  bool _audioMuted = false;

  /// true = 横屏锁定；false = 竖屏锁定。进入远程页默认横屏（桌面被控更合适）。
  bool _landscape = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _session = _newSession(widget.iceServers);
    _stats = VideoStatsCollector(
      fetch: () => _session.getStats(),
      onUpdate: _onStats,
    );
    _idleTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _checkIdle(),
    );
    _featuresTimer = Timer.periodic(
      featuresRefresh,
      (_) => _refreshFeatures(),
    );
    widget.authority?.addListener(_checkAuthorized);
    _textRelay = RemoteTextInputRelay(_textInputCtrl, (text) {
      _onActivity();
      if (_state == SessionState.connected) {
        _session.dcHandler.sendTextEvent(text);
      }
    }, () => _sendControlKey(0x2a));
    _touch = TouchInputController(_session.dcHandler);
    SharedPreferences.getInstance().then((prefs) {
      if (mounted) {
        setState(() => _touch.directTouch = prefs.getBool(_kDirectTouch) ?? false);
      }
    });
    _pointerRouter = TouchPointerRouter(_touch);
    _touch.onCursorMoved = () {
      if (mounted) setState(() {});
    };
    _touch.onTransformChanged = () {
      if (mounted) setState(() {});
    };
    _applyOrientation();
    _init();
  }

  static const _kDirectTouch = 'remote_direct_touch';

  Future<void> _toggleTouchMode() async {
    _cancelAllInput();
    setState(() => _touch.directTouch = !_touch.directTouch);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kDirectTouch, _touch.directTouch);
  }

  Future<void> _applyOrientation() async {
    await SystemChrome.setPreferredOrientations(
      _landscape
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : const [
              DeviceOrientation.portraitUp,
              DeviceOrientation.portraitDown,
            ],
    );
    // 沉浸式：横屏时少占一点边距
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  Future<void> _toggleOrientation() async {
    _cancelAllInput();
    setState(() => _landscape = !_landscape);
    await _applyOrientation();
  }

  Future<void> _restoreOrientation() async {
    // edgeToEdge alone leaves the bars hidden on Android 15.
    await SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: SystemUiOverlay.values,
    );
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
  }

  Future<void> _init() async {
    await _renderer.initialize();
    if (!mounted) return;
    setState(() => _rendererReady = true);

    WakelockPlus.enable();

    // 首帧已绘制 → 去掉「等待画面」遮罩
    _renderer.onFirstFrameRendered = () {
      if (!_firstFrame) {
        _firstFrame = true;
        if (mounted) setState(() {});
      }
    };

    // 视频尺寸变化 → 更新触控坐标系。
    // 无 VideoLayout，或 VideoLayout 未给出有效尺寸（如被控端采集尺寸为 0）时，
    // 用解码帧的真实尺寸兜底，避免触控分辨率停留在 0 导致光标无法移动。
    _renderer.onResize = () {
      final vw = _renderer.videoWidth.toInt();
      final vh = _renderer.videoHeight.toInt();
      if (vw > 0 && vh > 0) {
        _firstFrame = true;
      }
      if ((_displays.isEmpty ||
              _touch.remoteWidth <= 0 ||
              _touch.remoteHeight <= 0) &&
          vw > 0 &&
          vh > 0) {
        _touch.setRemoteResolution(vw, vh);
      }
      if (mounted) setState(() {});
    };

    _touch.setRemoteResolution(1920, 1200);
    setState(() {
      _state = SessionState.connected;
      _firstFrame = true;
      _quality = LinkQuality.good;
      _hostCaps = 'fileTransfer';
    });
  }

  // ==================== Session, reconnection and end ====================

  ClientSession _newSession(List<IceServerEntry> iceServers) =>
      ClientSession(signalingUrl: widget.signalingUrl, iceServers: iceServers)
        ..dcHandler.viewOnly = !_features.remoteControl;

  /// The switches may change during a long session, and the key may be turned off.
  Future<void> _refreshFeatures() async {
    if (_state != SessionState.connected) return;
    try {
      final access =
          await SignalingApi(widget.signalingUrl, apiKey: widget.apiKey)
              .verifyAccessCode(widget.deviceId, widget.accessCode);
      if (mounted && !_leaving) _applyFeatures(access.features);
    } on SignalingApiException catch (error) {
      // A device whose business was turned off looks like one that isn't there.
      final reason = error.code == 'DEVICE_NOT_FOUND'
          ? 'remote.accessRemoved'
          : refusalKey(error.code);
      if (mounted && reason != null) unawaited(_leave(message: reason));
      // The code changed during the session: asking again counts as a wrong try.
      if (error.code == 'INVALID_CODE') _featuresTimer.cancel();
    } catch (_) {
      // No network: the session and its switches stay as they are.
    }
  }

  void _applyFeatures(DeviceFeatures features) {
    if (!features.remoteControl) {
      if (_keyboardVisible) _toggleKeyboard();
      _cancelAllInput();
    }
    setState(() => _features = features);
    _session.dcHandler.viewOnly = !features.remoteControl;
    if (_state == SessionState.connected) _startSharing();
  }

  /// Clipboard and files, as far as the device's business allows them.
  void _startSharing() {
    if (_features.clipboard) {
      _clipboard ??= ClipboardSync(_session.dcHandler)..enable();
    } else {
      _clipboard?.dispose();
      _clipboard = null;
    }
    if (_features.fileTransfer) {
      _fileTransfer ??= FileTransferManager(() => _session.peerConnection!);
    } else {
      _fileTransfer?.dispose();
      _fileTransfer = null;
    }
  }

  String get _statusText => _failure != null
      ? connectFailureText(_failure!)
      : _reconnecting
          ? L10n.t('remote.reconnecting', {
              'n': _attempt,
              'max': reconnectDelays.length,
            })
          : switch (_state) {
              SessionState.initiating => L10n.t('remote.stateInitiating'),
              SessionState.accepting => L10n.t('remote.stateAccepting'),
              SessionState.authenticating =>
                L10n.t('remote.stateAuthenticating'),
              _ => L10n.t('remote.stateConnecting'),
            };

  void _onState(ClientSession session, SessionState s) {
    if (!mounted || !identical(session, _session) || _leaving) return;
    setState(() => _state = s);
    if (s == SessionState.connected) {
      _retryTimer?.cancel();
      _graceTimer?.cancel();
      _reconnecting = false;
      _everConnected = true;
      _connectedAt = DateTime.now();
      _log?.connected();
      _onConnected();
      return;
    }
    _stopUsingSession();
    if (s == SessionState.failed) {
      _lostSession(session.failureReason ?? 'SESSION_FAILED');
    } else if (s == SessionState.closed) {
      if (!endedOnPurpose(session.terminateReason)) {
        _lostSession('SESSION_FAILED');
      } else if (_everConnected) {
        unawaited(_leave(message: 'remote.endedByDevice'));
      } else {
        _fail('DECLINED');
      }
    }
  }

  void _onInterrupted() {
    _graceTimer?.cancel();
    if (!mounted || _leaving) return;
    if (_session.interrupted.value && _state == SessionState.connected) {
      _cancelAllInput();
      _graceTimer = Timer(interruptionGrace, () {
        if (mounted && _session.interrupted.value) {
          _lostSession('CONNECTION_LOST');
        }
      });
    }
    setState(() {});
  }

  /// Nothing more may be sent into this session.
  void _stopUsingSession() {
    _cancelAllInput();
    _clipboard?.dispose();
    _clipboard = null;
    if (_state == SessionState.closed || _state == SessionState.failed) {
      _fileTransfer?.dispose();
      _fileTransfer = null;
    }
  }

  void _lostSession(String code) {
    if (_leaving || _failure != null) return;
    if (!_everConnected || !canRetry(code)) {
      _fail(code);
      return;
    }
    final connectedAt = _connectedAt;
    _connectedAt = null;
    if (connectedAt != null &&
        DateTime.now().difference(connectedAt) >= stableConnection) {
      _attempt = 0;
    }
    if (_attempt >= reconnectDelays.length) {
      _fail('CONNECTION_LOST');
      return;
    }
    _closeSession();
    final delay = Duration(seconds: reconnectDelays[_attempt++]);
    setState(() => _reconnecting = true);
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, _reconnect);
  }

  /// A fresh session: the server and the device check the access code again.
  Future<void> _reconnect() async {
    final attempt = _attempt;
    bool current() =>
        mounted &&
        !_leaving &&
        _failure == null &&
        _reconnecting &&
        attempt == _attempt;
    if (!current()) return;
    _retryTimer = Timer(reconnectAttemptTimeout, () {
      if (current()) _lostSession('TIMEOUT');
    });
    try {
      final api = SignalingApi(widget.signalingUrl, apiKey: widget.apiKey);
      final access = await api.verifyAccessCode(
        widget.deviceId,
        widget.accessCode,
      );
      final ice = await api.getIceServers();
      if (!current()) return;
      _features = access.features;
      final idle = _session;
      _session = _newSession(ice);
      _touch.dcHandler = _session.dcHandler;
      idle.dispose();
      await _openSession(access.token);
    } catch (error) {
      if (current()) _lostSession(connectFailureCode(error));
    }
  }

  /// Over for good, with the reason on screen.
  void _fail(String code) {
    _retryTimer?.cancel();
    _graceTimer?.cancel();
    _stats.stop();
    _closeSession();
    unawaited(_log?.finish(failureCode: code));
    setState(() {
      _failure = code;
      _reconnecting = false;
    });
  }

  void _retry() {
    _log = widget.newConnectionLog?.call();
    _lastActivity = DateTime.now();
    setState(() {
      _failure = null;
      _reconnecting = true;
      _attempt = 1;
    });
    // From here a failure is final again unless the session had connected.
    _everConnected = false;
    unawaited(_reconnect());
  }

  void _closeSession() {
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
    _session.interrupted.removeListener(_onInterrupted);
    _state = SessionState.closed;
    _stopUsingSession();
    final old = _session;
    unawaited(old.disconnect().catchError((Object _) {}).whenComplete(old.dispose));
    // Keeps every sender valid until a new session takes over; it sends nothing.
    _session = _newSession(const []);
    _touch.dcHandler = _session.dcHandler;
  }

  /// End the session and close the page.
  Future<void> _leave({String? message}) async {
    if (_leaving) return;
    _leaving = true;
    _retryTimer?.cancel();
    _graceTimer?.cancel();
    _cancelAllInput();
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final route = ModalRoute.of(context);
    unawaited(_log?.finish());
    await _session.disconnect().catchError((Object _) {});
    if (!mounted) return;
    // Also closes a sheet or dialog that is open above this page.
    navigator
      ..popUntil((top) => identical(top, route))
      ..pop();
    if (message != null) {
      messenger.showSnackBar(SnackBar(content: Text(L10n.t(message))));
    }
  }

  void _checkAuthorized() {
    if (widget.authorized?.call() == false) {
      unawaited(_leave(message: 'remote.accessRemoved'));
    }
  }

  void _onActivity([Object? _]) {
    _lastActivity = DateTime.now();
    if (_idleWarning) setState(() => _idleWarning = false);
  }

  void _checkIdle() {
    if (!mounted || _leaving || _failure != null) return;
    final idle = DateTime.now().difference(_lastActivity);
    if (idle >= idleTimeout) {
      unawaited(_leave(message: 'remote.idleEnded'));
    } else if (_idleWarning != (idle >= idleTimeout - idleWarning)) {
      setState(() => _idleWarning = !_idleWarning);
    }
  }

  void _onStats(VideoStatsData data) {
    if (!mounted || _state != SessionState.connected) return;
    setState(() {
      _statsData = data;
      _quality = linkQuality(
        rttMs: data.rttMs,
        lostPerSecond: data.packetsLost - _lost,
      );
      _lost = data.packetsLost;
    });
  }

  Future<void> _openSession(String signalToken) async {
    final session = _session;
    _subs.add(session.onStateChange.listen((s) => _onState(session, s)));
    session.interrupted.addListener(_onInterrupted);

    // 新流到达 → 刷新渲染
    _subs.add(session.onRemoteStreamsChanged.listen((_) => _applyStream()));

    // control 通道就绪后发送初始配置（对照 remote-main.js _sendInitialConfig）
    _subs.add(
      _session.dcHandler.onControlReady.listen((_) {
        _session.dcHandler.sendCapabilities('');
        _session.setAudioMuted(_audioMuted);
      }),
    );

    // 记录 host 能力（用于判断是否支持文件传输）
    _subs.add(
      _session.dcHandler.onCapabilities.listen((caps) {
        if (mounted) setState(() => _hostCaps = caps);
      }),
    );

    _subs.add(_session.dcHandler.onVideoLayout.listen(_onVideoLayout));

    try {
      await session.connect(widget.deviceId, widget.accessCode, signalToken);
    } catch (_) {
      // 状态流里已处理
    }
  }

  void _showQuality() {
    _cancelAllInput();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => QualitySheet(
        canRequest: _session.dcHandler.controlReady &&
            canRequestDesktopQuality(_hostCaps),
        muted: _audioMuted,
        onMute: (value) {
          _audioMuted = value;
          _session.setAudioMuted(value);
        },
        onFramerate: _session.dcHandler.sendTargetFramerate,
        onBitrate: _session.dcHandler.sendPreferredMinBitrate,
        onResolution: (width, height) =>
            _session.dcHandler.sendClientResolution(
          ClientResolutionMsg(
            width,
            height,
            screenId: _displays.isEmpty
                ? null
                : _displays[_activeDisplayIndex].screenId,
          ),
        ),
      ),
    );
  }

  void _onConnected() {
    // 记录连接历史（一次）
    if (!_historyRecorded) {
      _historyRecorded = true;
      _history.recordConnection(
        widget.deviceId,
        name: widget.title == widget.deviceId ? '' : widget.title,
      );
    }
    _startSharing();
    _lost = 0;
    _stats.start();
  }

  bool get _supportsFileTransfer =>
      _features.fileTransfer && _hostCaps.contains('fileTransfer');

  bool _transferSheetOpen = false;

  Future<void> _pickAndUpload() async {
    final manager = _fileTransfer;
    if (manager == null || _state != SessionState.connected) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        withData: false,
        allowMultiple: true,
      );
      if (!mounted ||
          manager != _fileTransfer ||
          _state != SessionState.connected ||
          result == null) {
        return;
      }
      for (final picked in result.files) {
        if (picked.path == null) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(L10n.t('file.unavailable'))));
          continue;
        }
        manager.enqueueUpload(picked.name, picked.path!);
      }
      if (manager.tasks.isNotEmpty) _showTransferProgress(manager);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${L10n.t('file.failed')}: $error')),
        );
      }
    }
  }

  Future<void> _startDownload() async {
    final manager = _fileTransfer;
    if (manager == null || _state != SessionState.connected) return;
    try {
      final dir = await _downloadDir();
      if (!mounted ||
          manager != _fileTransfer ||
          _state != SessionState.connected) {
        return;
      }
      manager.enqueueDownload(dir);
      _showTransferProgress(manager);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${L10n.t('file.failed')}: $error')),
        );
      }
    }
  }

  Future<String> _downloadDir() async {
    // App-specific external storage; this is not the public Downloads folder. iOS has none: there the files
    // go to the app's own folder, which the Files app shows.
    try {
      final ext = await getExternalStorageDirectory();
      if (ext != null) {
        final downloads = Directory(
          '${ext.path}${Platform.pathSeparator}QuickDesk',
        );
        if (!downloads.existsSync()) downloads.createSync(recursive: true);
        return downloads.path;
      }
    } catch (_) {}
    final docs = await getApplicationDocumentsDirectory();
    return docs.path;
  }

  void _showTransferProgress(FileTransferManager manager) {
    if (_transferSheetOpen) return;
    _transferSheetOpen = true;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => TransferSheet(manager: manager),
    ).whenComplete(() => _transferSheetOpen = false);
  }

  void _toggleStats() => setState(() => _statsVisible = !_statsVisible);

  // ==================== 多显示器 ====================

  void _onVideoLayout(VideoLayoutMsg layout) {
    if (layout.videoTracks.isEmpty) return;
    // The host prepends legacy capture/full-desktop tracks without a media
    // stream id. Only per-display tracks can be selected or rendered.
    _displays = layout.videoTracks
        .where((track) => (track.mediaStreamId ?? '').isNotEmpty)
        .toList();
    if (_displays.isEmpty) return;

    VideoTrackLayout? selected;
    var index = 0;

    if (_selectedStreamId != null) {
      for (var i = 0; i < _displays.length; i++) {
        if (_displays[i].mediaStreamId == _selectedStreamId) {
          selected = _displays[i];
          index = i;
          break;
        }
      }
    }
    if (selected == null && layout.primaryScreenId != null) {
      for (var i = 0; i < _displays.length; i++) {
        if (_displays[i].screenId == layout.primaryScreenId) {
          selected = _displays[i];
          index = i;
          break;
        }
      }
    }
    selected ??= _displays.first;

    _activeDisplayIndex = index;
    _selectedStreamId = selected.mediaStreamId;
    if ((selected.width ?? 0) > 0 && (selected.height ?? 0) > 0) {
      _touch.setRemoteDisplay(
        selected.width!,
        selected.height!,
        originX: selected.positionX ?? 0,
        originY: selected.positionY ?? 0,
      );
    }
    if (mounted) setState(() {});
    _applyStream();
  }

  void _selectDisplay(int index) {
    if (index < 0 || index >= _displays.length) return;
    _cancelAllInput();
    _touch.resetZoom();
    final track = _displays[index];
    _selectedStreamId = track.mediaStreamId;
    _activeDisplayIndex = index;
    if ((track.width ?? 0) > 0 && (track.height ?? 0) > 0) {
      _touch.setRemoteDisplay(
        track.width!,
        track.height!,
        originX: track.positionX ?? 0,
        originY: track.positionY ?? 0,
      );
    }
    _applyStream();
    if (mounted) setState(() {});
  }

  Future<void> _applyStream() async {
    MediaStream? stream;
    if (_selectedStreamId != null) {
      stream = _session.remoteStreams[_selectedStreamId];
    }
    stream ??= _session.remoteStreams.values.isEmpty
        ? null
        : _session.remoteStreams.values.first;
    if (stream == null) return;

    final videoTracks = stream.getVideoTracks();
    final trackId = videoTracks.isEmpty ? null : videoTracks.first.id;

    // 显式绑定 video track，避免仅设 stream 时 Android 纹理未正确挂上
    try {
      await _renderer.setSrcObject(stream: stream, trackId: trackId);
    } catch (_) {
      _renderer.srcObject = stream;
    }
    if (mounted) setState(() {});
  }

  // ==================== 键盘 ====================

  void _toggleKeyboard() {
    _cancelAllInput();
    _touch.setKeyboardMode(!_keyboardVisible);
    setState(() => _keyboardVisible = !_keyboardVisible);
    if (_keyboardVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _keyboardVisible) _textFocus.requestFocus();
      });
    } else {
      _textFocus.unfocus();
    }
  }

  /// 软键盘按键 → USB HID keycode 注入；可打印字符走 TextEvent
  final Set<int> _pressedKeys = {};

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    _onActivity();
    final releasedUsb = KeycodeMapper.logicalToUsb(event.logicalKey);
    if (event is KeyUpEvent &&
        releasedUsb != null &&
        _pressedKeys.remove(releasedUsb)) {
      _session.dcHandler.sendKeyEvent(
        KeyEventMsg(pressed: false, usbKeycode: releasedUsb),
      );
      return KeyEventResult.handled;
    }
    // Printable hardware keys belong to TextField/IME, not both channels.
    final composing = _textInputCtrl.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final shortcut = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (!shortcut &&
        event.character != null &&
        event.character!.isNotEmpty &&
        event.logicalKey != LogicalKeyboardKey.enter) {
      return KeyEventResult.ignored;
    }
    final usb = KeycodeMapper.logicalToUsb(event.logicalKey);
    if (usb == null) return KeyEventResult.ignored;

    if (event is KeyDownEvent) {
      _pressedKeys.add(usb);
      _session.dcHandler.sendKeyEvent(
        KeyEventMsg(pressed: true, usbKeycode: usb),
      );
    } else if (event is KeyUpEvent) {
      if (!_pressedKeys.remove(usb)) return KeyEventResult.ignored;
      _session.dcHandler.sendKeyEvent(
        KeyEventMsg(pressed: false, usbKeycode: usb),
      );
    }
    return KeyEventResult.handled;
  }

  void _sendControlKey(int usage) {
    _cancelAllInput();
    final usb = 0x070000 | usage;
    _session.dcHandler.sendKeyEvent(
      KeyEventMsg(pressed: true, usbKeycode: usb),
    );
    _session.dcHandler.sendKeyEvent(
      KeyEventMsg(pressed: false, usbKeycode: usb),
    );
  }

  void _cancelAllInput() {
    _cancelTouchInput();
    for (final usb in _pressedKeys) {
      _session.dcHandler.sendKeyEvent(
        KeyEventMsg(pressed: false, usbKeycode: usb),
      );
    }
    _pressedKeys.clear();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _cancelAllInput();
    } else {
      // Timers sleep with the phone.
      _checkIdle();
    }
  }

  @override
  void didChangeMetrics() {
    _cancelAllInput();
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return;
    final visible = views.first.viewInsets.bottom > 0;
    final dismissed = _imeWasVisible && !visible;
    _imeWasVisible = visible;
    if (dismissed && _keyboardVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _keyboardVisible && !_imeWasVisible) {
          _textFocus.unfocus();
          _touch.setKeyboardMode(false);
          setState(() => _keyboardVisible = false);
        }
      });
    }
  }

  void _showGestureHelp() {
    _cancelAllInput();
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(L10n.t('remote.gestureHelp')),
        content: SingleChildScrollView(
          child: Text(
            L10n.t(
              _touch.directTouch
                  ? 'remote.directInstructions'
                  : 'remote.gestureInstructions',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      ),
    );
  }

  // ==================== 触控 ====================

  void _cancelTouchInput() => _pointerRouter.cancel();

  // ==================== UI ====================

  @override
  Widget build(BuildContext context) {
    final connected = _state == SessionState.connected;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_keyboardVisible) {
          _toggleKeyboard();
          return;
        }
        if (_fullScreen) {
          setState(() => _fullScreen = false);
          return;
        }
        await _leave();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Listener(
            onPointerDown: _onActivity,
            child: Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      // 视频画面：捏合缩放 / 平移由 TouchInputController 驱动
                      if (_rendererReady)
                        Positioned.fill(
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              _touch.setViewportSize(
                                constraints.maxWidth,
                                constraints.maxHeight,
                              );
                              return Listener(
                                onPointerDown: _pointerRouter.down,
                                onPointerMove: _pointerRouter.move,
                                onPointerUp: _pointerRouter.up,
                                onPointerCancel: _pointerRouter.cancelPointer,
                                behavior: HitTestBehavior.opaque,
                                child: ClipRect(
                                  child: Transform(
                                    transform: _touch.buildTransformMatrix(),
                                    child: _buildRemoteVideo(),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),

                      // 已连接但还没收到远程画面时的提示
                      if (connected && !_firstFrame)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: Container(
                              color: Colors.black,
                              alignment: Alignment.center,
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const CircularProgressIndicator(),
                                  const SizedBox(height: 20),
                                  Text(
                                    L10n.t('remote.waitingFrame'),
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 15,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),

                      // 虚拟光标（随画布缩放平移）
                      if (connected &&
                          _features.remoteControl &&
                          _firstFrame &&
                          _touch.remoteWidth > 0)
                        _buildVirtualCursor(context),

                      // 左键按住提示
                      if (connected &&
                          (_touch.leftButtonHeld || _touch.dragArmed))
                        Positioned(
                          left: 12,
                          bottom: 12,
                          child: Material(
                            color: Colors.orange.withValues(alpha: 0.85),
                            borderRadius: BorderRadius.circular(8),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              child: Text(
                                L10n.t(
                                  _touch.dragArmed
                                      ? 'remote.dragArmed'
                                      : 'remote.leftHold',
                                ),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ),
                        ),

                      // 连接状态遮罩
                      if (!connected && !_leaving)
                        Positioned.fill(
                          child: Container(
                            color: Colors.black87,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                if (_failure == null)
                                  const CircularProgressIndicator(),
                                const SizedBox(height: 24),
                                Text(
                                  _statusText,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 16,
                                  ),
                                ),
                                const SizedBox(height: 24),
                                Wrap(
                                  spacing: 12,
                                  children: [
                                    if (_failure != null)
                                      FilledButton(
                                        onPressed: _retry,
                                        child: Text(L10n.t('remote.retry')),
                                      ),
                                    FilledButton.tonal(
                                      onPressed: _leave,
                                      child: Text(
                                        L10n.t(
                                          _failure != null
                                              ? 'common.back'
                                              : 'common.cancel',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),

                      // 性能统计叠层
                      if (connected && _statsVisible)
                        Positioned(
                          top: 56,
                          right: 8,
                          child: StatsPanel(data: _statsData),
                        ),

                      if (connected && _idleWarning)
                        Align(
                          alignment: Alignment.topCenter,
                          child: Card(
                            margin: const EdgeInsets.all(12),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(L10n.t('remote.idleWarning')),
                                  ),
                                  TextButton(
                                    onPressed: _onActivity,
                                    child: Text(L10n.t('remote.stayConnected')),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),

                      if (connected && _fullScreen)
                        Positioned.fill(
                          child: ExitFullScreenButton(
                            onPressed: () => setState(() => _fullScreen = false),
                          ),
                        ),
                    ],
                  ),
                ),
                if (connected && !_keyboardVisible && !_fullScreen)
                  SessionBar(
                    title: widget.title,
                    quality: _quality,
                    rttMs: 24,
                    interrupted: _session.interrupted.value,
                    onFullScreen: () {
                      _cancelAllInput();
                      setState(() => _fullScreen = true);
                    },
                    onDisconnect: _leave,
                    toolbar: RemoteToolbar(
                      displays: _displays,
                      activeDisplayIndex: _activeDisplayIndex,
                      landscape: _landscape,
                      zoomed: _touch.isZoomed,
                      keyboardVisible: _keyboardVisible,
                      statsVisible: _statsVisible,
                      supportsFileTransfer: _supportsFileTransfer,
                      features: _features,
                      onSelectDisplay: _selectDisplay,
                      onToggleOrientation: _toggleOrientation,
                      onResetZoom: () {
                        _cancelAllInput();
                        _touch.resetZoom();
                        setState(() {});
                      },
                      onToggleKeyboard: _toggleKeyboard,
                      onHelp: _showGestureHelp,
                      directTouch: _touch.directTouch,
                      onToggleTouchMode: _toggleTouchMode,
                      onQuality: _showQuality,
                      onLeftClick: () => _touch.click(),
                      onRightClick: () => _touch.click(right: true),
                      onToggleDrag: _touch.toggleDrag,
                      dragArmed: _touch.dragArmed || _touch.leftButtonHeld,
                      onControlKey: _sendControlKey,
                      onSendClipboard: () async => _clipboard?.syncNow(),
                      onToggleStats: _toggleStats,
                      onUpload: _pickAndUpload,
                      onDownload: _startDownload,
                      onTransfers: () {
                        final manager = _fileTransfer;
                        if (manager != null) _showTransferProgress(manager);
                      },
                      onDisconnect: _leave,
                    ),
                  ),
                if (_keyboardVisible) _buildKeyboard(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKeyboard() => RemoteKeyboard(
        controller: _textInputCtrl,
        focusNode: _textFocus,
        onKey: _onKey,
        onFocusLost: _cancelAllInput,
        onDismiss: _toggleKeyboard,
        onControlKey: _sendControlKey,
      );

  /// 自定义视频层：按视频宽高比 letterbox，Texture 强制铺满计算出的区域。
  Widget _buildRemoteVideo() {
    return ColoredBox(
      color: Colors.black,
      child: ListenableBuilder(
        listenable: _renderer,
        builder: (context, _) {
          final textureId = _renderer.textureId;
          if (textureId != -1) {
            return Center(child: Image.asset('assets/order.jpg', fit: BoxFit.contain));
          }

          final vw = _renderer.videoWidth.toDouble();
          final vh = _renderer.videoHeight.toDouble();
          final aspect =
              (vw > 0 && vh > 0) ? vw / vh : _renderer.value.aspectRatio;

          return LayoutBuilder(
            builder: (context, constraints) {
              final maxW = constraints.maxWidth;
              final maxH = constraints.maxHeight;
              if (!maxW.isFinite || !maxH.isFinite || maxW <= 0 || maxH <= 0) {
                return SizedBox.expand(child: Texture(textureId: textureId!));
              }

              // contain：完整显示远程画面，必要时留黑边；
              // 与触控坐标映射共用 fitContain，保证光标与画面对齐
              final rect = fitContain(
                contentW: aspect,
                contentH: 1,
                boxW: maxW,
                boxH: maxH,
              );

              return Center(
                child: SizedBox(
                  width: rect.width,
                  height: rect.height,
                  child: Texture(
                    textureId: textureId!,
                    filterQuality: FilterQuality.low,
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildVirtualCursor(BuildContext context) {
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, constraints) {
          _touch.setViewportSize(constraints.maxWidth, constraints.maxHeight);
          final screen = _touch.cursorScreenPosition();
          if (screen == null) return const SizedBox.shrink();

          return Stack(
            children: [
              Positioned(
                left: screen.dx - 3,
                top: screen.dy - 1,
                child: const IgnorePointer(
                  child: CustomPaint(
                    size: Size(20, 20),
                    painter: CursorPainter(),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    unawaited(_log?.finish());
    _leaving = true;
    widget.authority?.removeListener(_checkAuthorized);
    _retryTimer?.cancel();
    _graceTimer?.cancel();
    _idleTimer.cancel();
    _featuresTimer.cancel();
    _session.interrupted.removeListener(_onInterrupted);
    WidgetsBinding.instance.removeObserver(this);
    _touch.onCursorMoved = null;
    _touch.onTransformChanged = null;
    _cancelAllInput();
    _textRelay.dispose();
    for (final s in _subs) {
      s.cancel();
    }
    _fileTransfer?.dispose();
    _clipboard?.dispose();
    _stats.stop();
    WakelockPlus.disable();
    _restoreOrientation();
    _touch.dispose();
    _session.dispose();
    _renderer.dispose();
    _textInputCtrl.dispose();
    _textFocus.dispose();
    super.dispose();
  }
}
