import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:quickdesk_android/account/account_hub.dart';
import 'package:quickdesk_android/account/account_service.dart';
import 'package:quickdesk_android/account/device_service.dart';
import 'package:quickdesk_android/api/signaling_api.dart';
import 'package:quickdesk_android/controller/clients/clients_page.dart';
import 'package:quickdesk_android/controller/remote/remote_launcher.dart';
import 'package:quickdesk_android/controller/wall/screen_wall_page.dart';
import 'package:quickdesk_android/controller/wall/wall_preview.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Account extends AccountService {
  _Account() : super(signalingUrl: 'wss://example.test');
  bool signedIn = true;
  int epoch = 1;
  @override
  bool get isLoggedIn => signedIn;
  @override
  int get sessionEpoch => epoch;
  @override
  String get username => 'alice';
  @override
  Future<void> initialize() async {}
  void signOut() {
    signedIn = false;
    epoch++;
    notifyListeners();
  }

  void switchUser() {
    epoch++;
    notifyListeners();
  }
}

Map<String, dynamic> _row(
  String id,
  String restaurant,
  String station, {
  bool online = false,
  bool loggedIn = true,
}) =>
    {
      'device_id': id,
      'restaurant_name': restaurant,
      'station_name': station,
      'online': online,
      'logged_in': loggedIn,
    };

class _Devices extends DeviceService {
  _Devices(super.account) {
    syncConnected = true;
  }
  List<Map<String, dynamic>> rows = [
    _row('100000001', 'PURE Thai', 'Main POS', online: true),
    _row('100000002', 'PURE Thai', 'Kitchen'),
    _row('100000003', 'Noodle Bar', 'Front', online: true, loggedIn: false),
  ];
  List<Map<String, dynamic>> starred = [
    {'device_id': '100000001', 'device_name': ''},
  ];
  final calls = <String>[];
  Object? bindError, renameError;

  void live(bool value) {
    syncConnected = value;
    notifyListeners();
  }

  void drop(String id) {
    rows.removeWhere((row) => row['device_id'] == id);
    notifyListeners();
  }

  @override
  List<Map<String, dynamic>> get devices => rows;
  @override
  List<Map<String, dynamic>> get favorites => starred;
  @override
  void start() {}
  @override
  Future<void> refresh() async {}
  @override
  Future<String> accessCode(String id) async {
    calls.add('code $id');
    return 'account-code';
  }

  @override
  Future<void> bind(String id, {String? accessCode}) async {
    if (bindError != null) throw bindError!;
    calls.add('bind $id $accessCode');
  }

  @override
  Future<void> rename(String id, {String? restaurant, String? station}) async {
    if (renameError != null) throw renameError!;
    calls.add('rename $id $restaurant $station');
  }

  @override
  Future<void> unbind(String id) async => calls.add('unbind $id');
  @override
  Future<void> addFavorite(String id, {String name = ''}) async =>
      calls.add('star $id');
  @override
  Future<void> removeFavorite(String id) async => calls.add('unstar $id');
}

class _Preview extends WallPreview {
  _Preview(this.id);
  final String id;
  String? code;
  bool stopped = false;
  @override
  WallPreviewState state = WallPreviewState.connecting;
  @override
  String get failure => '';
  @override
  RTCVideoRenderer? get renderer => null;
  @override
  Future<void> start(String accessCode) async => code = accessCode;
  @override
  void dispose() {
    stopped = true;
    super.dispose();
  }
}

