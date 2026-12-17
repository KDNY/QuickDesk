package com.quickcoder.quickdesk_android

import android.content.Context
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import java.lang.ref.WeakReference

/**
 * The app's screen. It attaches to the shared engine from [HostEngine] (see [HostChannels] for the platform
 * channels) and leaves it running when closed, so remote support keeps working without the screen.
 */
class MainActivity : FlutterActivity() {

    /** True while this screen is in front (screen-capture consent needs a resumed Activity). */
    var isResumedForHost = false
        private set

    override fun onCreate(savedInstanceState: Bundle?) {
        HostEngine.activity = WeakReference(this)
        super.onCreate(savedInstanceState)
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine = HostEngine.obtain(context)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun onResume() {
        super.onResume()
        HostEngine.activity = WeakReference(this)
        isResumedForHost = true
    }

    override fun onPause() {
        isResumedForHost = false
        super.onPause()
    }

    override fun onDestroy() {
        if (HostEngine.activity?.get() === this) HostEngine.activity = null
        super.onDestroy()
    }
}
