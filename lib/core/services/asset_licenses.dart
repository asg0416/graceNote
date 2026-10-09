import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// Package licenses are collected by Flutter; directly bundled assets need entries.
void registerAssetLicenses() {
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(
      const ['Pretendard'],
      await rootBundle.loadString('assets/licenses/Pretendard-OFL.txt'),
    );
    final license = await rootBundle.loadString(
      'assets/licenses/SEED-Design-LICENSE.txt',
    );
    final notice = await rootBundle.loadString(
      'assets/licenses/SEED-Design-NOTICE.txt',
    );
    yield LicenseEntryWithLineBreaks(
      const ['SEED Design'],
      '$notice\n\n$license',
    );
    yield LicenseEntryWithLineBreaks(
      const ['home_widget 0.10.0'],
      await rootBundle.loadString('assets/licenses/home_widget/LICENSE'),
    );
  });
}
