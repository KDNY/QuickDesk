import 'package:flutter/widgets.dart';

import '../core/app_settings.dart';
import 'account_scope.dart';
import 'account_service.dart';
import 'device_cache.dart';
import 'device_service.dart';

/// The one account session and device registry every screen shares. Follows the
/// saved server settings: a new server gets a new, separate session.
class AccountHub extends ChangeNotifier with WidgetsBindingObserver {
  AccountHub({AccountService? account, DeviceService? devices})
      : _givenAccount = account,
        _givenDevices = devices {
    WidgetsBinding.instance.addObserver(this);
    AppSettings.changes.addListener(_configure);
    _configure();
  }

  final AccountService? _givenAccount;
  final DeviceService? _givenDevices;

  AccountService? account;
  DeviceService? devices;
  AppSettings? settings;

  /// The saved session is being restored.
  bool busy = true;

  /// Why the saved session could not be restored or the server not be reached.
  Object? error;
  bool get failed => error != null;

  /// Changes with every server change; see [isCurrent].
  int generation = 0;
  int _request = 0;
  bool _disposed = false;
  DateTime? _pausedAt;

  bool get isLoggedIn => account?.isLoggedIn == true;

  /// True only while live presence can be verified; otherwise a device's status
  /// is unknown, whatever was last heard.
  bool get live => isLoggedIn && devices?.syncConnected == true;

  /// Whether work started at [generation] / [epoch] still belongs to the signed-in
  /// account. Check it after every await: never act for a previous account.
  bool isCurrent(int generation, int epoch) =>
      !_disposed &&
      this.generation == generation &&
      isLoggedIn &&
      account!.sessionEpoch == epoch;

  Future<void> _configure() async {
    final request = ++_request;
    final next = await AppSettings.load();
    if (_disposed || request != _request) return;
    if (account != null &&
        settings?.signalingUrl == next.signalingUrl &&
        settings?.apiKey == next.apiKey) {
      return;
    }
    ++generation;
    _release();
    settings = next;
    try {
      account = _givenAccount ??
          AccountService(
            signalingUrl: next.signalingUrl,
            apiKey: next.apiKeyOrNull,
          );
    } catch (e) {
      busy = false;
      error = e;
      notifyListeners();
      return;
    }
    AccountScope.current = account;
    devices = _givenDevices ?? DeviceService(account!, cache: DeviceCache());
    account!.addListener(notifyListeners);
    devices!.addListener(notifyListeners);
    await restore();
  }

  /// Restores the saved session; also the retry after a failed attempt.
  Future<void> restore() async {
    final current = generation;
    busy = true;
    error = null;
    notifyListeners();
    try {
      await account!.initialize();
    } catch (e) {
      if (!_disposed && current == generation) error = e;
    } finally {
      if (!_disposed && current == generation) {
        devices!.start();
        busy = false;
        notifyListeners();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _pausedAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed && _pausedAt != null) {
      final away = DateTime.now().difference(_pausedAt!);
      _pausedAt = null;
      // The business's switches may have changed meanwhile.
      account?.fetchFeatures().catchError((Object _) {});
      // The connection may have died while Android had the app asleep.
      if (!live || away > const Duration(seconds: 30)) devices?.reconnect();
    }
  }

  void _release() {
    if (identical(AccountScope.current, account)) AccountScope.current = null;
    account?.removeListener(notifyListeners);
    devices?.removeListener(notifyListeners);
    if (_givenDevices == null) devices?.dispose();
    if (_givenAccount == null) account?.dispose();
    devices = null;
    account = null;
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    AppSettings.changes.removeListener(_configure);
    _release();
    super.dispose();
  }
}
