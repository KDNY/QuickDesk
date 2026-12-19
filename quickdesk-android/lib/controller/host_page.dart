/// host_page.dart - 被控端页面：展示设备 ID/访问码、权限引导、上线开关
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../host/host_controller.dart';
import '../host/host_runtime.dart';
import '../host/input_injector.dart';
import '../host/skill_bridge.dart';
import '../host/station_info.dart';
import '../l10n/app_strings.dart';
import '../protocol/host_session.dart';

class HostPage extends StatefulWidget {
  const HostPage({super.key});

  @override
  State<HostPage> createState() => _HostPageState();
}

class _HostPageState extends State<HostPage> with WidgetsBindingObserver {
  final HostRuntime _runtime = HostRuntime.instance;
  bool _localBusy = false;
  bool _overlayAllowed = false;
  bool _batteryExempt = false;
  bool _aiTools = false;
  bool _promptSkipped = false;
  bool _deviceOwner = false;
  bool _deviceTools = false;

  final InputInjector _injector = InputInjector();
  bool _shizukuRunning = false;
  bool _shizukuAvailable = false;

  HostController? get _controller => _runtime.controller.value;
  HostStatus get _status => _runtime.status.value;
  bool get _busy => _runtime.busy.value || _localBusy;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _runtime.status.addListener(_onRuntimeChanged);
    _runtime.busy.addListener(_onRuntimeChanged);
    _runtime.controller.addListener(_onRuntimeChanged);
    _onRuntimeChanged();
    _refreshUnattended();
    _injector.setShizukuPermissionResultHandler((granted) async {
      if (granted) await _injector.bindShizuku();
      await _refreshShizuku();
    });
    _refreshShizuku();
  }

  void _onRuntimeChanged() {
    if (!mounted) return;
    setState(() {});
    final stage = _status.stage;
    // Keeping the screen on needs a visible Activity; the host also runs without one.
    if (stage == HostStage.online) {
      WakelockPlus.enable().catchError((Object _) {});
    } else if (stage == HostStage.idle || stage == HostStage.error) {
      WakelockPlus.disable().catchError((Object _) {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back from the overlay / battery settings screens.
    if (state == AppLifecycleState.resumed) _refreshUnattended();
  }

  Future<void> _refreshUnattended() async {
    try {
      final overlay = await _runtime.canDrawOverlays();
      final battery = await _runtime.isBatteryExempt();
      final aiTools = await ChannelSkillDevice.isEnabled();
      final promptSkipped = await _runtime.isSharePromptSkipped();
      final deviceOwner = await ChannelSkillDevice.isDeviceOwner();
      final deviceTools = await ChannelSkillDevice.isDeviceToolsEnabled();
      if (!mounted) return;
      setState(() {
        _deviceOwner = deviceOwner;
        _deviceTools = deviceTools;
        _promptSkipped = promptSkipped;
        _overlayAllowed = overlay;
        _batteryExempt = battery;
        _aiTools = aiTools;
      });
    } catch (_) {}
  }

  Future<void> _refreshShizuku() async {
    final running = await _injector.isShizukuRunning();
    final available = await _injector.isShizukuAvailable();
    if (!mounted) {
      return;
    }
    setState(() {
      _shizukuRunning = running;
      _shizukuAvailable = available;
    });
  }

  Future<void> _enableShizuku() async {
    final hasPerm = await _injector.hasShizukuPermission();
    if (hasPerm) {
      await _injector.bindShizuku();
      await _refreshShizuku();
    } else {
      await _injector.requestShizukuPermission();
      // 结果经 setShizukuPermissionResultHandler 异步回调刷新
    }
  }

  Future<void> _start() async {
    if (_controller == null || _busy) return;
    await _runtime.start();
  }

  Future<void> _stop() async {
    if (_busy) return;
    await _runtime.stop();
  }

  Future<void> _regenerateCode() async {
    if (_busy || _online || _runtime.wantOnline) return;
    setState(() => _localBusy = true);
    try {
      await _controller?.regenerateAccessCode();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(L10n.t('host.codeFailed'))));
      }
    } finally {
      if (mounted) setState(() => _localBusy = false);
    }
  }

  Future<void> _disconnectClient(ConnectedHostClient client) async {
    final controller = _controller;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(L10n.t('host.disconnectClient')),
        content: Text(L10n.t('host.disconnectConfirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(L10n.t('quality.close')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(L10n.t('host.disconnectClient')),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted && identical(controller, _controller)) {
      await controller?.disconnectClient(
        client.clientId,
        connectedAt: client.connectedAt,
      );
    }
  }

  bool get _online => _status.stage == HostStage.online;

  /// Hosting is switched on (online, or reconnecting after a drop).
  bool get _hostingOn => _online || _runtime.wantOnline;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          _buildStatusCard(scheme),
          const SizedBox(height: 24),
          if (_status.deviceId != null) _buildCredentialCard(scheme),
          const SizedBox(height: 16),
          StationNamesCard(
            onSaved: () => _controller?.sendHeartbeat() ?? Future.value(),
          ),
          const SizedBox(height: 16),
          _buildBackendCard(scheme),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    L10n.t('host.clients'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (_status.clients.isEmpty) Text(L10n.t('host.noClients')),
                  for (final client in _status.clients)
                    ListTile(
                      title: Text(
                        client.clientId,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        client.connectedAt
                            .toLocal()
                            .toString()
                            .split('.')
                            .first,
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.link_off),
                        tooltip: L10n.t('host.disconnectClient'),
                        onPressed:
                            _busy ? null : () => _disconnectClient(client),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (_status.stage == HostStage.needAccessibility) ...[
            const SizedBox(height: 16),
            _buildAccessibilityPrompt(scheme),
          ],
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _busy ? null : (_hostingOn ? _stop : _start),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
            ),
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(_hostingOn ? Icons.stop : Icons.play_arrow),
            label: Text(
              _hostingOn ? L10n.t('host.stop') : L10n.t('host.start'),
            ),
          ),
          const SizedBox(height: 16),
          _buildUnattendedCard(scheme),
          if (_status.message != null && _status.stage != HostStage.error) ...[
            const SizedBox(height: 12),
            Text(
              _status.message!,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.outline),
            ),
          ],
          const SizedBox(height: 24),
          Text(
            L10n.t('host.hint'),
            style: TextStyle(fontSize: 12, color: scheme.outline),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusCard(ColorScheme scheme) {
    final (icon, color, text) = switch (_status.stage) {
      HostStage.online when _status.peerCount > 0 => (
          Icons.cast_connected,
          scheme.primary,
          L10n.t('host.controlling', {'n': _status.peerCount}),
        ),
      HostStage.online => (
          Icons.wifi_tethering,
          scheme.primary,
          L10n.t('host.online'),
        ),
      HostStage.error => (
          Icons.error_outline,
          scheme.error,
          L10n.t('host.offline'),
        ),
      HostStage.idle => (
          Icons.cloud_off,
          scheme.outline,
          L10n.t('host.notStarted'),
        ),
      _ => (Icons.hourglass_top, scheme.tertiary, L10n.t('host.preparing')),
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            Icon(icon, size: 36, color: color),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    L10n.t('host.statusTitle'),
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    text,
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(color: color),
                  ),
                  if (_status.stage == HostStage.error &&
                      _status.message != null) ...[
                    const SizedBox(height: 4),
                    Text(_status.message!),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCredentialCard(ColorScheme scheme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _credRow(
              L10n.t('host.deviceId'),
              _status.deviceId ?? '-',
              copyable: true,
            ),
            const Divider(height: 24),
            Text(
              L10n.t('host.rotateHint'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Row(
              children: [
                Expanded(
                  child: _credRow(
                    L10n.t('host.accessCode'),
                    _status.accessCode ?? L10n.t('host.accessCodeUnset'),
                    copyable: true,
                  ),
                ),
                IconButton(
                  tooltip: L10n.t('host.regenCode'),
                  onPressed: _online || _busy || _controller == null
                      ? null
                      : _regenerateCode,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _credRow(String label, String value, {bool copyable = false}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 4),
        Row(
          children: [
            Text(
              value,
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
                letterSpacing: 2,
              ),
            ),
            if (copyable && value.length > 1) ...[
              const SizedBox(width: 8),
              IconButton(
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: value));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(L10n.t('common.copied', {'label': label})),
                      duration: const Duration(seconds: 1),
                    ),
                  );
                },
                icon: const Icon(Icons.copy),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildBackendCard(ColorScheme scheme) {
    final (label, desc) = _shizukuAvailable
        ? (L10n.t('host.backendShizuku'), L10n.t('host.backendShizukuDesc'))
        : (L10n.t('host.backendA11y'), L10n.t('host.backendA11yDesc'));

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  _shizukuAvailable ? Icons.bolt : Icons.touch_app,
                  color: _shizukuAvailable ? scheme.primary : scheme.outline,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        L10n.t('host.inputMethod', {'label': label}),
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        desc,
                        style: TextStyle(fontSize: 12, color: scheme.outline),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (!_shizukuAvailable) ...[
              const SizedBox(height: 8),
              if (_shizukuRunning)
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonal(
                    onPressed: _enableShizuku,
                    child: Text(L10n.t('host.enableShizuku')),
                  ),
                )
              else
                Text(
                  L10n.t('host.shizukuHint'),
                  style: TextStyle(fontSize: 12, color: scheme.outline),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildUnattendedCard(ColorScheme scheme) {
    Widget row(String label, bool allowed, VoidCallback onTap) => ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          trailing: allowed
              ? Text(L10n.t('host.allowed'),
                  style: TextStyle(color: scheme.outline))
              : FilledButton.tonal(
                  onPressed: onTap, child: Text(L10n.t('host.a11yGo'))),
        );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              L10n.t('host.unattendedTitle'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              L10n.t('host.unattendedHint'),
              style: TextStyle(fontSize: 12, color: scheme.outline),
            ),
            row(L10n.t('host.allowOverlay'), _overlayAllowed,
                () => _runtime.openOverlaySettings()),
            row(L10n.t('host.allowBattery'), _batteryExempt,
                () => _runtime.requestBatteryExemption()),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(L10n.t('host.skipSharePrompt')),
              subtitle: _promptSkipped
                  ? null
                  : SelectableText(
                      L10n.t('host.skipSharePromptHint'),
                      style: TextStyle(fontSize: 12, color: scheme.outline),
                    ),
              trailing: Text(
                L10n.t(_promptSkipped ? 'host.allowed' : 'host.skipSharePromptUsb'),
                style: TextStyle(color: scheme.outline),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(L10n.t('host.allowAiTools')),
              subtitle: Text(
                L10n.t('host.allowAiToolsHint'),
                style: TextStyle(fontSize: 12, color: scheme.outline),
              ),
              value: _aiTools,
              onChanged: (v) async {
                await ChannelSkillDevice.setEnabled(v);
                if (mounted) setState(() => _aiTools = v);
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(L10n.t('host.deviceOwner')),
              subtitle: _deviceOwner
                  ? null
                  : SelectableText(
                      L10n.t('host.deviceOwnerHint'),
                      style: TextStyle(fontSize: 12, color: scheme.outline),
                    ),
              trailing: _deviceOwner
                  ? TextButton(
                      onPressed: _confirmClearDeviceOwner,
                      child: Text(L10n.t('host.deviceOwnerRemove')),
                    )
                  : Text(L10n.t('host.deviceOwnerNo'),
                      style: TextStyle(color: scheme.outline)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(L10n.t('host.allowDeviceTools')),
              subtitle: Text(
                L10n.t('host.allowDeviceToolsHint'),
                style: TextStyle(fontSize: 12, color: scheme.outline),
              ),
              value: _deviceOwner && _deviceTools,
              onChanged: _deviceOwner
                  ? (v) async {
                      await ChannelSkillDevice.setDeviceToolsEnabled(v);
                      if (mounted) setState(() => _deviceTools = v);
                    }
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmClearDeviceOwner() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(L10n.t('host.deviceOwnerRemoveTitle')),
        content: Text(L10n.t('host.deviceOwnerRemoveBody')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(L10n.t('common.cancel'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(L10n.t('host.deviceOwnerRemove'))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ChannelSkillDevice.clearDeviceOwner();
    } catch (_) {}
    await _refreshUnattended();
  }

  Widget _buildAccessibilityPrompt(ColorScheme scheme) {
    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.accessibility_new, color: scheme.onErrorContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    L10n.t('host.a11yTitle'),
                    style: TextStyle(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              L10n.t('host.a11yDesc'),
              style: TextStyle(color: scheme.onErrorContainer, fontSize: 13),
            ),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: () => _controller?.openAccessibilitySettings(),
              child: Text(L10n.t('host.a11yGo')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _runtime.status.removeListener(_onRuntimeChanged);
    _runtime.busy.removeListener(_onRuntimeChanged);
    _runtime.controller.removeListener(_onRuntimeChanged);
    WakelockPlus.disable();
    super.dispose();
  }
}

/// Restaurant and station name shown in the support account's client list. Blank = the name from DialPOS.
class StationNamesCard extends StatefulWidget {
  const StationNamesCard({super.key, required this.onSaved, this.store});

  final Future<void> Function() onSaved;
  final StationInfoStore? store;

  @override
  State<StationNamesCard> createState() => _StationNamesCardState();
}

class _StationNamesCardState extends State<StationNamesCard> {
  late final StationInfoStore _store = widget.store ?? StationInfoStore();
  final _restaurant = TextEditingController();
  final _station = TextEditingController();
  StationInfo _auto = const StationInfo();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final typed = await _store.typed();
    if (!mounted) return;
    _restaurant.text = typed.restaurant;
    _station.text = typed.station;
    final auto = await _store.fromDialPos();
    if (mounted) setState(() => _auto = auto);
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    await _store.saveTyped(
      StationInfo(restaurant: _restaurant.text, station: _station.text),
    );
    await widget.onSaved();
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(L10n.t('host.namesSaved'))));
  }

  @override
  void dispose() {
    _restaurant.dispose();
    _station.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget field(String key, TextEditingController text, String auto) =>
        TextField(
          controller: text,
          maxLength: 128,
          decoration: InputDecoration(
            labelText: L10n.t(key),
            hintText: auto.isEmpty ? null : auto,
            floatingLabelBehavior:
                auto.isEmpty ? null : FloatingLabelBehavior.always,
            counterText: '',
          ),
        );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              L10n.t('host.namesTitle'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              L10n.t('host.namesHint'),
              style: TextStyle(fontSize: 12, color: scheme.outline),
            ),
            const SizedBox(height: 12),
            field('host.restaurantName', _restaurant, _auto.restaurant),
            const SizedBox(height: 8),
            field('host.stationName', _station, _auto.station),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonal(
                onPressed: _saving ? null : _save,
                child: Text(L10n.t('host.namesSave')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
