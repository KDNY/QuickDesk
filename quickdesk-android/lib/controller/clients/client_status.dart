/// Pieces the client list and the Screen Wall share.
library;

import 'package:flutter/material.dart';

import '../../account/account_hub.dart';
import '../../account/client_rows.dart';
import '../../l10n/app_strings.dart';

String clientStatusText(ClientStatus status) => L10n.t(
      switch (status) {
        ClientStatus.online => 'account.online',
        ClientStatus.offline => 'account.offline',
        ClientStatus.unknown => 'clients.unknown',
      },
    );

/// Always shown next to the status in words, never colour alone.
class StatusDot extends StatelessWidget {
  const StatusDot(this.status, {super.key});
  final ClientStatus status;

  @override
  Widget build(BuildContext context) {
    final outline = Theme.of(context).colorScheme.outline;
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: switch (status) {
          ClientStatus.online => const Color(0xFF2E9E4F),
          ClientStatus.offline => outline,
          ClientStatus.unknown => null,
        },
        border: status == ClientStatus.unknown
            ? Border.all(color: outline, width: 1.5)
            : null,
      ),
    );
  }
}

/// What the account's lists show before sign-in.
class SignedOutView extends StatelessWidget {
  const SignedOutView({
    super.key,
    required this.hub,
    required this.onSignIn,
    this.onConnectById,
  });
  final AccountHub hub;
  final VoidCallback onSignIn;
  final VoidCallback? onConnectById;

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.all(24),
        children: [
          if (hub.busy)
            const LinearProgressIndicator()
          else ...[
            const SizedBox(height: 24),
            Icon(
              Icons.devices_outlined,
              size: 56,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(
              L10n.t('clients.signInTitle'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(L10n.t('clients.signInBody'), textAlign: TextAlign.center),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: onSignIn,
              child: Text(L10n.t('account.login')),
            ),
            if (onConnectById != null) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: onConnectById,
                child: Text(L10n.t('clients.connectById')),
              ),
            ],
          ],
        ],
      );
}
