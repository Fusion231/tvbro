package com.gchofficial.iptvs.player

import androidx.media3.common.PlaybackException
import androidx.media3.datasource.DataSourceException
import java.io.IOException
import java.net.SocketTimeoutException
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class ProviderConnectionTrackerTest {
    @Test
    fun `an early connection failure can recover while the live buffer is still available`() {
        val tracker = ProviderConnectionTracker()
        tracker.liveAheadMs = 9_781
        val result = tracker.retryBufferedRead { attempt ->
            if (attempt == 1) throw DataSourceException(PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED)
            188
        }
        assertEquals(188, result)
        var calls = 0
        assertThrows(DataSourceException::class.java) {
            tracker.retryBufferedRead {
                calls++
                throw DataSourceException(PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS)
            }
        }
        assertEquals(1, calls)
    }

    @Test
    fun `a working replacement can recover from a second outage fifteen seconds later`() {
        val tracker = ProviderConnectionTracker()
        tracker.liveTs = true
        tracker.liveAheadMs = 15_373
        assertEquals(15_373L, tracker.claimBufferedRetry(0))
        tracker.bufferedReadResumed(532)
        tracker.liveAheadMs = 37_784
        assertEquals(null, tracker.claimBufferedRetry(8_531))
        assertEquals(37_784L, tracker.claimBufferedRetry(15_000))
        assertEquals(null, tracker.claimBufferedRetry(30_000))
    }

    @Test
    fun `a timeout during renewal does not defer the next read until the queue drains`() {
        val tracker = ProviderConnectionTracker()
        tracker.liveAheadMs = 20_884
        val timeout = IOException(SocketTimeoutException())
        val count = tracker.retryBufferedRead { attempt ->
            if (attempt < 3) throw timeout
            188
        }
        assertEquals(188, count)
        var calls = 0
        assertThrows(IOException::class.java) {
            tracker.retryBufferedRead { calls++; throw timeout }
        }
        assertEquals(3, calls)
        calls = 0
        assertThrows(IOException::class.java) {
            tracker.retryBufferedRead { calls++; throw IOException("rejected") }
        }
        assertEquals(1, calls)
        calls = 0
        assertThrows(IOException::class.java) {
            tracker.retryBufferedRead { calls++; tracker.liveAheadMs = 0; throw timeout }
        }
        assertEquals(1, calls)
    }

    @Test
    fun `a stalled live TS read can reopen once while queued frames keep playing`() {
        val tracker = ProviderConnectionTracker()
        tracker.liveAheadMs = 2_744
        assertEquals(null, tracker.claimBufferedRetry(3_000))
        tracker.liveTs = true
        assertEquals(2_744L, tracker.claimBufferedRetry(3_000))
        assertEquals(null, tracker.claimBufferedRetry(6_000))
        assertEquals(null, tracker.claimBufferedRetry(32_999))
        assertEquals(2_744L, tracker.claimBufferedRetry(33_000))
        tracker.liveAheadMs = 0
        assertEquals(null, tracker.claimBufferedRetry(63_000))
        tracker.liveAheadMs = 4_000
        tracker.resetDelivery(64_000)
        assertEquals(null, tracker.claimBufferedRetry(67_000))
        tracker.liveAheadMs = 4_000
        assertEquals(null, tracker.claimBufferedRetry(67_000))
        tracker.liveTs = true
        assertEquals(4_000L, tracker.claimBufferedRetry(67_000))
    }

    @Test
    fun deliveryUsesElapsedTimeAndCountsIdleWindowsAndReloads() {
        val tracker = ProviderConnectionTracker()
        tracker.resetDelivery(0)
        tracker.recordBytes(125_000)
        val beforeStall = tracker.totalBytes
        assertEquals(null, tracker.sampleKbps(4_999))
        tracker.recordBytes(625_000)
        assertEquals(1_000L, tracker.sampleKbps(6_000))
        assertEquals(625_000L, tracker.totalBytes - beforeStall)
        assertEquals(0L, tracker.sampleKbps(11_000))
        tracker.recordBytes(125_000)
        tracker.resetDelivery(12_000)
        assertEquals(0L, tracker.sampleKbps(17_000))
    }

    @Test
    fun `replacement waits for every cancelled HTTP source and resumes once`() {
        val tracker = ProviderConnectionTracker()
        val calls = AtomicInteger()
        tracker.opened(); tracker.opened()
        tracker.whenIdle { calls.incrementAndGet() }
        tracker.closed()
        assertEquals(0, calls.get())
        tracker.closed()
        assertEquals(1, calls.get())
        tracker.opened(); tracker.closed()
        assertEquals(1, calls.get())
        tracker.whenIdle { calls.incrementAndGet() }
        assertEquals(2, calls.get())
    }
}
