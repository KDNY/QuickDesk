import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../l10n/app_strings.dart';

/// Reads a business key from the QR code on the admin page or in the email to
/// the business. Pops with the key; other codes are ignored with a hint.
class ScanKeyPage extends StatefulWidget {
  const ScanKeyPage({super.key});

  static Future<String?> open(BuildContext context) => Navigator.of(context)
      .push<String>(MaterialPageRoute(builder: (_) => const ScanKeyPage()));

  /// The key a code holds, or null when it is some other code. The server's
  /// first key can be older than the dsk_ prefix.
  static String? keyIn(String? code) {
    final text = code?.trim() ?? '';
    return RegExp(r'^(dsk_)?[0-9a-f]{48}$').hasMatch(text) ? text : null;
  }

  @override
  State<ScanKeyPage> createState() => _ScanKeyPageState();
}

class _ScanKeyPageState extends State<ScanKeyPage> with WidgetsBindingObserver {
  final _camera = MobileScannerController(formats: [BarcodeFormat.qrCode]);
  var _facing = CameraFacing.back;
  var _wrongCode = false;
  var _done = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _camera.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Asking for the permission also pauses the app; leave that start alone.
    if (!_camera.value.hasCameraPermission) return;
    if (state == AppLifecycleState.resumed) _start();
    if (state == AppLifecycleState.inactive) _camera.stop();
  }

  Future<void> _start() async {
    if (!_camera.value.isStarting) {
      await _camera.start(cameraDirection: _facing);
    }
  }

  /// Counter tablets often stand with the back camera against a wall.
  Future<void> _switchCamera() async {
    if (_camera.value.isStarting) return;
    _facing = _facing == CameraFacing.back
        ? CameraFacing.front
        : CameraFacing.back;
    await _camera.stop();
    if (mounted) await _start();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_done || !mounted || capture.barcodes.isEmpty) return;
    for (final code in capture.barcodes) {
      final key = ScanKeyPage.keyIn(code.rawValue);
      if (key != null) {
        _done = true;
        Navigator.of(context).pop(key);
        return;
      }
    }
    if (!_wrongCode) setState(() => _wrongCode = true);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(L10n.t('scan.title')),
      actions: [
        IconButton(
          icon: const Icon(Icons.cameraswitch_outlined),
          tooltip: L10n.t('scan.switchCamera'),
          onPressed: _switchCamera,
        ),
      ],
    ),
    body: Column(
      children: [
        Expanded(
          child: MobileScanner(
            controller: _camera,
            onDetect: _onDetect,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      L10n.t(
                        error.errorCode ==
                                MobileScannerErrorCode.permissionDenied
                            ? 'scan.noPermission'
                            : 'scan.noCamera',
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    FilledButton.tonal(
                      onPressed: _start,
                      child: Text(L10n.t('scan.retry')),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              L10n.t(_wrongCode ? 'scan.wrongCode' : 'scan.hint'),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ],
    ),
  );
}
