/// platform_support.dart - what this kind of device can do.
library;

import 'package:flutter/foundation.dart';

/// The Google Play app only gives support: Play allows neither the AI tools nor our own updates. The same setting makes
/// android/app/build.gradle.kts leave the Android code for receiving support out of the app (docs/android-play-release.md).
const supportOnly = bool.fromEnvironment('SUPPORT_ONLY');

/// iPhones and iPads only give support. iOS lets no app put taps into other apps, so they can't receive it.
bool get canReceiveSupport => !supportOnly && defaultTargetPlatform != TargetPlatform.iOS;

/// Apple and Google want an app that makes accounts to delete them too. There the business hands out the account.
bool get canCreateAccount => !supportOnly && defaultTargetPlatform != TargetPlatform.iOS;
