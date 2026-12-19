package com.quickcoder.quickdesk_android

import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin
import com.cloudwebrtc.webrtc.GetUserMediaImpl
import com.cloudwebrtc.webrtc.video.LocalVideoTrack
import org.webrtc.SurfaceTextureHelper
import org.webrtc.VideoFrame

/**
 * Android hands over a captured picture only when the screen changes, so a viewer who joins while the screen is
 * still, or who loses a picture on the way, would see black or an old screen until something moves. This sends
 * the last picture again.
 *
 * flutter_webrtc has no call for it: its capture helper is reached by reflection (its ProGuard rules keep the
 * names). If a later version renames a field, [repeat] throws and sharing works as before, without the repeat.
 */
object IdleFrames {
    private const val IDLE_NS = 900_000_000L

    private var helper: SurfaceTextureHelper? = null
    private var trackId: String? = null

    @Volatile
    private var lastFrameNs = 0L

    /** Sends the last picture of [id] again, unless one went out within the last second. */
    fun repeat(id: String) {
        if (id != trackId) attach(id)
        if (System.nanoTime() - lastFrameNs >= IDLE_NS) helper?.forceFrame()
    }

    private fun attach(id: String) {
        val plugin = checkNotNull(FlutterWebRTCPlugin.sharedSingleton)
        val media = field(field(plugin, "methodCallHandler"), "getUserMediaImpl") as GetUserMediaImpl
        val capturer = checkNotNull(media.getCapturerInfo(id)).capturer
        val found = field(capturer, "surfaceTextureHelper") as SurfaceTextureHelper
        // A repeated picture keeps its old time, which would look like a late one to the viewer.
        (plugin.getLocalTrack(id) as LocalVideoTrack).addProcessor { frame ->
            val now = System.nanoTime()
            lastFrameNs = now
            frame.buffer.retain()
            VideoFrame(frame.buffer, frame.rotation, now)
        }
        helper = found
        trackId = id
    }

    private fun field(owner: Any, name: String): Any {
        val f = owner.javaClass.getDeclaredField(name)
        f.isAccessible = true
        return checkNotNull(f.get(owner))
    }
}
