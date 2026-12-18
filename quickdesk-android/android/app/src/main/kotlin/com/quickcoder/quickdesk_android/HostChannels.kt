package com.quickcoder.quickdesk_android

import android.content.Context
import android.content.Intent
import android.hardware.display.DisplayManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.text.TextUtils
import android.util.DisplayMetrics
import android.view.Display
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.webrtc.PeerConnectionFactory
import rikka.shizuku.Shizuku

/**
 * Platform channels of the shared engine (moved out of MainActivity so they work without one):
 *   quickdesk/screen_capture —— screen-capture foreground service, screen size, display changes
 *   quickdesk/host_identity  —— Chromium SPAKE2 host certificate (HostIdentity)
 *   quickdesk/input          —— input injection (InputRouter) + accessibility / Shizuku
 *   quickdesk/webrtc_config  —— WebRTC field trials (host playout delay)
 *   quickdesk/host_service   —— unattended hosting: autostart, consent prompt, battery, overlay, disconnect
 */
object HostChannels {
    private const val CHANNEL_SCREEN = "quickdesk/screen_capture"
    private const val CHANNEL_HOST_IDENTITY = "quickdesk/host_identity"
    private const val CHANNEL_INPUT = "quickdesk/input"
    private const val CHANNEL_WEBRTC_CONFIG = "quickdesk/webrtc_config"
    private const val CHANNEL_HOST_SERVICE = "quickdesk/host_service"

    /**
     * Forces the video sender's playout-delay RTP extension to {0,0}, matching the Chromium remoting host
     * (SetPlayoutDelay(Minimal)). Without it the desktop quickdesk_client hits a fatal NOTREACHED after the
     * first frame.
     */
    private const val WEBRTC_FIELD_TRIALS = "WebRTC-ForceSendPlayoutDelay/min_ms:0,max_ms:0/"

    private val main = Handler(Looper.getMainLooper())
    private var screenChannel: MethodChannel? = null
    private var inputChannel: MethodChannel? = null
    private var hostServiceChannel: MethodChannel? = null

