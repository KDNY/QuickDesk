package com.quickcoder.quickdesk_android

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import java.lang.ref.WeakReference

/**
 * The app's one Flutter engine, owned by the process instead of the Activity.
 *
 * The host protocol stack is Dart. Started from [HostService] (boot, app update) it runs with no Activity;
 * [MainActivity] attaches to the same engine when opened and detaches without destroying it, so hosting
 * survives the screen being closed.
 */
object HostEngine {
    private const val CACHE_ID = "quickdesk_host"

    /** The open MainActivity, if any (needed for screen-capture consent and moving the task back). */
    @Volatile
    var activity: WeakReference<MainActivity>? = null

    @Synchronized
    fun obtain(context: Context): FlutterEngine {
        FlutterEngineCache.getInstance().get(CACHE_ID)?.let { return it }
        val app = context.applicationContext
        val engine = FlutterEngine(app)
        // Channels must exist before Dart's main() runs: it calls quickdesk/webrtc_config at startup.
        HostChannels.register(engine, app)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(CACHE_ID, engine)
        return engine
    }

    fun currentActivity(): MainActivity? = activity?.get()?.takeIf { !it.isFinishing && !it.isDestroyed }
}
