/// connect_page.dart - connect to any device with its Device ID and access code
library;

import 'package:flutter/material.dart';

import '../account/account_hub.dart';
import '../account/client_rows.dart';
import '../core/app_settings.dart';
import '../host/host_runtime.dart';
import '../l10n/app_strings.dart';
import 'clients/client_actions.dart';
import 'connection_store.dart';
import 'remote/remote_launcher.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, required this.hub, this.open = openRemoteSession});
  final AccountHub hub;
  final RemoteOpener open;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final _deviceIdCtrl = TextEditingController();
  final _accessCodeCtrl = TextEditingController();
  bool _connecting = false;
  String? _error;

  final ConnectionStore _store = ConnectionStore();
  List<ConnectionEntry> _entries = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final settings = await AppSettings.load();
    if (!mounted) return;
    _deviceIdCtrl.text = settings.lastDeviceId;
    await _loadHistory();
  }

  Future<void> _loadHistory() async {
    final entries = await _store.loadSorted();
    if (!mounted) return;
    setState(() => _entries = entries);
  }

  /// Names from the account, for devices it knows.
  Map<String, String> get _names {
    final devices = widget.hub.isLoggedIn ? widget.hub.devices : null;
    if (devices == null) return const {};
    return {
      for (final row in favoriteRows(devices.favorites, devices.devices))
        row.deviceId: row.title,
      for (final row in clientRows(devices.devices)) row.deviceId: row.title,
    };
  }

  Future<void> _connect() async {
    if (_connecting) return;
    final deviceId = _deviceIdCtrl.text.replaceAll(RegExp(r'\s'), '');
    final accessCode = _accessCodeCtrl.text.trim();
    final error = deviceId.isEmpty || accessCode.isEmpty
        ? 'connect.needIdAndCode'
        : deviceId == HostRuntime.instance.status.value.deviceId
            ? 'clients.ownDevice'
            : null;
    if (error != null) {
      setState(() => _error = L10n.t(error));
      return;
    }

    setState(() {
      _connecting = true;
      _error = null;
    });
    try {
      await AppSettings.saveLastDeviceId(deviceId);
      if (!mounted) return;
      await widget.open(
        context,
        deviceId: deviceId,
        accessCode: accessCode,
        title: _names[deviceId] ?? deviceId,
      );
      await _loadHistory();
    } catch (e) {
      if (mounted) {
        setState(() => _error = connectFailureText(connectFailureCode(e)));
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(L10n.t('clients.connectById'))),
        body: SafeArea(
          child: ListenableBuilder(
            listenable: widget.hub,
            builder: (context, _) => Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: _form(context),
              ),
            ),
          ),
        ),
      );

  Widget _form(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final names = _names;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
      children: [
        TextField(
          key: const Key('connect-device-id'),
          controller: _deviceIdCtrl,
          keyboardType: TextInputType.number,
          style: const TextStyle(
            letterSpacing: 1.5,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
          decoration: InputDecoration(
            labelText: L10n.t('connect.deviceId'),
            hintText: L10n.t('connect.deviceIdHint'),
            prefixIcon: const Icon(Icons.tag),
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          key: const Key('connect-access-code'),
          controller: _accessCodeCtrl,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: L10n.t('connect.accessCode'),
            prefixIcon: const Icon(Icons.password),
          ),
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: _connecting ? null : _connect,
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 16),
          ),
          icon: _connecting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.cast_connected),
          label: Text(L10n.t('connect.connect')),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Semantics(
            liveRegion: true,
            child: Text(_error!, style: TextStyle(color: scheme.error)),
          ),
        ],
        if (_entries.isNotEmpty) ...[
          const SizedBox(height: 28),
          Text(
            L10n.t('connect.recentAndFav'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                for (final entry in _entries)
                  _buildHistoryTile(context, entry, names),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildHistoryTile(
    BuildContext context,
    ConnectionEntry e,
    Map<String, String> names,
  ) {
    final name = names[e.deviceId] ?? (e.name.isNotEmpty ? e.name : e.deviceId);
    // Signed in, the star is the account's favorite, the same on every client.
    final hub = widget.hub;
    final favorite = hub.isLoggedIn
        ? hub.devices!.favorites.any((f) => f['device_id'] == e.deviceId)
        : e.favorite;
    return Dismissible(
      key: ValueKey(e.deviceId),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        color: Theme.of(context).colorScheme.errorContainer,
        child: const Icon(Icons.delete_outline),
      ),
      onDismissed: (_) async {
        setState(() => _entries.remove(e));
        await _store.remove(e.deviceId);
      },
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: IconButton(
          icon: Icon(
            favorite ? Icons.star : Icons.star_border,
            color: favorite ? Colors.amber.shade700 : null,
          ),
          tooltip: L10n.t(favorite ? 'connect.unfavorite' : 'connect.favorite'),
          onPressed: () async {
            if (hub.isLoggedIn) {
              await ClientActions(hub).toggleFavorite(
                context,
                e.deviceId,
                favorite: favorite,
              );
            } else {
              await _store.toggleFavorite(e.deviceId);
              await _loadHistory();
            }
          },
        ),
        title: Text(name),
        subtitle: name != e.deviceId ? Text(e.deviceId) : null,
        onTap: () {
          _deviceIdCtrl.text = e.deviceId;
          _accessCodeCtrl.clear();
          FocusScope.of(context).requestFocus(FocusNode());
        },
      ),
    );
  }

  @override
  void dispose() {
    _deviceIdCtrl.dispose();
    _accessCodeCtrl.dispose();
    super.dispose();
  }
}
