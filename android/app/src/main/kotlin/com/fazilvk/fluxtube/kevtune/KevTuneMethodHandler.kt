package com.fazilvk.fluxtube.kevtune

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.media3.common.util.UnstableApi
import com.fazilvk.fluxtube.smarttube.SmartTubeAccountClient
import com.fazilvk.fluxtube.smarttube.SmartTubeEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

@UnstableApi
class KevTuneMethodHandler(
    appContext: Context,
    engine: SmartTubeEngine,
    accountClient: SmartTubeAccountClient,
    private val channel: MethodChannel,
) : MethodChannel.MethodCallHandler {

    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val mainHandler = Handler(Looper.getMainLooper())
    private val client = KevTuneMusicClient(
        appContext = appContext,
        tvAuth = engine.tvAuth,
        tvAccountClient = accountClient,
    )
    private val downloadStore = KevTuneDownloadStore(
        appContext = appContext,
        engine = engine,
        channel = channel,
        scope = scope,
    )
    private val audioPlayer = KevTuneAudioPlayer(
        appContext = appContext,
        engine = engine,
        channel = channel,
        scope = scope,
        downloadStore = downloadStore,
    )

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getAuthStatus" -> launchString(result) { client.getAuthStatus() }
            "getHome" -> {
                val params = call.argument<String>("params")
                val continuation = call.argument<String>("continuation")
                launchString(result) { client.getHome(params, continuation) }
            }
            "getExplore" -> launchString(result) { client.getExplore() }
            "getLibrary" -> launchString(result) { client.getLibrary() }
            "browse" -> {
                val browseId = call.argument<String>("browseId")
                    ?: return result.error("MISSING_ARG", "browseId is required", null)
                val params = call.argument<String>("params")
                launchString(result) { client.browse(browseId, params) }
            }
            "browseContinuation" -> {
                val continuation = call.argument<String>("continuation")
                    ?: return result.error("MISSING_ARG", "continuation is required", null)
                launchString(result) { client.browseContinuation(continuation) }
            }
            "search" -> {
                val query = call.argument<String>("query").orEmpty()
                if (query.isBlank()) {
                    return result.error("MISSING_ARG", "query is required", null)
                }
                val filter = call.argument<String>("filter")
                launchString(result) { client.search(query, filter) }
            }
            "getSuggestions" -> {
                val input = call.argument<String>("input").orEmpty()
                launchString(result) { client.getSuggestions(input) }
            }
            "getRadio" -> {
                val videoId = call.argument<String>("videoId")
                    ?: return result.error("MISSING_ARG", "videoId is required", null)
                val playlistId = call.argument<String>("playlistId")
                launchString(result) { client.getRadio(videoId, playlistId) }
            }
            "getLyrics" -> {
                val videoId = call.argument<String>("videoId")
                    ?: return result.error("MISSING_ARG", "videoId is required", null)
                val title = call.argument<String>("title")
                val artist = call.argument<String>("artist")
                val durationSec = (call.argument<Number>("durationSec") ?: 0).toInt()
                launchString(result) { client.getLyrics(videoId, title, artist, durationSec) }
            }
            "deletePlaylist" -> {
                val playlistId = call.argument<String>("playlistId")
                    ?: return result.error("MISSING_ARG", "playlistId is required", null)
                launchBool(result) { client.deletePlaylist(playlistId) }
            }
            "isLiked" -> {
                val videoId = call.argument<String>("videoId")
                    ?: return result.error("MISSING_ARG", "videoId is required", null)
                launchBool(result) { client.isLiked(videoId) }
            }
            "rate" -> {
                val videoId = call.argument<String>("videoId")
                    ?: return result.error("MISSING_ARG", "videoId is required", null)
                val action = call.argument<String>("action") ?: "like"
                launchBool(result) { client.rate(videoId, action) }
            }
            "savePlaylist" -> {
                val playlistId = call.argument<String>("playlistId")
                    ?: return result.error("MISSING_ARG", "playlistId is required", null)
                val save = call.argument<Boolean>("save") ?: true
                launchBool(result) { client.savePlaylist(playlistId, save) }
            }
            "subscribeChannel" -> {
                val channelId = call.argument<String>("channelId")
                    ?: return result.error("MISSING_ARG", "channelId is required", null)
                val subscribe = call.argument<Boolean>("subscribe") ?: true
                launchBool(result) { client.subscribeChannel(channelId, subscribe) }
            }
            // --- Offline downloads ---
            "getDownloads" -> {
                launchString(result) { downloadStore.listDownloadsJson() }
            }
            "enqueueDownloads" -> {
                val tracksJson = call.argument<String>("tracksJson") ?: "[]"
                val playlistJson = call.argument<String>("playlistJson")
                val added = downloadStore.enqueue(tracksJson, playlistJson)
                result.success(added)
            }
            "removeDownload" -> {
                val videoId = call.argument<String>("videoId")
                    ?: return result.error("MISSING_ARG", "videoId is required", null)
                launchBool(result) { downloadStore.remove(videoId) }
            }
            "removeDownloads" -> {
                val videoIdsJson = call.argument<String>("videoIdsJson") ?: "[]"
                scope.launch {
                    try {
                        val removed = downloadStore.removeBatch(videoIdsJson)
                        mainHandler.post { result.success(removed) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error("KEVTUNE_ERROR", e.message ?: "Failed to remove downloads", null)
                        }
                    }
                }
            }
            "unlinkDownloadPlaylist" -> {
                val playlistId = call.argument<String>("playlistId")
                    ?: return result.error("MISSING_ARG", "playlistId is required", null)
                launchBool(result) { downloadStore.unlinkPlaylist(playlistId) }
            }
            // --- Audio player controls ---
            "play" -> {
                val videoId = call.argument<String>("videoId")
                    ?: return result.error("MISSING_ARG", "videoId is required", null)
                audioPlayer.playVideo(videoId)
                result.success(true)
            }
            "preload" -> {
                val videoId = call.argument<String>("videoId")
                audioPlayer.preloadNext(videoId)
                result.success(true)
            }
            "resume" -> {
                audioPlayer.resume()
                result.success(true)
            }
            "pause" -> {
                audioPlayer.pause()
                result.success(true)
            }
            "stop" -> {
                audioPlayer.stop()
                result.success(true)
            }
            "seekTo" -> {
                val posMs = (call.argument<Number>("positionMs") ?: 0).toLong()
                audioPlayer.seekTo(posMs)
                result.success(true)
            }
            "setSpeed" -> {
                val speed = (call.argument<Number>("speed") ?: 1.0).toDouble()
                audioPlayer.setSpeed(speed)
                result.success(true)
            }
            "setLooping" -> {
                val loop = call.argument<Boolean>("looping") ?: false
                audioPlayer.setLooping(loop)
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun launchString(result: MethodChannel.Result, block: suspend () -> String) {
        scope.launch {
            try {
                val payload = block()
                mainHandler.post { result.success(payload) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("KEVTUNE_ERROR", e.message ?: "KevTune request failed", null)
                }
            }
        }
    }

    private fun launchBool(result: MethodChannel.Result, block: suspend () -> Boolean) {
        scope.launch {
            try {
                val ok = block()
                mainHandler.post { result.success(ok) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("KEVTUNE_ERROR", e.message ?: "KevTune request failed", null)
                }
            }
        }
    }

    fun dispose() {
        audioPlayer.release()
        scope.cancel()
    }
}