void main() {
  late _Account account;
  late _Devices devices;
  late AccountHub hub;
  final opened = <(String, String, String, bool Function()?)>[];
  Object? openError;

  Future<void> open(
    BuildContext context, {
    required String deviceId,
    required String accessCode,
    required String title,
    Listenable? authority,
    bool Function()? authorized,
  }) async {
    if (openError != null) throw openError!;
    opened.add((deviceId, accessCode, title, authorized));
  }

  setUp(() {
    L10n.locale = AppLocale.en;
    SharedPreferences.setMockInitialValues({
      'signaling_url': 'wss://example.test',
    });
    opened.clear();
    openError = null;
    account = _Account();
    devices = _Devices(account);
    hub = AccountHub(account: account, devices: devices);
  });
  tearDown(() {
    hub.dispose();
    devices.dispose();
    account.dispose();
  });

  Future<void> show(WidgetTester tester, Widget page, {Size? size}) async {
    tester.view.physicalSize = size ?? const Size(400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: page)));
    // The hub started in setUp, outside the test's fake time.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }

  Widget clients() => ClientsPage(hub: hub, onSignIn: () {}, open: open);
  Finder tile(String id) => find.byKey(ValueKey(id));
  Finder connect(String id) => find.descendant(
        of: tile(id),
        matching: find.widgetWithText(FilledButton, 'Connect'),
      );

  testWidgets('totals, groups and search', (tester) async {
    await show(tester, clients());
    expect(find.text('3'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    final noodle = tester.getTopLeft(find.text('Noodle Bar')).dy;
    expect(noodle, lessThan(tester.getTopLeft(find.text('PURE Thai')).dy));
    await tester.enterText(find.byKey(const Key('clients-search')), 'kitchen');
    await tester.pump();
    expect(tile('100000002'), findsOneWidget);
    expect(tile('100000001'), findsNothing);
    expect(find.text('3'), findsOneWidget); // totals stay for all devices
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pump();
    await tester.tap(find.text('Favorites'));
    await tester.pump();
    expect(tile('100000001'), findsOneWidget);
    expect(tile('100000003'), findsNothing);
  });

  testWidgets('without live presence every status is unknown', (tester) async {
    await show(tester, clients());
    expect(tester.widget<FilledButton>(connect('100000002')).onPressed, isNull);
    devices.live(false);
    await tester.pump();
    expect(find.text('Status unknown'), findsNWidgets(3));
    expect(
      tester.widget<FilledButton>(connect('100000002')).onPressed,
      isNotNull, // the server decides
    );
  });

  testWidgets('connects with the account code; access can be withdrawn', (
    tester,
  ) async {
    await show(tester, clients());
    await tester.tap(connect('100000001'));
    await tester.pump();
    final (id, code, title, authorized) = opened.single;
    expect((id, code), ('100000001', 'account-code'));
    expect(title, 'PURE Thai · Main POS');
    expect(authorized!(), isTrue);
    devices.live(false);
    expect(authorized(), isTrue); // a bad link must not end the session
    devices
      ..live(true)
      ..drop('100000001');
    expect(authorized(), isFalse);
    await tester.pumpAndSettle();
  });

  testWidgets('a device that is signed out needs its code typed', (
    tester,
  ) async {
    await show(tester, clients());
    await tester.tap(connect('100000003'));
    await tester.pump(); // the row shows progress, so nothing settles
    await tester.pump(const Duration(seconds: 1));
    expect(devices.calls, isEmpty);
    expect(opened, isEmpty);
    await tester.enterText(
      find.byKey(const Key('client-access-code')),
      'typed',
    );
    await tester.tap(find.byKey(const Key('client-dialog-submit')));
    await tester.pumpAndSettle();
    expect(opened.single.$2, 'typed');
  });

  testWidgets('a refused code is explained', (tester) async {
    openError = SignalingApiException(403, 'INVALID_CODE', 'x');
    await show(tester, clients());
    await tester.tap(connect('100000001'));
    await tester.pumpAndSettle();
    expect(find.text(connectFailureText('INVALID_CODE')), findsOneWidget);
  });

  testWidgets('add a client: checks the ID, sends the code, shows refusals', (
    tester,
  ) async {
    await show(tester, clients());
    await tester.tap(find.text('Add Client'));
    await tester.pumpAndSettle();
    final id = find.byKey(const Key('client-device-id'));
    final code = find.byKey(const Key('client-access-code'));
    final submit = find.byKey(const Key('client-dialog-submit'));
    await tester.enterText(id, '123');
    await tester.enterText(code, 'secret');
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.text('A Device ID has 9 digits'), findsOneWidget);
    await tester.enterText(id, '200 000 001');
    devices.bindError = const AccountException(403, 'INVALID_CODE', 'x');
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.text(connectFailureText('INVALID_CODE')), findsOneWidget);
    devices.bindError = null;
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(devices.calls, ['bind 200000001 secret']);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('add a client with names: saved after adding, can be retried', (
    tester,
  ) async {
    await show(tester, clients());
    await tester.tap(find.text('Add Client'));
    await tester.pumpAndSettle();
    final submit = find.byKey(const Key('client-dialog-submit'));
    Future<void> type(String key, String text) =>
        tester.enterText(find.byKey(Key(key)), text);
    await type('client-device-id', '200000001');
    await type('client-access-code', 'secret');
    await type('client-station', ' Server ');
    devices.renameError = const AccountException(0, 'NETWORK', 'x');
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.textContaining('was added, but'), findsOneWidget);
    expect(devices.calls, ['bind 200000001 secret']);
    devices.renameError = null;
    await type('client-restaurant', 'Golden Wok');
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(devices.calls.last, 'rename 200000001 Golden Wok Server');
    expect(find.byType(AlertDialog), findsNothing);
  });

  Future<void> menu(WidgetTester tester, String id, String item) async {
    await tester.tap(
      find.descendant(of: tile(id), matching: find.byTooltip('More')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(item));
    await tester.pumpAndSettle();
  }

  testWidgets('edit sends only the changed name; delete asks first', (
    tester,
  ) async {
    await show(tester, clients());
    await menu(tester, '100000002', 'Edit');
    expect(find.text('Business Name'), findsOneWidget);
    expect(find.text('Station Name'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('client-station')), 'Wok');
    await tester.tap(find.byKey(const Key('client-dialog-submit')));
    await tester.pumpAndSettle();
    expect(devices.calls, ['rename 100000002 null Wok']);
    devices.calls.clear();
    await menu(tester, '100000002', 'Delete');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(devices.calls, isEmpty);
    await menu(tester, '100000002', 'Delete');
    await tester.tap(find.byKey(const Key('client-dialog-submit')));
    await tester.pumpAndSettle();
    expect(devices.calls, ['unbind 100000002']);
  });

  testWidgets('an open dialog never acts for another account', (tester) async {
    await show(tester, clients());
    await menu(tester, '100000002', 'Delete');
    account.switchUser();
    await tester.pump();
    await tester.tap(find.byKey(const Key('client-dialog-submit')));
    await tester.pumpAndSettle();
    expect(devices.calls, isEmpty);
  });

  testWidgets('signed out: no devices, only sign-in and Device ID', (
    tester,
  ) async {
    await show(tester, clients());
    account.signOut();
    await tester.pump();
    expect(find.text('PURE Thai'), findsNothing);
    expect(find.text('Connect by Device ID'), findsOneWidget);
  });

  testWidgets('fits a small phone with large text', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: Scaffold(body: clients()),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  group('screen wall', () {
    final previews = <_Preview>[];
    setUp(previews.clear);

    Widget wall({bool visible = true}) => ScreenWallPage(
          hub: hub,
          visible: visible,
          onSignIn: () {},
          open: open,
          newPreview: (id) {
            final preview = _Preview(id);
            previews.add(preview);
            return preview;
          },
        );

    Future<void> startAll(WidgetTester tester) async {
      await tester.tap(find.text('Preview online devices'));
      for (var i = 0; i < 10; i++) {
        await tester.pump();
      }
    }

    testWidgets('previews online devices that need no typed code', (
      tester,
    ) async {
      await show(tester, wall());
      expect(previews, isEmpty); // nothing starts by itself
      await startAll(tester);
      // 100000002 is offline, 100000003 is signed out on the device.
      expect(previews.single.id, '100000001');
      expect(previews.single.code, 'account-code');
      await tester.tap(find.byTooltip('Stop preview'));
      await tester.pump();
      expect(previews.single.stopped, isTrue);
    });

    testWidgets('never more than the limit, nor longer than the timeout', (
      tester,
    ) async {
      devices.rows = [
        for (var i = 1; i <= 6; i++)
          _row('10000000$i', 'R', 'S$i', online: true),
      ];
      await show(tester, wall(), size: const Size(800, 1400));
      await startAll(tester);
      expect(previews, hasLength(kMaxWallPreviews));
      await tester.tap(find.text('Preview').first);
      await tester.pump();
      expect(previews, hasLength(kMaxWallPreviews));
      expect(find.text('Up to 4 previews at a time'), findsOneWidget);
      await tester.pump(kWallTimeout);
      expect(previews.every((p) => p.stopped), isTrue);
      await tester.pumpAndSettle();
    });

    testWidgets('stops when hidden, signed out or removed', (tester) async {
      await show(tester, wall());
      await startAll(tester);
      await show(tester, wall(visible: false));
      expect(previews.last.stopped, isTrue);

      await show(tester, wall());
      await startAll(tester);
      expect(previews.last.stopped, isFalse);
      devices.drop('100000001');
      expect(previews.last.stopped, isTrue);

      devices.rows = [_row('100000001', 'R', 'S', online: true)];
      devices.live(true);
      await tester.pump();
      await startAll(tester);
      expect(previews.last.stopped, isFalse);
      account.signOut();
      expect(previews.last.stopped, isTrue);
      await tester.pump();
    });

    testWidgets('a tap takes control; the preview pauses and comes back', (
      tester,
    ) async {
      await show(tester, wall());
      await startAll(tester);
      await tester.tap(find.text('Main POS'));
      for (var i = 0; i < 10; i++) {
        await tester.pump();
      }
      expect(previews.first.stopped, isTrue);
      expect(opened.single.$1, '100000001');
      expect(previews, hasLength(2));
      expect(previews.last.stopped, isFalse);
    });
  });

  test('raw errors never reach the user or the log', () {
    expect(
      connectFailureCode(Exception('https://host/?code=1')),
      'NETWORK_ERROR',
    );
    expect(
      connectFailureCode(SignalingApiException(429, 'X', '')),
      'TOO_MANY_ATTEMPTS',
    );
  });
}
