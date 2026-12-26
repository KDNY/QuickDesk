/// Temporary: shows the real screens with made-up devices, for the App Store pictures. SHOT picks the screen.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account/account_hub.dart';
import 'account/account_service.dart';
import 'account/device_service.dart';
import 'controller/connect_page.dart';
import 'controller/home_page.dart';
import 'controller/remote/remote_page.dart';
import 'controller/wall/wall_preview.dart';
import 'theme/app_theme.dart';

class DemoAccount extends AccountService {
  DemoAccount() : super(signalingUrl: 'wss://example.test');
  @override
  bool get isLoggedIn => true;
  @override
  String get username => 'support';
  @override
  Future<void> initialize() async {}
  @override
  Future<void> fetchFeatures() async {}
}

Map<String, dynamic> _row(String id, String place, String station, bool online) => {
      'device_id': id,
      'restaurant_name': place,
      'station_name': station,
      'online': online,
      'logged_in': true,
    };

class DemoDevices extends DeviceService {
  DemoDevices(super.account) {
    syncConnected = true;
  }
  @override
  List<Map<String, dynamic>> get devices => [
        _row('100000001', 'Demo Bistro', 'Main POS', true),
        _row('100000002', 'Demo Bistro', 'Bar POS', true),
        _row('100000003', 'Demo Bistro', 'Office PC', false),
        _row('100000004', 'Sample Noodle House', 'Main POS', true),
        _row('100000005', 'Sample Noodle House', 'Patio POS', false),
      ];
  @override
  List<Map<String, dynamic>> get favorites => [
        {'device_id': '100000001', 'device_name': ''},
      ];
  @override
  void start() {}
  @override
  Future<void> refresh() async {}
  @override
  Future<String> accessCode(String id) async => 'demo';
}

class DemoPreview extends WallPreview {
  DemoPreview(this.id);
  final String id;
  @override
  WallPreviewState state = WallPreviewState.verifying;
  @override
  String get failure => '';
  @override
  RTCVideoRenderer? get renderer => null;
  @override
  Future<void> start(String accessCode) async {
    state = WallPreviewState.live;
    notifyListeners();
  }
}

Widget storePage(String shot, AccountHub hub) => switch (shot) {
      'remote' => RemotePage(
          signalingUrl: 'wss://example.test',
          deviceId: '100000001',
          title: 'Demo Bistro · Main POS',
          accessCode: 'demo',
          signalToken: 'demo',
          iceServers: const [],
        ),
      'connect' => ConnectPage(hub: hub),
      'wall' => HomePage(hub: hub, start: 1),
      _ => HomePage(hub: hub),
    };

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await (await SharedPreferences.getInstance()).setString('last_device_id', '100 000 001');
  final account = DemoAccount();
  final hub = AccountHub(account: account, devices: DemoDevices(account));
  runApp(MaterialApp(
    title: 'DialPOS Support',
    debugShowCheckedModeBanner: false,
    theme: AppTheme.light(),
    home: storePage(Platform.environment['SHOT'] ?? 'list', hub),
  ));
}
