package com.gchofficial.iptvs.player

import android.net.Uri
import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DecoderReuseEvaluation
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.ExtractorsFactory
import androidx.media3.extractor.ForwardingExtractor
import androidx.media3.extractor.ForwardingExtractorOutput
import androidx.media3.extractor.ForwardingTrackOutput
import androidx.media3.extractor.TrackOutput
import androidx.media3.extractor.ts.TsExtractor

private class LiveTsBoundary(val offsetUs: Long)

internal fun Format.liveTsFormat(offsetUs: Long, flags: Int): Format {
    if (offsetUs == 0L || flags and C.BUFFER_FLAG_KEY_FRAME == 0 || sampleMimeType != MimeTypes.VIDEO_H264) return this
    val marker = customData
    if (marker != null && (marker !is LiveTsBoundary || marker.offsetUs == offsetUs)) return this
    // Queue the boundary with the keyframe so prefetched video before it still plays.
    return buildUpon().setCustomData(LiveTsBoundary(offsetUs)).build()
}

internal fun Format.needsLiveTsFlush(old: Format, reuse: Int): Boolean =
    reuse == DecoderReuseEvaluation.REUSE_RESULT_YES_WITHOUT_RECONFIGURATION &&
        customData is LiveTsBoundary && customData !== old.customData

internal class LiveTsClock {
    private class Track(var latestUs: Long, var offsetUs: Long, var stepUs: Long = 1) {
        var previousLastUs = C.TIME_UNSET
        var skippingReplay = false
    }
    private val tracks = mutableMapOf<Int, Track>()
    private val videoKeys = linkedMapOf<Pair<Int, Long>, Int>()
    var offsetUs = 0L
        private set

    fun adjustVideo(id: Int, timeUs: Long, keySize: Int?, renewed: Boolean): Long? {
        val track = tracks[id]
        if (keySize != null && timeUs != C.TIME_UNSET) {
            // A reopened live URL can start with the provider's cached tail instead of a new timeline.
            if (track != null && timeUs <= track.latestUs && (renewed || track.skippingReplay)) {
                val match = videoKeys[id to timeUs] == keySize
                tracks.values.forEach { it.skippingReplay = match }
            }
        }
        if (track?.skippingReplay == true && timeUs <= track.latestUs) return null
        track?.skippingReplay = false
        val adjusted = adjust(id, timeUs)
        if (keySize != null && timeUs != C.TIME_UNSET) {
            videoKeys[id to timeUs] = keySize
            if (videoKeys.size > 64) videoKeys.remove(videoKeys.keys.first())
        }
        return adjusted
    }

    fun adjustAudio(id: Int, timeUs: Long): Long? {
        if (timeUs == C.TIME_UNSET) return timeUs
        val track = tracks[id]
        if (track?.skippingReplay == true && timeUs <= track.latestUs) return null
        track?.skippingReplay = false
        val adjusted = adjust(id, timeUs)
        // Audio timestamps already queued before the splice would pull the playback clock backwards.
        return adjusted.takeIf { it > tracks.getValue(id).previousLastUs }
    }

    fun adjust(id: Int, timeUs: Long): Long {
        if (timeUs == C.TIME_UNSET) return timeUs
        val track = tracks.getOrPut(id) { Track(timeUs, offsetUs) }
        val deltaUs = timeUs - track.latestUs
        if (deltaUs < -10_000_000L) {
            track.previousLastUs = track.latestUs + track.offsetUs
            // Share one correction across tracks, but switch each only when its own clock rolls back.
            if (track.offsetUs == offsetUs) {
                offsetUs += track.stepUs - deltaUs
                videoKeys.clear()
            }
            track.offsetUs = offsetUs
            track.latestUs = timeUs
        } else if (deltaUs > 0) {
            if (deltaUs <= 100_000L) track.stepUs = deltaUs
            track.latestUs = timeUs
        }
        return timeUs + track.offsetUs
    }

    fun reset() {
        tracks.clear()
        videoKeys.clear()
        offsetUs = 0
    }
}

@UnstableApi
internal class LiveTsExtractors(
    private val connections: ProviderConnectionTracker,
    private val defaults: ExtractorsFactory = DefaultExtractorsFactory(),
    private val enabled: () -> Boolean,
) : ExtractorsFactory by defaults {
    override fun createExtractors() = wrap(defaults.createExtractors())

    override fun createExtractors(uri: Uri, responseHeaders: Map<String, List<String>>) =
        wrap(defaults.createExtractors(uri, responseHeaders))

    private fun wrap(extractors: Array<Extractor>): Array<Extractor> {
        if (enabled()) {
            val index = extractors.indexOfFirst { it is TsExtractor }
            if (index >= 0) extractors[index] = LiveTsExtractor(extractors[index], connections)
        }
        return extractors
    }
}

@UnstableApi
private class LiveTsExtractor(extractor: Extractor, private val connections: ProviderConnectionTracker) :
    ForwardingExtractor(extractor) {
    private val clock = LiveTsClock()

    override fun seek(position: Long, timeUs: Long) {
        clock.reset()
        super.seek(position, timeUs)
    }

    override fun init(output: ExtractorOutput) {
        connections.liveTs = true
        super.init(object : ForwardingExtractorOutput(output) {
            override fun track(id: Int, type: Int): TrackOutput {
                return object : ForwardingTrackOutput(super.track(id, type)) {
                    private var videoFormat: Format? = null

                    override fun format(format: Format) {
                        if (type == C.TRACK_TYPE_VIDEO) videoFormat = format
                        super.format(format)
                    }

                    override fun sampleMetadata(
                        timeUs: Long, flags: Int, size: Int, offset: Int, cryptoData: TrackOutput.CryptoData?,
                    ) {
                        val before = clock.offsetUs
                        val adjusted = when {
                            type == C.TRACK_TYPE_AUDIO -> clock.adjustAudio(id, timeUs) ?: return
                            type == C.TRACK_TYPE_VIDEO -> {
                                val keySize = size.takeIf { flags and C.BUFFER_FLAG_KEY_FRAME != 0 && timeUs != C.TIME_UNSET }
                                val renewed = keySize != null && connections.checkRenewedKeyframe
                                if (renewed) connections.checkRenewedKeyframe = false
                                val pts = clock.adjustVideo(id, timeUs, keySize, renewed)
                                if (renewed) Log.i("TVBro.LiveTS", "renewed keyframe replay=${pts == null}")
                                pts ?: return
                            }
                            timeUs == C.TIME_UNSET -> timeUs
                            else -> timeUs + before
                        }
                        if (clock.offsetUs != before) {
                            Log.i("TVBro.LiveTS", "corrected clock jumpMs=${(clock.offsetUs - before) / 1000} type=$type ptsMs=${adjusted / 1000}")
                        }
                        val current = videoFormat
                        if (current != null && timeUs != C.TIME_UNSET) {
                            val next = current.liveTsFormat(adjusted - timeUs, flags)
                            if (next !== current) {
                                Log.i("TVBro.LiveTS", "first keyframe after clock reset ptsMs=${adjusted / 1000}")
                                format(next)
                            }
                        }
                        super.sampleMetadata(adjusted, flags, size, offset, cryptoData)
                    }
                }
            }
        })
    }
}
