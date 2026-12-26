package com.fazilvk.fluxtube.kevtune

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.CacheKeyFactory
import androidx.media3.datasource.cache.CacheWriter
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.upstream.DefaultAllocator
import com.fazilvk.fluxtube.player.NewPipeSharedExoPlayer
import com.fazilvk.fluxtube.player.StreamClientRegistry
import com.fazilvk.fluxtube.player.YouTubeChunkedHttpDataSource
import com.fazilvk.fluxtube.smarttube.SmartTubeEngine
import com.google.gson.JsonParser
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/**
 * Dedicated audio-only Media3 ExoPlayer for KEVTUNE music playback.
 * Reuses the app's [NewPipeSharedExoPlayer.cache], [YouTubeChunkedHttpDataSource],
 * [StreamClientRegistry] user-agent matching, and [SmartTubeEngine.getStreamInfo].
 */
@UnstableApi
class KevTuneAudioPlayer(
    private val appContext: Context,
    private val engine: SmartTubeEngine,
    private val channel: MethodChannel,
    private val scope: CoroutineScope,
    private val downloadStore: KevTuneDownloadStore? = null,
) {
    private data class ResolvedAudio(
        val videoId: String,
        val url: String,
        val userAgent: String,
        val codec: String?,
        val bitrateKbps: Int,
        val sampleRate: Int,
        val contentLength: Long,
        val resolvedAtMs: Long,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val sharedCache by lazy { NewPipeSharedExoPlayer.cache(appContext) }

    /**
     * Stable cache key matching MeeTube's `Media3PlayerCache.buildStableKey`:
     * keys `googlevideo.com` streams by video id, itag, lmt, and xtags (plus
     * `sq`/`range` when present) so preloaded bytes are always reused even
     * when ExoPlayer opens a freshly signed URL or different CDN host.
     */
    private val stableCacheKeyFactory = CacheKeyFactory { dataSpec: DataSpec ->
        buildStableCacheKey(dataSpec.uri) ?: dataSpec.key ?: dataSpec.uri.toString()
    }

    private fun buildDataSourceFactory(userAgent: String): CacheDataSource.Factory {
        val httpFactory = DefaultHttpDataSource.Factory()
            .setUserAgent(userAgent)
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(20_000)
            .setDefaultRequestProperties(
                mapOf(
                    "Origin" to "https://www.youtube.com",
                    "Referer" to "https://www.youtube.com/",
                    "Accept-Encoding" to "identity",
                ),
            )
        return CacheDataSource.Factory()
            .setCache(sharedCache)
            .setCacheKeyFactory(stableCacheKeyFactory)
            .setUpstreamDataSourceFactory(YouTubeChunkedHttpDataSource.Factory(httpFactory))
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
    }

    private val preloadedStreams = ConcurrentHashMap<String, ResolvedAudio>()

    @Volatile
    private var preloadTargetId: String? = null
    private var preloadJob: Job? = null

    @Volatile
    private var activeVideoId: String? = null
    @Volatile
    private var activeFormatCodec: String? = null
    @Volatile
    private var activeFormatBitrateKbps: Int = 0
    @Volatile
    private var activeFormatSampleRate: Int = 0
    private var resolveJob: Job? = null
    private var player: ExoPlayer? = null
    private var playerErrorRetriedFor: String? = null

    /**
     * Position to resume at when the audio source is (re)applied: set when a
     * playback error interrupts a track mid-play (network death on the road),
     * consumed by [applyResolvedStream], cleared on a fresh track request.
     */
    @Volatile
    private var pendingResumePositionMs: Long = 0L

    /** Player errors worth waiting the network out for (IO/connection family). */
    private val networkPlayerErrorCodes = setOf(
        PlaybackException.ERROR_CODE_IO_UNSPECIFIED,
        PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED,
        PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT,
    )

    private val positionRunnable = object : Runnable {
        override fun run() {
            emitState()
            if (player?.isPlaying == true) {
                mainHandler.postDelayed(this, 450L)
            }
        }
    }

    private fun ensurePlayer(): ExoPlayer {
        player?.let { return it }
        return ExoPlayer.Builder(appContext)
            .setLoadControl(
                DefaultLoadControl.Builder()
                    .setAllocator(DefaultAllocator(true, 64 * 1024))
                    .setBufferDurationsMs(15_000, 60_000, 1_500, 3_500)
                    .setTargetBufferBytes(-1)
                    .setPrioritizeTimeOverSizeThresholds(true)
                    .build(),
            )
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                    .build(),
                /* handleAudioFocus = */ true,
            )
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .setHandleAudioBecomingNoisy(true)
            .build()
            .also { exo ->
                exo.addListener(
                    object : Player.Listener {
                        override fun onPlaybackStateChanged(playbackState: Int) {
                            emitState()
                            if (playbackState == Player.STATE_ENDED) {
                                mainHandler.post {
                                    channel.invokeMethod(
                                        "onTrackEnded",
                                        mapOf("videoId" to activeVideoId),
                                    )
                                }
                            }
                            scheduleUpdates()
                        }

                        override fun onIsPlayingChanged(isPlaying: Boolean) {
                            emitState()
                            scheduleUpdates()
                        }

                        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                            emitState()
                        }

                        override fun onPlayerError(error: PlaybackException) {
                            val vid = activeVideoId
                            Log.w(TAG, "Audio playback error for $vid: ${error.message}")
                            emitLog("ExoPlayer error for $vid: ${error.errorCodeName} / ${error.message}")
                            if (vid == null) return
                            val alreadyRetried = playerErrorRetriedFor == vid
                            val networkError = error.errorCode in networkPlayerErrorCodes
                            // Re-resolve once on expired URL / transient stream error, and
                            // indefinitely on network-class failures - keeping the position
                            // so a network-death recovery resumes mid-track.
                            if (!alreadyRetried || networkError) {
                                if (!alreadyRetried) playerErrorRetriedFor = vid
                                pendingResumePositionMs = player?.currentPosition ?: 0L
                                emitLog("Auto re-resolving audio stream for $vid after player error (network=$networkError)")
                                playVideo(vid, isRetry = true)
                                return
                            }
                            mainHandler.post {
                                channel.invokeMethod(
                                    "onPlaybackError",
                                    mapOf(
                                        "videoId" to vid,
                                        "message" to friendlyError(error.message),
                                    ),
                                )
                            }
                        }
                    },
                )
                player = exo
            }
    }

    fun playVideo(videoId: String, isRetry: Boolean = false) {
        activeVideoId = videoId
        activeFormatCodec = null
        activeFormatBitrateKbps = 0
        activeFormatSampleRate = 0
        if (!isRetry) {
            playerErrorRetriedFor = null
            pendingResumePositionMs = 0L
        } else {
            preloadedStreams.remove(videoId)
        }
        resolveJob?.cancel()
        emitLog("playVideo($videoId, isRetry=$isRetry)")
        // Pause the shared video player so video & music never clash.
        mainHandler.post {
            runCatching { NewPipeSharedExoPlayer.get(appContext).pause() }
            channel.invokeMethod(
                "onPlaybackState",
                mapOf(
                    "videoId" to videoId,
                    "playing" to false,
                    "buffering" to true,
                    "positionMs" to 0L,
                    "durationMs" to 0L,
                ),
            )
        }

        // Offline-first fast path: play permanently downloaded file with zero
        // network requests (survives airplane mode & LRU cache eviction).
        val localFile = downloadStore?.localAudioFile(videoId)
        if (localFile != null) {
            val rec = downloadStore?.getRecord(videoId)
            activeFormatCodec = rec?.codec
            activeFormatBitrateKbps = rec?.bitrateKbps ?: 0
            activeFormatSampleRate = rec?.sampleRate ?: 0
            emitLog("playVideo($videoId) playing from offline download (${localFile.name})")
            mainHandler.post {
                if (activeVideoId != videoId) return@post
                val exo = ensurePlayer()
                val localFactory = ProgressiveMediaSource.Factory(DefaultDataSource.Factory(appContext))
                val source = localFactory.createMediaSource(MediaItem.fromUri(Uri.fromFile(localFile)))
                val resumeAt = pendingResumePositionMs
                pendingResumePositionMs = 0L
                exo.setMediaSource(source, resumeAt.coerceAtLeast(0L))
                exo.playWhenReady = true
                exo.prepare()
                scheduleUpdates()
                emitState()
            }
            return
        }

        // Fast path: MeeTube-style transition. If the track was already
        // pre-resolved (and likely pre-cached on disk), skip InnerTube
        // completely and start ExoPlayer immediately.
        if (!isRetry) {
            val cached = getFreshPreloaded(videoId)
            if (cached != null) {
                emitLog("playVideo($videoId) hit preloaded stream cache")
                applyAudio(cached)
                return
            }
        }

        resolveJob = scope.launch(Dispatchers.IO) {
            try {
                val raw = resolveStreamWithRetry(videoId) ?: return@launch
                if (activeVideoId != videoId) return@launch
                applyResolvedStream(videoId, raw)
            } catch (e: Exception) {
                Log.w(TAG, "Failed to resolve audio for $videoId: ${e.message}")
                emitLog("resolve failed for $videoId: ${e.message}")
                if (activeVideoId != videoId) return@launch
                if (isNetworkFailure(e)) {
                    // MeetTube-style recovery: stay quiet and keep retrying
                    // until the connection comes back, however long that is,
                    // instead of surfacing an error that needs a manual play.
                    awaitNetworkAndResolve(videoId)
                    return@launch
                }
                mainHandler.post {
                    channel.invokeMethod(
                        "onPlaybackError",
                        mapOf(
                            "videoId" to videoId,
                            "message" to friendlyError(e.message),
                        ),
                    )
                }
            }
        }
    }

    /**
     * MeeTube-style read-ahead (`MeeTuneSongCache`): a few seconds into the
     * active song, resolves the next queued track and downloads it into the
     * shared disk cache in 2 MB ranged chunks keyed by video id + itag so the
     * transition plays straight from storage with no gap or stutter.
     */
    fun preloadNext(videoId: String?) {
        val cleanId = videoId?.trim()?.takeIf { it.isNotEmpty() }
        if (cleanId == null) {
            preloadTargetId = null
            preloadJob?.cancel()
            preloadJob = null
            return
        }
        if (cleanId == activeVideoId) return
        if (downloadStore?.localAudioFile(cleanId) != null) return
        if (cleanId == preloadTargetId && preloadJob?.isActive == true) return
        preloadTargetId = cleanId
        preloadJob?.cancel()
        preloadJob = scope.launch(Dispatchers.IO) {
            try {
                // Let the active song get full bandwidth during its startup.
                delay(PRELOAD_DELAY_MS)
                if (preloadTargetId != cleanId || activeVideoId == cleanId) return@launch
                val resolved = getFreshPreloaded(cleanId) ?: run {
                    val raw = engine.getStreamInfo(cleanId, fast = true)
                    if (preloadTargetId != cleanId) return@launch
                    selectBestAudio(cleanId, raw).also { cachePreloaded(it) }
                }
                emitLog("preloadNext($cleanId) resolved; caching bytes")
                downloadIntoCache(cleanId, resolved)
            } catch (e: Exception) {
                Log.d(TAG, "preloadNext($cleanId) skipped: ${e.message}")
            }
        }
    }

    private fun downloadIntoCache(videoId: String, resolved: ResolvedAudio) {
        val uri = Uri.parse(resolved.url)
        val dataSource = buildDataSourceFactory(resolved.userAgent).createDataSourceForDownloading()
        val total = resolved.contentLength
        if (total > 0L) {
            var at = 0L
            while (at < total) {
                if (preloadTargetId != videoId || activeVideoId == videoId) return
                val len = minOf(PRELOAD_CHUNK_BYTES, total - at)
                val spec = DataSpec.Builder()
                    .setUri(uri)
                    .setPosition(at)
                    .setLength(len)
                    .build()
                CacheWriter(dataSource, spec, null, null).cache()
                at += len
            }
            emitLog("preloadNext($videoId) cached ${total / 1024} KB")
        } else {
            // Unknown content length: warm the initial 2 MB so playback starts instantly.
            if (preloadTargetId != videoId || activeVideoId == videoId) return
            val spec = DataSpec.Builder()
                .setUri(uri)
                .setPosition(0L)
                .setLength(PRELOAD_CHUNK_BYTES)
                .build()
            CacheWriter(dataSource, spec, null, null).cache()
            emitLog("preloadNext($videoId) warmed initial 2 MB")
        }
    }

    private fun getFreshPreloaded(videoId: String): ResolvedAudio? {
        val entry = preloadedStreams[videoId] ?: return null
        if (System.currentTimeMillis() - entry.resolvedAtMs >= PRELOAD_STREAM_TTL_MS) {
            preloadedStreams.remove(videoId)
            return null
        }
        return entry
    }

    private fun cachePreloaded(resolved: ResolvedAudio) {
        val now = System.currentTimeMillis()
        preloadedStreams.entries.removeIf { now - it.value.resolvedAtMs >= PRELOAD_STREAM_TTL_MS }
        if (preloadedStreams.size >= MAX_PRELOADED_STREAMS) {
            val oldest = preloadedStreams.entries.minByOrNull { it.value.resolvedAtMs }?.key
            if (oldest != null) preloadedStreams.remove(oldest)
        }
        preloadedStreams[resolved.videoId] = resolved
    }

    /** Parse + source application shared by the fresh resolve and the network-recovery loop. */
    private fun applyResolvedStream(videoId: String, raw: String) {
        val resolved = selectBestAudio(videoId, raw)
        cachePreloaded(resolved)
        applyAudio(resolved)
    }

    private fun selectBestAudio(videoId: String, raw: String): ResolvedAudio {
        val root = JsonParser.parseString(raw).asJsonObject
        val audioArr = root.getAsJsonArray("audioStreams")

        var bestUrl: String? = null
        var bestScore = -1
        var bestCodec: String? = null
        var bestBitrateKbps = 0
        var bestSampleRate = 0
        var bestContentLength = 0L
        if (audioArr != null) {
            for (el in audioArr) {
                if (!el.isJsonObject) continue
                val obj = el.asJsonObject
                val url = obj.get("url")?.takeIf { it.isJsonPrimitive }?.asString
                    ?.takeIf { it.isNotBlank() } ?: continue
                val bitrate = obj.get("bitrate")
                    ?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asInt
                    ?: obj.get("averageBitrate")
                        ?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asInt
                        ?.times(1000)
                    ?: 0
                val mime = obj.get("mimeType")
                    ?.takeIf { it.isJsonPrimitive }?.asString.orEmpty()
                val codecRaw = obj.get("codec")
                    ?.takeIf { it.isJsonPrimitive }?.asString.orEmpty()
                val sampleRate = obj.get("audioSampleRate")
                    ?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asInt
                    ?: obj.get("audioSampleRate")
                        ?.takeIf { it.isJsonPrimitive }?.asString?.toIntOrNull()
                    ?: 0
                val contentLength = obj.get("contentLength")
                    ?.takeIf { it.isJsonPrimitive }?.asString?.toLongOrNull()
                    ?: obj.get("fileSize")
                        ?.takeIf { it.isJsonPrimitive }?.asString?.toLongOrNull()
                    ?: Uri.parse(url).getQueryParameter("clen")?.toLongOrNull()
                    ?: 0L
                // Slight preference for AAC/M4A compatibility at comparable bitrate,
                // otherwise highest bitrate (Opus/WebM works great on Media3).
                val score = bitrate + if (mime.contains("mp4")) 5_000 else 0
                if (score > bestScore) {
                    bestScore = score
                    bestUrl = url
                    bestCodec = when {
                        codecRaw.contains("opus", true) || mime.contains("webm", true) -> "OPUS"
                        codecRaw.contains("mp4a", true) || mime.contains("mp4", true) -> "AAC"
                        codecRaw.isNotBlank() -> codecRaw.uppercase().substringBefore('.')
                        else -> null
                    }
                    bestBitrateKbps = if (bitrate > 0) (bitrate / 1000) else 0
                    bestSampleRate = sampleRate
                    bestContentLength = contentLength
                }
            }
        }
        if (bestUrl == null) {
            // Fallback to a muxed stream if no audio-only format exists.
            val muxed = root.getAsJsonArray("videoStreams")
            bestUrl = muxed?.firstOrNull()
                ?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("url")?.takeIf { it.isJsonPrimitive }?.asString
            if (bestContentLength <= 0L && !bestUrl.isNullOrBlank()) {
                bestContentLength = Uri.parse(bestUrl).getQueryParameter("clen")?.toLongOrNull() ?: 0L
            }
        }
        if (bestUrl.isNullOrBlank()) {
            throw IllegalStateException("No playable audio stream for $videoId")
        }

        val registeredUa = StreamClientRegistry.get(videoId)?.second ?: DEFAULT_UA
        return ResolvedAudio(
            videoId = videoId,
            url = bestUrl,
            userAgent = registeredUa,
            codec = bestCodec,
            bitrateKbps = bestBitrateKbps,
            sampleRate = bestSampleRate,
            contentLength = bestContentLength,
            resolvedAtMs = System.currentTimeMillis(),
        )
    }

    private fun applyAudio(resolved: ResolvedAudio) {
        val videoId = resolved.videoId
        activeFormatCodec = resolved.codec
        activeFormatBitrateKbps = resolved.bitrateKbps
        activeFormatSampleRate = resolved.sampleRate

        mainHandler.post {
            if (activeVideoId != videoId) return@post
            val exo = ensurePlayer()
            val mediaSourceFactory = ProgressiveMediaSource.Factory(buildDataSourceFactory(resolved.userAgent))
            val source = mediaSourceFactory.createMediaSource(MediaItem.fromUri(Uri.parse(resolved.url)))
            // A network-death recovery resumes where the track cut off; a
            // fresh request starts from the top.
            val resumeAt = pendingResumePositionMs
            pendingResumePositionMs = 0L
            exo.setMediaSource(source, resumeAt.coerceAtLeast(0L))
            exo.playWhenReady = true
            exo.prepare()
            scheduleUpdates()
            emitState()
        }
    }

    private fun buildStableCacheKey(uri: Uri): String? {
        var host = uri.host?.lowercase(Locale.ROOT) ?: return null
        if (host.endsWith(".")) host = host.dropLast(1)
        if (host != "googlevideo.com" && !host.endsWith(".googlevideo.com")) return null

        val id = uri.getQueryParameter("id") ?: return null
        val itag = uri.getQueryParameter("itag") ?: return null
        val lmt = uri.getQueryParameter("lmt").orEmpty()
        val xtags = uri.getQueryParameter("xtags").orEmpty()
        var key = "yt.$id.$itag.$lmt.$xtags"

        val sq = uri.getQueryParameter("sq") ?: run {
            val segments = uri.pathSegments
            val idx = segments.indexOf("sq")
            if (idx >= 0 && idx + 1 < segments.size && segments[idx + 1].all(Char::isDigit)) {
                segments[idx + 1]
            } else {
                null
            }
        }
        if (sq != null) key += ".sq$sq"

        val range = uri.getQueryParameter("range") ?: run {
            val segments = uri.pathSegments
            val idx = segments.indexOf("range")
            if (idx >= 0 && idx + 1 < segments.size) segments[idx + 1] else null
        }
        return if (range == null) key else "$key.range$range"
    }

    /**
     * MeetTube's network-recovery semantics (DefaultNetworkRecoveryWatcher
     * + ErrorFixerController.armConnectivityRetry, adapted for music): when
     * the failure is network-related, keep retrying the resolve until the
     * connection comes back - however long that takes - and resume where the
     * track cut off. Runs inside the track's resolveJob, so a stop() or a
     * different track selection cancels it.
     */
    private suspend fun awaitNetworkAndResolve(videoId: String) {
        val resumeAt = pendingResumePositionMs
        mainHandler.post {
            channel.invokeMethod(
                "onPlaybackWaiting",
                mapOf(
                    "videoId" to videoId,
                    "message" to "Sem internet. A música volta sozinha quando a conexão voltar.",
                ),
            )
        }
        var cycle = 0
        while (activeVideoId == videoId) {
            cycle++
            // Probe quickly at first, then settle into a slow poll; the resolve
            // itself is the connectivity probe (the engine has to hit DNS).
            delay(if (cycle == 1) 5_000L else 15_000L)
            if (activeVideoId != videoId) return
            try {
                val raw = resolveStreamWithRetry(videoId)
                if (activeVideoId != videoId) return
                raw ?: return
                if (pendingResumePositionMs == 0L) pendingResumePositionMs = resumeAt
                emitLog("network recovered for $videoId after $cycle wait cycle(s); resuming playback")
                applyResolvedStream(videoId, raw)
                return
            } catch (e: Exception) {
                emitLog("recovery cycle $cycle for $videoId failed: ${e.message.orEmpty()}")
                if (!isNetworkFailure(e)) {
                    mainHandler.post {
                        channel.invokeMethod(
                            "onPlaybackError",
                            mapOf(
                                "videoId" to videoId,
                                "message" to friendlyError(e.message),
                            ),
                        )
                    }
                    return
                }
            }
        }
    }

    /** DNS/offline/transport-class failures are worth waiting the network out for. */
    private fun isNetworkFailure(e: Exception): Boolean {
        val msg = e.message.orEmpty()
        return msg.contains("transport_dns", true) ||
            msg.contains("UnknownHostException", true) ||
            msg.contains("Unable to resolve host", true) ||
            msg.contains("transport_failed", true) ||
            msg.contains("timeout", true) ||
            msg.contains("EAI_NODATA", true) ||
            msg.contains("EOFException", true) ||
            msg.contains("Network is unreachable", true) ||
            msg.contains("ENETUNREACH", true) ||
            msg.contains("Connection refused", true) ||
            msg.contains("ECONNREFUSED", true) ||
            msg.contains("ECONNRESET", true)
    }

    /**
     * Retries transient DNS/network hiccups (common during track transitions or
     * brief Wi-Fi power-save dips): fast=true -> 800ms -> fast=true -> 1600ms -> fast=false.
     */
    private suspend fun resolveStreamWithRetry(videoId: String): String? {
        val attempts = listOf(true to 0L, true to 800L, false to 1600L)
        var lastError: Exception? = null
        for ((index, spec) in attempts.withIndex()) {
            val (fast, waitMs) = spec
            if (waitMs > 0) delay(waitMs)
            if (activeVideoId != videoId) return null
            try {
                return engine.getStreamInfo(videoId, fast = fast)
            } catch (e: Exception) {
                lastError = e
                val msg = e.message.orEmpty()
                emitLog("resolve attempt ${index + 1}/${attempts.size} (fast=$fast) failed for $videoId: $msg")
                val transient = msg.contains("transport_dns", ignoreCase = true) ||
                    msg.contains("UnknownHostException", ignoreCase = true) ||
                    msg.contains("Unable to resolve host", ignoreCase = true) ||
                    msg.contains("transport_failed", ignoreCase = true) ||
                    msg.contains("timeout", ignoreCase = true) ||
                    msg.contains("EAI_NODATA", ignoreCase = true) ||
                    msg.contains("EOFException", ignoreCase = true)
                if (!transient && index >= 1) break
            }
        }
        throw lastError ?: IllegalStateException("Could not load audio stream")
    }

    private fun friendlyError(raw: String?): String {
        val msg = raw.orEmpty()
        return when {
            msg.contains("transport_dns", true) ||
                msg.contains("UnknownHostException", true) ||
                msg.contains("Unable to resolve host", true) ->
                "Sem conexão DNS no momento. Toque em play para tentar novamente."
            msg.contains("timeout", true) ->
                "Conexão expirou ao carregar a faixa. Toque em play para tentar novamente."
            msg.isNotBlank() -> msg.take(140)
            else -> "Erro ao reproduzir áudio."
        }
    }

    private fun emitLog(message: String) {
        mainHandler.post {
            channel.invokeMethod("onDebugLog", mapOf("message" to message))
        }
    }

    fun resume() {
        mainHandler.post {
            runCatching { NewPipeSharedExoPlayer.get(appContext).pause() }
            player?.play()
            scheduleUpdates()
        }
    }

    fun pause() {
        mainHandler.post {
            player?.pause()
            emitState()
        }
    }

    fun stop() {
        resolveJob?.cancel()
        preloadJob?.cancel()
        preloadTargetId = null
        activeVideoId = null
        mainHandler.post {
            mainHandler.removeCallbacks(positionRunnable)
            player?.stop()
            emitState()
        }
    }

    fun seekTo(positionMs: Long) {
        mainHandler.post {
            player?.seekTo(positionMs.coerceAtLeast(0L))
            emitState()
        }
    }

    fun setSpeed(speed: Double) {
        mainHandler.post {
            player?.setPlaybackSpeed(speed.toFloat().coerceIn(0.25f, 3.0f))
        }
    }

    fun setLooping(loop: Boolean) {
        mainHandler.post {
            player?.repeatMode = if (loop) Player.REPEAT_MODE_ONE else Player.REPEAT_MODE_OFF
        }
    }

    private fun scheduleUpdates() {
        mainHandler.removeCallbacks(positionRunnable)
        if (player?.isPlaying == true) {
            mainHandler.postDelayed(positionRunnable, 450L)
        }
    }

    private fun emitState() {
        val exo = player
        val pos = exo?.currentPosition?.coerceAtLeast(0L) ?: 0L
        val dur = exo?.duration?.takeIf { it != C.TIME_UNSET && it > 0 } ?: 0L
        val playing = exo?.isPlaying == true
        val buffering = exo?.playbackState == Player.STATE_BUFFERING
        val fmt = exo?.audioFormat
        val sampleRate = if (activeFormatSampleRate > 0) activeFormatSampleRate else (fmt?.sampleRate ?: 0)
        mainHandler.post {
            channel.invokeMethod(
                "onPlaybackState",
                mapOf(
                    "videoId" to activeVideoId,
                    "playing" to playing,
                    "buffering" to buffering,
                    "positionMs" to pos,
                    "durationMs" to dur,
                    "codec" to activeFormatCodec,
                    "bitrateKbps" to activeFormatBitrateKbps,
                    "sampleRateHz" to sampleRate,
                ),
            )
        }
    }

    fun release() {
        resolveJob?.cancel()
        preloadJob?.cancel()
        preloadTargetId = null
        mainHandler.removeCallbacks(positionRunnable)
        mainHandler.post {
            player?.release()
            player = null
        }
    }

    companion object {
        private const val TAG = "KevTuneAudioPlayer"
        private const val PRELOAD_DELAY_MS = 3_000L
        private const val PRELOAD_CHUNK_BYTES = 2L * 1024L * 1024L
        private const val PRELOAD_STREAM_TTL_MS = 20 * 60_000L
        private const val MAX_PRELOADED_STREAMS = 8
        private const val DEFAULT_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    }
}
