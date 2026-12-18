package com.quickcoder.quickdesk_android.oem

import android.app.admin.DeviceAdminReceiver

/**
 * Device Owner receiver. Made Device Owner only over ADB on a freshly reset device:
 * `adb shell dpm set-device-owner com.quickcoder.quickdesk_android/.oem.QdDeviceAdminReceiver`.
 */
class QdDeviceAdminReceiver : DeviceAdminReceiver()
