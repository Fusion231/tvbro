package com.gchofficial.iptvs

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import androidx.media3.common.PlaybackException
import androidx.media3.common.util.UnstableApi
import com.gchofficial.iptvs.player.AspectMode
import com.gchofficial.iptvs.player.BufferPreset
import com.gchofficial.iptvs.player.ExoPlayerEngine
import com.gchofficial.iptvs.player.PlayerUiState
import com.gchofficial.iptvs.player.SubtitleSpec
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

@UnstableApi
internal class MultiViewViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val options = args as? Map<*, *>
        return MultiViewPlatformView(
            context,
            MethodChannel(messenger, "iptvs/multiview_video/$viewId"),
            BufferPreset.fromName(options?.get("bufferPreset") as? String),
        )
    }
}

@UnstableApi
private class MultiViewPlatformView(
    context: Context,
    private val channel: MethodChannel,
    bufferPreset: BufferPreset,
) : PlatformView {
    private val state = PlayerUiState(title = "", isLive = true)
    private val engine = ExoPlayerEngine(
        context, state, emptyMap(), bufferPreset, retryLoads = false, clipVideoToPane = true,
    )
    private val handler = Handler(Looper.getMainLooper())
    private var active = false
    private var released = false
    private var waitingForFirstFrame = false
    private val progress = object : Runnable {
        override fun run() {
            if (!active || released || !state.playbackRequested) return
            engine.syncProgress()
            publishState()
            handler.postDelayed(this, 500)
        }
    }

    init {
        (engine.view as ViewGroup).apply {
            isFocusable = false
            isFocusableInTouchMode = false
            descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        engine.applyAspect(AspectMode.Fit)
        engine.claimViewSurface()
        engine.onPlaybackReady = {
            waitingForFirstFrame = false
            if (active) publishState()
        }
        engine.onPlaybackStatusChanged = {
            if (active) {
                publishState()
                handler.removeCallbacks(progress)
                if (state.playbackRequested && !state.ended) handler.postDelayed(progress, 500)
            }
        }
        engine.onProviderRejected = {
            if (active) channel.invokeMethod("providerError", it.eventFields())
        }
        engine.onUnsupportedVideo = { fail("Unsupported Android video") }
        engine.onRecoverableError = {
            if (active && state.isLive) {
                val code = (engine.playbackFailure as? PlaybackException)?.errorCode ?: 0
                fail("Android live transport error $code")
            }
            else fail("Android playback failed")
        }
        channel.setMethodCallHandler { call, result ->
            if (released) {
                result.error("closed", "The playback panel is closed.", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "open" -> {
                    val url = call.argument<String>("url")
                    if (url.isNullOrBlank()) {
                        result.error("invalid_media", "The playback URL is missing.", null)
                        return@setMethodCallHandler
                    }
                    engine.updateHeaders(call.argument<Map<String, String>>("headers").orEmpty())
                    state.isLive = call.argument<Boolean>("live") ?: true
                    val subtitles = call.argument<List<Map<String, String>>>("subtitles").orEmpty()
                        .mapNotNull { item ->
                            val subtitleUrl = item["url"] ?: return@mapNotNull null
                            SubtitleSpec(subtitleUrl, item["label"].orEmpty(), item["language"].orEmpty())
                        }
                    active = true
                    waitingForFirstFrame = true
                    engine.load(url, subtitles)
                    call.argument<Number>("startMs")?.toLong()?.takeIf { it > 0 }?.let(engine::seekTo)
                    if (call.argument<Boolean>("play") == false) engine.pause()
                }
                "play" -> engine.play()
                "pause" -> engine.pause()
                "toggle" -> engine.playPause()
                "seek" -> engine.seekTo((call.arguments as Number).toLong())
                "volume" -> engine.setVolume((call.arguments as Number).toFloat().coerceIn(0f, 1f))
                "rate" -> engine.setSpeed((call.arguments as Number).toFloat())
                "audio" -> engine.selectAudio(call.arguments as String)
                "subtitle" -> engine.selectSubtitle(call.arguments as String)
                "aspect" -> engine.applyAspect(
                    AspectMode.entries.firstOrNull { it.label == call.arguments } ?: AspectMode.Fit,
                )
                "stop" -> {
                    active = false
                    handler.removeCallbacks(progress)
                    engine.stop()
                    engine.whenTransportStopped { result.success(null) }
                    return@setMethodCallHandler
                }
                "release" -> release()
                else -> {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
            }
            result.success(null)
        }
    }

    private fun publishState() {
        channel.invokeMethod(
            "state",
            mapOf(
                "playing" to state.isPlaying,
                "buffering" to ((state.isBuffering || state.loadingStream || waitingForFirstFrame) &&
                    !state.ended && (!state.isLive || state.playbackRequested)),
                "position" to state.positionMs,
                "duration" to state.durationMs,
                "audio" to state.audioTracks.map { listOf(it.id, it.label) },
                "subtitles" to state.subtitleTracks.map { listOf(it.id, it.label) },
            ),
        )
        if (state.ended) channel.invokeMethod("ended", null)
    }

    private fun fail(message: String) {
        if (active) channel.invokeMethod("error", message)
    }

    private fun release() {
        if (released) return
        released = true
        active = false
        handler.removeCallbacks(progress)
        engine.release()
    }

    override fun getView(): View = engine.view

    override fun dispose() {
        release()
        channel.setMethodCallHandler(null)
    }
}
