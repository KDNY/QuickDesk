/// platform_support.dart - what this kind of device can do.
library;

import 'package:flutter/foundation.dart';

/// iPhones and iPads only give support. iOS lets no app put taps into other apps, so they can't receive it.
bool get canReceiveSupport => defaultTargetPlatform != TargetPlatform.iOS;
