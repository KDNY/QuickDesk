package com.quickcoder.quickdesk_android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log

/**
 * Always-on foreground service that keeps the host online without the app's screen: it owns the shared
 * Flutter engine ([HostEngine]), whose Dart side signs in to the signaling server and waits for viewers.
 *
 * Type specialUse: Android 15+ forbids starting mediaProjection / dataSync foreground services from
 * BOOT_COMPLETED, and this service doesn't capture the screen itself (ScreenCaptureService does, after the
 * staff allows it). Its notification carries a Disconnect button that ends every remote session.
 */
class HostService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            val notification = buildNotification(this)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (error: Throwable) {
            Log.e(TAG, "Unable to start host foreground service", error)
            stopSelf(startId)
            return START_NOT_STICKY
        }
        HostEngine.obtain(applicationContext)
        return START_STICKY
    }

    override fun onDestroy() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    /** The notification's Disconnect button. */
    class DisconnectReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            HostChannels.disconnectAll()
        }
    }

    companion object {
        private const val TAG = "HostService"
        private const val CHANNEL_HOST = "quickdesk_host"
        private const val CHANNEL_CONSENT = "quickdesk_host_consent"
        private const val NOTIFICATION_ID = 1002
        private const val CONSENT_NOTIFICATION_ID = 1003

        fun start(context: Context) {
            try {
                context.startForegroundService(Intent(context, HostService::class.java))
            } catch (error: Throwable) {
                Log.e(TAG, "Unable to start HostService", error)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, HostService::class.java))
        }

        private fun ensureChannels(context: Context): NotificationManager {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_HOST, "Remote support", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "QuickDesk is ready for remote support"
                    setShowBadge(false)
                },
            )
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_CONSENT, "Screen sharing requests", NotificationManager.IMPORTANCE_HIGH)
                    .apply { description = "A technician asks to see the screen" },
            )
            return manager
        }

        private fun openAppIntent(context: Context): PendingIntent = PendingIntent.getActivity(
            context,
            0,
            Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

        private fun buildNotification(context: Context): Notification {
            ensureChannels(context)
            val disconnect = PendingIntent.getBroadcast(
                context,
                0,
                Intent(context, DisconnectReceiver::class.java),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            return Notification.Builder(context, CHANNEL_HOST)
                .setContentTitle("QuickDesk remote support is on")
                .setContentText("A technician with the access code can connect")
                .setSmallIcon(android.R.drawable.ic_menu_share)
                .setContentIntent(openAppIntent(context))
                .addAction(
                    Notification.Action.Builder(null, "Disconnect", disconnect).build(),
                )
                .setOngoing(true)
                .build()
        }

        fun showConsentNotification(context: Context) {
            val manager = ensureChannels(context)
            manager.notify(
                CONSENT_NOTIFICATION_ID,
                Notification.Builder(context, CHANNEL_CONSENT)
                    .setContentTitle("Technician asks to see the screen")
                    .setContentText("Tap to allow screen sharing")
                    .setSmallIcon(android.R.drawable.ic_menu_share)
                    .setContentIntent(openAppIntent(context))
                    .setAutoCancel(true)
                    .setCategory(Notification.CATEGORY_CALL)
                    .build(),
            )
        }

        fun clearConsentNotification(context: Context) {
            (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .cancel(CONSENT_NOTIFICATION_ID)
        }
    }
}

/** Starts the host after a reboot or an app update, if hosting was switched on. */
class HostBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED ->
                if (HostPrefs.autostart(context)) HostService.start(context)
        }
    }
}

/** "Hosting is on": set by Start, cleared by Stop; survives reboots. */
object HostPrefs {
    private const val FILE = "quickdesk_host"
    private const val KEY_AUTOSTART = "autostart"
    private const val KEY_AI_TOOLS = "ai_tools"
    private const val KEY_DEVICE_TOOLS = "device_tools"

    fun autostart(context: Context): Boolean =
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE).getBoolean(KEY_AUTOSTART, false)

    fun setAutostart(context: Context, enabled: Boolean) {
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit().putBoolean(KEY_AUTOSTART, enabled).apply()
    }

    /** "Allow AI tools" — off until switched on on the device itself. */
    fun aiToolsEnabled(context: Context): Boolean =
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE).getBoolean(KEY_AI_TOOLS, false)

    fun setAiToolsEnabled(context: Context, enabled: Boolean) {
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit().putBoolean(KEY_AI_TOOLS, enabled).apply()
    }

    /** "Allow updates and restart" (M4, Device Owner only) — off until switched on on the device itself. */
    fun deviceToolsEnabled(context: Context): Boolean =
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE).getBoolean(KEY_DEVICE_TOOLS, false)

    fun setDeviceToolsEnabled(context: Context, enabled: Boolean) {
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit().putBoolean(KEY_DEVICE_TOOLS, enabled).apply()
    }
}
