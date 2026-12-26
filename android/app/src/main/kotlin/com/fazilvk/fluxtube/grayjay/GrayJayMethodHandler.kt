package com.fazilvk.fluxtube.grayjay

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import com.google.gson.Gson
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Handles MethodChannel calls from Flutter for the embedded GrayJay YouTube plugin engine,
 * including optional YouTube WebView login and personalized feed extraction.
 */
class GrayJayMethodHandler(private val activity: Activity) : MethodChannel.MethodCallHandler {

    private val engine = GrayJayEngine(activity.applicationContext)
    private val accountClient = GrayJayAccountClient(engine.authStore)
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val mainHandler = Handler(Looper.getMainLooper())
    private val gson = Gson()

    init {
        // Warm up QuickJS + GrayJay bytecode immediately. The cipher/BotGuard
        // warm-up is triggered as soon as the first Home feed lands (see
        // getHomeFeed below) so it never races the initial Home load; the
        // delayed backstop covers sessions that never visit Home. Both paths
        // are guarded in the engine (cipherWarmedUp / realStreamRequested /
        // warmupInFlight), so extra triggers are no-ops.
        scope.launch {
            engine.warmUp()
            delay(12_000L)
            engine.warmUpCipher()
        }
    }

    @Volatile
    private var homeWarmupTriggered = false

