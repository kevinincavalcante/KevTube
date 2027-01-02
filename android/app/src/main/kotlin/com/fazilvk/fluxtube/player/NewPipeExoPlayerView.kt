package com.fazilvk.fluxtube.player

import android.content.Context
import android.media.audiofx.LoudnessEnhancer
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.LayoutInflater
import android.view.TextureView
import android.view.View
import java.lang.ref.WeakReference
import com.fazilvk.fluxtube.R
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.dash.DashMediaSource
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.source.MergingMediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.upstream.DefaultAllocator
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView

import java.util.concurrent.ConcurrentHashMap

object StreamClientRegistry {
    private val clients = ConcurrentHashMap<String, Triple<String, String, String?>>()

    fun set(
        videoId: String,
        client: String,
        userAgent: String,
        floorUserAgent: String? = null,
    ) {
        if (videoId.isBlank() || userAgent.isBlank()) return
        if (clients.size > 64) clients.clear()
        clients[videoId] = Triple(client, userAgent, floorUserAgent)
    }

    fun clear(videoId: String?) {
        if (!videoId.isNullOrBlank()) clients.remove(videoId)
    }

    /** (client name, primary UA, reel-floor UA?) for [videoId]. */
    fun get(videoId: String?): Triple<String, String, String?>? =
        if (videoId.isNullOrBlank()) null else clients[videoId]
}

@UnstableApi
object NewPipeSharedExoPlayer {
    private var player: ExoPlayer? = null
    private var cache: SimpleCache? = null
    private val surfaceOwners = mutableListOf<WeakReference<NewPipeExoPlayerView>>()
    var sourceKey: String? = null

    private fun pruneDeadOwners() {
        surfaceOwners.removeAll { it.get() == null }
    }

    fun isActiveOwner(view: NewPipeExoPlayerView): Boolean {
        pruneDeadOwners()
        return surfaceOwners.lastOrNull()?.get() === view
    }

    /**
     * Makes [view] the single active [PlayerView] bound to the shared
     * [ExoPlayer]. Detaching the previous owner first prevents two
     * `TextureView`s from racing for the same video surface during route
     * transitions, fullscreen switches, or PiP enter/exit.
     */
    fun attach(view: NewPipeExoPlayerView, forceRebind: Boolean = false) {
        val shared = player ?: return
        pruneDeadOwners()
        val previousOwner = surfaceOwners.lastOrNull()?.get()
        if (previousOwner != null && previousOwner !== view) {
            previousOwner.detachPlayerViewOnly()
        }
        surfaceOwners.removeAll { it.get() === view }
        surfaceOwners.add(WeakReference(view))
        view.bindPlayerView(shared, forceRebind = forceRebind)
    }

    fun rebindIfActive(view: NewPipeExoPlayerView) {
        val shared = player ?: return
        if (!isActiveOwner(view)) return
        view.bindPlayerView(shared, forceRebind = true)
    }

    /**
     * Detaches [view] safely during dispose. An older view tearing down after
     * a newer view already mounted never clears the active video surface; if
     * the top view closes (e.g. exiting fullscreen or PiP), the underlying
     * mounted view automatically reclaims the surface.
     */
    fun detach(view: NewPipeExoPlayerView) {
        pruneDeadOwners()
        val wasTop = surfaceOwners.lastOrNull()?.get() === view
        surfaceOwners.removeAll { it.get() === view }
        view.detachPlayerViewOnly()
        if (wasTop) {
            val shared = player ?: return
            val nextOwner = surfaceOwners.lastOrNull()?.get() ?: return
            nextOwner.bindPlayerView(shared, forceRebind = true)
            nextOwner.notifyStateSafely()
        }
    }

