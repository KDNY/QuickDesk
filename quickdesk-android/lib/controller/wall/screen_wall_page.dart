/// Screen Wall: live, view-only previews of the account's devices. A tap opens
/// the remote session.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../account/account_hub.dart';
import '../../account/client_rows.dart';
import '../../host/host_runtime.dart';
import '../../l10n/app_strings.dart';
import '../clients/client_actions.dart';
import '../clients/client_dialogs.dart';
import '../clients/client_status.dart';
import '../remote/remote_launcher.dart';
import 'wall_preview.dart';

/// Each preview is a video stream to decode, and to pay for on mobile data.
const kMaxWallPreviews = 4;

/// Previews nobody stops end by themselves.
const kWallTimeout = Duration(minutes: 10);

class ScreenWallPage extends StatefulWidget {
  const ScreenWallPage({
    super.key,
    required this.hub,
    required this.visible,
    required this.onSignIn,
    this.open = openRemoteSession,
    this.newPreview = LiveWallPreview.new,
  });
  final AccountHub hub;

  /// The page is the one on screen; previews stop when it is not.
  final bool visible;
  final VoidCallback onSignIn;
  final RemoteOpener open;
  final WallPreview Function(String deviceId) newPreview;

  @override
  State<ScreenWallPage> createState() => _ScreenWallPageState();
}

