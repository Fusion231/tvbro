package com.gchofficial.iptvs.player

import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.exoplayer.DecoderReuseEvaluation
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveTsClockTest {
    @Test
    fun `a renewed feed cannot queue an overlapping group of pictures twice`() {
        val clock = LiveTsClock()
        clock.adjustVideo(1, 10_000_000, 84_000, false)
        clock.adjustAudio(2, 10_000_000)
        clock.adjustVideo(1, 35_280_000, null, false)
        clock.adjustAudio(2, 35_280_000)
        assertNull(clock.adjustVideo(1, 10_000_000, 84_000, true))
        assertNull(clock.adjustAudio(2, 10_024_000))
        assertNull(clock.adjustVideo(1, 35_280_000, null, false))
        assertEquals(35_320_000L, clock.adjustVideo(1, 35_320_000, null, false))
        assertEquals(35_328_000L, clock.adjustAudio(2, 35_328_000))
        assertEquals(0L, clock.offsetUs)
        assertTrue(clock.adjustVideo(1, 10_000_000, 93_000, true)!! > 35_320_000)
        clock.reset()
        assertEquals(10_000_000L, clock.adjustVideo(1, 10_000_000, 84_000, true))
    }

    @Test
    fun `a video reset does not replay the last 240 ms of queued audio`() {
        val clock = LiveTsClock()
        clock.adjust(1, 42_680_000)
        clock.adjust(1, 42_700_000)
        clock.adjustAudio(2, 42_928_000)
        clock.adjustAudio(2, 42_952_000)
        assertEquals(42_720_000L, clock.adjust(1, 80_000))
        assertEquals(C.TIME_UNSET, clock.adjustAudio(2, C.TIME_UNSET))
        for (i in 0..9) assertNull(clock.adjustAudio(2, 96_000L + i * 24_000L))
        assertEquals(42_976_000L, clock.adjustAudio(2, 336_000))
        assertEquals(43_000_000L, clock.adjustAudio(2, 360_000))
        clock.reset()
        assertEquals(0L, clock.adjustAudio(2, 0))
    }

    @Test
    fun `only the first AVC keyframe on each new clock drains the old decoder`() {
        val avc = Format.Builder().setSampleMimeType(MimeTypes.VIDEO_H264).build()
        val key = C.BUFFER_FLAG_KEY_FRAME
        assertSame(avc, avc.liveTsFormat(0, key))
        assertSame(avc, avc.liveTsFormat(45_500_000, 0))
        val second = avc.liveTsFormat(45_500_000, key)
        val third = second.liveTsFormat(131_060_000, key)
        assertSame(second, second.liveTsFormat(45_500_000, key))
        val keep = DecoderReuseEvaluation.REUSE_RESULT_YES_WITHOUT_RECONFIGURATION
        for ((old, next) in listOf(avc to second, second to third)) {
            assertNotEquals(old, next)
            assertTrue(next.needsLiveTsFlush(old, keep))
        }
        assertFalse(second.needsLiveTsFlush(second, keep))
        assertFalse(second.needsLiveTsFlush(avc, DecoderReuseEvaluation.REUSE_RESULT_NO))
        val audio = Format.Builder().setSampleMimeType(MimeTypes.AUDIO_AAC).build()
        assertSame(audio, audio.liveTsFormat(45_500_000, key))
    }

    @Test
    fun `a live clock reset keeps adjacent audio samples and the video offset`() {
        val clock = LiveTsClock()
        clock.adjust(1, 86_488_000)
        clock.adjust(1, 86_512_000)
        clock.adjust(2, 86_440_000)
        assertEquals(86_536_000L, clock.adjust(1, 136_000))
        // The last video packet of the old timeline can arrive after new audio.
        assertEquals(86_480_000L, clock.adjust(2, 86_480_000))
        assertEquals(86_520_000L, clock.adjust(2, 120_000))
        assertEquals(86_560_000L, clock.adjust(1, 160_000))
        clock.adjust(1, 45_688_000)
        clock.adjust(1, 45_712_000)
        assertEquals(132_136_000L, clock.adjust(1, 120_000))
    }

    @Test
    fun `normal frame reordering and missing timestamps pass through and seeking clears the offset`() {
        val clock = LiveTsClock()
        for (time in listOf(14_000_000L, 14_120_000L, 14_040_000L, C.TIME_UNSET, 14_080_000L)) {
            assertEquals(time, clock.adjust(1, time))
        }
        clock.adjust(1, 0)
        assertEquals(C.TIME_UNSET, clock.adjust(1, C.TIME_UNSET))
        clock.reset()
        assertEquals(0L, clock.adjust(1, 0))
    }
}