    @Volatile
    private var pendingLoginResult: MethodChannel.Result? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isAvailable" -> result.success(true)
            "getAuthStatus" -> result.success(
                gson.toJson(
                    mapOf(
                        "isLoggedIn" to engine.authStore.isLoggedIn(),
                    )
                )
            )
            "startLogin" -> handleStartLogin(result)
            "logout" -> handleLogout(result)
            "reEnable" -> launchString(result) {
                engine.reEnable()
                """{"ok":true}"""
            }
            "getStreamInfo" -> {
                val id = call.argument<String>("id") ?: return missingArg(result, "Video ID is required")
                launchString(result) { engine.getStreamInfo(id, fast = false) }
            }
            "getStreamInfoFast" -> {
                val id = call.argument<String>("id") ?: return missingArg(result, "Video ID is required")
                launchString(result) { engine.getStreamInfo(id, fast = true) }
            }
            "search" -> {
                val query = call.argument<String>("query") ?: return missingArg(result, "Query is required")
                val filter = call.argument<String>("filter") ?: "all"
                val nextPage = call.argument<String>("nextPage")
                launchString(result) { engine.search(query, filter, nextPage) }
            }
            "getSearchSuggestions" -> {
                val query = call.argument<String>("query") ?: return missingArg(result, "Query is required")
                launchString(result) { engine.getSearchSuggestions(query) }
            }
            "getChannel" -> {
                val id = call.argument<String>("id") ?: return missingArg(result, "Channel ID is required")
                launchString(result) { engine.getChannel(id) }
            }
            "getChannelTab" -> {
                val url = call.argument<String>("url") ?: return missingArg(result, "Tab URL is required")
                val tabId = call.argument<String>("id")
                val nextPage = call.argument<String>("nextPage")
                launchString(result) { engine.getChannelTab(url, tabId, nextPage) }
            }
            "getComments" -> {
                val id = call.argument<String>("id") ?: return missingArg(result, "Video ID is required")
                launchString(result) { engine.getComments(id, null) }
            }
            "getMoreComments" -> {
                val id = call.argument<String>("id") ?: return missingArg(result, "Video ID is required")
                val nextPage = call.argument<String>("nextPage") ?: return missingArg(result, "nextPage is required")
                launchString(result) { engine.getComments(id, nextPage) }
            }
            "getCommentReplies" -> {
                val repliesPage = call.argument<String>("repliesPage") ?: return missingArg(result, "repliesPage is required")
                launchString(result) { engine.getCommentReplies(repliesPage) }
            }
            "getHomeFeed" -> launchString(result) {
                val feed = engine.getHomeFeed()
                if (!homeWarmupTriggered) {
                    homeWarmupTriggered = true
                    scope.launch { engine.warmUpCipher() }
                }
                feed
            }
            "getShorts" -> {
                val nextPage = call.argument<String>("nextPage")
                launchString(result) { engine.getShorts(nextPage) }
            }
            "getUserSubscriptions" -> launchString(result) { engine.getUserSubscriptions() }
            "getUserPlaylists" -> launchString(result) { engine.getUserPlaylists() }
            "getUserHistory" -> launchString(result) { engine.getUserHistory() }
            "getAuthenticatedPlaylist" -> {
                val id = call.argument<String>("id")
                    ?: return missingArg(result, "Playlist ID is required")
                launchString(result) { accountClient.getAuthenticatedPlaylist(id) }
            }
            "editPlaylistVideo" -> {
                val playlistId = call.argument<String>("playlistId")
                    ?: return missingArg(result, "Playlist ID is required")
                val videoId = call.argument<String>("videoId")
                    ?: return missingArg(result, "Video ID is required")
                val add = call.argument<Boolean>("add") ?: true
                launchBool(result) { accountClient.editPlaylistVideo(playlistId, videoId, add) }
            }
            "createPlaylist" -> {
                val title = call.argument<String>("title")
                    ?: return missingArg(result, "Playlist title is required")
                val videoId = call.argument<String>("videoId")
                launchString(result) { accountClient.createPlaylist(title, videoId) }
            }
            "setSubscribed" -> {
                val channelId = call.argument<String>("channelId")
                    ?: return missingArg(result, "Channel ID is required")
                val subscribe = call.argument<Boolean>("subscribe") ?: true
                launchBool(result) { accountClient.setSubscribed(channelId, subscribe) }
            }
            "getNotifications" -> {
                val ctoken = call.argument<String>("ctoken")
                launchString(result) { accountClient.getNotifications(ctoken) }
            }
            "markNotificationRead" -> {
                val recordParams = call.argument<String>("recordParams")
                launchBool(result) { accountClient.markNotificationRead(recordParams) }
            }
            "sendLiveChatMessage" -> {
                val videoId = call.argument<String>("videoId")
                    ?: return missingArg(result, "Video ID is required")
                val message = call.argument<String>("message").orEmpty()
                launchString(result) { accountClient.sendLiveChatMessage(videoId, message) }
            }
            "getLastError" -> result.success(engine.getLastError())
            else -> result.notImplemented()
        }
    }

    private fun handleStartLogin(result: MethodChannel.Result) {
        if (pendingLoginResult != null) {
            result.error("LOGIN_IN_PROGRESS", "A login flow is already open", null)
            return
        }
        pendingLoginResult = result
        mainHandler.post {
            try {
                val intent = Intent(activity, GrayJayLoginActivity::class.java)
                @Suppress("DEPRECATION")
                activity.startActivityForResult(intent, REQUEST_CODE_LOGIN)
            } catch (e: Exception) {
                pendingLoginResult = null
                result.error("LOGIN_ERROR", e.message ?: "Failed to open login screen", null)
            }
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int): Boolean {
        if (requestCode != REQUEST_CODE_LOGIN) return false
        val pending = pendingLoginResult ?: return true
        pendingLoginResult = null

        if (resultCode == Activity.RESULT_OK && engine.authStore.isLoggedIn()) {
            scope.launch {
                runCatching { engine.reEnable() }
                mainHandler.post { pending.success(true) }
            }
        } else {
            pending.success(false)
        }
        return true
    }

    private fun handleLogout(result: MethodChannel.Result) {
        scope.launch {
            engine.authStore.clearLoginSession()
            engine.clearSavedState()
            runCatching { engine.reEnable() }
            mainHandler.post { result.success(true) }
        }
    }

    private fun launchString(result: MethodChannel.Result, block: suspend () -> String) {
        scope.launch {
            try {
                val payload = block()
                mainHandler.post { result.success(payload) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("GRAYJAY_ERROR", e.message ?: "GrayJay execution failed", null)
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
                    result.error("GRAYJAY_ERROR", e.message ?: "GrayJay execution failed", null)
                }
            }
        }
    }

    private fun missingArg(result: MethodChannel.Result, message: String) {
        result.error("INVALID_ARGUMENT", message, null)
    }

    fun dispose() {
        scope.cancel()
        engine.dispose()
    }

    companion object {
        const val REQUEST_CODE_LOGIN = 4812
    }
}
