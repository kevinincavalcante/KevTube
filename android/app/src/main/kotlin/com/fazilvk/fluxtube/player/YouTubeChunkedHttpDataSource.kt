package com.fazilvk.fluxtube.player

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.TransferListener
import java.io.IOException
import kotlin.math.min

/**
 * Fetches YouTube `googlevideo.com` progressive streams in bounded HTTP Range chunks.
 * YouTube throttles long-lived unbounded connections after the initial burst (~5-7s);
 * re-issuing ~2 MB range requests keeps buffer fill speed high and avoids playback stalls.
 */
@UnstableApi
class YouTubeChunkedHttpDataSource(
    private val upstream: HttpDataSource,
    private val chunkSizeBytes: Long = DEFAULT_CHUNK_SIZE_BYTES,
) : DataSource {

    private var originalSpec: DataSpec? = null
    private var currentPosition: Long = 0L
    private var remainingRequested: Long = C.LENGTH_UNSET.toLong()
    private var totalStreamLength: Long = C.LENGTH_UNSET.toLong()
    private var chunkedActive: Boolean = false
    private var opened: Boolean = false

    override fun addTransferListener(transferListener: TransferListener) {
        upstream.addTransferListener(transferListener)
    }

    @Throws(IOException::class)
    override fun open(dataSpec: DataSpec): Long {
        originalSpec = dataSpec
        currentPosition = dataSpec.position
        remainingRequested = dataSpec.length
        totalStreamLength = C.LENGTH_UNSET.toLong()
        chunkedActive = false

        val host = dataSpec.uri.host?.lowercase() ?: ""
        val isGoogleVideo = host.endsWith("googlevideo.com")
        val shouldChunk = isGoogleVideo &&
            dataSpec.httpMethod == DataSpec.HTTP_METHOD_GET &&
            (dataSpec.length == C.LENGTH_UNSET.toLong() || dataSpec.length > chunkSizeBytes)

        if (!shouldChunk) {
            opened = true
            return upstream.open(dataSpec)
        }

        val firstChunkLength = computeNextChunkLength()
        val firstSpec = dataSpec.buildUpon()
            .setPosition(currentPosition)
            .setLength(firstChunkLength)
            .build()

        val bytesOpened = openWithPostFallback(firstSpec)
        opened = true

        val parsedTotal = parseTotalLength(upstream.responseHeaders)
        if (parsedTotal > 0L) {
            totalStreamLength = parsedTotal
            chunkedActive = true
            val availableFromStart = (totalStreamLength - currentPosition).coerceAtLeast(0L)
            return if (remainingRequested != C.LENGTH_UNSET.toLong()) {
                min(remainingRequested, availableFromStart)
            } else {
                availableFromStart
            }
        }

        // Server did not return Content-Range (e.g. 200 OK full body); fall back cleanly.
        return bytesOpened
    }

    @Throws(IOException::class)
    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0

        if (chunkedActive && remainingRequested == 0L) {
            return C.RESULT_END_OF_INPUT
        }

        while (true) {
            val readCount = upstream.read(buffer, offset, length)
            if (readCount != C.RESULT_END_OF_INPUT) {
                if (readCount > 0) {
                    currentPosition += readCount
                    if (remainingRequested != C.LENGTH_UNSET.toLong()) {
                        remainingRequested = (remainingRequested - readCount).coerceAtLeast(0L)
                    }
                }
                return readCount
            }

            if (!chunkedActive) {
                return C.RESULT_END_OF_INPUT
            }

            val reachedTotalEnd = totalStreamLength != C.LENGTH_UNSET.toLong() &&
                currentPosition >= totalStreamLength
            val reachedRequestedEnd = remainingRequested == 0L

            if (reachedTotalEnd || reachedRequestedEnd) {
                return C.RESULT_END_OF_INPUT
            }

            openNextChunk()
        }
    }

    @Throws(IOException::class)
    private fun openNextChunk() {
        val baseSpec = originalSpec ?: throw IOException("Missing original DataSpec")
        try {
            upstream.close()
        } catch (_: IOException) {
            // Ignore close errors before reopening next chunk.
        }
        opened = false

        val nextLen = computeNextChunkLength()
        val nextSpec = baseSpec.buildUpon()
            .setPosition(currentPosition)
            .setLength(nextLen)
            .build()

        openWithPostFallback(nextSpec)
        opened = true
    }

    /**
     * Matching liTube's `GET_POST_COMPATIBILITY`: when googlevideo replies
     * HTTP 403 to a GET on `/videoplayback`, retry the exact same URL/range
     * as `POST` with body `[0x78, 0x00]` and remember the URL for later chunks.
     */
    @Throws(IOException::class)
    private fun openWithPostFallback(spec: DataSpec): Long {
        val urlKey = spec.uri.toString().substringBefore("&range=").substringBefore("&rn=")
        val isVideoPlayback = spec.uri.encodedPath?.startsWith("/videoplayback") == true
        if (isVideoPlayback && spec.httpMethod == DataSpec.HTTP_METHOD_GET && urlKey in postFallbackUrls) {
            return upstream.open(
                spec.buildUpon()
                    .setHttpMethod(DataSpec.HTTP_METHOD_POST)
                    .setHttpBody(POST_COMPAT_BODY)
                    .build(),
            )
        }
        return try {
            upstream.open(spec)
        } catch (e: HttpDataSource.InvalidResponseCodeException) {
            if (isVideoPlayback && spec.httpMethod == DataSpec.HTTP_METHOD_GET && e.responseCode == 403) {
                try {
                    upstream.close()
                } catch (_: IOException) {
                }
                val bytes = upstream.open(
                    spec.buildUpon()
                        .setHttpMethod(DataSpec.HTTP_METHOD_POST)
                        .setHttpBody(POST_COMPAT_BODY)
                        .build(),
                )
                rememberPostUrl(urlKey)
                bytes
            } else {
                throw e
            }
        }
    }

    private fun computeNextChunkLength(): Long {
        var len = chunkSizeBytes
        if (remainingRequested != C.LENGTH_UNSET.toLong()) {
            len = min(len, remainingRequested)
        }
        if (totalStreamLength != C.LENGTH_UNSET.toLong()) {
            val left = (totalStreamLength - currentPosition).coerceAtLeast(0L)
            len = min(len, left)
        }
        return len.coerceAtLeast(1L)
    }

    override fun getUri(): Uri? = originalSpec?.uri ?: upstream.uri

    override fun getResponseHeaders(): Map<String, List<String>> = upstream.responseHeaders

    @Throws(IOException::class)
    override fun close() {
        originalSpec = null
        chunkedActive = false
        if (opened) {
            opened = false
            upstream.close()
        }
    }

    class Factory(
        private val upstreamFactory: HttpDataSource.Factory,
        private val chunkSizeBytes: Long = DEFAULT_CHUNK_SIZE_BYTES,
    ) : DataSource.Factory {
        override fun createDataSource(): DataSource {
            return YouTubeChunkedHttpDataSource(
                upstream = upstreamFactory.createDataSource(),
                chunkSizeBytes = chunkSizeBytes,
            )
        }
    }

    companion object {
        // 2 MB keeps each YouTube Range request in the fast initial CDN burst window.
        const val DEFAULT_CHUNK_SIZE_BYTES: Long = 2L * 1024L * 1024L
        private val POST_COMPAT_BODY = byteArrayOf(0x78, 0x00)
        private val postFallbackUrls = java.util.Collections.synchronizedSet(LinkedHashSet<String>())
        private val CONTENT_RANGE_REGEX = Regex("""bytes\s+\d+-\d+/(\d+)""", RegexOption.IGNORE_CASE)

        private fun rememberPostUrl(key: String) {
            synchronized(postFallbackUrls) {
                postFallbackUrls.add(key)
                while (postFallbackUrls.size > 128) {
                    val it = postFallbackUrls.iterator()
                    if (it.hasNext()) {
                        it.next()
                        it.remove()
                    }
                }
            }
        }

        private fun parseTotalLength(headers: Map<String, List<String>>): Long {
            for ((key, values) in headers) {
                if (!key.equals("content-range", ignoreCase = true)) continue
                for (value in values) {
                    val match = CONTENT_RANGE_REGEX.find(value) ?: continue
                    val parsed = match.groupValues[1].toLongOrNull()
                    if (parsed != null && parsed > 0L) return parsed
                }
            }
            return C.LENGTH_UNSET.toLong()
        }
    }
}
