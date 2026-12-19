/// Remote Support: the account's devices, favorites and connection logs.
library;

import 'package:flutter/material.dart';

import '../../account/account_hub.dart';
import '../../account/client_rows.dart';
import '../../host/host_runtime.dart';
import '../../l10n/app_strings.dart';
import '../connect_page.dart';
import '../remote/remote_launcher.dart';
import 'client_actions.dart';
import 'client_status.dart';
import 'connection_log_list.dart';

class ClientsPage extends StatefulWidget {
  const ClientsPage({
    super.key,
    required this.hub,
    required this.onSignIn,
    this.open = openRemoteSession,
  });
  final AccountHub hub;
  final VoidCallback onSignIn;
  final RemoteOpener open;

  @override
  State<ClientsPage> createState() => _ClientsPageState();
}

enum _View { devices, favorites, logs }

class _ClientsPageState extends State<ClientsPage> {
  late final _actions = ClientActions(widget.hub, open: widget.open);
  late final Listenable _sources = Listenable.merge([
    widget.hub,
    HostRuntime.instance.status,
  ]);
  final _search = TextEditingController();
  _View _view = _View.devices;
  String? _connecting;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _connect(ClientRow row) async {
    if (_connecting != null) return;
    setState(() => _connecting = row.deviceId);
    await _actions.connect(context, row);
    if (mounted) setState(() => _connecting = null);
  }

  void _connectById() => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ConnectPage(hub: widget.hub, open: widget.open),
        ),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _sources,
        builder: (context, _) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: widget.hub.isLoggedIn
                ? _dashboard(context)
                : SignedOutView(
                    hub: widget.hub,
                    onSignIn: widget.onSignIn,
                    onConnectById: _connectById,
                  ),
          ),
        ),
      );

  Widget _dashboard(BuildContext context) {
    final hub = widget.hub;
    final devices = hub.devices!;
    final own = HostRuntime.instance.status.value.deviceId ?? '';
    final all = clientRows(devices.devices, ownDeviceId: own);
    final favorites = favoriteRows(
      devices.favorites,
      devices.devices,
      ownDeviceId: own,
    );
    final favoriteIds = {for (final row in favorites) row.deviceId};

    return RefreshIndicator(
      onRefresh: () async {
        if (!hub.live) devices.reconnect();
        await devices.refresh();
      },
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ..._totals(context, all),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              FilledButton.icon(
                onPressed: _connectById,
                icon: const Icon(Icons.cast),
                label: Text(L10n.t('clients.connectById')),
              ),
              OutlinedButton.icon(
                onPressed: () => _actions.add(context),
                icon: const Icon(Icons.add),
                label: Text(L10n.t('clients.add')),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SegmentedButton<_View>(
            showSelectedIcon: false,
            segments: [
              for (final (view, label) in [
                (_View.devices, 'clients.connected'),
                (_View.favorites, 'clients.favorites'),
                (_View.logs, 'clients.logs'),
              ])
                ButtonSegment(
                  value: view,
                  label: Text(L10n.t(label), textAlign: TextAlign.center),
                ),
            ],
            selected: {_view},
            onSelectionChanged: (view) => setState(() => _view = view.first),
          ),
          const SizedBox(height: 12),
          if (_view == _View.logs)
            ConnectionLogList(
              connections: devices.connections,
              names: {
                for (final row in [...favorites, ...all])
                  row.deviceId: row.title,
              },
            )
          else
            ..._list(
              context,
              _view == _View.favorites ? favorites : all,
              favoriteIds,
            ),
        ],
      ),
    );
  }

  List<Widget> _totals(BuildContext context, List<ClientRow> all) {
    final live = widget.hub.live;
    final online = all.where((row) => row.online).length;
    return [
      Row(
        children: [
          _Total(L10n.t('clients.total'), '${all.length}'),
          const SizedBox(width: 8),
          _Total(
            L10n.t('account.online'),
            live ? '$online' : '–',
            status: ClientStatus.online,
          ),
          const SizedBox(width: 8),
          _Total(
            L10n.t('account.offline'),
            live ? '${all.length - online}' : '–',
            status: ClientStatus.offline,
          ),
        ],
      ),
      if (!live)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Semantics(
            liveRegion: true,
            child: Text(
              L10n.t('clients.notLive'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ),
    ];
  }

  List<Widget> _list(
    BuildContext context,
    List<ClientRow> all,
    Set<String> favoriteIds,
  ) {
    final hub = widget.hub;
    final rows = searchRows(all, _search.text);
    return [
      TextField(
        key: const Key('clients-search'),
        controller: _search,
        onChanged: (_) => setState(() {}),
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: L10n.t('clients.search'),
          prefixIcon: const Icon(Icons.search),
          suffixIcon: _search.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear),
                  tooltip: L10n.t('clients.clearSearch'),
                  onPressed: () => setState(_search.clear),
                ),
        ),
      ),
      if (rows.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 32),
          child: hub.devices!.loading && all.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : Text(
                  L10n.t(
                    all.isNotEmpty
                        ? 'clients.noMatch'
                        : _view == _View.favorites
                            ? 'clients.noFavorites'
                            : 'clients.noDevices',
                  ),
                  textAlign: TextAlign.center,
                ),
        ),
      for (final (restaurant, group) in groupByRestaurant(rows)) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
          child: Text(
            restaurant.isEmpty ? L10n.t('clients.noRestaurant') : restaurant,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        Card(
          child: Column(
            children: [
              for (final row in group)
                _ClientTile(
                  key: ValueKey(row.deviceId),
                  row: row,
                  status: row.status(live: hub.live),
                  favorite: favoriteIds.contains(row.deviceId),
                  connecting: _connecting == row.deviceId,
                  onConnect: _connecting == null && !row.own
                      ? () => _connect(row)
                      : null,
                  onEdit: () => _actions.edit(context, row),
                  onDelete: () => _actions.delete(context, row),
                  onFavorite: () => _actions.toggleFavorite(
                    context,
                    row.deviceId,
                    favorite: favoriteIds.contains(row.deviceId),
                    name: row.station,
                  ),
                ),
            ],
          ),
        ),
      ],
    ];
  }
}

