import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:quickdesk_android/account/scan_key_page.dart';
import 'package:quickdesk_android/account/server_settings_card.dart';
import 'package:quickdesk_android/core/app_settings.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A camera that "sees" whatever the test adds to [codes].
class _Camera extends MobileScannerPlatform {
  final codes = StreamController<BarcodeCapture?>.broadcast();
  final starts = <CameraFacing>[];
  MobileScannerException? failure;

  void see(String text) =>
      codes.add(BarcodeCapture(barcodes: [Barcode(rawValue: text)]));

  @override
  Stream<BarcodeCapture?> get barcodesStream => codes.stream;
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Widget buildCameraView() => const SizedBox.expand();
  @override
  Future<MobileScannerViewAttributes> start(StartOptions startOptions) async {
    starts.add(startOptions.cameraDirection);
    if (failure case final e?) throw e;
    return MobileScannerViewAttributes(
      cameraDirection: startOptions.cameraDirection,
      currentTorchMode: TorchState.unavailable,
      size: const Size(640, 480),
      numberOfCameras: 2,
    );
  }

  @override
  Future<void> stop({bool force = false}) async {}
  @override
  Future<void> updateScanWindow(Rect? window) async {}
  @override
  Future<void> dispose() async {}
}

final _key = 'dsk_${'0a' * 24}';

void main() {
  late _Camera camera;

  setUp(() {
    L10n.locale = AppLocale.en;
    SharedPreferences.setMockInitialValues({'api_key': 'old'});
    MobileScannerPlatform.instance = camera = _Camera();
  });

  Future<void> openScanner(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ServerSettingsCard(
            settings: AppSettings(
              signalingUrl: kDefaultSignalingUrl,
              apiKey: '',
              lastDeviceId: '',
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    expect(find.byType(ScanKeyPage), findsOneWidget);
  }

  test('only a whole business key counts', () {
    expect(ScanKeyPage.keyIn(' $_key\n'), _key);
    expect(ScanKeyPage.keyIn('0a' * 24), '0a' * 24);
    for (final other in [null, '', 'dsk_', 'https://example.com', '$_key!']) {
      expect(ScanKeyPage.keyIn(other), isNull);
    }
  });

  testWidgets('a scanned key is saved, another code is not', (tester) async {
    await openScanner(tester);

    camera.see('https://example.com/menu');
    await tester.pumpAndSettle();
    expect(find.textContaining('not a DialPOS Support key'), findsOneWidget);
    expect((await AppSettings.load()).apiKey, 'old');

    // The camera reports the same code many times a second.
    camera.see(_key);
    camera.see(_key);
    await tester.pumpAndSettle();
    expect(find.byType(ServerSettingsCard), findsOneWidget);
    expect(find.text('Server settings saved'), findsOneWidget);
    expect((await AppSettings.load()).apiKey, _key);
  });

  testWidgets('without the camera permission it says so and can retry', (
    tester,
  ) async {
    camera.failure = const MobileScannerException(
      errorCode: MobileScannerErrorCode.permissionDenied,
    );
    await openScanner(tester);
    expect(find.textContaining('needs the camera'), findsOneWidget);

    camera.failure = null;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.textContaining('needs the camera'), findsNothing);
  });

  testWidgets('can use the front camera', (tester) async {
    await openScanner(tester);
    await tester.tap(find.byTooltip('Switch camera'));
    await tester.pumpAndSettle();
    expect(camera.starts, [CameraFacing.back, CameraFacing.front]);
  });
}
