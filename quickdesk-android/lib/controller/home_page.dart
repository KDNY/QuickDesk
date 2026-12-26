/// home_page.dart - Remote Support, Screen Wall, Receive Support and Account
library;

import 'package:flutter/material.dart';

import '../account/account_hub.dart';
import '../account/account_page.dart';
import '../core/platform_support.dart';
import '../l10n/app_strings.dart';
import '../l10n/locale_controller.dart';
import 'clients/clients_page.dart';
import 'host_page.dart';
import 'wall/screen_wall_page.dart';
import '../store_pictures.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.hub, this.start = 0});
  final int start;

  /// For tests; otherwise the page makes its own.
  final AccountHub? hub;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const _wall = 1;
  static const _receive = 2;
  static const _account = 3;
  late int _index = widget.start;
  late final AccountHub _hub = widget.hub ?? AccountHub();

  @override
  void dispose() {
    if (widget.hub == null) _hub.dispose();
    super.dispose();
  }

  void _signIn() => setState(() => _index = _account);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _hub,
        builder: (context, _) => _page(context),
      );

  Widget _page(BuildContext context) {
    // The business can turn the Devices view off.
    final wall = _hub.account?.features.devicesView ?? true;
    if (!wall && _index == _wall) _index = 0;
    final tabs = [
      0,
      if (wall) _wall,
      if (canReceiveSupport) _receive,
      _account,
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(
          L10n.t(
            const [
              'home.remoteTitle',
              'home.wallTitle',
              'home.receiveTitle',
              'account.title',
            ][_index],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => LocaleController.instance.toggle(),
            child: Text(
              L10n.locale == AppLocale.zh ? 'EN' : '中',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        // IndexedStack 保活页面：被控页在切走后仍保持会话
        child: IndexedStack(
          index: _index,
          children: [
            ClientsPage(hub: _hub, onSignIn: _signIn),
            ScreenWallPage(
              hub: _hub,
              visible: _index == _wall,
              onSignIn: _signIn,
              newPreview: DemoPreview.new,
            ),
            if (canReceiveSupport) const HostPage() else const SizedBox(),
            AccountPage(hub: _hub),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tabs.indexOf(_index),
        onDestinationSelected: (i) => setState(() => _index = tabs[i]),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.support_agent),
            label: L10n.t('home.remote'),
          ),
          if (wall)
            NavigationDestination(
              icon: const Icon(Icons.grid_view),
              label: L10n.t('home.wall'),
            ),
          if (canReceiveSupport)
            NavigationDestination(
              icon: const Icon(Icons.smartphone_outlined),
              label: L10n.t('home.receive'),
            ),
          NavigationDestination(
            icon: const Icon(Icons.person_outline),
            label: L10n.t('account.title'),
          ),
        ],
      ),
    );
  }
}
