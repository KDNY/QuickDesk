/// Account: server settings, sign-in and what belongs to this device. Account
/// tokens are never transferred to a new server.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/business.dart';
import '../core/platform_support.dart';
import '../host/host_credential_store.dart';
import '../l10n/app_strings.dart';
import 'account_hub.dart';
import 'account_service.dart';
import 'device_service.dart';
import 'server_settings_card.dart';

const kPrivacyPolicyUrl = 'https://dialpos.com/privacy';

class AccountPage extends StatefulWidget {
  const AccountPage({super.key, required this.hub, this.hostStore});
  final AccountHub hub;
  final HostCredentialStore Function(AccountService)? hostStore;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  bool _busy = false;
  String? _error;
  int _generation = 0;

  AccountHub get _hub => widget.hub;

  @override
  void initState() {
    super.initState();
    _generation = _hub.generation;
    _hub.addListener(_changed);
  }

  @override
  void dispose() {
    _hub.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (_generation != _hub.generation) {
        _generation = _hub.generation;
        _busy = false;
        _error = null;
      }
    });
  }

  bool _current(int generation, int epoch) =>
      mounted && _hub.isCurrent(generation, epoch);

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) {
      return;
    }
    final generation = _generation;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted && generation == _generation) {
        setState(
          () => _error = refusalText(e is AccountException ? e.code : '') ?? L10n.t(
            switch (e is AccountException ? e.code : '') {
              'HOST_NOT_READY' => 'account.hostNotReady',
              'LOGOUT_OFFLINE' => 'account.logoutOffline',
              'SECURE_STORAGE' => 'account.storageFailed',
              _ => 'account.actionFailed',
            },
          ),
        );
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _busy = false);
      }
    }
  }

  Future<bool> _confirm(String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(L10n.t('common.cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(L10n.t('account.confirm')),
            ),
          ],
        ),
      ) ??
      false;

  HostCredentialStore _hostStore(AccountService account) =>
      widget.hostStore?.call(account) ??
      HostCredentialStore(
        signalingUrl: account.signalingUrl,
        apiKey: account.apiKey,
      );

  Future<void> _bindHost() => _run(() async {
    final account = _hub.account!;
    final devices = _hub.devices!;
    final generation = _hub.generation;
    final epoch = account.sessionEpoch;
    final store = _hostStore(account);
    final credentials = await store.load();
    if (!_current(generation, epoch)) {
      return;
    }
    if (!credentials.isProvisioned) {
      throw const AccountException(
        0,
        'HOST_NOT_READY',
        'Start this host first.',
      );
    }
    if (!await _confirm(
          L10n.t('account.bindConfirm', {
            'id': credentials.deviceId!,
            'account': account.username,
            'server': account.httpBase,
          }),
        ) ||
        !_current(generation, epoch)) {
      return;
    }
    // Device reprovisioning while the confirmation was open invalidates consent.
    final latest = await store.load();
    if (!_current(generation, epoch) ||
        !latest.isProvisioned ||
        latest.deviceId != credentials.deviceId ||
        latest.deviceUuid != credentials.deviceUuid) {
      return;
    }
    // The server wants the device's own access code as proof of ownership.
    await devices.bind(latest.deviceId!, accessCode: latest.accessCode);
  });

  Future<void> _logout(
    AccountService account,
    int generation,
    int epoch,
  ) async {
    HostCredentials? credentials;
    var hostReadFailed = false;
    try {
      credentials = await _hostStore(account).load();
    } catch (_) {
      hostReadFailed = true;
    }
    if (!_current(generation, epoch)) {
      return;
    }
    // Never block account logout on an unrelated Host Keystore failure.
    // Server checks ownership; DELETE session changes logged_in, not ownership.
    await account.logout(
      deviceId: credentials?.isProvisioned == true
          ? credentials!.deviceId
          : null,
    );
    if (hostReadFailed) {
      throw const AccountException(
        0,
        'LOGOUT_OFFLINE',
        'Signed out, but host session revocation could not be confirmed.',
      );
    }
  }

  Future<void> _openPrivacyPolicy() async {
    if (!await launchUrl(
      Uri.parse(kPrivacyPolicyUrl),
      mode: LaunchMode.externalApplication,
    )) {
      throw Exception('Cannot open $kPrivacyPolicyUrl');
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = _hub.account;
    final devices = _hub.devices;
    final settings = _hub.settings;
    final busy = _busy || _hub.busy;
    final signedIn = _hub.isLoggedIn && devices != null;
    // Once signed in, the device list says for itself whether it loaded.
    final loadError = (signedIn ? null : _hub.error) ?? devices?.error;
    final error =
        _error ??
        (loadError == null
            ? null
            : refusalText(loadError is AccountException ? loadError.code : '') ??
              L10n.t(
                // The server refuses every request without its API key.
                loadError is AccountException && loadError.code == 'FORBIDDEN'
                    ? 'account.error.FORBIDDEN'
                    : 'account.loadFailed',
              ));
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (busy || devices?.loading == true)
              const LinearProgressIndicator(),
            if (error != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_hub.failed && !signedIn && account != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: busy ? null : _hub.restore,
                  child: Text(L10n.t('account.refresh')),
                ),
              ),
            const SizedBox(height: 12),
            if (account != null && !signedIn && !busy)
              AccountLoginForm(
                key: ObjectKey(account),
                account: account,
                onAuthenticated: () async {
                  devices?.start();
                  await devices?.refresh();
                },
              ),
            if (signedIn) ..._signedIn(context, account!, devices, busy),
            const SizedBox(height: 24),
            if (settings != null)
              ServerSettingsCard(
                key: ValueKey((settings.signalingUrl, settings.apiKey)),
                settings: settings,
              ),
            const SizedBox(height: 12),
            // Google Play wants the privacy policy reachable inside the app.
            TextButton(
              key: const Key('account-privacy'),
              onPressed: () => _run(_openPrivacyPolicy),
              child: Text(L10n.t('account.privacyPolicy')),
            ),
            TextButton(
              key: const Key('account-licenses'),
              onPressed: () => showLicensePage(
                context: context,
                applicationName: 'DialPOS Support',
                applicationLegalese: L10n.t('account.publisher'),
              ),
              child: Text(L10n.t('account.licenses')),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _signedIn(
    BuildContext context,
    AccountService account,
    DeviceService devices,
    bool busy,
  ) => [
    Text(account.username, style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 8),
    Wrap(
      spacing: 8,
      children: [
        OutlinedButton.icon(
          key: const Key('account-bind-host'),
          onPressed: busy ? null : _bindHost,
          icon: const Icon(Icons.link),
          label: Text(L10n.t('account.bindHost')),
        ),
        OutlinedButton.icon(
          onPressed: busy ? null : () => _run(devices.refresh),
          icon: const Icon(Icons.refresh),
          label: Text(L10n.t('account.refresh')),
        ),
        TextButton(
          onPressed: busy
              ? null
              : () async {
                  final generation = _hub.generation;
                  final epoch = account.sessionEpoch;
                  if (!await _confirm(L10n.t('account.logoutConfirm')) ||
                      !_current(generation, epoch)) {
                    return;
                  }
                  await _run(() => _logout(account, generation, epoch));
                },
          child: Text(L10n.t('account.logout')),
        ),
      ],
    ),
  ];
}

/// Separate widget keeps form state stable when account/device notifications arrive.
class AccountLoginForm extends StatefulWidget {
  const AccountLoginForm({
    super.key,
    required this.account,
    required this.onAuthenticated,
    this.openUrl,
  });
  final AccountService account;
  final Future<void> Function() onAuthenticated;
  final Future<bool> Function(Uri)? openUrl;
  @override
  State<AccountLoginForm> createState() => _AccountLoginFormState();
}

class _AccountLoginFormState extends State<AccountLoginForm> {
  final _form = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  final _code = TextEditingController();
  String _mode = 'login';
  String? _error;
  bool _busy = false;
  int _seconds = 0;
  Timer? _timer;
  @override
  void dispose() {
    _timer?.cancel();
    for (final c in [_username, _password, _phone, _email, _code]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _required(String? v) =>
      v == null || v.trim().isEmpty ? L10n.t('account.required') : null;
  String _message(Object e) {
    if (e is AccountException) {
      final key = 'account.error.${e.code}';
      final translated = L10n.t(key);
      if (translated != key) {
        return translated;
      }
    }
    return L10n.t('account.actionFailed');
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      switch (_mode) {
        case 'register':
          await widget.account.register(
            username: _username.text.trim(),
            password: _password.text,
            phone: _phone.text.trim(),
            email: _email.text.trim(),
            smsCode: _code.text.trim(),
          );
        case 'sms':
          await widget.account.loginSms(_phone.text.trim(), _code.text.trim());
        default:
          await widget.account.login(_username.text.trim(), _password.text);
      }
      if (!mounted) {
        return;
      }
      _password.clear();
      _code.clear();
      await widget.onAuthenticated();
    } catch (e) {
      if (mounted) {
        setState(() => _error = _message(e));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _sendSms() async {
    if (_busy || _seconds > 0 || _phone.text.trim().isEmpty) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.account.sendSmsCode(
        _phone.text.trim(),
        _mode == 'register' ? 'register' : 'login',
      );
      if (!mounted) {
        return;
      }
      setState(() => _seconds = 60);
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        setState(() => _seconds--);
        if (_seconds <= 0) {
          timer.cancel();
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = _message(e));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _forgotPassword() async {
    if (_busy) {
      return;
    }
    final epoch = widget.account.sessionEpoch;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final uri = await widget.account.passwordResetUri();
      if (!mounted || epoch != widget.account.sessionEpoch) {
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(L10n.t('account.forgotPassword')),
          content: Text(
            L10n.t('account.resetExternal', {'url': uri.toString()}),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(L10n.t('common.cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(L10n.t('account.confirm')),
            ),
          ],
        ),
      );
      if (!mounted ||
          confirmed != true ||
          epoch != widget.account.sessionEpoch) {
        return;
      }
      final opened =
          await (widget.openUrl?.call(uri) ??
              launchUrl(uri, mode: LaunchMode.externalApplication));
      if (!opened) {
        throw const AccountException(
          0,
          'RESET_UNAVAILABLE',
          'Cannot open WebClient.',
        );
      }
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _switch(String mode) => setState(() {
    _mode = mode;
    _error = null;
    _password.clear();
    _code.clear();
    _form.currentState?.reset();
  });
  @override
  Widget build(BuildContext context) => AutofillGroup(
    child: Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            L10n.t(_mode == 'register' ? 'account.register' : 'account.login'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 16),
          if (_mode != 'sms') ...[
            TextFormField(
              key: const Key('account-username'),
              controller: _username,
              enabled: !_busy,
              autocorrect: false,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.username],
              validator: _required,
              decoration: InputDecoration(
                labelText: L10n.t('account.username'),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const Key('account-password'),
              controller: _password,
              enabled: !_busy,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: [
                _mode == 'register'
                    ? AutofillHints.newPassword
                    : AutofillHints.password,
              ],
              validator: (v) {
                if (v == null || v.isEmpty) {
                  return L10n.t('account.required');
                }
                return null;
              },
              onFieldSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: L10n.t('account.password'),
                helperText: _mode == 'register'
                    ? L10n.t('account.passwordRule')
                    : null,
                helperMaxLines: 3,
              ),
            ),
          ],
          if (_mode == 'register' || _mode == 'sms') ...[
            const SizedBox(height: 12),
            TextFormField(
              controller: _phone,
              enabled: !_busy,
              keyboardType: TextInputType.phone,
              autofillHints: const [AutofillHints.telephoneNumber],
              validator: _mode == 'sms' ? _required : null,
              decoration: InputDecoration(
                labelText: L10n.t(
                  _mode == 'sms' ? 'account.phone' : 'account.phoneOptional',
                ),
              ),
            ),
            if (widget.account.smsEnabled) ...[
              const SizedBox(height: 12),
              TextFormField(
                controller: _code,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                autofillHints: const [AutofillHints.oneTimeCode],
                validator: (value) =>
                    _mode == 'sms' || _phone.text.trim().isNotEmpty
                    ? _required(value)
                    : null,
                decoration: InputDecoration(
                  labelText: L10n.t('account.smsCode'),
                ),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: _busy || _seconds > 0 ? null : _sendSms,
                  child: Text(
                    _seconds > 0 ? '${_seconds}s' : L10n.t('account.sendSms'),
                  ),
                ),
              ),
            ],
          ],
          if (_mode == 'register') ...[
            const SizedBox(height: 12),
            TextFormField(
              controller: _email,
              enabled: !_busy,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              decoration: InputDecoration(
                labelText: L10n.t('account.emailOptional'),
              ),
            ),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
          const SizedBox(height: 16),
          FilledButton(
            key: const Key('account-submit'),
            onPressed: _busy ? null : _submit,
            child: Text(
              L10n.t(
                _busy
                    ? 'account.working'
                    : _mode == 'register'
                    ? 'account.register'
                    : 'account.login',
              ),
            ),
          ),
          Wrap(
            spacing: 8,
            children: [
              if (_mode != 'register')
                TextButton(
                  key: const Key('account-forgot-password'),
                  onPressed: _busy ? null : _forgotPassword,
                  child: Text(L10n.t('account.forgotPassword')),
                ),
              if (_mode != 'login')
                TextButton(
                  onPressed: _busy ? null : () => _switch('login'),
                  child: Text(L10n.t('account.passwordLogin')),
                ),
              if (_mode != 'register' &&
                  canCreateAccount &&
                  widget.account.registerEnabled)
                TextButton(
                  onPressed: _busy ? null : () => _switch('register'),
                  child: Text(L10n.t('account.register')),
                ),
              if (_mode != 'sms' && widget.account.smsEnabled)
                TextButton(
                  onPressed: _busy ? null : () => _switch('sms'),
                  child: Text(L10n.t('account.smsLogin')),
                ),
            ],
          ),
        ],
      ),
    ),
  );
}