    fun register(engine: FlutterEngine, app: Context) {
        val messenger = engine.dartExecutor.binaryMessenger

        ShizukuInputInjector.init(app)
        try {
            Shizuku.addRequestPermissionResultListener { _, grantResult ->
                if (grantResult == android.content.pm.PackageManager.PERMISSION_GRANTED) {
                    ShizukuInputInjector.bind()
                }
                inputChannel?.invokeMethod("shizukuPermissionResult", grantResult == 0)
            }
        } catch (_: Throwable) {
        }

        com.quickcoder.quickdesk_android.skills.SkillRegistry.register(messenger, app)

        val screenCh = MethodChannel(messenger, CHANNEL_SCREEN)
        screenChannel = screenCh
        val displayManager = app.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
        displayManager?.registerDisplayListener(object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) {}
            override fun onDisplayRemoved(displayId: Int) {}
            override fun onDisplayChanged(displayId: Int) {
                if (displayId != Display.DEFAULT_DISPLAY) return
                val (w, h) = realScreenSize(app)
                screenChannel?.invokeMethod("displayChanged", mapOf("width" to w, "height" to h))
            }
        }, main)
        screenCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "startService" -> ScreenCaptureService.start(app) { errorMessage ->
                    if (errorMessage == null) {
                        result.success(true)
                    } else {
                        result.error("SCREEN_CAPTURE_SERVICE_START_FAILED", errorMessage, null)
                    }
                }
                "stopService" -> {
                    ScreenCaptureService.stop(app)
                    result.success(true)
                }
                "getScreenSize" -> {
                    val (w, h) = realScreenSize(app)
                    result.success(mapOf("width" to w, "height" to h))
                }
                "repeatFrame" -> try {
                    IdleFrames.repeat(call.arguments as String)
                    result.success(true)
                } catch (error: Throwable) {
                    result.error("REPEAT_FRAME_FAILED", error.toString(), null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, CHANNEL_WEBRTC_CONFIG).setMethodCallHandler { call, result ->
            when (call.method) {
                "applyFieldTrials" -> try {
                    // Must run after flutter_webrtc's PeerConnectionFactory.initialize (which resets field
                    // trials) and before the first video sender exists.
                    PeerConnectionFactory.initializeFieldTrials(WEBRTC_FIELD_TRIALS)
                    result.success(true)
                } catch (error: Throwable) {
                    result.error("FIELD_TRIALS_FAILED", error.message ?: error.javaClass.simpleName, null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, CHANNEL_HOST_IDENTITY).setMethodCallHandler { call, result ->
            when (call.method) {
                "getCertificate" -> Thread({
                    try {
                        val certificate = HostIdentity.getOrCreateCertificate()
                        main.post { result.success(certificate) }
                    } catch (error: Throwable) {
                        main.post {
                            result.error(
                                "HOST_IDENTITY_UNAVAILABLE",
                                error.message ?: error.javaClass.simpleName,
                                null,
                            )
                        }
                    }
                }, "quickdesk-host-identity").start()
                else -> result.notImplemented()
            }
        }

        val inputCh = MethodChannel(messenger, CHANNEL_INPUT)
        inputChannel = inputCh
        inputCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "isAccessibilityEnabled" -> result.success(isAccessibilityEnabled(app))
                "openAccessibilitySettings" -> {
                    app.startActivity(
                        Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    )
                    result.success(true)
                }
                "isShizukuRunning" -> result.success(ShizukuInputInjector.isShizukuRunning())
                "hasShizukuPermission" -> result.success(ShizukuInputInjector.hasPermission())
                "isShizukuAvailable" -> result.success(ShizukuInputInjector.isAvailable())
                "requestShizukuPermission" -> {
                    ShizukuInputInjector.requestPermission()
                    result.success(true)
                }
                "bindShizuku" -> {
                    ShizukuInputInjector.bind()
                    result.success(true)
                }
                "injectMouse" -> InputRouter.routeMouse(
                    call.argument<Int>("x") ?: 0,
                    call.argument<Int>("y") ?: 0,
                    call.argument<Int>("button") ?: 0,
                    call.argument<Int>("buttonDown") ?: -1,
                    (call.argument<Double>("wheelDeltaY") ?: 0.0).toFloat(),
                    result,
                )
                "injectKey" -> InputRouter.routeKey(
                    call.argument<Int>("usbKeycode") ?: 0,
                    call.argument<Boolean>("pressed") ?: false,
                    result,
                )
                "injectText" -> InputRouter.routeText(call.argument<String>("text") ?: "", result)
                "globalAction" -> {
                    val svc = InputAccessibilityService.instance
                    if (svc == null) {
                        result.error("NO_A11Y", "Accessibility service not running", null)
                    } else {
                        when (call.argument<String>("action")) {
                            "back" -> svc.performBack()
                            "home" -> svc.performHome()
                            "recents" -> svc.performRecents()
                        }
                        result.success(true)
                    }
                }
                else -> result.notImplemented()
            }
        }

        val hostCh = MethodChannel(messenger, CHANNEL_HOST_SERVICE)
        hostServiceChannel = hostCh
        hostCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "getAutostart" -> result.success(HostPrefs.autostart(app))
                "setAutostart" -> {
                    val on = call.argument<Boolean>("enabled") ?: false
                    HostPrefs.setAutostart(app, on)
                    if (on) HostService.start(app) else HostService.stop(app)
                    result.success(true)
                }
                "hasActivity" -> result.success(HostEngine.currentActivity()?.isResumedForHost == true)
                "requestForeground" -> {
                    // Bring the app up so the staff can allow screen sharing. Starting an Activity from the
                    // background needs "display over other apps"; without it, post a notification to tap.
                    val shown = HostEngine.currentActivity()?.isResumedForHost == true
                    if (!shown) {
                        val opened = Settings.canDrawOverlays(app) && try {
                            app.startActivity(
                                Intent(app, MainActivity::class.java).addFlags(
                                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
                                ),
                            )
                            true
                        } catch (_: Throwable) {
                            false
                        }
                        HostService.showConsentNotification(app)
                        result.success(opened)
                    } else {
                        result.success(true)
                    }
                }
                "consentDone" -> {
                    HostService.clearConsentNotification(app)
                    result.success(true)
                }
                "moveToBack" -> result.success(HostEngine.currentActivity()?.moveTaskToBack(true) ?: false)
                "isBatteryExempt" -> result.success(isBatteryExempt(app))
                "requestBatteryExemption" -> {
                    if (!isBatteryExempt(app)) {
                        try {
                            app.startActivity(
                                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                                    .setData(Uri.parse("package:${app.packageName}"))
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                            )
                        } catch (_: Throwable) {
                        }
                    }
                    result.success(true)
                }
                "canDrawOverlays" -> result.success(Settings.canDrawOverlays(app))
                // True when `appops set <pkg> PROJECT_MEDIA allow` was run over ADB: Android then grants
                // screen capture without the "Share your screen" prompt.
                "isSharePromptSkipped" -> result.success(
                    try {
                        val ops = app.getSystemService(Context.APP_OPS_SERVICE) as android.app.AppOpsManager
                        ops.unsafeCheckOpNoThrow("android:project_media", android.os.Process.myUid(), app.packageName) ==
                            android.app.AppOpsManager.MODE_ALLOWED
                    } catch (_: Throwable) {
                        false
                    },
                )
                "openOverlaySettings" -> {
                    app.startActivity(
                        Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${app.packageName}"))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    )
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Notification "Disconnect" button → Dart ends every remote session. */
    fun disconnectAll() {
        main.post { hostServiceChannel?.invokeMethod("disconnectAll", null) }
    }

    private fun isBatteryExempt(app: Context): Boolean =
        (app.getSystemService(Context.POWER_SERVICE) as PowerManager).isIgnoringBatteryOptimizations(app.packageName)

    /** Real screen pixel size of the default display (with rotation), without needing an Activity. */
    private fun realScreenSize(app: Context): Pair<Int, Int> = try {
        val display = (app.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager)
            .getDisplay(Display.DEFAULT_DISPLAY)
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        display.getRealMetrics(metrics)
        Pair(metrics.widthPixels, metrics.heightPixels)
    } catch (_: Throwable) {
        Pair(0, 0)
    }

    private fun isAccessibilityEnabled(app: Context): Boolean {
        val expected = "${app.packageName}/${app.packageName}.InputAccessibilityService"
        val enabled = try {
            Settings.Secure.getInt(app.contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED)
        } catch (e: Settings.SettingNotFoundException) {
            0
        }
        if (enabled != 1) return false
        val services = Settings.Secure.getString(
            app.contentResolver,
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
        ) ?: return false
        val splitter = TextUtils.SimpleStringSplitter(':')
        splitter.setString(services)
        for (component in splitter) {
            if (component.equals(expected, ignoreCase = true)) return true
        }
        return false
    }
}
