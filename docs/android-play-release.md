# Releasing the Google Play app

The Google Play app (`com.dialpos.support`) is the Flutter app in `quickdesk-android`, built to give support only, like the
iPhone app. Devices that receive support keep the app from the download page (`com.quickcoder.quickdesk_android`). They are
two separate apps and can be on one device together.

Google Play does not allow two things the full app does: AI tools that act through the accessibility service, and installing
updates from outside Google Play. The Play app has no code for them, and none for screen capture or device owner either.

## Build it

```
flutter build appbundle --release --dart-define=SUPPORT_ONLY=true --build-name=<version> --build-number=<number>
```

- `SUPPORT_ONLY=true` is the only switch. The Dart code hides the Receive tab and Register, and `android/app/build.gradle.kts`
  reads the same setting to use `android/app/src/play` and the Play app ID.
- The version is the first three numbers of the `version` file. Every upload needs a higher build number.
- The file is `build/app/outputs/bundle/release/app-release.aab`, signed with the key in `android/key.properties`. For Play
  that is only the upload key: Google signs the app people install with its own key.
- Low on memory? Set `GRADLE_OPTS=-Dorg.gradle.jvmargs=-Xmx3g` first; the default asks for 8 GB.
- Without the Android command-line tools, Flutter ends with "failed to strip debug symbols" although the file is good. A build
  that really failed leaves the previous file in place, so check that the version code is the new one.

## Check before an upload

The app must ask for none of these: accessibility service, `SYSTEM_ALERT_WINDOW`, `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`,
`REQUEST_INSTALL_PACKAGES`, `RECEIVE_BOOT_COMPLETED`, any `FOREGROUND_SERVICE`, device admin, Shizuku.
