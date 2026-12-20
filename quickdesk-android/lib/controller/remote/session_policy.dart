/// When a session reconnects, when it ends, and how good its link is.
library;

/// Seconds before each attempt to reconnect: about two minutes in all.
const reconnectDelays = [0, 2, 4, 8, 15, 15, 15, 15, 15, 15, 15];

/// How long one attempt may take; the device can be asked nothing meanwhile.
const reconnectAttemptTimeout = Duration(seconds: 30);

/// A short drop often heals by itself; after this, reconnect.
const interruptionGrace = Duration(seconds: 5);

/// Reconnects count as one streak until a connection has lasted this long.
const stableConnection = Duration(seconds: 10);

/// A session nobody touches ends, so a forgotten phone does not stay connected
/// to a customer's device.
const idleTimeout = Duration(minutes: 15);
const idleWarning = Duration(minutes: 1);

/// False when trying again cannot help: the device or the server refused, rather
/// than the network failing.
bool canRetry(String? failureCode) => !const {
      'INVALID_CODE',
      'DEVICE_NOT_FOUND',
      'FORBIDDEN',
      'KEY_INVALID',
      'KEY_OFF',
      'BUSINESS_OFF',
      'TOO_MANY_ATTEMPTS',
      'AUTH_REJECTED',
      'UNAUTHORIZED',
    }.contains(failureCode);

/// Whether the device ended the session on purpose, with Jingle's [reason], or
/// because its own connection failed.
bool endedOnPurpose(String? reason) =>
    reason == null ||
    const {'success', 'decline', 'cancel', 'expired'}.contains(reason);

enum LinkQuality { unknown, good, fair, poor }

/// From the round-trip time and the video packets lost in the last second.
LinkQuality linkQuality({required int rttMs, required int lostPerSecond}) {
  if (rttMs <= 0) return LinkQuality.unknown;
  if (rttMs >= 400 || lostPerSecond >= 30) return LinkQuality.poor;
  if (rttMs >= 150 || lostPerSecond >= 5) return LinkQuality.fair;
  return LinkQuality.good;
}
