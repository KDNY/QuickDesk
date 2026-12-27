/// The notices of QuickDesk, Chromium and WebRTC for the licenses page. Flutter adds those of the packages.
/// The file is written by scripts/third_party_licenses.py.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Every component has its name between two lines of "=".
Iterable<LicenseEntry> parseThirdPartyLicenses(String text) sync* {
  final parts = text.replaceAll('\r\n', '\n').split('${'=' * 80}\n');
  for (var i = 1; i + 1 < parts.length; i += 2) {
    yield LicenseEntryWithLineBreaks([parts[i].trim()], parts[i + 1].trim());
  }
}

void registerThirdPartyLicenses() => LicenseRegistry.addLicense(() async* {
  yield* Stream.fromIterable(
    parseThirdPartyLicenses(
      await rootBundle.loadString('assets/THIRD_PARTY_LICENSES'),
    ),
  );
});
