/// What the device's business allows, and why its key was refused
/// (SignalingServer/docs/user-api-docs.md §2 and §3.4).
library;

import '../l10n/app_strings.dart';

/// The feature switches of the business that owns a device. They only take
/// features away: nothing here turns on what is off on the device itself.
class DeviceFeatures {
  final bool remoteControl;
  final bool fileTransfer;
  final bool clipboard;
  final bool aiTools;
  final bool devicesView;

  const DeviceFeatures({
    this.remoteControl = true,
    this.fileTransfer = true,
    this.clipboard = true,
    this.aiTools = true,
    this.devicesView = true,
  });

  /// A switch the server doesn't name is on: older servers have none.
  factory DeviceFeatures.fromJson(Object? json) {
    bool on(String name) => json is! Map || json[name] != false;
    return DeviceFeatures(
      remoteControl: on('remote_control'),
      fileTransfer: on('file_transfer'),
      clipboard: on('clipboard'),
      aiTools: on('ai_tools'),
      devicesView: on('devices_view'),
    );
  }

  Map<String, dynamic> toJson() => {
        'remote_control': remoteControl,
        'file_transfer': fileTransfer,
        'clipboard': clipboard,
        'ai_tools': aiTools,
        'devices_view': devicesView,
      };
}

/// How often a running app asks for the switches again.
const featuresRefresh = Duration(minutes: 5);

/// Refusals that concern the key, the business or its devices, with their texts.
const _refusals = {
  'KEY_INVALID': 'refused.keyInvalid',
  'KEY_OFF': 'refused.keyOff',
  'BUSINESS_OFF': 'refused.businessOff',
  'DEVICE_LIMIT_REACHED': 'refused.deviceLimit',
  'DEVICE_OTHER_BUSINESS': 'refused.otherBusiness',
  'FEATURE_OFF': 'refused.featureOff',
};

/// The problem code of a response body; the reason when a key was refused.
String problemCode(Map<String, dynamic> body, String fallback) {
  final code = body['code'], reason = body['reason'];
  if (code == 'FORBIDDEN' && _refusals.containsKey(reason)) return '$reason';
  return code is String ? code : fallback;
}

/// The key of the text for [code], or null when it is another kind of error.
String? refusalKey(String code) => _refusals[code];

String? refusalText(String code) {
  final key = refusalKey(code);
  return key == null ? null : L10n.t(key);
}