    fun get(context: Context): ExoPlayer {
        val existing = player
        if (existing != null) return existing

        val trackSelector = DefaultTrackSelector(context).apply {
            setParameters(
                buildUponParameters()
                    .setAllowVideoMixedMimeTypeAdaptiveness(true)
                    .setAllowAudioMixedMimeTypeAdaptiveness(true)
            )
        }

        return ExoPlayer.Builder(context.applicationContext)
            .setTrackSelector(trackSelector)
            .setLoadControl(
                DefaultLoadControl.Builder()
                    .setAllocator(DefaultAllocator(true, 64 * 1024))
                    // Match `smarttube-ref` ExoPlayerInitializer defaults:
                    // 500ms starved live streams on the first segment and caused
                    // constant rebuffering / ~3s loops.
                    .setBufferDurationsMs(
                        15_000,
                        60_000,
                        2_500,
                        5_000
                    )
                    .setTargetBufferBytes(-1)
                    .setPrioritizeTimeOverSizeThresholds(true)
                    .build()
            )
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
                    .build(),
                /* handleAudioFocus = */ true
            )
            // Pause when headphones are unplugged or Bluetooth disconnects.
            .setHandleAudioBecomingNoisy(true)
            .build()
            .also { player = it }
    }

    private var loudness: LoudnessEnhancer? = null
    private var loudnessSessionId = C.AUDIO_SESSION_ID_UNSET

    /** Returns false when the boost could not be applied (no audio session yet). */
    fun setVolumeBoost(player: ExoPlayer, gainMb: Int): Boolean {
        return try {
            if (gainMb <= 0) {
                loudness?.enabled = false
                return true
            }
            val sessionId = player.audioSessionId
            // Session 0 is the global output mix; never attach an effect to it.
            if (sessionId == C.AUDIO_SESSION_ID_UNSET) return false
            if (loudness == null || loudnessSessionId != sessionId) {
                loudness?.release()
                loudness = LoudnessEnhancer(sessionId)
                loudnessSessionId = sessionId
            }
            loudness?.setTargetGain(gainMb)
            loudness?.enabled = true
            true
        } catch (e: Exception) {
            false
        }
    }

    @Synchronized
    fun cache(context: Context): SimpleCache {
        val existing = cache
        if (existing != null) return existing

        return SimpleCache(
            context.applicationContext.cacheDir.resolve("exo_media"),
            LeastRecentlyUsedCacheEvictor(256L * 1024L * 1024L),
            StandaloneDatabaseProvider(context.applicationContext)
        ).also { cache = it }
    }

    fun play(): Boolean {
        val existing = player ?: return false
        if (existing.playbackState == Player.STATE_IDLE && existing.mediaItemCount > 0) {
            existing.prepare()
        }
        existing.play()
        return true
    }

    fun pause(): Boolean {
        val existing = player ?: return false
        existing.pause()
        return true
    }

    fun stop(): Boolean {
        val existing = player ?: return false
        existing.stop()
        sourceKey = null
        return true
    }

    fun seekTo(positionMs: Long): Boolean {
        val existing = player ?: return false
        existing.seekTo(positionMs.coerceAtLeast(0))
        return true
    }

    fun seekBy(deltaMs: Long): Long {
        val existing = player ?: return 0L
        val duration = existing.duration
        val upperBound = if (duration == C.TIME_UNSET) Long.MAX_VALUE else duration.coerceAtLeast(0)
        val target = (existing.currentPosition + deltaMs)
            .coerceAtLeast(0)
            .coerceAtMost(upperBound)
        existing.seekTo(target)
        return target
    }
}

