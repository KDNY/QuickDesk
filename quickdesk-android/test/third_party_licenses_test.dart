import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/core/third_party_licenses.dart';

void main() {
  test('the bundled file lists QuickDesk, Chromium and WebRTC', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final entries = parseThirdPartyLicenses(
      await rootBundle.loadString('assets/THIRD_PARTY_LICENSES'),
    ).toList();
    final names = entries.expand((entry) => entry.packages).join(', ');
    expect(entries.length, greaterThan(20));
    for (final name in ['QuickDesk', 'Chromium', 'WebRTC', 'Shizuku']) {
      expect(names, contains(name));
    }
    String text(LicenseEntry entry) =>
        entry.paragraphs.map((paragraph) => paragraph.text).join(' ');
    expect(text(entries.first), contains('Copyright (c) 2026 Barry'));
    expect(entries.map(text), everyElement(isNotEmpty));
  });
}
