package com.quickcoder.quickdesk_android.oem

import android.app.PendingIntent
import android.app.admin.DevicePolicyManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.os.Build
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * What this device lets QuickDesk do beyond the screen: silent app installs and a restart. Stock Android
 * allows neither; a Device Owner allows both. A vendor SDK (Wiseasy, PAX, Sunmi) would be a third adapter.
 */
interface OemPlatformAdapter {
    val name: String
    val canSilentInstall: Boolean
    val canReboot: Boolean

    /** Installs [apk] as [packageName]. With [wait], returns Android's result; without, returns at once. */
    fun install(apk: File, packageName: String, wait: Boolean): String

    fun reboot()
}

object OemPlatform {
    fun admin(context: Context) = ComponentName(context, QdDeviceAdminReceiver::class.java)

    fun isDeviceOwner(context: Context): Boolean = try {
        (context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager)
            .isDeviceOwnerApp(context.packageName)
    } catch (_: Throwable) {
        false
    }

    /** Gives up Device Owner, so QuickDesk can be uninstalled normally again. */
    fun clearDeviceOwner(context: Context) {
        @Suppress("DEPRECATION")
        (context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager)
            .clearDeviceOwnerApp(context.packageName)
    }

    fun current(context: Context): OemPlatformAdapter =
        if (isDeviceOwner(context)) DeviceOwnerAdapter(context.applicationContext) else StockAdapter
}

object StockAdapter : OemPlatformAdapter {
    override val name = "stock"
    override val canSilentInstall = false
    override val canReboot = false
    override fun install(apk: File, packageName: String, wait: Boolean): String =
        throw UnsupportedOperationException("needs Device Owner")

    override fun reboot() = throw UnsupportedOperationException("needs Device Owner")
}

class DeviceOwnerAdapter(private val context: Context) : OemPlatformAdapter {
    override val name = "device-owner"
    override val canSilentInstall = true
    override val canReboot = true

    override fun install(apk: File, packageName: String, wait: Boolean): String {
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(packageName)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            }
        }
        val id = installer.createSession(params)
        val action = "${context.packageName}.INSTALL_RESULT.$id"
        val latch = CountDownLatch(1)
        var outcome = "no result from Android within ${INSTALL_TIMEOUT_S}s"
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) {
                val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
                val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
                outcome = if (status == PackageInstaller.STATUS_SUCCESS) "installed" else "failed ($status): $message"
                latch.countDown()
            }
        }
        if (wait) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(receiver, IntentFilter(action), Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(receiver, IntentFilter(action))
            }
        }
        try {
            installer.openSession(id).use { session ->
                session.openWrite("base.apk", 0, apk.length()).use { out ->
                    apk.inputStream().use { it.copyTo(out) }
                    session.fsync(out)
                }
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
                val pending = PendingIntent.getBroadcast(context, id, Intent(action).setPackage(context.packageName), flags)
                session.commit(pending.intentSender)
            }
            if (!wait) return "committed"
            latch.await(INSTALL_TIMEOUT_S, TimeUnit.SECONDS)
            return outcome
        } finally {
            if (wait) runCatching { context.unregisterReceiver(receiver) }
        }
    }

    override fun reboot() {
        (context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager)
            .reboot(OemPlatform.admin(context))
    }

    private companion object {
        const val INSTALL_TIMEOUT_S = 120L
    }
}