@UnstableApi
class NewPipeExoPlayerView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    creationParams: Map<*, *>
) : PlatformView, MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(
        messenger,
        "com.fazilvk.fluxtube/newpipe_exoplayer_$viewId"
    )
    private val httpDataSourceFactory = DefaultHttpDataSource.Factory()
        .setUserAgent(USER_AGENT)
        .setAllowCrossProtocolRedirects(true)
        .setConnectTimeoutMs(15_000)
        .setReadTimeoutMs(15_000)
        .setDefaultRequestProperties(
            mapOf(
                "Origin" to "https://www.youtube.com",
                "Referer" to "https://www.youtube.com/",
                "Accept-Encoding" to "identity",
            ),
        )
    private val dataSourceFactory: DataSource.Factory = CacheDataSource.Factory()
        .setCache(NewPipeSharedExoPlayer.cache(context))
        .setUpstreamDataSourceFactory(YouTubeChunkedHttpDataSource.Factory(httpDataSourceFactory))
        .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
    private val liveDataSourceFactory = DefaultHttpDataSource.Factory()
        .setUserAgent(USER_AGENT)
        .setAllowCrossProtocolRedirects(true)
        .setConnectTimeoutMs(30_000)
        .setReadTimeoutMs(30_000)
        .setDefaultRequestProperties(
            mapOf(
                "Origin" to "https://www.youtube.com",
                "Referer" to "https://www.youtube.com/",
            ),
        )
    private val mediaSourceFactory = ProgressiveMediaSource.Factory(dataSourceFactory)
    // Match `smarttube-ref` ExoMediaSourceFactory: do not enable chunkless
    // preparation on live HLS (causes timestamp resets / ~3s loops on Media3).
    private val liveHlsFactory = HlsMediaSource.Factory(liveDataSourceFactory)
    private val player = NewPipeSharedExoPlayer.get(context)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val positionUpdateRunnable = object : Runnable {
        override fun run() {
            sendState()
            if (player.isPlaying) {
                mainHandler.postDelayed(this, POSITION_UPDATE_INTERVAL_MS)
            }
        }
    }
    private val listener = object : Player.Listener {
        override fun onPlaybackStateChanged(playbackState: Int) {
            if (isLive && playbackState == Player.STATE_ENDED) {
                android.util.Log.w("NewPipeExoPlayer", "Live stream hit STATE_ENDED, requesting refresh")
                channel.invokeMethod("onLiveUrlExpired", mapOf<String, Any?>())
            }
            sendState()
            schedulePositionUpdates()
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            sendState()
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            playerView.keepScreenOn = isPlaying
            sendState()
            schedulePositionUpdates()
        }

        override fun onPositionDiscontinuity(
            oldPosition: Player.PositionInfo,
            newPosition: Player.PositionInfo,
            reason: Int
        ) {
            sendState()
        }

        override fun onPlayerError(error: PlaybackException) {
            val errorCode = error.errorCodeName
            val isPlaylistStuck = errorCode.contains("PlaylistStuck") ||
                error.cause?.javaClass?.simpleName?.contains("PlaylistStuck") == true
            val httpStatus = (error.cause as? HttpDataSource.InvalidResponseCodeException)?.responseCode
            channel.invokeMethod(
                "onError",
                mapOf(
                    "message" to (error.message ?: "Playback error"),
                    "code" to errorCode,
                    "httpStatus" to httpStatus,
                    "isPlaylistStuck" to isPlaylistStuck,
                    "sourceType" to sourceType,
                    "isLive" to isLive,
                    "client" to activeClientName
                )
            )
            if (isPlaylistStuck && isLive) {
                android.util.Log.w("NewPipeExoPlayer", "Live HLS playlist stuck, requesting URL refresh")
                channel.invokeMethod("onLiveUrlExpired", mapOf<String, Any?>())
            }
        }
    }
    private val playerView = (LayoutInflater.from(context)
        .inflate(R.layout.newpipe_player_view, null) as PlayerView).apply {
        keepScreenOn = this@NewPipeExoPlayerView.player.isPlaying
        resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
    }

    private var sourceType = ""
    private var isLive = false
    private var activeClientName = "default"
    private var isDisposed = false
    private val attachStateListener = object : View.OnAttachStateChangeListener {
        override fun onViewAttachedToWindow(v: View) {
            mainHandler.post {
                if (!isDisposed) {
                    NewPipeSharedExoPlayer.rebindIfActive(this@NewPipeExoPlayerView)
                }
            }
        }

        override fun onViewDetachedFromWindow(v: View) = Unit
    }

    init {
        channel.setMethodCallHandler(this)
        player.addListener(listener)
        playerView.addOnAttachStateChangeListener(attachStateListener)
        NewPipeSharedExoPlayer.attach(this)
        load(creationParams)
    }

    internal fun bindPlayerView(shared: ExoPlayer, forceRebind: Boolean) {
        if (isDisposed) return
        if (forceRebind || playerView.player !== shared) {
            if (playerView.player != null) {
                playerView.player = null
            }
            playerView.player = shared
            val surface = playerView.videoSurfaceView
            if (forceRebind && surface is TextureView && surface.isAvailable) {
                shared.clearVideoTextureView(surface)
                shared.setVideoTextureView(surface)
            }
            playerView.invalidate()
        }
        playerView.keepScreenOn = shared.isPlaying
    }

    internal fun detachPlayerViewOnly() {
        if (playerView.player != null) {
            playerView.player = null
        }
        playerView.keepScreenOn = false
    }

    internal fun notifyStateSafely() {
        if (isDisposed) return
        runCatching { sendState() }
    }

    override fun getView(): View = playerView

    override fun dispose() {
        isDisposed = true
        mainHandler.removeCallbacksAndMessages(null)
        playerView.removeOnAttachStateChangeListener(attachStateListener)
        player.removeListener(listener)
        channel.setMethodCallHandler(null)
        NewPipeSharedExoPlayer.detach(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "play" -> {
                if (player.playbackState == Player.STATE_IDLE && player.mediaItemCount > 0) {
                    player.prepare()
                }
                player.play()
                result.success(null)
            }
            "pause" -> {
                player.pause()
                result.success(null)
            }
            "stop" -> {
                player.stop()
                NewPipeSharedExoPlayer.sourceKey = null
                playerView.keepScreenOn = false
                sendState()
                result.success(null)
            }
            "seekTo" -> {
                val positionMs = (call.argument<Number>("positionMs") ?: 0).toLong()
                player.seekTo(positionMs.coerceAtLeast(0))
                result.success(null)
            }
            "load" -> {
                val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                val keepPosition = args["keepPosition"] as? Boolean ?: false
                val mergedArgs = args.toMutableMap()
                if (keepPosition && !mergedArgs.containsKey("startPositionMs")) {
                    mergedArgs["startPositionMs"] = player.currentPosition.coerceAtLeast(0)
                }
                load(mergedArgs)
                result.success(null)
            }
            "setSpeed" -> {
                val speed = (call.argument<Number>("speed") ?: 1.0).toFloat()
                player.setPlaybackSpeed(speed.coerceIn(0.25f, 3.0f))
                result.success(null)
            }
            "setLooping" -> {
                val looping = call.argument<Boolean>("looping") ?: false
                player.repeatMode = if (looping) Player.REPEAT_MODE_ONE else Player.REPEAT_MODE_OFF
                result.success(null)
            }
            "setSkipSilence" -> {
                player.skipSilenceEnabled = call.argument<Boolean>("enabled") ?: false
                result.success(null)
            }
            "setVolumeBoost" -> {
                val gainMb = (call.argument<Number>("gainMb") ?: 0).toInt()
                result.success(NewPipeSharedExoPlayer.setVolumeBoost(player, gainMb))
            }
            "getPosition" -> result.success(player.currentPosition.coerceAtLeast(0))
            "getDuration" -> {
                val duration = player.duration
                result.success(if (duration == C.TIME_UNSET) 0 else duration.coerceAtLeast(0))
            }
            "isPlaying" -> result.success(player.isPlaying)
            "setResizeMode" -> {
                playerView.resizeMode = resizeModeFrom(call.argument<String>("fitMode"))
                result.success(null)
            }
            "reattach" -> {
                NewPipeSharedExoPlayer.attach(this, forceRebind = true)
                sendState()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Settings > Pause on Phone Call. Absent on re-attach, so keep the current value. */
    private fun applyAudioFocus(params: Map<*, *>) {
        val enabled = params["handleAudioFocus"] as? Boolean ?: return
        player.setAudioAttributes(MEDIA_AUDIO_ATTRIBUTES, enabled)
    }

    private fun load(params: Map<*, *>) {
        applyAudioFocus(params)
        val attachOnly = params["attachOnly"] as? Boolean ?: false
        if (attachOnly) {
            playerView.resizeMode = resizeModeFrom(params["fitMode"] as? String)
            NewPipeSharedExoPlayer.attach(this, forceRebind = true)
            sendState()
            return
        }

        sourceType = params["sourceType"] as? String ?: "progressive"
        isLive = params["isLive"] as? Boolean ?: false
        val sourceKey = params["sourceKey"] as? String
        val videoId = (params["videoId"] as? String)?.takeIf { it.isNotBlank() }
            ?: sourceKey?.substringBefore('|')?.takeIf { it.isNotBlank() }
        val clearUserAgent = params["clearUserAgent"] as? Boolean ?: false
        if (clearUserAgent) {
            StreamClientRegistry.clear(videoId)
        }
        val explicitUa = (params["userAgent"] as? String)?.takeIf { it.isNotBlank() }
        val registered = if (clearUserAgent) null else StreamClientRegistry.get(videoId)
        // Muxed formats merged from the reel floor were minted under the
        // ANDROID identity; fetching them with the primary client's UA is
        // rejected by the CDN (403), so progressive loads use the floor UA
        // when the engine registered one.
        val floorUa = if (sourceType == "progressive") registered?.third else null
        val effectiveUserAgent = explicitUa ?: floorUa ?: registered?.second ?: USER_AGENT
        activeClientName = when {
            explicitUa != null -> "explicit"
            floorUa != null -> "reel-floor"
            registered != null -> registered.first
            else -> "default"
        }
        httpDataSourceFactory.setUserAgent(effectiveUserAgent)
        liveDataSourceFactory.setUserAgent(effectiveUserAgent)
        val startPositionMs = (params["startPositionMs"] as? Number)?.toLong() ?: 0L
        val playWhenReady = params["playWhenReady"] as? Boolean ?: true
        playerView.resizeMode = resizeModeFrom(params["fitMode"] as? String)

        if (!sourceKey.isNullOrBlank() &&
            NewPipeSharedExoPlayer.sourceKey == sourceKey &&
            player.mediaItemCount > 0
        ) {
            NewPipeSharedExoPlayer.attach(this)
            if (player.playbackState == Player.STATE_IDLE) {
                player.prepare()
            }
            player.playWhenReady = playWhenReady
            schedulePositionUpdates()
            sendState()
            return
        }

        val mediaSource = when (sourceType) {
            "dash" -> {
                val manifestUrl = params["manifestUrl"] as? String
                if (manifestUrl.isNullOrBlank()) return
                val factory = if (isLive) liveDataSourceFactory else dataSourceFactory
                DashMediaSource.Factory(factory)
                    .createMediaSource(mediaItem(manifestUrl, params))
            }
            "hls" -> {
                val manifestUrl = params["manifestUrl"] as? String
                if (manifestUrl.isNullOrBlank()) return
                val factory = if (isLive) liveHlsFactory else HlsMediaSource.Factory(dataSourceFactory)
                factory.createMediaSource(mediaItem(manifestUrl, params))
            }
            "merging" -> {
                val videoUrl = params["videoUrl"] as? String
                val audioUrl = params["audioUrl"] as? String
                if (videoUrl.isNullOrBlank() || audioUrl.isNullOrBlank()) return
                val videoSource = mediaSourceFactory
                    .createMediaSource(mediaItem(videoUrl, params))
                val audioSource = mediaSourceFactory
                    .createMediaSource(MediaItem.fromUri(Uri.parse(audioUrl)))
                MergingMediaSource(videoSource, audioSource)
            }
            else -> {
                val videoUrl = params["videoUrl"] as? String
                if (videoUrl.isNullOrBlank()) return
                mediaSourceFactory.createMediaSource(mediaItem(videoUrl, params))
            }
        }

        // On live HLS/DASH streams, passing `0` (or a saved position) forces
        // ExoPlayer to seek to the oldest expired DVR segment instead of the
        // live edge, causing ~3s playback followed by loops or abrupt ends.
        if (isLive) {
            player.setMediaSource(mediaSource, C.TIME_UNSET)
        } else {
            player.setMediaSource(mediaSource, startPositionMs.coerceAtLeast(0))
        }
        NewPipeSharedExoPlayer.attach(this)
        NewPipeSharedExoPlayer.sourceKey = sourceKey
        player.playWhenReady = playWhenReady
        player.prepare()
        schedulePositionUpdates()
        sendState()
    }

    private fun mediaItem(url: String, params: Map<*, *>): MediaItem {
        val selectedSubtitleUrl = params["selectedSubtitleUrl"] as? String
        val selectedSubtitleLanguage = params["selectedSubtitleLanguage"] as? String
        val builder = MediaItem.Builder().setUri(Uri.parse(url))
        if (isLive) {
            // Keep a safe live offset and steady 1.0x speed so ExoPlayer does
            // not constantly chase the live edge and starve the buffer.
            builder.setLiveConfiguration(
                MediaItem.LiveConfiguration.Builder()
                    .setTargetOffsetMs(15_000L)
                    .setMinPlaybackSpeed(1.0f)
                    .setMaxPlaybackSpeed(1.0f)
                    .build()
            )
        }
        if (!selectedSubtitleUrl.isNullOrBlank()) {
            builder.setSubtitleConfigurations(
                listOf(
                    MediaItem.SubtitleConfiguration.Builder(Uri.parse(selectedSubtitleUrl))
                        .setMimeType(mimeTypeForSubtitle(selectedSubtitleUrl))
                        .setLanguage(selectedSubtitleLanguage)
                        .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                        .build()
                )
            )
        }
        return builder.build()
    }

    private fun mimeTypeForSubtitle(url: String): String {
        val lower = url.lowercase()
        return when {
            lower.contains("ttml") || lower.endsWith(".ttml") || lower.endsWith(".xml") ->
                MimeTypes.APPLICATION_TTML
            lower.endsWith(".srt") -> MimeTypes.APPLICATION_SUBRIP
            else -> MimeTypes.TEXT_VTT
        }
    }

    private fun sendState() {
        val duration = player.duration
        channel.invokeMethod(
            "onState",
            mapOf(
                "isPlaying" to player.isPlaying,
                "playWhenReady" to (player.playWhenReady &&
                    player.playbackState != Player.STATE_ENDED &&
                    player.playbackState != Player.STATE_IDLE),
                "isBuffering" to (player.playbackState == Player.STATE_BUFFERING),
                "positionMs" to player.currentPosition.coerceAtLeast(0),
                "durationMs" to if (duration == C.TIME_UNSET) 0 else duration.coerceAtLeast(0),
                "sourceType" to sourceType,
                "isLive" to isLive
            )
        )
    }

    private fun schedulePositionUpdates() {
        mainHandler.removeCallbacks(positionUpdateRunnable)
        if (player.isPlaying) {
            mainHandler.postDelayed(positionUpdateRunnable, POSITION_UPDATE_INTERVAL_MS)
        }
    }

    private fun resizeModeFrom(fitMode: String?): Int {
        return when (fitMode) {
            "cover" -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
            "fill" -> AspectRatioFrameLayout.RESIZE_MODE_FILL
            else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
        }
    }

    companion object {
        private val MEDIA_AUDIO_ATTRIBUTES: AudioAttributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
            .build()
        private const val POSITION_UPDATE_INTERVAL_MS = 1_000L
        private const val USER_AGENT =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
    }
}
