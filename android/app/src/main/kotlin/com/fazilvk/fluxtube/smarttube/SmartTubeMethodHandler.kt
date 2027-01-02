package com.fazilvk.fluxtube.smarttube

import android.app.Activity
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * MethodChannel handler for the SmartTube (MediaServiceCore) playback
 * engine. Playback-only by design: feed/home/search/comments stay on the
 * GrayJay engine (see NewPipeChannel routing on the Dart side).
 */
class SmartTubeMethodHandler(activity: Activity) : MethodChannel.MethodCallHandler {
    private val appContext = activity.applicationContext
    internal val avatarResolver = ChannelAvatarResolver(appContext)
    internal val engine = SmartTubeEngine(appContext, avatarResolver)
    internal val accountClient = SmartTubeAccountClient(
        engine.tvAuth,
        avatarResolver = avatarResolver,
    )
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val mainHandler = Handler(Looper.getMainLooper())

    init {
        // Prime pools/minter at app start so the first tapped video does
        // not pay cold-start costs (see SmartTubeEngine.warmUp).
        scope.launch { engine.warmUp() }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isAvailable" -> result.success(true)
            "getNetworkType" -> result.success(currentNetworkType())
            "getTvAuthStatus" -> result.success(engine.tvAuth.isLoggedIn())
            "startTvLogin" -> launchString(result) { engine.tvAuth.startDeviceAuth() }
            "pollTvLogin" -> {
                val deviceCode = call.argument<String>("deviceCode")
                    ?: return result.error("MISSING_ARG", "deviceCode is required", null)
                launchString(result) { engine.tvAuth.pollDeviceAuth(deviceCode) }
            }
            "logoutTv" -> {
                engine.tvAuth.logout()
                result.success(true)
            }
            "getCachedChannelAvatar" -> {
                val channelId = call.argument<String>("channelId")
                val name = call.argument<String>("name")
                result.success(avatarResolver.get(channelId, name))
            }
            "fetchChannelAvatar" -> {
                val channelId = call.argument<String>("channelId")
                val name = call.argument<String>("name")
                val videoId = call.argument<String>("videoId")
                launchString(result) {
                    avatarResolver.fetch(channelId, name, videoId).orEmpty()
                }
            }
            "putChannelAvatar" -> {
                val channelId = call.argument<String>("channelId")
                val name = call.argument<String>("name")
                val url = call.argument<String>("url")
                avatarResolver.put(channelId, name, url)
                result.success(true)
            }
            "seedChannelAvatars" -> {
                val entries = call.argument<List<Map<String, Any?>>>("entries").orEmpty()
                val triples = entries.map { entry ->
                    Triple(
                        entry["channelId"] as? String,
                        entry["name"] as? String,
                        entry["url"] as? String,
                    )
                }
                result.success(avatarResolver.seed(triples))
            }
            "getTvHomeFeed" -> {
                val continuation = call.argument<String>("continuation")
                launchString(result) { accountClient.getHomeFeed(continuation) }
            }
            "getTvTopicFeed" -> {
                val browseId = call.argument<String>("browseId")
                    ?: return result.error("MISSING_ARG", "browseId is required", null)
                val includeSubscribedLive = call.argument<Boolean>("includeSubscribedLive") ?: false
                launchString(result) {
                    accountClient.getTopicFeed(browseId, includeSubscribedLive)
                }
            }
            "getTvShorts" -> {
                val continuation = call.argument<String>("nextPage")
                launchString(result) { accountClient.getShorts(continuation) }
            }
            "getUserSubscriptions" -> launchString(result) { accountClient.getUserSubscriptions() }
            "getUserPlaylists" -> launchString(result) { accountClient.getUserPlaylists() }
            "getUserPlaylistSummaries" -> launchString(result) { accountClient.getUserPlaylistSummaries() }
            "getUserHistory" -> launchString(result) { accountClient.getUserHistory() }
            "getAuthenticatedPlaylist" -> {
                val id = call.argument<String>("id")
                    ?: return result.error("MISSING_ARG", "Playlist ID is required", null)
                launchString(result) { accountClient.getAuthenticatedPlaylist(id) }
            }
            "getPlaylistsForVideo" -> {
                val videoId = call.argument<String>("videoId")
                    ?: return result.error("MISSING_ARG", "videoId is required", null)
                launchString(result) { accountClient.getPlaylistsForVideo(videoId) }
            }
            "editPlaylistVideo" -> {
                val playlistId = call.argument<String>("playlistId")
                    ?: return result.error("MISSING_ARG", "playlistId is required", null)
                val videoId = call.argument<String>("videoId")
                    ?: return result.error("MISSING_ARG", "videoId is required", null)
                val add = call.argument<Boolean>("add") ?: true
                launchBool(result) { accountClient.editPlaylistVideo(playlistId, videoId, add) }
            }
            "createPlaylist" -> {
                val title = call.argument<String>("title")
                    ?: return result.error("MISSING_ARG", "title is required", null)
                val videoId = call.argument<String>("videoId")
                launchString(result) { accountClient.createPlaylist(title, videoId) }
            }
            "deletePlaylist" -> {
                val playlistId = call.argument<String>("playlistId")
                    ?: return result.error("MISSING_ARG", "playlistId is required", null)
                launchBool(result) { accountClient.deletePlaylist(playlistId) }
            }
            "setSubscribed" -> {
                val channelId = call.argument<String>("channelId")
                    ?: return result.error("MISSING_ARG", "channelId is required", null)
                val subscribe = call.argument<Boolean>("subscribe") ?: true
                launchBool(result) { accountClient.setSubscribed(channelId, subscribe) }
            }
            "setLike" -> {
                val videoId = call.argument<String>("videoId")
                    ?: return result.error("MISSING_ARG", "videoId is required", null)
                val like = call.argument<Boolean>("like") ?: true
                launchBool(result) { accountClient.setLike(videoId, like) }
            }
            "getStreamInfo" -> {
                val id = call.argument<String>("id")
                    ?: return result.error("MISSING_ARG", "Video ID is required", null)
                launchString(result) { engine.getStreamInfo(id, fast = false) }
            }
            "getStreamInfoFast" -> {
                val id = call.argument<String>("id")
                    ?: return result.error("MISSING_ARG", "Video ID is required", null)
                launchString(result) { engine.getStreamInfo(id, fast = true) }
            }
            "getLiveChatStart" -> {
                val id = call.argument<String>("id")
                    ?: return result.error("MISSING_ARG", "Video ID is required", null)
                launchString(result) { engine.getLiveChatStart(id) }
            }
            "getLiveChat" -> {
                val continuation = call.argument<String>("continuation")
                    ?: return result.error("MISSING_ARG", "Continuation is required", null)
                launchString(result) { engine.getLiveChat(continuation) }
            }
            "getComments" -> {
                val id = call.argument<String>("id")
                    ?: return result.error("MISSING_ARG", "Video ID is required", null)
                val continuation = call.argument<String>("continuation")
                launchString(result) { engine.getComments(id, continuation) }
            }
            "getCommentReplies" -> {
                val replyKey = call.argument<String>("repliesPage")
                    ?: return result.error("MISSING_ARG", "Replies page token is required", null)
                launchString(result) { engine.getCommentReplies(replyKey) }
            }
            "getCommentWriteStatus" -> {
                val id = call.argument<String>("id")
                    ?: return result.error("MISSING_ARG", "Video ID is required", null)
                launchString(result) { engine.getCommentWriteStatus(id) }
            }
            "createComment" -> {
                val id = call.argument<String>("id")
                    ?: return result.error("MISSING_ARG", "Video ID is required", null)
                val text = call.argument<String>("text")
                    ?: return result.error("MISSING_ARG", "Comment text is required", null)
                launchString(result) { engine.createComment(id, text) }
            }
            "replyToComment" -> {
                val id = call.argument<String>("id")
                    ?: return result.error("MISSING_ARG", "Video ID is required", null)
                val parentId = call.argument<String>("parentId")
                    ?: return result.error("MISSING_ARG", "parentId is required", null)
                val text = call.argument<String>("text")
                    ?: return result.error("MISSING_ARG", "Reply text is required", null)
                launchString(result) { engine.replyToComment(id, parentId, text) }
            }
            "deleteComment" -> {
                val commentId = call.argument<String>("commentId")
                    ?: return result.error("MISSING_ARG", "commentId is required", null)
                launchBool(result) { engine.deleteOwnComment(commentId) }
            }
            "rateComment" -> {
                val commentId = call.argument<String>("commentId")
                    ?: return result.error("MISSING_ARG", "commentId is required", null)
                val vote = call.argument<String>("vote")
                    ?: return result.error("MISSING_ARG", "vote is required", null)
                launchBool(result) { engine.rateCommentById(commentId, vote) }
            }
            "getHomeFeed" -> {
                val continuation = call.argument<String>("continuation")
                launchString(result) { engine.getHomeFeed(continuation) }
            }
            "getHomeChips" -> {
                launchString(result) { engine.getHomeChips() }
            }
            "getHomeChipFeed" -> {
                val continuation = call.argument<String>("continuation")
                    ?: return result.error("MISSING_ARG", "continuation is required", null)
                val includeMixes = call.argument<Boolean>("includeMixes") ?: false
                launchString(result) { engine.getHomeChipFeed(continuation, includeMixes) }
            }
            "reportPlaybackHistory" -> {
                val videoId = call.argument<String>("videoId")
                    ?: return result.error("MISSING_ARG", "videoId is required", null)
                val positionSec = (call.argument<Number>("positionSec"))?.toFloat() ?: 0f
                val durationSec = (call.argument<Number>("durationSec"))?.toFloat() ?: 0f
                val isStart = call.argument<Boolean>("isStart") ?: false
                val state = call.argument<String>("state") ?: "playing"
                launchBool(result) {
                    accountClient.reportPlaybackHistory(
                        videoId = videoId,
                        positionSec = positionSec,
                        durationSec = durationSec,
                        isStart = isStart,
                        state = state,
                    )
                }
            }
            "getShorts" -> {
                val continuation = call.argument<String>("nextPage")
                launchString(result) { engine.getShorts(continuation) }
            }
            "search" -> {
                val query = call.argument<String>("query").orEmpty()
                val filter = call.argument<String>("filter") ?: "all"
                val continuation = call.argument<String>("nextPage")
                if (query.isBlank() && continuation.isNullOrBlank()) {
                    return result.error("MISSING_ARG", "Query or continuation is required", null)
                }
                launchString(result) { engine.search(query, filter, continuation) }
            }
            "getAccountSearchHistory" -> {
                launchString(result) { engine.getAccountSearchHistory() }
            }
            "getSearchSuggestions" -> {
                val query = call.argument<String>("query").orEmpty()
                if (query.isBlank()) {
                    launchString(result) { engine.getAccountSearchHistory() }
                } else {
                    launchString(result) { engine.getSearchSuggestions(query) }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun currentNetworkType(): String {
        return try {
            val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return "other"
            val network = cm.activeNetwork ?: return "offline"
            val caps = cm.getNetworkCapabilities(network) ?: return "other"
            when {
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
                else -> "other"
            }
        } catch (_: Exception) {
            "other"
        }
    }

    private fun launchString(result: MethodChannel.Result, block: suspend () -> String) {
        scope.launch {
            try {
                val payload = block()
                mainHandler.post { result.success(payload) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("SMARTTUBE_ERROR", e.message ?: "SmartTube execution failed", null)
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
                    result.error("SMARTTUBE_ERROR", e.message ?: "SmartTube execution failed", null)
                }
            }
        }
    }

    fun dispose() {
        scope.cancel()
        engine.close()
    }
}