class _Total extends StatelessWidget {
  const _Total(this.label, this.value, {this.status});
  final String label;
  final String value;
  final ClientStatus? status;

  @override
  Widget build(BuildContext context) => Expanded(
        child: Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(value, style: Theme.of(context).textTheme.headlineSmall),
                  Row(
                    children: [
                      if (status != null) ...[
                        StatusDot(status!),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
}

class _ClientTile extends StatelessWidget {
  const _ClientTile({
    super.key,
    required this.row,
    required this.status,
    required this.favorite,
    required this.connecting,
    required this.onConnect,
    required this.onEdit,
    required this.onDelete,
    required this.onFavorite,
  });
  final ClientRow row;
  final ClientStatus status;
  final bool favorite;
  final bool connecting;
  final VoidCallback? onConnect;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onFavorite;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    final names = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          row.station.isEmpty ? row.deviceId : row.station,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 2),
        Wrap(
          spacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            StatusDot(status),
            Text(clientStatusText(status), style: small),
            Text(
              'ID ${row.deviceId}',
              style: small?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (row.own) Text(L10n.t('clients.thisDevice'), style: small),
          ],
        ),
      ],
    );
    final actions = [
      if (connecting)
        const Padding(
          padding: EdgeInsets.all(14),
          child: SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        )
      else
        FilledButton.tonal(
          onPressed: status == ClientStatus.offline ? null : onConnect,
          child: Text(L10n.t('connect.connect')),
        ),
      IconButton(
        icon: Icon(
          favorite ? Icons.star : Icons.star_border,
          color: favorite ? Colors.amber.shade700 : null,
        ),
        tooltip: L10n.t(favorite ? 'connect.unfavorite' : 'connect.favorite'),
        onPressed: onFavorite,
      ),
      PopupMenuButton<VoidCallback>(
        tooltip: L10n.t('clients.more'),
        onSelected: (action) => action(),
        itemBuilder: (_) => [
          PopupMenuItem(value: onEdit, child: Text(L10n.t('clients.edit'))),
          PopupMenuItem(value: onDelete, child: Text(L10n.t('clients.delete'))),
        ],
      ),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
      child: LayoutBuilder(
        builder: (context, box) =>
            box.maxWidth < MediaQuery.textScalerOf(context).scale(320)
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      names,
                      Wrap(alignment: WrapAlignment.end, children: actions),
                    ],
                  )
                : Row(children: [Expanded(child: names), ...actions]),
      ),
    );
  }
}
