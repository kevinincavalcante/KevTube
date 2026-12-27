package com.fazilvk.fluxtube.kevtune

import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.content.ContextCompat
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
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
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
    @Volatile
    private var endedDispatchedFor: String? = null

    /**
     * Guards against missing WAKE_LOCK permission on unusual ROMs (mirrors
     * InterTune's #356 guard).
     */
    private val mayHoldWakeLock: Boolean by lazy {
        ContextCompat.checkSelfPermission(
            appContext,
            android.Manifest.permission.WAKE_LOCK,
        ) == PackageManager.PERMISSION_GRANTED
    }

    /**
     * Short-lived CPU + Wi-Fi locks covering the gap where ExoPlayer releases
     * its own wake locks (STATE_ENDED -> Dart skipNext -> play -> resolve ->
     * STATE_READY, plus online retry probes). Without these, Doze / OEM battery
     * freezers throttle track transitions while the screen is off.
     */
    private val wakeLockLock = Any()
    private val transitionWakeLock: PowerManager.WakeLock? by lazy {
        if (!mayHoldWakeLock) return@lazy null
        runCatching {
            val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
            pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "kevtube:kevtune_transition")
                ?.apply { setReferenceCounted(false) }
        }.getOrNull()
    }
    private val transitionWifiLock: WifiManager.WifiLock? by lazy {
        if (!mayHoldWakeLock) return@lazy null
        runCatching {
            val wm = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                @Suppress("DEPRECATION")
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            wm?.createWifiLock(mode, "kevtube:kevtune_transition")
                ?.apply { setReferenceCounted(false) }
        }.getOrNull()
    }
    private val releaseLocksRunnable = Runnable { releaseTransitionLocks() }

    /**
     * Connectivity observer (matching InterTune's NetworkConnectivityObserver):
     * tracks all internet-capable networks so a secondary link dropping does not
     * look offline, and wakes [awaitNetworkAndResolve] immediately when a network
     * returns.
     */
    private val connectivityManager: ConnectivityManager? by lazy {
        appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    }
    private val availableNetworks = mutableSetOf<Network>()
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    @Volatile
    private var isNetworkConnected: Boolean = true
    @Volatile
    private var networkWakeSignal: CompletableDeferred<Unit>? = null

    private fun isCurrentlyOnline(): Boolean = runCatching {
        val cm = connectivityManager ?: return@runCatching true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val active = cm.activeNetwork ?: return@runCatching false
            cm.getNetworkCapabilities(active)
                ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
        } else {
            @Suppress("DEPRECATION")
            cm.activeNetworkInfo?.isConnected == true
        }
    }.getOrDefault(true)

    private fun ensureNetworkObserver() {
        synchronized(availableNetworks) {
            if (networkCallback != null) return
            val cm = connectivityManager ?: return
            isNetworkConnected = isCurrentlyOnline()
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    synchronized(availableNetworks) { availableNetworks.add(network) }
                    isNetworkConnected = true
                    networkWakeSignal?.complete(Unit)
                }

                override fun onLost(network: Network) {
                    val remaining = synchronized(availableNetworks) {
                        availableNetworks.remove(network)
                        availableNetworks.size
                    }
                    isNetworkConnected = remaining > 0 || isCurrentlyOnline()
                    if (isNetworkConnected) {
                        networkWakeSignal?.complete(Unit)
                    }
                }
            }
            val request = NetworkRequest.Builder()
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
            runCatching {
                cm.registerNetworkCallback(request, callback)
                networkCallback = callback
            }.onFailure {
                Log.w(TAG, "Failed to register network callback: ${it.message}")
            }
        }
    }

    private fun unregisterNetworkObserver() {
        val cb = synchronized(availableNetworks) {
            val current = networkCallback
            networkCallback = null
            availableNetworks.clear()
            current
        }
        if (cb != null) {
            runCatching { connectivityManager?.unregisterNetworkCallback(cb) }
        }
        networkWakeSignal?.cancel()
        networkWakeSignal = null
    }

    private fun acquireTransitionLocks(timeoutMs: Long) {
        if (!mayHoldWakeLock) return
        synchronized(wakeLockLock) {
            runCatching { transitionWakeLock?.acquire(timeoutMs) }
            runCatching {
                val wl = transitionWifiLock
                if (wl != null && !wl.isHeld) wl.acquire()
            }
            mainHandler.removeCallbacks(releaseLocksRunnable)
            mainHandler.postDelayed(releaseLocksRunnable, timeoutMs)
        }
    }

    private fun releaseTransitionLocks() {
        synchronized(wakeLockLock) {
            mainHandler.removeCallbacks(releaseLocksRunnable)
            runCatching {
                val cpu = transitionWakeLock
                if (cpu != null && cpu.isHeld) cpu.release()
            }
            runCatching {
                val wifi = transitionWifiLock
                if (wifi != null && wifi.isHeld) wifi.release()
            }
        }
    }

    private fun dispatchTrackEnded(videoId: String?) {
        if (videoId != null && endedDispatchedFor == videoId) return
        endedDispatchedFor = videoId
        // Hold CPU + Wi-Fi awake across the native->Dart->native track transition.
        acquireTransitionLocks(TRANSITION_LOCK_TIMEOUT_MS)
        mainHandler.post {
            channel.invokeMethod(
                "onTrackEnded",
                mapOf("videoId" to videoId),
            )
        }
    }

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
        ensureNetworkObserver()
        player?.let { return it }
        return ExoPlayer.Builder(appContext)
            .setLoadControl(
                DefaultLoadControl.Builder()
                    .setAllocator(DefaultAllocator(true, 64 * 1024))
                    // Buffer up to 5 min (matching InterTune) so full tracks load
                    // in a single burst instead of waking the radio repeatedly.
                    .setBufferDurationsMs(30_000, 300_000, 1_500, 3_500)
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
            .setWakeMode(if (mayHoldWakeLock) C.WAKE_MODE_NETWORK else C.WAKE_MODE_NONE)
            .setHandleAudioBecomingNoisy(true)
            .build()
            .also { exo ->
                exo.addListener(
                    object : Player.Listener {
                        override fun onPlaybackStateChanged(playbackState: Int) {
                            emitState()
                            when (playbackState) {
                                Player.STATE_READY -> {
                                    if (resolveJob?.isActive != true) {
                                        releaseTransitionLocks()
                                    }
                                }
                                Player.STATE_ENDED -> {
                                    dispatchTrackEnded(activeVideoId)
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
                            val exoRef = player
                            val pos = exoRef?.currentPosition?.coerceAtLeast(0L) ?: 0L
                            val dur = exoRef?.duration?.takeIf { it != C.TIME_UNSET && it > 0L } ?: 0L
                            val alreadyRetried = playerErrorRetriedFor == vid
                            val networkError = error.errorCode in networkPlayerErrorCodes
                            // If a network/IO error hits at the very tail of a track
                            // (e.g. closing/reopening the last chunk), advance cleanly
                            // instead of looping forever trying to re-resolve 9:29 / -0:00.
                            if (networkError && dur > 0L && pos >= dur - NEAR_END_THRESHOLD_MS &&
                                exoRef?.repeatMode != Player.REPEAT_MODE_ONE
                            ) {
                                emitLog("Near-end IO error for $vid (${pos}ms/${dur}ms); advancing")
                                dispatchTrackEnded(vid)
                                return
                            }
                            // Re-resolve once on expired URL / transient stream error, and
                            // retry on network-class failures - keeping the position so a
                            // mid-track recovery resumes where it cut off.
                            if (!alreadyRetried || networkError) {
                                if (!alreadyRetried) playerErrorRetriedFor = vid
                                pendingResumePositionMs = pos
                                emitLog("Auto re-resolving audio stream for $vid after player error (network=$networkError)")
                                playVideo(vid, isRetry = true)
                                return
                            }
                            releaseTransitionLocks()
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
        ensureNetworkObserver()
        acquireTransitionLocks(RESOLVE_LOCK_TIMEOUT_MS)
        activeVideoId = videoId
        activeFormatCodec = null
        activeFormatBitrateKbps = 0
        activeFormatSampleRate = 0
        if (!isRetry) {
            playerErrorRetriedFor = null
            endedDispatchedFor = null
            pendingResumePositionMs = 0L
        } else {
            preloadedStreams.remove(videoId)
        }
        val initialPosMs = if (isRetry) pendingResumePositionMs.coerceAtLeast(0L) else 0L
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
                    "positionMs" to initialPosMs,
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
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.w(TAG, "Failed to resolve audio for $videoId: ${e.message}")
                emitLog("resolve failed for $videoId: ${e.message}")
                if (activeVideoId != videoId) return@launch
                if (isNetworkFailure(e)) {
                    awaitNetworkAndResolve(videoId)
                    return@launch
                }
                releaseTransitionLocks()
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
     * Network recovery combining InterTune's NetworkRetryPolicy with
     * ConnectivityManager callbacks:
     * - When genuinely offline, releases transition locks to save battery,
     *   shows the offline waiting notice, and wakes immediately when a
     *   network returns (with a 15s fallback poll).
     * - When online, retries with transition locks held using a bounded
     *   backoff ladder (2s, 4s, 8s, 12s, 15s) and shows "Reconectando…"
     *   instead of falsely claiming there is no internet.
     */
    private suspend fun awaitNetworkAndResolve(videoId: String) {
        val resumeAt = pendingResumePositionMs
        var onlineAttempt = 0
        var lastMessage: String? = null
        var lastError: Exception? = null

        fun emitWaiting(msg: String) {
            if (lastMessage == msg) return
            lastMessage = msg
            mainHandler.post {
                if (activeVideoId != videoId) return@post
                channel.invokeMethod(
                    "onPlaybackWaiting",
                    mapOf(
                        "videoId" to videoId,
                        "message" to msg,
                    ),
                )
            }
        }

        while (activeVideoId == videoId) {
            val online = isNetworkConnected || isCurrentlyOnline()
            if (!online) {
                onlineAttempt = 0
                releaseTransitionLocks()
                emitWaiting("Sem internet. A música volta sozinha quando a conexão voltar.")
                val signal = CompletableDeferred<Unit>()
                networkWakeSignal = signal
                if (isNetworkConnected || isCurrentlyOnline()) {
                    if (networkWakeSignal === signal) networkWakeSignal = null
                    continue
                }
                try {
                    withTimeoutOrNull(OFFLINE_POLL_MS) { signal.await() }
                } finally {
                    if (networkWakeSignal === signal) networkWakeSignal = null
                }
                if (activeVideoId != videoId) return
                if (!(isNetworkConnected || isCurrentlyOnline())) continue
            } else {
                onlineAttempt++
                if (onlineAttempt > MAX_ONLINE_RETRY_ATTEMPTS) {
                    releaseTransitionLocks()
                    mainHandler.post {
                        if (activeVideoId != videoId) return@post
                        channel.invokeMethod(
                            "onPlaybackError",
                            mapOf(
                                "videoId" to videoId,
                                "message" to friendlyError(lastError?.message),
                            ),
                        )
                    }
                    return
                }
                acquireTransitionLocks(RETRY_LOCK_TIMEOUT_MS)
                emitWaiting("Reconectando…")
                val backoffMs = ONLINE_RETRY_DELAYS_MS
                    .getOrElse(onlineAttempt - 1) { ONLINE_RETRY_DELAYS_MS.last() }
                delay(backoffMs)
            }

            if (activeVideoId != videoId) return
            acquireTransitionLocks(RETRY_LOCK_TIMEOUT_MS)
            try {
                val raw = engine.getStreamInfo(videoId, fast = onlineAttempt % 2 == 1)
                if (activeVideoId != videoId) return
                if (pendingResumePositionMs == 0L) pendingResumePositionMs = resumeAt
                emitLog("network recovered for $videoId (onlineAttempt=$onlineAttempt); resuming playback")
                applyResolvedStream(videoId, raw)
                return
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                lastError = e
                emitLog("recovery attempt=$onlineAttempt online=$online for $videoId failed: ${e.message.orEmpty()}")
                if (!isNetworkFailure(e)) {
                    releaseTransitionLocks()
                    mainHandler.post {
                        if (activeVideoId != videoId) return@post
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
            } catch (e: CancellationException) {
                throw e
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
        releaseTransitionLocks()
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
        endedDispatchedFor = null
        releaseTransitionLocks()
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
        unregisterNetworkObserver()
        releaseTransitionLocks()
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
        private const val TRANSITION_LOCK_TIMEOUT_MS = 30_000L
        private const val RESOLVE_LOCK_TIMEOUT_MS = 90_000L
        private const val RETRY_LOCK_TIMEOUT_MS = 45_000L
        private const val NEAR_END_THRESHOLD_MS = 3_000L
        private const val OFFLINE_POLL_MS = 15_000L
        private const val MAX_ONLINE_RETRY_ATTEMPTS = 5
        private val ONLINE_RETRY_DELAYS_MS = longArrayOf(2_000L, 4_000L, 8_000L, 12_000L, 15_000L)
        private const val DEFAULT_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    }
}
