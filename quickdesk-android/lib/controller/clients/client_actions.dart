/// What a technician can do with a listed device, the same from every list.
library;

import 'package:flutter/material.dart';

import '../../account/account_hub.dart';
import '../../account/client_rows.dart';
import '../../l10n/app_strings.dart';
import '../remote/remote_launcher.dart';
import 'client_dialogs.dart';

class ClientActions {
  const ClientActions(this.hub, {this.open = openRemoteSession});
  final AccountHub hub;
  final RemoteOpener open;

  static void message(BuildContext context, String text) =>
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));

  /// The access code this account may use without asking: the one of its own,
  /// signed-in device, or one saved with the favorite. Empty: ask the user.
  Future<String> savedCode(ClientRow row) async {
    if (row.registered && row.signedIn) {
      try {
        return await hub.devices!.accessCode(row.deviceId);
      } on FormatException {
        // The device has not reported a code yet.
      }
    }
    return row.password;
  }

  /// True while [row] may be used by the account signed in now. Read it once, then
  /// call the result: it turns false on sign-out and when the device is removed.
  bool Function() authorization(ClientRow row) {
    final generation = hub.generation;
    final epoch = hub.account!.sessionEpoch;
    return () =>
        hub.isCurrent(generation, epoch) &&
        // Without a connection nobody can say the device was removed: keep going.
        (!row.registered ||
            !hub.live ||
            hub.devices!.devices.any((d) => d['device_id'] == row.deviceId));
  }

  Future<void> connect(BuildContext context, ClientRow row) async {
    if (row.status(live: hub.live) == ClientStatus.offline) {
      message(context, L10n.t('connect.errHostOffline'));
      return;
    }
    final authorized = authorization(row);
    try {
      var code = await savedCode(row);
      if (!authorized() || !context.mounted) return;
      if (code.isEmpty) {
        code = await showDialog<String>(
              context: context,
              builder: (_) => AccessCodeDialog(name: row.title),
            ) ??
            '';
        if (code.isEmpty || !authorized() || !context.mounted) return;
      }
      await open(
        context,
        deviceId: row.deviceId,
        accessCode: code,
        title: row.title,
        authority: hub,
        authorized: authorized,
      );
    } catch (error) {
      if (authorized() && context.mounted) {
        message(context, connectFailureText(connectFailureCode(error)));
      }
    }
    // The session that just ended belongs in the connection logs.
    if (hub.isLoggedIn) await hub.devices?.refresh();
  }

  /// Runs a dialog's action only while the account that opened it is still the
  /// one signed in.
  Future<void> Function(Future<void> Function()) _forThisAccount() {
    final generation = hub.generation;
    final epoch = hub.account!.sessionEpoch;
    return (action) async {
      if (!hub.isCurrent(generation, epoch)) {
        throw StateError('The account changed');
      }
      await action();
    };
  }

  Future<void> add(BuildContext context) async {
    final devices = hub.devices!;
    final run = _forThisAccount();
    final added = await showDialog<bool>(
      context: context,
      builder: (_) => AddClientDialog(
        onAdd: (id, code) => run(() => devices.bind(id, accessCode: code)),
        onName: (id, {restaurant, station}) => run(
          () => devices.rename(id, restaurant: restaurant, station: station),
        ),
      ),
    );
    if (added == true && context.mounted) {
      message(context, L10n.t('clients.added'));
    }
  }

  Future<void> edit(BuildContext context, ClientRow row) {
    final devices = hub.devices!;
    final run = _forThisAccount();
    return showDialog<bool>(
      context: context,
      builder: (_) => EditClientDialog(
        row: row,
        onSave: ({restaurant, station}) => run(
          () => devices.rename(
            row.deviceId,
            restaurant: restaurant,
            station: station,
          ),
        ),
      ),
    );
  }

  Future<void> delete(BuildContext context, ClientRow row) {
    final devices = hub.devices!;
    final run = _forThisAccount();
    return showDialog<bool>(
      context: context,
      builder: (_) => DeleteClientDialog(
        row: row,
        onDelete: () => run(
          () => row.registered
              ? devices.unbind(row.deviceId)
              : devices.removeFavorite(row.deviceId),
        ),
      ),
    );
  }

  Future<void> toggleFavorite(
    BuildContext context,
    String deviceId, {
    required bool favorite,
    String name = '',
  }) async {
    try {
      await (favorite
          ? hub.devices!.removeFavorite(deviceId)
          : hub.devices!.addFavorite(deviceId, name: name));
    } catch (_) {
      if (context.mounted) message(context, L10n.t('account.actionFailed'));
    }
  }
}