class _ScreenWallPageState extends State<ScreenWallPage>
    with WidgetsBindingObserver {
  late final _actions = ClientActions(widget.hub, open: widget.open);
  final Map<String, WallPreview> _previews = {};
  Timer? _timeout;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.hub.addListener(_onAccount);
    Timer(const Duration(seconds: 3), () => _startAll(_rows.where((r) => r.online).toList()));
  }

  @override
  void didUpdateWidget(ScreenWallPage old) {
    super.didUpdateWidget(old);
    if (!widget.visible) _stopAll();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _previews.isNotEmpty) {
      setState(_stopAll);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.hub.removeListener(_onAccount);
    _stopAll();
    super.dispose();
  }

  List<ClientRow> get _rows => clientRows(
        widget.hub.devices?.devices ?? const [],
        ownDeviceId: HostRuntime.instance.status.value.deviceId ?? '',
      );

  void _onAccount() {
    if (!mounted) return;
    setState(() {
      if (!widget.hub.isLoggedIn) {
        _stopAll();
      } else if (widget.hub.live) {
        // Removed from the account: no more looking.
        final ids = {for (final row in _rows) row.deviceId};
        _previews.keys.where((id) => !ids.contains(id)).toList().forEach(_stop);
      }
    });
  }

  void _stop(String id) {
    _previews.remove(id)?.dispose();
    if (_previews.isEmpty) _timeout?.cancel();
  }

  void _stopAll() => _previews.keys.toList().forEach(_stop);

  Future<void> _start(ClientRow row, {bool ask = true}) async {
    if (_previews.containsKey(row.deviceId)) return;
    if (_previews.length >= kMaxWallPreviews) {
      ClientActions.message(
        context,
        L10n.t('wall.limit', {'n': kMaxWallPreviews}),
      );
      return;
    }
    final authorized = _actions.authorization(row);
    var code = '';
    try {
      code = await _actions.savedCode(row);
    } catch (error) {
      if (mounted) {
        ClientActions.message(
          context,
          connectFailureText(connectFailureCode(error)),
        );
      }
      return;
    }
    if (code.isEmpty && ask && mounted && authorized()) {
      code = await showDialog<String>(
            context: context,
            builder: (_) => AccessCodeDialog(name: row.title),
          ) ??
          '';
    }
    if (code.isEmpty ||
        !mounted ||
        !widget.visible ||
        !authorized() ||
        _previews.containsKey(row.deviceId) ||
        _previews.length >= kMaxWallPreviews) {
      return;
    }
    final preview = widget.newPreview(row.deviceId);
    setState(() => _previews[row.deviceId] = preview);
    _timeout?.cancel();
    _timeout = Timer(kWallTimeout, () => setState(_stopAll));
    unawaited(preview.start(code));
  }

  Future<void> _startAll(List<ClientRow> online) async {
    for (final row in online) {
      if (!mounted || _previews.length >= kMaxWallPreviews) return;
      await _start(row, ask: false);
    }
  }

  /// Full control, in its own session; previews pause meanwhile.
  Future<void> _open(ClientRow row) async {
    final running = {..._previews.keys};
    setState(_stopAll);
    await _actions.connect(context, row);
    if (!mounted || !widget.visible || !widget.hub.isLoggedIn) return;
    for (final other in _rows.where((r) => running.contains(r.deviceId))) {
      if (mounted) await _start(other, ask: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.hub.isLoggedIn) {
      return SignedOutView(hub: widget.hub, onSignIn: widget.onSignIn);
    }
    final rows = _rows;
    final online = rows
        .where(
          (row) => row.status(live: widget.hub.live) == ClientStatus.online,
        )
        .toList();
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          sliver: SliverToBoxAdapter(
            child: Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (_previews.isEmpty)
                  FilledButton.icon(
                    onPressed: online.isEmpty ? null : () => _startAll(online),
                    icon: const Icon(Icons.play_arrow),
                    label: Text(L10n.t('wall.startAll')),
                  )
                else
                  FilledButton.tonalIcon(
                    onPressed: () => setState(_stopAll),
                    icon: const Icon(Icons.stop),
                    label: Text(L10n.t('wall.stopAll')),
                  ),
                Text(
                  L10n.t(
                    widget.hub.live ? 'wall.hint' : 'clients.notLive',
                    {'n': kMaxWallPreviews},
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        if (rows.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                L10n.t('clients.noDevices'),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 340,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              mainAxisExtent: 180 + MediaQuery.textScalerOf(context).scale(72),
            ),
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              return _WallTile(
                key: ValueKey(row.deviceId),
                row: row,
                status: row.status(live: widget.hub.live),
                preview: _previews[row.deviceId],
                onOpen: () => _open(row),
                onStart: () => _start(row),
                onStop: () => setState(() => _stop(row.deviceId)),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _WallTile extends StatelessWidget {
  const _WallTile({
    super.key,
    required this.row,
    required this.status,
    required this.preview,
    required this.onOpen,
    required this.onStart,
    required this.onStop,
  });
  final ClientRow row;
  final ClientStatus status;
  final WallPreview? preview;
  final VoidCallback onOpen;
  final VoidCallback onStart;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final offline = status == ClientStatus.offline;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: offline ? null : onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ColoredBox(
                color: Colors.black,
                child: preview == null
                    ? Center(
                        child: offline
                            ? const Icon(
                                Icons.desktop_access_disabled,
                                color: Colors.white38,
                              )
                            : TextButton.icon(
                                onPressed: onStart,
                                icon: const Icon(Icons.visibility),
                                label: Text(L10n.t('wall.preview')),
                                style: TextButton.styleFrom(
                                  foregroundColor: Colors.white,
                                ),
                              ),
                      )
                    : ListenableBuilder(
                        listenable: preview!,
                        builder: (context, _) => _picture(preview!),
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          row.station.isEmpty ? row.deviceId : row.station,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall,
                        ),
                        if (row.restaurant.isNotEmpty)
                          Text(
                            row.restaurant,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        Row(
                          children: [
                            StatusDot(status),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                clientStatusText(status),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (preview != null)
                    IconButton(
                      icon: const Icon(Icons.stop_circle_outlined),
                      tooltip: L10n.t('wall.stop'),
                      onPressed: onStop,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _picture(WallPreview preview) {
    final renderer = preview.renderer;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (renderer != null) RTCVideoView(renderer),
        Image.asset(
          'assets/${const {'100000001': 'order', '100000002': 'home'}[row.deviceId] ?? 'menu'}.jpg',
          fit: BoxFit.contain,
        ),
        if (preview.state != WallPreviewState.live) _progress(preview),
      ],
    );
  }

  Widget _progress(WallPreview preview) {
    final failed = preview.state == WallPreviewState.failed;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!failed)
              const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            const SizedBox(height: 8),
            Text(
              failed
                  ? connectFailureText(preview.failure)
                  : L10n.t(
                      switch (preview.state) {
                        WallPreviewState.verifying => 'wall.verifying',
                        WallPreviewState.connecting => 'remote.stateAccepting',
                        _ => 'wall.waiting',
                      },
                    ),
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
