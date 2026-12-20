import 'package:flutter/material.dart';

import '../core/app_settings.dart';
import '../l10n/app_strings.dart';
import 'scan_key_page.dart';

/// The server this device uses, for supporting others and for being supported.
class ServerSettingsCard extends StatefulWidget {
  const ServerSettingsCard({super.key, required this.settings});
  final AppSettings settings;

  @override
  State<ServerSettingsCard> createState() => _ServerSettingsCardState();
}

class _ServerSettingsCardState extends State<ServerSettingsCard> {
  late final _url = TextEditingController(text: widget.settings.signalingUrl);
  late final _apiKey = TextEditingController(text: widget.settings.apiKey);

  @override
  void dispose() {
    _url.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final messenger = ScaffoldMessenger.of(context);
    var message = 'connect.secureServerRequired';
    if (AppSettings.isSecureSignalingUrl(_url.text)) {
      await AppSettings.save(signalingUrl: _url.text, apiKey: _apiKey.text);
      message = 'account.saved';
    }
    messenger.showSnackBar(SnackBar(content: Text(L10n.t(message))));
  }

  /// The scanner only returns a real key, so it is saved right away.
  Future<void> _scan() async {
    final key = await ScanKeyPage.open(context);
    if (key == null || !mounted) return;
    _apiKey.text = key;
    await _save();
  }

  @override
  Widget build(BuildContext context) => Card(
        child: ExpansionTile(
          leading: const Icon(Icons.dns_outlined),
          title: Text(L10n.t('connect.serverSettings')),
          subtitle: Text(
            widget.settings.signalingUrl,
            key: const Key('account-server'),
          ),
          // Without a key the server refuses everything, so ask for it up front.
          initiallyExpanded: widget.settings.apiKey.isEmpty,
          shape: const Border(),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: L10n.t('connect.serverUrl'),
                hintText: kDefaultSignalingUrl,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _apiKey,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: L10n.t('connect.apiKey'),
                suffixIcon: TextButton.icon(
                  onPressed: _scan,
                  icon: const Icon(Icons.qr_code_scanner),
                  label: Text(L10n.t('scan.button')),
                ),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: _save,
              child: Text(L10n.t('account.save')),
            ),
          ],
        ),
      );
}
