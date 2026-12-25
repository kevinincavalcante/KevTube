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
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheDataSource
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
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val httpDataSourceFactory = DefaultHttpDataSource.Factory()
        .setUserAgent(DEFAULT_UA)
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

    private val dataSourceFactory = CacheDataSource.Factory()
        .setCache(NewPipeSharedExoPlayer.cache(appContext))
        .setUpstreamDataSourceFactory(YouTubeChunkedHttpDataSource.Factory(httpDataSourceFactory))
        .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)

    private val mediaSourceFactory = ProgressiveMediaSource.Factory(dataSourceFactory)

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

    /** Parse + source application shared by the fresh resolve and the network-recovery loop. */
    private suspend fun applyResolvedStream(videoId: String, raw: String) {
        val root = JsonParser.parseString(raw).asJsonObject
        val audioArr = root.getAsJsonArray("audioStreams")

        var bestUrl: String? = null
        var bestScore = -1
        var bestCodec: String? = null
        var bestBitrateKbps = 0
        var bestSampleRate = 0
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
                }
            }
        }
        if (bestUrl == null) {
            // Fallback to a muxed stream if no audio-only format exists.
            val muxed = root.getAsJsonArray("videoStreams")
            bestUrl = muxed?.firstOrNull()
                ?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("url")?.takeIf { it.isJsonPrimitive }?.asString
        }
        if (bestUrl.isNullOrBlank()) {
            throw IllegalStateException("No playable audio stream for $videoId")
        }

        activeFormatCodec = bestCodec
        activeFormatBitrateKbps = bestBitrateKbps
        activeFormatSampleRate = bestSampleRate

        val registeredUa = StreamClientRegistry.get(videoId)?.second ?: DEFAULT_UA
        mainHandler.post {
            if (activeVideoId != videoId) return@post
            httpDataSourceFactory.setUserAgent(registeredUa)
            val exo = ensurePlayer()
            val source = mediaSourceFactory.createMediaSource(MediaItem.fromUri(Uri.parse(bestUrl)))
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
        mainHandler.removeCallbacks(positionRunnable)
        mainHandler.post {
            player?.release()
            player = null
        }
    }

    companion object {
        private const val TAG = "KevTuneAudioPlayer"
        private const val DEFAULT_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    }
}
