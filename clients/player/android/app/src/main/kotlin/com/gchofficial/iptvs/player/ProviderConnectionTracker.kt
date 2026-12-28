package com.gchofficial.iptvs.player

import androidx.media3.common.PlaybackException
import androidx.media3.datasource.DataSourceException
import java.io.IOException
import java.net.SocketTimeoutException
import java.util.concurrent.atomic.AtomicLong

/** Completion observer for HTTP sources, including asynchronous Loader cancellation. */
class ProviderConnectionTracker {
    private var active = 0
    private val listeners = mutableListOf<() -> Unit>()
    private val deliveredBytes = AtomicLong()
    val totalBytes: Long get() = deliveredBytes.get()
    @Volatile var liveAheadMs = 0L
    @Volatile var liveTs = false
    @Volatile var checkRenewedKeyframe = false

    private var nextBufferedRetryMs = 0L

    @Synchronized fun bufferedReadResumed(nowMs: Long) {
        checkRenewedKeyframe = true
        nextBufferedRetryMs = nowMs + ReconnectPolicy.STALL_RECONNECT_MS
    }

    internal fun retryBufferedRead(reopen: (Int) -> Int): Int {
        // Returning a timeout to Media3 here defers its retry until the sample queue is empty.
        for (attempt in 1 until LiveReconnectBudget.MAX_ATTEMPTS) {
            try {
                return reopen(attempt)
            } catch (error: IOException) {
                if (liveAheadMs <= 0 || Thread.currentThread().isInterrupted) throw error
                if (error.cause is SocketTimeoutException) continue
                if (error !is DataSourceException ||
                    error.reason != PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED
                ) throw error
                // A failed open can return immediately. Back off on the loader, leaving time to reconnect.
                val delayMs = minOf(2_000L * attempt, liveAheadMs - 1_000L)
                if (delayMs <= 0) throw error
                try {
                    Thread.sleep(delayMs)
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    throw error
                }
                if (liveAheadMs <= 0) throw error
            }
        }
        return reopen(LiveReconnectBudget.MAX_ATTEMPTS)
    }

    @Synchronized fun claimBufferedRetry(nowMs: Long): Long? {
        val ahead = liveAheadMs
        if (!liveTs || ahead <= 0 || Thread.currentThread().isInterrupted) return null
        if (nowMs < nextBufferedRetryMs) return null
        nextBufferedRetryMs = nowMs + LiveReconnectBudget.HEALTHY_RESET_MS
        return ahead
    }

    private var sampleStartMs = 0L
    private var sampleStartBytes = 0L

    fun recordBytes(count: Int) { deliveredBytes.addAndGet(count.toLong()) }

    @Synchronized fun resetDelivery(nowMs: Long) {
        liveTs = false
        checkRenewedKeyframe = false
        liveAheadMs = 0
        nextBufferedRetryMs = 0
        sampleStartBytes = totalBytes
        sampleStartMs = nowMs
    }

    fun sampleKbps(nowMs: Long): Long? {
        val elapsed = nowMs - sampleStartMs
        if (elapsed < 5_000) return null
        sampleStartMs = nowMs
        val bytes = totalBytes
        val kbps = (bytes - sampleStartBytes) * 8 / elapsed
        sampleStartBytes = bytes
        return kbps
    }

    @Synchronized fun opened() { active++ }
    fun closed() {
        val callbacks = synchronized(this) {
            check(active > 0)
            active--
            if (active == 0) listeners.toList().also { listeners.clear() } else emptyList()
        }
        callbacks.forEach { it() }
    }
    fun whenIdle(onIdle: () -> Unit) {
        val idle = synchronized(this) {
            if (active == 0) true else { listeners.add(onIdle); false }
        }
        if (idle) onIdle()
    }
}
