package com.gchofficial.iptvs.player

import android.net.Uri
import android.os.SystemClock
import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource

/** Capture the final response origin before Media3 closes the failed source and forgets its URI. */
@UnstableApi
class ProviderHttpDataSource(
    private val upstream: HttpDataSource,
    private val connections: ProviderConnectionTracker? = null,
    private val directLiveUri: Uri? = null,
) : HttpDataSource by upstream {
    private var opened = false
    private var continuous = false
    override fun open(dataSpec: DataSpec): Long = try {
        if (!opened) { opened = true; connections?.opened() }
        val length = upstream.open(dataSpec)
        continuous = directLiveUri == dataSpec.uri && dataSpec.httpMethod == DataSpec.HTTP_METHOD_GET &&
            dataSpec.position == 0L && length == C.LENGTH_UNSET.toLong()
        length
    } catch (error: HttpDataSource.InvalidResponseCodeException) {
        val rejection = ProviderRejection.fromResponse(
            error.responseCode,
            error.headerFields,
            upstream.uri?.toString() ?: error.dataSpec.uri.toString(),
        )
        if (rejection == null) throw error
        throw ProviderHttpRejection(error, rejection)
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        val count = try {
            upstream.read(buffer, offset, length)
        } catch (error: HttpDataSource.HttpDataSourceException) {
            if (!continuous || error.reason != PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT) throw error
            val ahead = connections?.claimBufferedRetry(SystemClock.elapsedRealtime()) ?: throw error
            // Replace only the socket. Keep the loader, queued samples and provider slot alive.
            Log.i("TVBro.LiveTS", "live read timeout aheadMs=$ahead")
            connections.retryBufferedRead { attempt ->
                try {
                    upstream.close()
                    if (Thread.currentThread().isInterrupted) throw error
                    open(error.dataSpec)
                    val bytes = upstream.read(buffer, offset, length)
                    if (bytes > 0) {
                        connections.bufferedReadResumed(SystemClock.elapsedRealtime())
                        Log.i("TVBro.LiveTS", "live read resumed attempt=$attempt bytes=$bytes aheadMs=${connections.liveAheadMs}")
                    }
                    bytes
                } catch (failure: HttpDataSource.HttpDataSourceException) {
                    Log.i("TVBro.LiveTS", "live read failed attempt=$attempt type=${failure.type} reason=${failure.reason}")
                    throw failure
                }
            }
        }
        if (count > 0) connections?.recordBytes(count)
        return count
    }

    override fun close() {
        try { upstream.close() } finally {
            if (opened) { opened = false; connections?.closed() }
        }
    }
}

@UnstableApi
private class ProviderHttpRejection(
    error: HttpDataSource.InvalidResponseCodeException,
    val rejection: ProviderRejection,
) : HttpDataSource.HttpDataSourceException(
    rejection.toString(),
    error,
    error.dataSpec,
    PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS,
    HttpDataSource.HttpDataSourceException.TYPE_OPEN,
)

@UnstableApi
fun playbackProviderRejection(error: Throwable): ProviderRejection? {
    for (cause in generateSequence(error) { it.cause }.take(12)) {
        if (cause is ProviderHttpRejection) return cause.rejection
        if (cause is HttpDataSource.InvalidResponseCodeException) {
            return ProviderRejection.fromResponse(
                cause.responseCode,
                cause.headerFields,
                cause.dataSpec.uri.toString(),
            )
        }
    }
    return null
}
