package com.quickcoder.quickdesk_android.skills

import android.accessibilityservice.AccessibilityService
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Base64
import android.view.Display
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import com.quickcoder.quickdesk_android.HostPrefs
import com.quickcoder.quickdesk_android.InputAccessibilityService
import com.quickcoder.quickdesk_android.oem.OemPlatform
import com.quickcoder.quickdesk_android.ShizukuInputInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.time.Instant
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Android skills for AI agents, answered over the session's skill bridge (Dart `skill_bridge.dart` →
 * MethodChannel quickdesk/skills). Off until "Allow AI tools" is switched on on the device. Every UI tool
 * is refused while a payment app is on screen, card numbers and password fields are masked, and every call
 * is written to an on-device audit log.
 */
object SkillRegistry {
    private const val CHANNEL = "quickdesk/skills"
    private const val AUDIT_FILE = "skill-audit.log"
    private const val AUDIT_MAX_BYTES = 512 * 1024

    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "quickdesk-skills") }
    private val main = Handler(Looper.getMainLooper())

    // Latest snapshot: node ids index into these lists.
    private var snapshot = 0
    private var snapshotNodes: List<AccessibilityNodeInfo> = emptyList()
    private var snapshotData: List<UiNodeData> = emptyList()
    private var lastScreenshotAt = 0L

    fun register(messenger: BinaryMessenger, app: Context) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isEnabled" -> result.success(HostPrefs.aiToolsEnabled(app))
                "setEnabled" -> {
                    HostPrefs.setAiToolsEnabled(app, call.argument<Boolean>("enabled") ?: false)
                    result.success(true)
                }
                "listTools" -> result.success(
                    when {
                        !HostPrefs.aiToolsEnabled(app) -> "[]"
                        deviceToolsAllowed(app) -> JSONArray().also { all ->
                            for (i in 0 until SkillSchemas.TOOLS.length()) all.put(SkillSchemas.TOOLS.get(i))
                            for (i in 0 until SkillSchemas.DEVICE_TOOLS.length()) all.put(SkillSchemas.DEVICE_TOOLS.get(i))
                        }.toString()
                        else -> SkillSchemas.TOOLS.toString()
                    },
                )
                "isDeviceOwner" -> result.success(OemPlatform.isDeviceOwner(app))
                "clearDeviceOwner" -> {
                    try {
                        OemPlatform.clearDeviceOwner(app)
                        HostPrefs.setDeviceToolsEnabled(app, false)
                        result.success(true)
                    } catch (e: Throwable) {
                        result.error("clear_failed", e.message, null)
                    }
                }
                "isDeviceToolsEnabled" -> result.success(HostPrefs.deviceToolsEnabled(app))
                "setDeviceToolsEnabled" -> {
                    HostPrefs.setDeviceToolsEnabled(app, call.argument<Boolean>("enabled") ?: false)
                    result.success(true)
                }
                "call" -> {
                    val tool = call.argument<String>("tool") ?: ""
                    val argsJson = call.argument<String>("args") ?: "{}"
                    val clientId = call.argument<String>("clientId") ?: ""
                    worker.execute {
                        val reply = invoke(app, tool, argsJson, clientId)
                        main.post { result.success(reply.toString()) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Returns {"result": CallToolResult} or {"error": message}. */
    private fun invoke(app: Context, tool: String, argsJson: String, clientId: String): JSONObject {
        val started = SystemClock.elapsedRealtime()
        val args = try {
            JSONObject(argsJson)
        } catch (_: Throwable) {
            JSONObject()
        }
        val outcome = try {
            if (!HostPrefs.aiToolsEnabled(app)) throw SkillError("AI tools are switched off on this device")
            val result = run(app, tool, args)
            // After anything that may change the screen, node ids must be read again.
            if (tool in ACTIONS) invalidateSnapshot()
            JSONObject().put("result", result)
        } catch (e: SkillError) {
            JSONObject().put("error", e.message)
        } catch (e: Throwable) {
            JSONObject().put("error", "${tool} failed: ${e.javaClass.simpleName}")
        }
        audit(app, clientId, tool, args, outcome, SystemClock.elapsedRealtime() - started)
        return outcome
    }

    private class SkillError(message: String) : Exception(message)

    private fun deviceToolsAllowed(app: Context) = HostPrefs.deviceToolsEnabled(app) && OemPlatform.isDeviceOwner(app)

    private val ACTIONS = setOf("tap_node", "tap_xy", "swipe", "input_text", "global_action", "launch_app")

    private fun invalidateSnapshot() {
        snapshot++
        snapshotNodes = emptyList()
        snapshotData = emptyList()
    }

    /** The topmost application window (a dialog above its activity), else the active window. */
    private fun topRoot(svc: InputAccessibilityService): AccessibilityNodeInfo? {
        val top = try {
            svc.windows.filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }.maxByOrNull { it.layer }?.root
        } catch (_: Throwable) {
            null
        }
        return top ?: svc.rootInActiveWindow
    }

    private fun service(): InputAccessibilityService =
        InputAccessibilityService.instance ?: throw SkillError("accessibility service is not running")

    private fun run(app: Context, tool: String, a: JSONObject): JSONObject = when (tool) {
        "device_info" -> McpResult.json(deviceInfo(app))
        "pos_diagnostics" -> McpResult.json(posDiagnostics())
        "install_app" -> {
            requireDeviceTools(app)
            McpResult.json(installApp(app, a.optString("url"), a.optString("sha256").lowercase()))
        }
        "restart_device" -> {
            requireDeviceTools(app)
            val platform = OemPlatform.current(app)
            // Reply first; the restart follows.
            Thread {
                Thread.sleep(2000)
                platform.reboot()
            }.start()
            McpResult.text("restarting in 2 s")
        }
        "get_ui_tree" -> {
            guard(app)
            McpResult.json(takeSnapshot(a.optInt("max_depth", 25), a.optBoolean("include_invisible", false)))
        }
        "find_node" -> {
            guard(app)
            val query = a.optString("query").ifEmpty { throw SkillError("query is required") }
            takeSnapshot(40, false)
            val hits = snapshotData.filter {
                UiTreeJson.matches(it, query, a.optString("match", "any"), a.optBoolean("exact", false))
            }.take(a.optInt("limit", 10).coerceIn(1, 100))
            McpResult.json(
                JSONObject().put("snapshot", snapshot).put("nodes", JSONArray(hits.map { UiTreeJson.node(it) })),
            )
        }
        "tap_node" -> {
            guard(app)
            val (node, data) = nodeFrom(a)
            val long = a.optBoolean("long", false)
            // Prefer the node's own click (or its nearest clickable parent's): a simulated touch at the
            // text's centre proved unreliable on DialPOS (Compose) screens.
            val action = if (long) AccessibilityNodeInfo.ACTION_LONG_CLICK else AccessibilityNodeInfo.ACTION_CLICK
            var target: AccessibilityNodeInfo? = node
            var hops = 0
            while (target != null && hops <= 5 && !(if (long) target.isLongClickable else target.isClickable)) {
                target = target.parent
                hops++
            }
            val how = when {
                target != null && hops <= 5 && target.performAction(action) -> if (hops == 0) "click" else "click (parent +$hops)"
                service().skillTap(((data.left + data.right) / 2).toFloat(), ((data.top + data.bottom) / 2).toFloat(), long) -> "touch"
                else -> throw SkillError("tap did not complete")
            }
            McpResult.json(
                JSONObject().put("ok", true).put("method", how)
                    .put("bounds", JSONArray(listOf(data.left, data.top, data.right, data.bottom))),
            )
        }
        "tap_xy" -> {
            guard(app)
            if (!a.has("x") || !a.has("y")) throw SkillError("x and y are required")
            if (!service().skillTap(a.getDouble("x").toFloat(), a.getDouble("y").toFloat(), a.optBoolean("long"))) {
                throw SkillError("tap did not complete")
            }
            McpResult.json(JSONObject().put("ok", true))
        }
        "swipe" -> {
            guard(app)
            for (k in listOf("x1", "y1", "x2", "y2")) if (!a.has(k)) throw SkillError("$k is required")
            val ok = service().skillSwipe(
                a.getDouble("x1").toFloat(), a.getDouble("y1").toFloat(),
                a.getDouble("x2").toFloat(), a.getDouble("y2").toFloat(),
                a.optLong("duration_ms", 300),
            )
            if (!ok) throw SkillError("swipe did not complete")
            McpResult.json(JSONObject().put("ok", true))
        }
        "input_text" -> {
            guard(app)
            val (node, data) = nodeFrom(a)
            if (data.password) throw SkillError("refused: password field")
            if (!data.editable) throw SkillError("node ${data.id} is not editable")
            val text = a.optString("text")
            val value = if (a.optBoolean("append")) (node.text?.toString() ?: "") + text else text
            val set = node.performAction(
                AccessibilityNodeInfo.ACTION_SET_TEXT,
                Bundle().apply {
                    putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, value)
                },
            )
            val ok = set || run {
                // Paste fallback for fields that ignore ACTION_SET_TEXT.
                val cm = app.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                cm.setPrimaryClip(ClipData.newPlainText("DialPOS Support", text))
                node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                node.performAction(AccessibilityNodeInfo.ACTION_PASTE)
            }
            if (!ok) throw SkillError("text was not accepted")
            McpResult.json(JSONObject().put("ok", true))
        }
        "global_action" -> {
            val action = when (a.optString("action").uppercase()) {
                "BACK" -> AccessibilityService.GLOBAL_ACTION_BACK
                "HOME" -> AccessibilityService.GLOBAL_ACTION_HOME
                "RECENTS" -> AccessibilityService.GLOBAL_ACTION_RECENTS
                "NOTIFICATIONS" -> AccessibilityService.GLOBAL_ACTION_NOTIFICATIONS
                "QUICK_SETTINGS" -> AccessibilityService.GLOBAL_ACTION_QUICK_SETTINGS
                else -> throw SkillError("action must be BACK, HOME, RECENTS, NOTIFICATIONS or QUICK_SETTINGS")
            }
            if (!service().performGlobalAction(action)) throw SkillError("action was refused")
            McpResult.json(JSONObject().put("ok", true))
        }
        "launch_app" -> {
            val pkg = a.optString("package")
            if (!(pkg.startsWith("com.dialpos.") || pkg == "com.android.settings")) {
                throw SkillError("only DialPOS apps and Settings can be launched")
            }
            val intent = app.packageManager.getLaunchIntentForPackage(pkg)
                ?: throw SkillError("$pkg is not installed")
            app.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            McpResult.json(JSONObject().put("ok", true))
        }
        "screenshot" -> {
            guard(app)
            screenshot(a.optDouble("scale", 0.5).coerceIn(0.25, 1.0), a.optBoolean("overlay_nodes", false))
        }
        else -> throw SkillError("unknown tool: $tool")
    }

    // ---------------------------------------------------------------- guard

    private fun denyList(app: Context): Set<String> {
        val handlers = try {
            app.packageManager.queryIntentActivities(Intent(PaymentGuard.CODEPAY_ACTION), 0)
                .map { it.activityInfo.packageName }
        } catch (_: Throwable) {
            emptyList()
        }
        return PaymentGuard.DEFAULT_DENY + handlers
    }

    /** Packages of the application windows on screen (the active one first). */
    private fun visiblePackages(svc: InputAccessibilityService): List<String> {
        val pkgs = mutableListOf<String>()
        svc.rootInActiveWindow?.packageName?.toString()?.let { pkgs += it }
        try {
            for (w in svc.windows) {
                if (w.type == AccessibilityWindowInfo.TYPE_APPLICATION) {
                    w.root?.packageName?.toString()?.let { if (it !in pkgs) pkgs += it }
                }
            }
        } catch (_: Throwable) {
        }
        return pkgs
    }

    private fun guard(app: Context) {
        val svc = service()
        // QuickDesk's own screen shows the device's access code: never readable or tappable by the AI.
        if (app.packageName in visiblePackages(svc)) throw SkillError("refused: DialPOS Support's own screen is in front")
        val denied = PaymentGuard.deniedPackage(visiblePackages(svc), denyList(app))
        if (denied != null) throw SkillError("refused: payment screen in front ($denied)")
    }

    // ---------------------------------------------------------------- UI tree

    private fun takeSnapshot(maxDepth: Int, includeInvisible: Boolean): JSONObject {
        val svc = service()
        val root = topRoot(svc) ?: throw SkillError("no active window")
        val nodes = mutableListOf<AccessibilityNodeInfo>()
        val data = mutableListOf<UiNodeData>()
        var truncated = false
        fun walk(n: AccessibilityNodeInfo, parent: Int, depth: Int) {
            if (data.size >= UiTreeJson.MAX_NODES) {
                truncated = true
                return
            }
            if (!includeInvisible && !n.isVisibleToUser) return
            val r = Rect().also { n.getBoundsInScreen(it) }
            val id = data.size
            nodes += n
            data += UiNodeData(
                id = id,
                parent = parent,
                cls = n.className?.toString() ?: "",
                text = n.text?.toString(),
                desc = n.contentDescription?.toString(),
                resId = n.viewIdResourceName,
                left = r.left, top = r.top, right = r.right, bottom = r.bottom,
                clickable = n.isClickable,
                editable = n.isEditable,
                scrollable = n.isScrollable,
                checked = n.isChecked,
                focused = n.isFocused,
                password = n.isPassword,
            )
            if (depth >= maxDepth.coerceIn(1, 60)) return
            for (i in 0 until n.childCount) n.getChild(i)?.let { walk(it, id, depth + 1) }
        }
        walk(root, -1, 0)
        snapshot++
        snapshotNodes = nodes
        snapshotData = data
        return UiTreeJson.tree(snapshot, root.packageName?.toString(), displayInfo(svc), data, truncated)
    }

    private fun nodeFrom(a: JSONObject): Pair<AccessibilityNodeInfo, UiNodeData> {
        if (!a.has("node_id") || !a.has("snapshot")) throw SkillError("node_id and snapshot are required")
        if (a.getInt("snapshot") != snapshot) {
            throw SkillError("stale snapshot ${a.getInt("snapshot")}: the screen may have changed, call get_ui_tree again")
        }
        val id = a.getInt("node_id")
        if (id !in snapshotNodes.indices) throw SkillError("node_id $id is not in snapshot $snapshot")
        val node = snapshotNodes[id]
        node.refresh()
        return node to snapshotData[id]
    }

    private fun displayInfo(ctx: Context): Triple<Int, Int, Int> = try {
        val d = (ctx.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager).getDisplay(Display.DEFAULT_DISPLAY)
        val m = android.util.DisplayMetrics()
        @Suppress("DEPRECATION")
        d.getRealMetrics(m)
        Triple(m.widthPixels, m.heightPixels, d.rotation * 90)
    } catch (_: Throwable) {
        Triple(0, 0, 0)
    }

    // ---------------------------------------------------------------- screenshot

    private fun screenshot(scale: Double, overlay: Boolean): JSONObject {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) throw SkillError("screenshot needs Android 11+")
        val svc = service()
        if (overlay) takeSnapshot(40, false)
        // The system allows about one accessibility screenshot per second.
        val wait = 1100 - (SystemClock.elapsedRealtime() - lastScreenshotAt)
        if (wait > 0) Thread.sleep(wait)
        val done = CountDownLatch(1)
        var bitmap: Bitmap? = null
        var error: String? = null
        svc.takeScreenshot(
            Display.DEFAULT_DISPLAY,
            worker.let { java.util.concurrent.Executor { r -> main.post(r) } },
            object : AccessibilityService.TakeScreenshotCallback {
                override fun onSuccess(result: AccessibilityService.ScreenshotResult) {
                    try {
                        val hw = Bitmap.wrapHardwareBuffer(result.hardwareBuffer, result.colorSpace)
                        bitmap = hw?.copy(Bitmap.Config.ARGB_8888, true)
                        hw?.recycle()
                    } finally {
                        result.hardwareBuffer.close()
                        done.countDown()
                    }
                }

                override fun onFailure(errorCode: Int) {
                    error = if (errorCode == AccessibilityService.ERROR_TAKE_SCREENSHOT_SECURE_WINDOW) {
                        "refused: a secure window is on screen"
                    } else {
                        "screenshot failed (code $errorCode)"
                    }
                    done.countDown()
                }
            },
        )
        if (!done.await(5, TimeUnit.SECONDS)) throw SkillError("screenshot timed out")
        lastScreenshotAt = SystemClock.elapsedRealtime()
        val full = bitmap ?: throw SkillError(error ?: "screenshot failed")
        if (overlay) drawOverlay(full)
        val w = (full.width * scale).toInt().coerceAtLeast(1)
        val h = (full.height * scale).toInt().coerceAtLeast(1)
        val scaled = if (scale < 1.0) Bitmap.createScaledBitmap(full, w, h, true) else full
        val out = ByteArrayOutputStream()
        scaled.compress(Bitmap.CompressFormat.JPEG, 70, out)
        if (scaled !== full) scaled.recycle()
        full.recycle()
        val caption = if (overlay) "snapshot $snapshot: numbers are node ids for tap_node" else null
        return McpResult.image(Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP), "image/jpeg", caption)
    }

    private fun drawOverlay(bitmap: Bitmap) {
        val canvas = Canvas(bitmap)
        val box = Paint().apply {
            style = Paint.Style.STROKE
            strokeWidth = 3f
            color = Color.MAGENTA
        }
        val label = Paint().apply {
            color = Color.WHITE
            textSize = 28f
            isAntiAlias = true
        }
        val bg = Paint().apply { color = Color.MAGENTA }
        for (n in snapshotData) {
            if (!n.clickable && !n.editable) continue
            canvas.drawRect(n.left.toFloat(), n.top.toFloat(), n.right.toFloat(), n.bottom.toFloat(), box)
            val text = n.id.toString()
            val tw = label.measureText(text)
            canvas.drawRect(n.left.toFloat(), n.top.toFloat(), n.left + tw + 12, n.top + 34f, bg)
            canvas.drawText(text, n.left + 6f, n.top + 28f, label)
        }
    }

    // ---------------------------------------------------------------- device info

    private fun deviceInfo(app: Context): JSONObject {
        val battery = app.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = cm.getNetworkCapabilities(cm.activeNetwork)
        val network = when {
            caps == null -> "none"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            else -> "other"
        }
        val dialpos = JSONObject()
        val launcher = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        for (ri in app.packageManager.queryIntentActivities(launcher, 0)) {
            val pkg = ri.activityInfo.packageName
            if (!pkg.startsWith("com.dialpos.") || dialpos.has(pkg)) continue
            val info = app.packageManager.getPackageInfo(pkg, 0)
            dialpos.put(pkg, "${info.versionName} (${info.longVersionCode})")
        }
        val svc = InputAccessibilityService.instance
        val wifi = JSONObject()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && caps != null &&
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
        ) {
            if (caps.signalStrength != NetworkCapabilities.SIGNAL_STRENGTH_UNSPECIFIED) wifi.put("rssi_dbm", caps.signalStrength)
            val info = caps.transportInfo as? android.net.wifi.WifiInfo
            if (info != null) {
                wifi.put("link_mbps", info.linkSpeed)
                wifi.put("frequency_mhz", info.frequency)
            }
        }
        val ips = cm.getLinkProperties(cm.activeNetwork)?.linkAddresses
            ?.map { it.address }?.filter { !it.isLoopbackAddress && !it.isLinkLocalAddress }
            ?.map { it.hostAddress ?: "" } ?: emptyList()
        val stat = android.os.StatFs(android.os.Environment.getDataDirectory().path)
        val mem = android.app.ActivityManager.MemoryInfo().also {
            (app.getSystemService(Context.ACTIVITY_SERVICE) as android.app.ActivityManager).getMemoryInfo(it)
        }
        return JSONObject()
            .put("model", "${Build.MANUFACTURER} ${Build.MODEL}")
            .put("android", "${Build.VERSION.RELEASE} (SDK ${Build.VERSION.SDK_INT})")
            .put("build", Build.DISPLAY)
            .put("security_patch", Build.VERSION.SECURITY_PATCH)
            .put("wifi", wifi)
            .put("ip", JSONArray(ips))
            .put("storage_free_mb", stat.availableBytes / (1024 * 1024))
            .put("storage_total_mb", stat.totalBytes / (1024 * 1024))
            .put("memory_free_mb", mem.availMem / (1024 * 1024))
            .put("memory_low", mem.lowMemory)
            .put("battery_percent", battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY))
            .put("charging", battery.isCharging)
            .put("network", network)
            .put("uptime_min", SystemClock.elapsedRealtime() / 60000)
            .put("foreground", svc?.rootInActiveWindow?.packageName?.toString() ?: "")
            .put("accessibility", svc != null)
            .put("shizuku", ShizukuInputInjector.isShizukuRunning())
            .put("dialpos_apps", dialpos)
    }

    // ---------------------------------------------------------------- install / restart (M4)

    private const val MAX_APK_BYTES = 300L * 1024 * 1024

    private fun requireDeviceTools(app: Context) {
        if (!OemPlatform.isDeviceOwner(app)) throw SkillError("refused: DialPOS Support is not Device Owner on this device")
        if (!HostPrefs.deviceToolsEnabled(app)) {
            throw SkillError("refused: \"Allow updates and restart\" is switched off on this device")
        }
    }

    private fun installApp(app: Context, url: String, sha256: String): JSONObject {
        if (!ApkPolicy.urlAllowed(url)) throw SkillError("refused: the URL must be https (or http://127.0.0.1)")
        if (!ApkPolicy.sha256Valid(sha256)) throw SkillError("refused: sha256 must be 64 hex characters")
        val dir = File(app.cacheDir, "skill-install").apply { mkdirs() }
        val apk = File(dir, "download-${System.currentTimeMillis()}.apk")
        try {
            val digest = download(url, apk)
            if (digest != sha256) throw SkillError("refused: SHA-256 is $digest, not the expected $sha256")

            val pm = app.packageManager
            @Suppress("DEPRECATION")
            val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
            val info = pm.getPackageArchiveInfo(apk.path, flags) ?: throw SkillError("refused: not a readable APK")
            val pkg = info.packageName
            @Suppress("DEPRECATION")
            val signatures = (if (Build.VERSION.SDK_INT >= 28) info.signingInfo?.apkContentsSigners else null)
                ?: info.signatures ?: emptyArray()
            val signers = signatures.map { sha256Hex(it.toByteArray()) }
            @Suppress("DEPRECATION")
            val newVersion = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
            val installed = try {
                val p = pm.getPackageInfo(pkg, 0)
                @Suppress("DEPRECATION")
                if (Build.VERSION.SDK_INT >= 28) p.longVersionCode else p.versionCode.toLong()
            } catch (_: PackageManager.NameNotFoundException) {
                null
            }
            ApkPolicy.refusal(pkg, app.packageName, signers, newVersion, installed)?.let { throw SkillError(it) }

            val out = JSONObject()
                .put("package", pkg)
                .put("version", "${info.versionName} ($newVersion)")
                .put("installed_before", installed ?: JSONObject.NULL)
                .put("signer", if (pkg == app.packageName) "DialPOS Support key" else "DialPOS release key")
            val platform = OemPlatform.current(app)
            if (pkg == app.packageName) {
                // Installing ourselves ends this process: reply first, install a moment later.
                val keep = File(dir, "self.apk")
                apk.renameTo(keep)
                Thread {
                    Thread.sleep(1500)
                    try {
                        platform.install(keep, pkg, wait = false)
                    } catch (_: Throwable) {
                    }
                }.start()
                return out.put("status", "installing DialPOS Support itself: this session drops and reconnects")
            }
            val wasInFront = InputAccessibilityService.instance?.rootInActiveWindow?.packageName?.toString() == pkg
            val status = platform.install(apk, pkg, wait = true)
            out.put("status", status)
            // A DialPOS app that was on screen comes back after its update.
            if (status == "installed" && wasInFront) {
                pm.getLaunchIntentForPackage(pkg)?.let {
                    it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    runCatching { app.startActivity(it) }
                    out.put("relaunched", true)
                }
            }
            return out
        } finally {
            apk.delete()
        }
    }

    /** Downloads [url] into [dest] (at most [MAX_APK_BYTES]) and returns the file's SHA-256. */
    private fun download(url: String, dest: File): String {
        val conn = java.net.URL(url).openConnection() as java.net.HttpURLConnection
        conn.connectTimeout = 10_000
        conn.readTimeout = 30_000
        try {
            if (conn.responseCode !in 200..299) throw SkillError("download failed: HTTP ${conn.responseCode}")
            val md = java.security.MessageDigest.getInstance("SHA-256")
            var total = 0L
            conn.inputStream.use { input ->
                dest.outputStream().use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        total += n
                        if (total > MAX_APK_BYTES) throw SkillError("refused: the APK is larger than 300 MB")
                        md.update(buf, 0, n)
                        output.write(buf, 0, n)
                    }
                }
            }
            return md.digest().joinToString("") { "%02x".format(it) }
        } finally {
            conn.disconnect()
        }
    }

    private fun sha256Hex(bytes: ByteArray): String =
        java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    // ---------------------------------------------------------------- POS diagnostics

    private const val STORE_SERVER = "http://127.0.0.1:8770"

    /** The Main POS store server on this device; /diagnostics answers loopback callers only. */
    private fun posDiagnostics(): JSONObject {
        val out = JSONObject()
        for (path in listOf("health", "diagnostics")) {
            val (code, body) = try {
                localGet("$STORE_SERVER/$path")
            } catch (e: Throwable) {
                out.put(path, "unreachable (${e.javaClass.simpleName}): DialPOS store server not running on this device?")
                continue
            }
            out.put(
                path,
                when {
                    code == 200 -> try {
                        JSONObject(Redactor.redact(body)!!)
                    } catch (_: Throwable) {
                        Redactor.redact(body.take(4000))
                    }
                    code == 404 && path == "diagnostics" -> "not available: this DialPOS version has no /diagnostics"
                    else -> "HTTP $code"
                },
            )
        }
        return out
    }

    private fun localGet(url: String): Pair<Int, String> {
        val conn = java.net.URL(url).openConnection() as java.net.HttpURLConnection
        conn.connectTimeout = 3000
        conn.readTimeout = 5000
        return try {
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            code to (stream?.bufferedReader()?.use { it.readText().take(64 * 1024) } ?: "")
        } finally {
            conn.disconnect()
        }
    }

    // ---------------------------------------------------------------- audit

    private fun audit(app: Context, clientId: String, tool: String, args: JSONObject, outcome: JSONObject, ms: Long) {
        try {
            val safeArgs = Redactor.redact(args.toString())!!.let {
                if (tool == "input_text") it.replace(Regex("\"text\":\"(?:[^\"\\\\]|\\\\.)*\""), "\"text\":\"${Redactor.MASK}\"") else it
            }.take(300)
            val result = if (outcome.has("error")) "error: ${outcome.getString("error")}" else
                "ok ${outcome.getJSONObject("result").toString().length} bytes"
            val line = "${Instant.now()} client=$clientId tool=$tool args=$safeArgs ${ms}ms $result\n"
            val file = File(app.filesDir, AUDIT_FILE)
            if (file.length() > AUDIT_MAX_BYTES) file.renameTo(File(app.filesDir, "$AUDIT_FILE.1"))
            file.appendText(line)
        } catch (_: Throwable) {
        }
    }
}
