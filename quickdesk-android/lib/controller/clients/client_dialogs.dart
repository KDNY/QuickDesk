/// Add, edit, delete and access-code dialogs of the client lists.
library;

import 'package:flutter/material.dart';

import '../../account/account_service.dart';
import '../../account/client_rows.dart';
import '../../api/business.dart';
import '../../l10n/app_strings.dart';

/// Server limit for restaurant and station names.
const _maxName = 128;

String addClientErrorText(Object error) =>
    refusalText(error is AccountException ? error.code : '') ??
    L10n.t(
      switch (error is AccountException ? error.code : '') {
        'INVALID_CODE' => 'connect.errInvalidCode',
        'DEVICE_NOT_FOUND' => 'clients.errNoDevice',
        'TOO_MANY_ATTEMPTS' || 'RATE_LIMITED' => 'connect.errTooManyAttempts',
        _ => 'clients.errAdd',
      },
    );

/// A dialog whose confirm button runs [submit]; it closes when that succeeds and
/// shows [errorText] when it fails.
class _SubmitDialog extends StatefulWidget {
  const _SubmitDialog({
    required this.title,
    required this.action,
    required this.fields,
    required this.submit,
    required this.errorText,
    this.hint,
  });
  final String title;
  final String action;
  final String? hint;
  final List<Widget> fields;
  final Future<void> Function() submit;
  final String Function(Object error) errorText;

  @override
  State<_SubmitDialog> createState() => _SubmitDialogState();
}

class _SubmitDialogState extends State<_SubmitDialog> {
  final _form = GlobalKey<FormState>();
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.submit();
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = widget.errorText(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final field in widget.fields)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: field,
                  ),
                if (widget.hint != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      widget.hint!,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(L10n.t('common.cancel')),
          ),
          FilledButton(
            key: const Key('client-dialog-submit'),
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(widget.action),
          ),
        ],
      );
}

Widget _codeField(TextEditingController controller, {bool autofocus = false}) =>
    TextFormField(
      key: const Key('client-access-code'),
      controller: controller,
      autofocus: autofocus,
      obscureText: true,
      enableSuggestions: false,
      autocorrect: false,
      decoration: InputDecoration(labelText: L10n.t('connect.accessCode')),
      validator: (value) =>
          (value ?? '').trim().isEmpty ? L10n.t('account.required') : null,
    );

Widget _nameField(Key key, TextEditingController controller, String label) =>
    TextFormField(
      key: key,
      controller: controller,
      maxLength: _maxName,
      decoration: InputDecoration(labelText: L10n.t(label), counterText: ''),
    );

/// The device was added but its names were not saved.
class _NamesNotSaved implements Exception {
  const _NamesNotSaved();
}

class AddClientDialog extends StatefulWidget {
  const AddClientDialog({
    super.key,
    required this.onAdd,
    required this.onName,
  });
  final Future<void> Function(String deviceId, String accessCode) onAdd;

  /// Runs after [onAdd], with only the names that were typed.
  final Future<void> Function(
    String deviceId, {
    String? restaurant,
    String? station,
  }) onName;

  @override
  State<AddClientDialog> createState() => _AddClientDialogState();
}

class _AddClientDialogState extends State<AddClientDialog> {
  final _id = TextEditingController();
  final _code = TextEditingController();
  final _restaurant = TextEditingController();
  final _station = TextEditingController();

  String get _deviceId => _id.text.replaceAll(RegExp(r'\s'), '');

  @override
  void dispose() {
    _id.dispose();
    _code.dispose();
    _restaurant.dispose();
    _station.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final id = _deviceId;
    String? typed(TextEditingController field) =>
        field.text.trim().isEmpty ? null : field.text.trim();
    final restaurant = typed(_restaurant);
    final station = typed(_station);
    await widget.onAdd(id, _code.text.trim());
    if (restaurant == null && station == null) return;
    try {
      await widget.onName(id, restaurant: restaurant, station: station);
    } catch (_) {
      throw const _NamesNotSaved();
    }
  }

  @override
  Widget build(BuildContext context) => _SubmitDialog(
        title: L10n.t('clients.add'),
        action: L10n.t('clients.add'),
        hint: L10n.t('clients.addHint'),
        errorText: (error) => error is _NamesNotSaved
            ? L10n.t('clients.errAddNames')
            : addClientErrorText(error),
        submit: _add,
        fields: [
          TextFormField(
            key: const Key('client-device-id'),
            controller: _id,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: L10n.t('connect.deviceId'),
              hintText: L10n.t('connect.deviceIdHint'),
            ),
            validator: (_) => RegExp(r'^\d{9}$').hasMatch(_deviceId)
                ? null
                : L10n.t('clients.idNineDigits'),
          ),
          _codeField(_code),
          _nameField(
            const Key('client-restaurant'),
            _restaurant,
            'clients.restaurantOptional',
          ),
          _nameField(
            const Key('client-station'),
            _station,
            'clients.stationOptional',
          ),
        ],
      );
}

class EditClientDialog extends StatefulWidget {
  const EditClientDialog({super.key, required this.row, required this.onSave});
  final ClientRow row;

  /// Gets only the names that were changed.
  final Future<void> Function({String? restaurant, String? station}) onSave;

  @override
  State<EditClientDialog> createState() => _EditClientDialogState();
}

class _EditClientDialogState extends State<EditClientDialog> {
  late final _restaurant = TextEditingController(text: widget.row.restaurant);
  late final _station = TextEditingController(text: widget.row.station);

  @override
  void dispose() {
    _restaurant.dispose();
    _station.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    String? changed(TextEditingController field, String before) =>
        field.text.trim() == before ? null : field.text.trim();
    final restaurant = changed(_restaurant, widget.row.restaurant);
    final station = changed(_station, widget.row.station);
    if (restaurant == null && station == null) return;
    await widget.onSave(restaurant: restaurant, station: station);
  }

  @override
  Widget build(BuildContext context) => _SubmitDialog(
        title: L10n.t('clients.editTitle', {'id': widget.row.deviceId}),
        action: L10n.t('clients.save'),
        hint: L10n.t('clients.editHint'),
        errorText: (_) => L10n.t('clients.errSave'),
        submit: _save,
        fields: [
          _nameField(
            const Key('client-restaurant'),
            _restaurant,
            'host.restaurantName',
          ),
          _nameField(const Key('client-station'), _station, 'host.stationName'),
        ],
      );
}

class DeleteClientDialog extends StatelessWidget {
  const DeleteClientDialog({
    super.key,
    required this.row,
    required this.onDelete,
  });
  final ClientRow row;
  final Future<void> Function() onDelete;

  @override
  Widget build(BuildContext context) => _SubmitDialog(
        title: L10n.t('clients.deleteTitle', {'name': row.title}),
        action: L10n.t('clients.delete'),
        errorText: (_) => L10n.t('clients.errDelete'),
        submit: onDelete,
        fields: [
          Text(
            L10n.t(
              row.registered
                  ? 'clients.deleteBody'
                  : 'clients.deleteFavoriteBody',
            ),
          ),
        ],
      );
}

/// Asks for the access code for this one connection; it is not saved.
class AccessCodeDialog extends StatefulWidget {
  const AccessCodeDialog({super.key, required this.name});
  final String name;

  @override
  State<AccessCodeDialog> createState() => _AccessCodeDialogState();
}

class _AccessCodeDialogState extends State<AccessCodeDialog> {
  final _form = GlobalKey<FormState>();
  final _code = TextEditingController();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.name),
        content: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(L10n.t('clients.askCode')),
              const SizedBox(height: 12),
              _codeField(_code, autofocus: true),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(L10n.t('common.cancel')),
          ),
          FilledButton(
            key: const Key('client-dialog-submit'),
            onPressed: () {
              if (_form.currentState!.validate()) {
                Navigator.pop(context, _code.text.trim());
              }
            },
            child: Text(L10n.t('connect.connect')),
          ),
        ],
      );
}
