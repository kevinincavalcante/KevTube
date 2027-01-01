package com.fazilvk.fluxtube.smarttube

import android.content.Context
import android.util.Log
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import com.liskovsoft.youtubeapi.videoinfo.V2.ChatPage
import com.liskovsoft.youtubeapi.videoinfo.V2.Comment
import com.liskovsoft.youtubeapi.videoinfo.V2.CommentPage
import com.liskovsoft.youtubeapi.videoinfo.V2.CommentVote
import com.liskovsoft.youtubeapi.videoinfo.V2.HomeSection
import com.liskovsoft.youtubeapi.videoinfo.V2.HttpClient
import com.liskovsoft.youtubeapi.videoinfo.V2.HttpReply
import com.liskovsoft.youtubeapi.videoinfo.V2.HttpRequest
import com.liskovsoft.youtubeapi.videoinfo.V2.MediaItem
import com.liskovsoft.youtubeapi.videoinfo.V2.PlaybackLoad
import com.liskovsoft.youtubeapi.videoinfo.V2.PlaybackPreference
import com.liskovsoft.youtubeapi.videoinfo.V2.PlaybackSession
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerChallenge
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerChallengeRequest
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerClient
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerFormat
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerScript
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerScriptProvider
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerSolver
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerToken
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerTokenProvider
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerTokenRequest
import com.liskovsoft.youtubeapi.videoinfo.V2.ReadResult
import com.liskovsoft.youtubeapi.videoinfo.V2.RequestContext
import com.liskovsoft.youtubeapi.videoinfo.V2.TokenPurpose
import com.liskovsoft.youtubeapi.videoinfo.V2.WatchPage
import com.liskovsoft.youtubeapi.videoinfo.V2.WebSession
import com.liskovsoft.youtubeapi.videoinfo.V2.createVideoComment
import com.liskovsoft.youtubeapi.videoinfo.V2.deleteComment
import com.liskovsoft.youtubeapi.videoinfo.V2.loadChat
import com.liskovsoft.youtubeapi.videoinfo.V2.loadCommentReplies
import com.liskovsoft.youtubeapi.videoinfo.V2.loadComments
import com.liskovsoft.youtubeapi.videoinfo.V2.loadHome
import com.liskovsoft.youtubeapi.videoinfo.V2.loadSearch
import com.liskovsoft.youtubeapi.videoinfo.V2.loadSearchSuggestions
import com.liskovsoft.youtubeapi.videoinfo.V2.loadWatch
import com.liskovsoft.youtubeapi.videoinfo.V2.rateComment
import com.liskovsoft.youtubeapi.videoinfo.V2.replyVideoComment
import com.liskovsoft.youtubeapi.videoinfo.V2.transportError
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.Locale
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.zip.GZIPInputStream

/**
 * SmartTube playback engine: MediaServiceCore (HydeYYHH fork, V2 API) with
 * host bridges supplied by KevTube — OkHttp transport, an EJS cipher solver
 * and a BgUtils PoToken minter, both running in hidden WebViews. Mirrors
 * LiTube's playback wiring (PlaybackSession + loadWatch).
 *
 * Scope is deliberately playback-only: when the SmartTube service is
 * selected, feed/home/search/comments keep going through the GrayJay
 * engine (and its FUTO login); this engine only resolves stream URLs and
 * watch-page metadata/related items for the player.
 */
class SmartTubeEngine(
    private val appContext: Context,
    val avatarResolver: ChannelAvatarResolver = ChannelAvatarResolver(appContext),
) {

    private val gson = Gson()

    // The V2 core expects raw statuses (it handles redirects itself), like
    // its JvmHttpClient. The bridge/solver client follows redirects for
    // page/script/interpreter fetches.
    private val bridgeClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .writeTimeout(30, TimeUnit.SECONDS)
        .followRedirects(false)
        .followSslRedirects(false)
        .build()
    private val contextClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .writeTimeout(30, TimeUnit.SECONDS)
        .build()

    private val cipherSolver = SmartTubeCipherSolver(appContext) { smartContext() }
    private val minter = SmartTubePoTokenMinter(appContext) { smartContext() }
    val tvAuth = SmartTubeTvAuth(appContext, contextClient)
    private val tvPlayer = SmartTubeTvPlayer(appContext, tvAuth, cipherSolver, contextClient)
    private val httpBridge = HttpBridge()

    /** Per-thread attempt trail for the in-flight getStreamInfo call (see onAttempt). */
    private val attemptTrail = ThreadLocal<MutableList<String>?>()

    // The watch page (related videos, chapters, localized title) is fetched
    // alongside stream resolution. It only needs OkHttp, so it can run off
    // the calling thread without touching the main-thread WebView runtimes.
    // Cached pool (not single-thread): a cancelled/timed-out request must
    // never queue the next video's watch page behind it.
    private val watchExecutor: ExecutorService = Executors.newCachedThreadPool {
        Thread(it, "kevtube-watch").apply { isDaemon = true }
    }

    private val session by lazy {
        PlaybackSession(
            http = httpBridge,
            solver = SolverAdapter(),
            tokens = TokenAdapter(),
            scripts = Scripts(),
            onAttempt = { attempt ->
                Log.d(
                    TAG,
                    "attempt client=${attempt.client} ${attempt.elapsedMs}ms " +
                        "status=${attempt.status} err=${attempt.error?.code} " +
                        "cause=${attempt.error?.cause}",
                )
                // Per-call attempt trail for the response JSON (diagnostics):
                // shows why queue leaders were rejected (login_required =
                // bot-check, challenge_failed = decipher, transport, ...),
                // including the HTTP status when the core recorded one and
                // the exception class (the core sanitizes messages, so this
                // carries no credentials) - it pinpointed the scheme-less
                // PLAYER_JS_URL regression and keeps the next transport
                // failure a one-line diagnosis.
                attemptTrail.get()?.add(
                    "${attempt.client}:" +
                        (attempt.error?.code ?: attempt.status ?: "ok") +
                        (attempt.error?.status?.let { "#$it" } ?: "") +
                        (attempt.error?.cause?.let { "[$it]" } ?: ""),
                )
            },
        )
    }

    fun close() {
        watchExecutor.shutdownNow()
        cipherSolver.releaseRuntime()
        minter.invalidate()
    }

    /**
     * Cold-start priming, fired once when the handler is created at app
     * start: the first /player of a session used to pay for a cold
     * connection pool, the account visitorData homepage fetch, and the
     * BgUtils minter initialization all at tap time - and the first
     * attempts then failed bot-checks (no PoToken yet) or transports
     * while everything warmed up. Warm the bridge pool, resolve the
     * account visitor, and initialize the minter runtime in the
     * background. Best-effort: every step swallows its own failure.
     */
    fun warmUp() {
        val sw0 = System.currentTimeMillis()
        runCatching {
            bridgeClient.newCall(
                Request.Builder()
                    .url("https://www.youtube.com/")
                    .header("User-Agent", DESKTOP_UA)
                    .get()
                    .build(),
            ).execute().use { it.close() }
        }.onFailure { Log.w(TAG, "warmUp bridge prime failed: ${it.javaClass.simpleName}") }
        runCatching {
            futoCookies()?.let { accountVisitorData(it) }
            // Dummy PLAYER mint: forces BgUtils init (challenge +
            // interpreter + GenerateIT) and caches a token under the
            // dummy id; real mints afterwards reuse the runtime.
            minter.token(TokenPurpose.PLAYER, PoBinding.VIDEO, "jNQXAC9IVRw")
        }.onFailure { Log.w(TAG, "warmUp minter prime failed: ${it.javaClass.simpleName}") }
        Log.d(TAG, "warmUp finished in ${System.currentTimeMillis() - sw0}ms")
    }

    // --- Home feed & Shorts ---------------------------------------------------

    fun getHomeFeed(continuation: String?): String {
        val started = System.currentTimeMillis()
        val context = requestContext()
        val rawContinuation = continuation?.removePrefix(SMARTTUBE_TOKEN_PREFIX)
            ?.takeIf { it.isNotBlank() }
        val result = loadHome(
            section = HomeSection.HOME,
            context = context,
            continuation = rawContinuation,
            http = httpBridge,
        )
        if (!result.ok) {
            throw IOException(
                "SMARTTUBE_HOME_${result.error?.code ?: "ERROR"}: ${result.error?.detail.orEmpty()}",
            )
        }
        val page = result.value!!
        val videos = JsonArray()
        val seen = HashSet<String>()
        fun addItem(item: MediaItem) {
            val id = item.id.trim()
            if (id.length != 11 || item.kind in setOf("channel", "playlist", "post")) return
            if (!seen.add(id)) return
            val isShort = isShortKind(item.kind)
            videos.add(
                JsonObject().apply {
                    putStr(
                        "url",
                        if (isShort) "https://www.youtube.com/shorts/$id"
                        else "https://www.youtube.com/watch?v=$id",
                    )
                    putStr("name", item.title)
                    putStr("thumbnailUrl", item.thumbnail ?: "https://i.ytimg.com/vi/$id/hqdefault.jpg")
                    putStr("type", "STREAM")
                    putStr("uploaderName", item.author)
                    // Blank channelId (TV hero items carry none) must omit
                    // uploaderUrl entirely: "…/channel/" derives an empty
                    // channelId in Dart and breaks the watch route.
                    putStr("uploaderUrl", item.channelId?.takeIf { it.isNotBlank() }?.let { "https://www.youtube.com/channel/$it" })
                    putStr(
                        "uploaderAvatarUrl",
                        resolvedChannelAvatar(item.channelId, item.author, item.authorThumbnail),
                    )
                    putNum("duration", parseDurationText(item.duration) ?: -1)
                    putNum("viewCount", item.viewCount?.let(::parseCount) ?: -1)
                    putDate("uploadDate", item.published)
                    putBool("isLive", item.live)
                    putBool("isShort", isShort)
                    putStr("contentAvailability", "AVAILABLE")
                },
            )
        }
        for (item in page.items) addItem(item)
        for (group in page.groups) {
            for (item in group.items) addItem(item)
        }
        // A logged-in TV-shaped Home can answer as shelves instead of one
        // flat richGrid: then the page has no nextKey and each MediaGroup
        // carries its own continuation (SmartTube's `continueGroup` path,
        // see BrowsePresenter/CatalogSession in reference/). Both tokens
        // hit the same `/browse?continuation=...` endpoint, so surfacing
        // a group key here keeps the walk alive on either layout.
        val nextKey = page.nextKey?.takeIf { it.isNotBlank() }
            ?: page.groups.firstNotNullOfOrNull { group ->
                group.nextKey?.takeIf { it.isNotBlank() }
            }
        val nextToken = nextKey?.let { "$SMARTTUBE_TOKEN_PREFIX$it" }
        val root = JsonObject().apply {
            add("videos", videos)
            putStr("nextPage", nextToken)
        }
        Log.d(
            TAG,
            "getHomeFeed(signedIn=${context.signedIn}) -> ${videos.size()} items " +
                "nextPage=${nextToken != null} (pageKey=${page.nextKey != null}, " +
                "groupKeys=${page.groups.count { !it.nextKey.isNullOrBlank() }}) " +
                "in ${System.currentTimeMillis() - started}ms",
        )
        return gson.toJson(root)
    }

    /**
     * Fetches YouTube Web Home's personalized filter chips (`Música`, `Mixes`,
     * `Notícias`, etc.) from `FEwhat_to_watch` using the user's web session
     * cookies (FUTO login). Returns an empty list when no web session is
     * active so the app falls back to its built-in topics.
     */
    fun getHomeChips(): String {
        val cookies = futoCookies()?.takeIf { it.isNotBlank() }
            ?: return gson.toJson(JsonObject().apply { add("chips", JsonArray()) })
        val root = postWebBrowse(
            cookies = cookies,
            browseId = "FEwhat_to_watch",
            continuation = null,
        ) ?: return gson.toJson(JsonObject().apply { add("chips", JsonArray()) })

        val chipsOut = JsonArray()
        val seenTitles = HashSet<String>()
        val chipBar = findFirstJsonObject(root, "feedFilterChipBarRenderer")
        val contents = chipBar?.getAsJsonArray("contents")
        if (contents != null) {
            for (el in contents) {
                val chip = el.takeIf { it.isJsonObject }?.asJsonObject
                    ?.getAsJsonObject("chipCloudChipRenderer") ?: continue
                if (chip.get("isSelected")?.takeIf { it.isJsonPrimitive }?.asBoolean == true) {
                    continue
                }
                val title = readWebText(chip.get("text"))?.trim()?.takeIf { it.isNotEmpty() }
                    ?: continue
                val token = chip.getAsJsonObject("navigationEndpoint")
                    ?.getAsJsonObject("continuationCommand")
                    ?.get("token")
                    ?.takeIf { it.isJsonPrimitive }
                    ?.asString
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() }
                    ?: continue
                val norm = title.lowercase(Locale.US)
                if (norm == "all" || norm == "tudo" || norm == "todos") continue
                if (!seenTitles.add(norm)) continue
                chipsOut.add(
                    JsonObject().apply {
                        addProperty("title", cleanBidiMarks(title))
                        addProperty("token", token)
                    },
                )
            }
        }
        Log.d(TAG, "getHomeChips() -> ${chipsOut.size()} web chips")
        return gson.toJson(JsonObject().apply { add("chips", chipsOut) })
    }

    /**
     * Loads or paginates a YouTube Web Home filter chip feed using the opaque
     * continuation token returned by [getHomeChips] (or a previous page).
     */
    fun getHomeChipFeed(continuation: String, includeMixes: Boolean = false): String {
        val rawToken = continuation.trim()
        if (rawToken.isEmpty()) {
            return gson.toJson(JsonObject().apply {
                add("videos", JsonArray())
                putStr("nextPage", null)
            })
        }
        val cookies = futoCookies()
        val root = postWebBrowse(
            cookies = cookies,
            browseId = null,
            continuation = rawToken,
        ) ?: return gson.toJson(JsonObject().apply {
            add("videos", JsonArray())
            putStr("nextPage", null)
        })

        val videos = JsonArray()
        val seen = HashSet<String>()
        fun collectAll(withMixes: Boolean) {
            root.get("onResponseReceivedActions")?.let { collectWebChipVideos(it, videos, seen, withMixes) }
            root.get("onResponseReceivedEndpoints")?.let { collectWebChipVideos(it, videos, seen, withMixes) }
            root.get("contents")?.let { collectWebChipVideos(it, videos, seen, withMixes) }
        }
        collectAll(includeMixes)
        // Fallback: if a chip returned zero regular videos (e.g. a localized
        // Mixes/Radio chip whose title doesn't contain "mix"), retry keeping
        // Mix/radio/playlist cards so the chip isn't left blank.
        var usedMixFallback = false
        if (!includeMixes && videos.size() == 0) {
            collectAll(true)
            usedMixFallback = videos.size() > 0
        }

        val nextPage = findLastContinuationToken(root.get("onResponseReceivedActions"))
            ?: findLastContinuationToken(root.get("onResponseReceivedEndpoints"))
            ?: findLastContinuationToken(root.get("contents"))

        Log.d(
            TAG,
            "getHomeChipFeed(includeMixes=$includeMixes, fallback=$usedMixFallback) -> " +
                "${videos.size()} items, nextPage=${nextPage != null}, " +
                "keys=${root.keySet().joinToString(",")}",
        )
        return gson.toJson(
            JsonObject().apply {
                add("videos", videos)
                putStr("nextPage", nextPage)
            },
        )
    }

    private fun postWebBrowse(
        cookies: String?,
        browseId: String?,
        continuation: String?,
    ): JsonObject? {
        return try {
            val lang = deviceLanguageCode()
            val region = deviceRegionCode()
            val payload = JsonObject().apply {
                add("context", JsonObject().apply {
                    add("client", JsonObject().apply {
                        addProperty("clientName", "WEB")
                        addProperty("clientVersion", "2.20260101.00.00")
                        addProperty("hl", lang)
                        addProperty("gl", region)
                        cachedAccountVisitor?.takeIf { it.isNotBlank() }?.let {
                            addProperty("visitorData", it)
                        }
                    })
                })
                if (!browseId.isNullOrBlank()) addProperty("browseId", browseId)
                if (!continuation.isNullOrBlank()) addProperty("continuation", continuation)
            }
            val reqBuilder = Request.Builder()
                .url("https://www.youtube.com/youtubei/v1/browse")
                .header("User-Agent", DESKTOP_UA)
                .header("Origin", "https://www.youtube.com")
                .header("Referer", "https://www.youtube.com/")
                .header("X-Origin", "https://www.youtube.com")
                .header("X-Goog-AuthUser", "0")
                .post(
                    gson.toJson(payload)
                        .toRequestBody("application/json; charset=utf-8".toMediaType()),
                )
            if (!cookies.isNullOrBlank()) {
                reqBuilder.header("Cookie", cookies)
                futoCookie("SAPISID")?.let { sapisid ->
                    reqBuilder.header(
                        "Authorization",
                        computeSapisidHash(sapisid, "https://www.youtube.com"),
                    )
                }
            }
            cachedAccountVisitor?.takeIf { it.isNotBlank() }?.let {
                reqBuilder.header("X-Goog-Visitor-Id", it)
            }
            contextClient.newCall(reqBuilder.build()).execute().use { resp ->
                if (!resp.isSuccessful) {
                    Log.w(TAG, "postWebBrowse HTTP ${resp.code}")
                    return null
                }
                val body = resp.body?.string() ?: return null
                JsonParser.parseString(body).takeIf { it.isJsonObject }?.asJsonObject
            }
        } catch (e: Exception) {
            Log.w(TAG, "postWebBrowse failed: ${e.javaClass.simpleName}: ${e.message}")
            null
        }
    }

    private fun readWebText(node: com.google.gson.JsonElement?): String? {
        if (node == null || node.isJsonNull) return null
        if (node.isJsonPrimitive) return node.asString
        if (!node.isJsonObject) return null
        val obj = node.asJsonObject
        obj.get("simpleText")?.takeIf { it.isJsonPrimitive }?.asString?.let { return it }
        obj.get("content")?.takeIf { it.isJsonPrimitive }?.asString?.let { return it }
        val runs = obj.getAsJsonArray("runs") ?: return null
        val sb = StringBuilder()
        for (r in runs) {
            val t = r.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("text")?.takeIf { it.isJsonPrimitive }?.asString
            if (t != null) sb.append(t)
        }
        return sb.toString().takeIf { it.isNotEmpty() }
    }

    private fun bestWebThumbnail(node: com.google.gson.JsonElement?): String? {
        val objNode = node?.takeIf { it.isJsonObject }?.asJsonObject ?: return null
        val thumbs = objNode.getAsJsonArray("thumbnails")
            ?: objNode.getAsJsonArray("sources")
            ?: return null
        var bestUrl: String? = null
        var bestWidth = -1
        for (t in thumbs) {
            val obj = t.takeIf { it.isJsonObject }?.asJsonObject ?: continue
            val url = obj.get("url")?.takeIf { it.isJsonPrimitive }?.asString ?: continue
            val w = obj.get("width")?.takeIf { it.isJsonPrimitive }?.asInt ?: 0
            if (w >= bestWidth) {
                bestWidth = w
                bestUrl = url
            }
        }
        return normalizeImageUrl(bestUrl)
    }

    private fun collectWebChipVideos(
        node: com.google.gson.JsonElement?,
        out: JsonArray,
        seen: MutableSet<String>,
        includeMixes: Boolean = false,
    ) {
        if (node == null || node.isJsonNull) return
        if (node.isJsonArray) {
            for (el in node.asJsonArray) collectWebChipVideos(el, out, seen, includeMixes)
            return
        }
        if (!node.isJsonObject) return
        val obj = node.asJsonObject
        val renderer = obj.getAsJsonObject("videoRenderer")
            ?: obj.getAsJsonObject("compactVideoRenderer")
            ?: obj.getAsJsonObject("gridVideoRenderer")
        if (renderer != null) {
            runCatching { parseWebVideoRenderer(renderer) }.getOrNull()?.let { (id, item) ->
                if (seen.add(id)) out.add(item)
            }
            return
        }
        val lockup = obj.get("lockupViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
        if (lockup != null) {
            runCatching { parseWebLockupViewModel(lockup, includeMixes) }.getOrNull()?.let { (id, item) ->
                if (seen.add(id)) out.add(item)
            }
            return
        }
        if (includeMixes) {
            val radio = obj.get("radioRenderer")?.takeIf { it.isJsonObject }?.asJsonObject
                ?: obj.get("gridRadioRenderer")?.takeIf { it.isJsonObject }?.asJsonObject
                ?: obj.get("compactRadioRenderer")?.takeIf { it.isJsonObject }?.asJsonObject
            if (radio != null) {
                runCatching { parseWebRadioOrPlaylistRenderer(radio, isMixHint = true) }.getOrNull()?.let { (id, item) ->
                    if (seen.add(id)) out.add(item)
                }
                return
            }
            val playlist = obj.get("playlistRenderer")?.takeIf { it.isJsonObject }?.asJsonObject
                ?: obj.get("gridPlaylistRenderer")?.takeIf { it.isJsonObject }?.asJsonObject
                ?: obj.get("compactPlaylistRenderer")?.takeIf { it.isJsonObject }?.asJsonObject
            if (playlist != null) {
                runCatching { parseWebRadioOrPlaylistRenderer(playlist, isMixHint = false) }.getOrNull()?.let { (id, item) ->
                    if (seen.add(id)) out.add(item)
                }
                return
            }
        }
        for ((key, value) in obj.entrySet()) {
            // Skip Shorts/shelves so the Home feed stays clean; skip
            // Mix/radio/playlist nodes unless explicitly requested.
            if (
                key == "reelItemRenderer" ||
                key == "shortsLockupViewModel" ||
                key == "richShelfRenderer" ||
                (!includeMixes && (
                    key == "radioRenderer" ||
                        key == "gridRadioRenderer" ||
                        key == "compactRadioRenderer" ||
                        key == "playlistRenderer" ||
                        key == "gridPlaylistRenderer" ||
                        key == "compactPlaylistRenderer"
                    ))
            ) {
                continue
            }
            collectWebChipVideos(value, out, seen, includeMixes)
        }
    }

    private fun isMixTitleOrId(playlistId: String, title: String): Boolean {
        if (playlistId.startsWith("RD")) return true
        val lower = title.lowercase()
        return lower.startsWith("mix ") || lower.startsWith("mix:") || lower.startsWith("my mix") ||
            lower.startsWith("meu mix") || lower.contains("mix de ") || lower.contains("mix - ")
    }

    private fun buildMixPlaylistItem(
        playlistId: String,
        videoId: String?,
        title: String,
        thumb: String,
        subtitle: String?,
        isMix: Boolean,
    ): Pair<String, JsonObject> {
        val url = if (!videoId.isNullOrBlank()) {
            "https://www.youtube.com/watch?v=$videoId&list=$playlistId"
        } else {
            "https://www.youtube.com/playlist?list=$playlistId"
        }
        val item = JsonObject().apply {
            putStr("url", url)
            putStr("name", cleanBidiMarks(title))
            putStr("thumbnailUrl", thumb)
            putStr("type", if (isMix) "MIX" else "PLAYLIST")
            putStr("uploaderName", subtitle?.let(::cleanBidiMarks))
            putStr("uploaderUrl", null)
            putStr("uploaderAvatarUrl", null)
            putBool("uploaderVerified", false)
            putNum("duration", -1)
            putNum("viewCount", -1)
            putDate("uploadDate", null)
            putBool("isLive", false)
            putBool("isShort", false)
            putStr("contentAvailability", "AVAILABLE")
        }
        return "pl:$playlistId" to item
    }

    private fun parseWebRadioOrPlaylistRenderer(obj: JsonObject, isMixHint: Boolean): Pair<String, JsonObject>? {
        val nav = obj.get("navigationEndpoint")?.takeIf { it.isJsonObject }?.asJsonObject
        val watchEp = nav?.get("watchEndpoint")?.takeIf { it.isJsonObject }?.asJsonObject
        val watchPlaylistEp = nav?.get("watchPlaylistEndpoint")?.takeIf { it.isJsonObject }?.asJsonObject
        val browseEp = nav?.get("browseEndpoint")?.takeIf { it.isJsonObject }?.asJsonObject

        val playlistId = obj.get("playlistId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: watchEp?.get("playlistId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                ?.takeIf { it.isNotEmpty() }
            ?: watchPlaylistEp?.get("playlistId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                ?.takeIf { it.isNotEmpty() }
            ?: browseEp?.get("browseId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                ?.removePrefix("VL")?.takeIf { it.isNotEmpty() }
            ?: return null

        val videoId = watchEp?.get("videoId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
            ?.takeIf { it.length == 11 }
        val title = readWebText(obj.get("title"))?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val subtitle = readWebText(obj.get("longBylineText"))?.trim()?.takeIf { it.isNotEmpty() }
            ?: readWebText(obj.get("shortBylineText"))?.trim()?.takeIf { it.isNotEmpty() }
        val thumb = bestWebThumbnail(obj.get("thumbnail"))
            ?: obj.get("thumbnails")?.takeIf { it.isJsonArray }?.asJsonArray
                ?.firstOrNull()?.let { bestWebThumbnail(it) }
            ?: videoId?.let { "https://i.ytimg.com/vi/$it/hqdefault.jpg" }
            ?: return null

        val isMix = isMixHint || isMixTitleOrId(playlistId, title)
        return buildMixPlaylistItem(playlistId, videoId, title, thumb, subtitle, isMix)
    }

    private fun parseWebLockupViewModel(
        vm: JsonObject,
        includeMixes: Boolean = false,
    ): Pair<String, JsonObject>? {
        val contentType = vm.get("contentType")?.takeIf { it.isJsonPrimitive }?.asString.orEmpty()
        if (
            contentType.contains("SHORT") ||
            contentType.contains("PODCAST") ||
            contentType.contains("COURSE")
        ) {
            return null
        }

        val contentImage = vm.get("contentImage")?.takeIf { it.isJsonObject }?.asJsonObject
        val collectionThumbVm = contentImage?.get("collectionThumbnailViewModel")
            ?.takeIf { it.isJsonObject }?.asJsonObject
            ?.get("primaryThumbnail")?.takeIf { it.isJsonObject }?.asJsonObject
            ?.get("thumbnailViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
        val isPlaylistOrMix = contentType.contains("PLAYLIST") || collectionThumbVm != null
        if (isPlaylistOrMix && !includeMixes) {
            return null
        }

        val onTapCmd = vm.get("rendererContext")?.takeIf { it.isJsonObject }?.asJsonObject
            ?.get("commandContext")?.takeIf { it.isJsonObject }?.asJsonObject
            ?.get("onTap")?.takeIf { it.isJsonObject }?.asJsonObject
            ?.get("innertubeCommand")?.takeIf { it.isJsonObject }?.asJsonObject
        if (onTapCmd?.has("reelWatchEndpoint") == true) return null

        if (isPlaylistOrMix) {
            val watchEp = onTapCmd?.get("watchEndpoint")?.takeIf { it.isJsonObject }?.asJsonObject
            val watchPlaylistEp = onTapCmd?.get("watchPlaylistEndpoint")?.takeIf { it.isJsonObject }?.asJsonObject
            val browseEp = onTapCmd?.get("browseEndpoint")?.takeIf { it.isJsonObject }?.asJsonObject
            val rawContentId = vm.get("contentId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
            val playlistId = watchEp?.get("playlistId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?: watchPlaylistEp?.get("playlistId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                    ?.takeIf { it.isNotEmpty() }
                ?: browseEp?.get("browseId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                    ?.removePrefix("VL")?.takeIf { it.isNotEmpty() }
                ?: rawContentId?.takeIf { it.length >= 4 }
                ?: return null
            val videoId = watchEp?.get("videoId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                ?.takeIf { it.length == 11 }
            val metaVm = vm.get("metadata")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("lockupMetadataViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
                ?: return null
            val title = readWebText(metaVm.get("title"))?.trim()?.takeIf { it.isNotEmpty() }
                ?: return null
            val thumbVm = collectionThumbVm
                ?: contentImage?.get("thumbnailViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
            val thumb = bestWebThumbnail(thumbVm?.get("image"))
                ?: videoId?.let { "https://i.ytimg.com/vi/$it/hqdefault.jpg" }
                ?: return null
            val rows = metaVm.get("metadata")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("contentMetadataViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("metadataRows")?.takeIf { it.isJsonArray }?.asJsonArray
            val subtitleParts = mutableListOf<String>()
            if (rows != null && rows.size() > 0) {
                val firstParts = rows.get(0)?.takeIf { it.isJsonObject }?.asJsonObject
                    ?.get("metadataParts")?.takeIf { it.isJsonArray }?.asJsonArray
                if (firstParts != null) {
                    for (p in firstParts) {
                        val t = readWebText(
                            p.takeIf { it.isJsonObject }?.asJsonObject?.get("text"),
                        )?.trim()?.takeIf { it.isNotEmpty() }
                        if (t != null) subtitleParts.add(t)
                    }
                }
            }
            val subtitle = subtitleParts.joinToString(" • ").takeIf { it.isNotEmpty() }
            val isMix = isMixTitleOrId(playlistId, title)
            return buildMixPlaylistItem(playlistId, videoId, title, thumb, subtitle, isMix)
        }

        val id = vm.get("contentId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
            ?.takeIf { it.length == 11 }
            ?: onTapCmd?.get("watchEndpoint")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("videoId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                ?.takeIf { it.length == 11 }
            ?: return null

        val metaVm = vm.get("metadata")?.takeIf { it.isJsonObject }?.asJsonObject
            ?.get("lockupMetadataViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
            ?: return null
        val title = readWebText(metaVm.get("title"))?.trim()?.takeIf { it.isNotEmpty() }
            ?: return null

        val thumbVm = contentImage?.get("thumbnailViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
        val thumb = bestWebThumbnail(thumbVm?.get("image"))
            ?: "https://i.ytimg.com/vi/$id/hqdefault.jpg"

        var duration: Int? = null
        var isLive = false
        val overlays = thumbVm?.get("overlays")?.takeIf { it.isJsonArray }?.asJsonArray
        if (overlays != null) {
            fun inspectBadges(arr: JsonArray?) {
                if (arr == null) return
                for (b in arr) {
                    val bvm = b.takeIf { it.isJsonObject }?.asJsonObject
                        ?.get("thumbnailBadgeViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
                        ?: continue
                    val style = bvm.get("badgeStyle")?.takeIf { it.isJsonPrimitive }?.asString.orEmpty()
                    val text = bvm.get("text")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                    if (style.contains("LIVE")) {
                        isLive = true
                    } else if (duration == null && !text.isNullOrEmpty()) {
                        duration = parseDurationText(text)
                    }
                }
            }
            for (ov in overlays) {
                val ovObj = ov.takeIf { it.isJsonObject }?.asJsonObject ?: continue
                inspectBadges(
                    ovObj.get("thumbnailOverlayBadgeViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
                        ?.get("thumbnailBadges")?.takeIf { it.isJsonArray }?.asJsonArray,
                )
                inspectBadges(
                    ovObj.get("thumbnailBottomOverlayViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
                        ?.get("badges")?.takeIf { it.isJsonArray }?.asJsonArray,
                )
            }
        }

        val imageObj = metaVm.get("image")?.takeIf { it.isJsonObject }?.asJsonObject
        val decorated = imageObj?.get("decoratedAvatarViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
        val avatar = bestWebThumbnail(
            decorated?.get("avatar")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("avatarViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("image"),
        ) ?: bestWebThumbnail(
            imageObj?.get("avatarStackViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("avatars")?.takeIf { it.isJsonArray }?.asJsonArray
                ?.firstOrNull()?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("avatarViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("image"),
        )

        var uploaderName: String? = null
        var channelId: String? = null
        var verified = false
        var viewText: String? = null
        var published: String? = null

        val rows = metaVm.get("metadata")?.takeIf { it.isJsonObject }?.asJsonObject
            ?.get("contentMetadataViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
            ?.get("metadataRows")?.takeIf { it.isJsonArray }?.asJsonArray
        if (rows != null) {
            for (rowIdx in 0 until rows.size()) {
                val parts = rows.get(rowIdx)?.takeIf { it.isJsonObject }?.asJsonObject
                    ?.get("metadataParts")?.takeIf { it.isJsonArray }?.asJsonArray ?: continue
                if (rowIdx == 0) {
                    val firstPart = parts.firstOrNull()?.takeIf { it.isJsonObject }?.asJsonObject
                    val textObj = firstPart?.get("text")?.takeIf { it.isJsonObject }?.asJsonObject
                    uploaderName = readWebText(textObj)?.trim()?.takeIf { it.isNotEmpty() }
                    val attachmentRuns = textObj?.get("attachmentRuns")
                        ?.takeIf { it.isJsonArray }?.asJsonArray
                    if (attachmentRuns != null && attachmentRuns.size() > 0) {
                        verified = true
                    }
                    val cmdRuns = textObj?.get("commandRuns")
                        ?.takeIf { it.isJsonArray }?.asJsonArray
                    if (cmdRuns != null) {
                        for (cr in cmdRuns) {
                            val bid = cr.takeIf { it.isJsonObject }?.asJsonObject
                                ?.get("onTap")?.takeIf { it.isJsonObject }?.asJsonObject
                                ?.get("innertubeCommand")?.takeIf { it.isJsonObject }?.asJsonObject
                                ?.get("browseEndpoint")?.takeIf { it.isJsonObject }?.asJsonObject
                                ?.get("browseId")?.takeIf { it.isJsonPrimitive }?.asString
                            if (!bid.isNullOrBlank()) {
                                channelId = bid
                                break
                            }
                        }
                    }
                } else {
                    for (p in parts) {
                        val t = readWebText(
                            p.takeIf { it.isJsonObject }?.asJsonObject?.get("text"),
                        )?.trim()?.takeIf { it.isNotEmpty() } ?: continue
                        if (viewText == null && looksLikeViewCount(t)) {
                            viewText = t
                        } else if (published == null && !looksLikeViewCount(t)) {
                            published = t
                        }
                    }
                }
            }
        }
        if (channelId.isNullOrBlank()) {
            channelId = decorated?.get("rendererContext")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("commandContext")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("onTap")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("innertubeCommand")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("browseEndpoint")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("browseId")?.takeIf { it.isJsonPrimitive }?.asString
                ?.takeIf { it.isNotBlank() }
        }

        val item = JsonObject().apply {
            putStr("url", "https://www.youtube.com/watch?v=$id")
            putStr("name", cleanBidiMarks(title))
            putStr("thumbnailUrl", thumb)
            putStr("type", "STREAM")
            putStr("uploaderName", uploaderName?.let(::cleanBidiMarks))
            putStr("uploaderUrl", channelId?.let { "https://www.youtube.com/channel/$it" })
            putStr("uploaderAvatarUrl", resolvedChannelAvatar(channelId, uploaderName, avatar))
            putBool("uploaderVerified", verified)
            putNum("duration", duration ?: -1)
            putNum("viewCount", viewText?.let(::parseCount) ?: -1)
            putDate("uploadDate", published)
            putBool("isLive", isLive)
            putBool("isShort", false)
            putStr("contentAvailability", detectWebAvailability(vm))
        }
        return id to item
    }

    private fun parseWebVideoRenderer(vr: JsonObject): Pair<String, JsonObject>? {
        val id = vr.get("videoId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
            ?.takeIf { it.length == 11 } ?: return null
        val nav = vr.getAsJsonObject("navigationEndpoint")
        if (nav?.has("reelWatchEndpoint") == true) return null
        val title = readWebText(vr.get("title"))?.trim()?.takeIf { it.isNotEmpty() }
            ?: return null

        val ownerRuns = vr.getAsJsonObject("ownerText")?.getAsJsonArray("runs")
            ?: vr.getAsJsonObject("longBylineText")?.getAsJsonArray("runs")
            ?: vr.getAsJsonObject("shortBylineText")?.getAsJsonArray("runs")
        val firstOwner = ownerRuns?.firstOrNull()?.takeIf { it.isJsonObject }?.asJsonObject
        val uploaderName = firstOwner?.get("text")?.takeIf { it.isJsonPrimitive }?.asString
            ?: readWebText(vr.get("ownerText"))
        val channelId = firstOwner?.getAsJsonObject("navigationEndpoint")
            ?.getAsJsonObject("browseEndpoint")
            ?.get("browseId")
            ?.takeIf { it.isJsonPrimitive }
            ?.asString
            ?.takeIf { it.isNotBlank() }

        val avatar = bestWebThumbnail(
            vr.getAsJsonObject("channelThumbnailSupportedRenderers")
                ?.getAsJsonObject("channelThumbnailWithLinkRenderer")
                ?.get("thumbnail"),
        ) ?: bestWebThumbnail(vr.get("channelThumbnail"))

        var verified = false
        val badges = vr.getAsJsonArray("ownerBadges")
        if (badges != null) {
            for (b in badges) {
                val style = b.takeIf { it.isJsonObject }?.asJsonObject
                    ?.getAsJsonObject("metadataBadgeRenderer")
                    ?.get("style")?.takeIf { it.isJsonPrimitive }?.asString
                if (style != null && (style.contains("VERIFIED") || style.contains("ARTIST"))) {
                    verified = true
                    break
                }
            }
        }

        val lengthText = readWebText(vr.get("lengthText"))
        val duration = parseDurationText(lengthText)
        var isLive = lengthText == null &&
            vr.getAsJsonArray("badges")?.any { b ->
                val style = b.takeIf { it.isJsonObject }?.asJsonObject
                    ?.getAsJsonObject("metadataBadgeRenderer")
                    ?.get("style")?.takeIf { it.isJsonPrimitive }?.asString
                style != null && style.contains("LIVE")
            } == true
        if (!isLive && duration == null) {
            val overlays = vr.getAsJsonArray("thumbnailOverlays")
            if (overlays != null) {
                for (ov in overlays) {
                    val style = ov.takeIf { it.isJsonObject }?.asJsonObject
                        ?.getAsJsonObject("thumbnailOverlayTimeStatusRenderer")
                        ?.get("style")?.takeIf { it.isJsonPrimitive }?.asString
                    if (style == "LIVE") {
                        isLive = true
                        break
                    }
                }
            }
        }

        val viewText = readWebText(vr.get("viewCountText"))
            ?: readWebText(vr.get("shortViewCountText"))
        val views = viewText?.let(::parseCount)
        val published = readWebText(vr.get("publishedTimeText"))
        val thumb = bestWebThumbnail(vr.get("thumbnail"))
            ?: "https://i.ytimg.com/vi/$id/hqdefault.jpg"

        val item = JsonObject().apply {
            putStr("url", "https://www.youtube.com/watch?v=$id")
            putStr("name", cleanBidiMarks(title))
            putStr("thumbnailUrl", thumb)
            putStr("type", "STREAM")
            putStr("uploaderName", uploaderName?.let(::cleanBidiMarks))
            putStr("uploaderUrl", channelId?.let { "https://www.youtube.com/channel/$it" })
            putStr("uploaderAvatarUrl", resolvedChannelAvatar(channelId, uploaderName, avatar))
            putBool("uploaderVerified", verified)
            putNum("duration", duration ?: -1)
            putNum("viewCount", views ?: -1)
            putDate("uploadDate", published)
            putBool("isLive", isLive)
            putBool("isShort", false)
            putStr("contentAvailability", detectWebAvailability(vr))
        }
        return id to item
    }

    /**
     * Checks badge/overlay nodes only (not the video title) for `MEMBERSHIP`
     * / `PAID` markers so Home can hide unplayable paid/members-only items.
     */
    private fun detectWebAvailability(node: JsonObject): String {
        val badgeText = buildString {
            node.get("badges")?.let { append(it.toString()) }
            node.get("ownerBadges")?.let { append(' ').append(it.toString()) }
            node.get("thumbnailOverlays")?.let { append(' ').append(it.toString()) }
            node.get("contentImage")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("thumbnailViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("overlays")?.let { append(' ').append(it.toString()) }
            node.get("metadata")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("lockupMetadataViewModel")?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("metadata")?.let { append(' ').append(it.toString()) }
        }.lowercase(Locale.US)
        if (
            badgeText.contains("members_only") ||
            badgeText.contains("members-only") ||
            badgeText.contains("members only") ||
            badgeText.contains("sponsors_only") ||
            badgeText.contains("badge_style_type_members_only") ||
            badgeText.contains("somente membros") ||
            badgeText.contains("exclusivo para membros") ||
            badgeText.contains("solo para miembros")
        ) {
            return "MEMBERSHIP"
        }
        if (
            badgeText.contains("badge_style_type_ypc") ||
            badgeText.contains("buy or rent") ||
            badgeText.contains("comprar ou alugar")
        ) {
            return "PAID"
        }
        return "AVAILABLE"
    }

    private fun findLastContinuationToken(node: com.google.gson.JsonElement?): String? {
        if (node == null || node.isJsonNull) return null
        var last: String? = null
        fun walk(el: com.google.gson.JsonElement?) {
            if (el == null || el.isJsonNull) return
            if (el.isJsonArray) {
                for (child in el.asJsonArray) walk(child)
                return
            }
            if (!el.isJsonObject) return
            val obj = el.asJsonObject
            obj.getAsJsonObject("continuationItemRenderer")
                ?.getAsJsonObject("continuationEndpoint")
                ?.getAsJsonObject("continuationCommand")
                ?.get("token")
                ?.takeIf { it.isJsonPrimitive }
                ?.asString
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?.let { last = it }
            for ((_, value) in obj.entrySet()) walk(value)
        }
        walk(node)
        return last
    }

    fun getShorts(continuation: String?): String {
        val started = System.currentTimeMillis()
        val rawContinuation = continuation?.removePrefix(SMARTTUBE_TOKEN_PREFIX)
            ?.takeIf { it.isNotBlank() }
        val context = requestContext()
        val result = loadHome(
            section = HomeSection.SHORTS,
            context = context,
            continuation = rawContinuation,
            http = httpBridge,
        )
        if (!result.ok) {
            throw IOException(
                "SMARTTUBE_SHORTS_${result.error?.code ?: "ERROR"}: ${result.error?.detail.orEmpty()}",
            )
        }
        val page = result.value!!
        val videos = JsonArray()
        val seen = HashSet<String>()
        for (item in page.items) {
            val id = item.id.trim()
            if (id.length != 11 || !seen.add(id)) continue
            videos.add(
                JsonObject().apply {
                    putStr("url", "https://www.youtube.com/shorts/$id")
                    putStr("name", item.title)
                    putStr("thumbnailUrl", item.thumbnail ?: "https://i.ytimg.com/vi/$id/hqdefault.jpg")
                    putStr("type", "STREAM")
                    putStr("uploaderName", item.author)
                    putStr("uploaderUrl", item.channelId?.takeIf { it.isNotBlank() }?.let { "https://www.youtube.com/channel/$it" })
                    putStr(
                        "uploaderAvatarUrl",
                        resolvedChannelAvatar(item.channelId, item.author, item.authorThumbnail),
                    )
                    putNum("duration", parseDurationText(item.duration) ?: -1)
                    putNum("viewCount", item.viewCount?.let(::parseCount) ?: -1)
                    putDate("uploadDate", item.published)
                    putBool("isLive", false)
                    putBool("isShort", true)
                    putStr("contentAvailability", "AVAILABLE")
                },
            )
        }
        val nextToken = page.nextKey?.takeIf { it.isNotBlank() }?.let { "$SMARTTUBE_TOKEN_PREFIX$it" }
        val root = JsonObject().apply {
            add("videos", videos)
            putStr("nextPage", nextToken)
        }
        Log.d(
            TAG,
            "getShorts(page=${rawContinuation != null}) -> ${videos.size()} items " +
                "in ${System.currentTimeMillis() - started}ms",
        )
        return gson.toJson(root)
    }

    // --- Search & suggestions -------------------------------------------------

    fun search(query: String, filter: String, continuation: String?): String {
        val started = System.currentTimeMillis()
        val rawContinuation = continuation?.removePrefix(SMARTTUBE_TOKEN_PREFIX)
            ?.takeIf { it.isNotBlank() }
        val params = if (rawContinuation == null) {
            when (filter.lowercase(Locale.US)) {
                "videos" -> "EgIQAQ=="
                "channels" -> "EgIQAg=="
                "playlists" -> "EgIQAw=="
                else -> null
            }
        } else {
            null
        }
        val context = requestContext()
        val result = loadSearch(
            text = if (rawContinuation == null) query else null,
            context = context,
            params = params,
            continuation = rawContinuation,
            http = httpBridge,
        )
        if (!result.ok) {
            throw IOException(
                "SMARTTUBE_SEARCH_${result.error?.code ?: "ERROR"}: ${result.error?.detail.orEmpty()}",
            )
        }
        val page = result.value!!
        val items = JsonArray()
        val seen = HashSet<String>()
        val kindCounts = LinkedHashMap<String, Int>()
        fun addItem(item: MediaItem) {
            val id = item.id.trim()
            if (id.isEmpty() || item.kind == "post") return
            val bucket = when (item.kind) {
                "channel" -> "c"
                "playlist" -> "p"
                else -> "v"
            }
            if (!seen.add("$bucket:$id")) return
            val obj = searchItemJson(item) ?: return
            items.add(obj)
            val k = item.kind.orEmpty().ifBlank { "unknown" }
            kindCounts[k] = (kindCounts[k] ?: 0) + 1
        }
        for (item in page.items) addItem(item)
        for (group in page.groups) {
            for (item in group.items) addItem(item)
        }
        val nextToken = page.nextKey?.takeIf { it.isNotBlank() }?.let { "$SMARTTUBE_TOKEN_PREFIX$it" }
        val root = JsonObject().apply {
            add("items", items)
            putStr("nextPage", nextToken)
            putStr("searchSuggestion", null)
            putBool("isCorrectedSearch", false)
        }
        Log.d(
            TAG,
            "search(${query.take(32)}, filter=$filter, page=${rawContinuation != null}) " +
                "-> ${items.size()} items $kindCounts in ${System.currentTimeMillis() - started}ms",
        )
        return gson.toJson(root)
    }

    fun getAccountSearchHistory(): String {
        val language = deviceLanguageCode()
        val region = deviceRegionCode()
        val history = fetchSignedInSuggestions("", language, region)
        return gson.toJson(history ?: emptyList<String>())
    }

    fun getSearchSuggestions(query: String): String {
        val language = deviceLanguageCode()
        val region = deviceRegionCode()
        // Signed-in path: TV OAuth2 (`clients1.google.com`, matching
        // SmartTube/MeeTube) first, then Web cookies (`suggestqueries-clients6`)
        // with Origin/Referer/SAPISIDHASH. Falls back to anonymous autocomplete
        // for non-empty queries so suggestions never hard-fail.
        val signedIn = fetchSignedInSuggestions(query, language, region)
        if (!signedIn.isNullOrEmpty()) {
            return gson.toJson(signedIn)
        }
        if (query.isBlank()) {
            return "[]"
        }
        // No identity() bootstrap needed for autocomplete: keep cold-start
        // suggestions instant via a direct suggestqueries.google.com GET.
        val context = RequestContext(
            language = language,
            region = region,
        )
        val result = loadSearchSuggestions(
            text = query,
            context = context,
            http = httpBridge,
        )
        if (!result.ok) {
            throw IOException(
                "SMARTTUBE_SUGGEST_${result.error?.code ?: "ERROR"}: ${result.error?.detail.orEmpty()}",
            )
        }
        return gson.toJson(result.value.orEmpty())
    }

    /**
     * Fetches personalized suggestions (or account search history when [query]
     * is empty) using the signed-in Google account:
     * 1. SmartTube TV OAuth2 Bearer token against `clients1.google.com`
     *    (`client=youtube-lr&ds=yt&xhr=t&oe=utf-8&xssi=t`), matching
     *    `smarttube-ref`/`meetube-ref` `SearchApi2`.
     * 2. Web login cookies (`futoCookies()`) against `suggestqueries-clients6.youtube.com`
     *    with `Origin`, `Referer`, and `SAPISIDHASH` when available.
     */
    private fun fetchSignedInSuggestions(
        query: String,
        language: String,
        region: String,
    ): List<String>? {
        val encoded = java.net.URLEncoder.encode(query, "UTF-8")

        // 1. TV OAuth2 (exact endpoint used by MeeTube/SmartTube)
        if (tvAuth.isLoggedIn()) {
            val langPart = if (query.isBlank()) "" else "&hl=$language"
            val url = "https://clients1.google.com/complete/search" +
                "?client=youtube-lr&ds=yt&xhr=t&oe=utf-8&xssi=t&gl=$region$langPart&q=$encoded"
            var token = try {
                tvAuth.getAccessToken(forceRefresh = false)
            } catch (_: Exception) {
                null
            }
            for (attempt in 0..1) {
                if (token.isNullOrBlank()) break
                try {
                    val resp = smartContext().get(
                        url,
                        mapOf("Authorization" to listOf("Bearer $token")),
                    )
                    if (resp.code == 401 && attempt == 0) {
                        token = try {
                            tvAuth.getAccessToken(forceRefresh = true)
                        } catch (_: Exception) {
                            null
                        }
                        continue
                    }
                    if (resp.code == 200 && resp.body.isNotBlank()) {
                        val parsed = parseSuggestJsonp(resp.body)
                        if (!parsed.isNullOrEmpty()) {
                            Log.d(
                                TAG,
                                "TV OAuth2 suggestions(${parsed.size}) for '${query.take(12)}…'",
                            )
                            return parsed
                        }
                    } else {
                        Log.w(TAG, "TV OAuth2 suggestions unusable (HTTP ${resp.code})")
                    }
                    break
                } catch (e: Exception) {
                    Log.w(TAG, "TV OAuth2 suggestions failed: ${e.javaClass.simpleName}")
                    break
                }
            }
        }

        // 2. Web cookies (FUTO login) fallback
        val cookies = futoCookies()
        if (!cookies.isNullOrBlank()) {
            val url = "https://suggestqueries-clients6.youtube.com/complete/search" +
                "?client=youtube&gs_ri=youtube&ds=yt&hl=$language&gl=$region&q=$encoded"
            val headers = LinkedHashMap<String, List<String>>()
            headers["Cookie"] = listOf(cookies)
            headers["User-Agent"] = listOf(DESKTOP_UA)
            headers["Origin"] = listOf("https://www.youtube.com")
            headers["Referer"] = listOf("https://www.youtube.com/")
            futoCookie("SAPISID")?.let { sapisid ->
                headers["Authorization"] = listOf(computeSapisidHash(sapisid, "https://www.youtube.com"))
            }
            try {
                val resp = smartContext().get(url, headers)
                if (resp.code == 200 && resp.body.isNotBlank()) {
                    val parsed = parseSuggestJsonp(resp.body)
                    if (!parsed.isNullOrEmpty()) {
                        Log.d(
                            TAG,
                            "signed-in web suggestions(${parsed.size}) for '${query.take(12)}…'",
                        )
                        return parsed
                    }
                }
                Log.w(TAG, "signed-in web suggestions unusable (HTTP ${resp.code})")
            } catch (e: Exception) {
                Log.w(TAG, "signed-in web suggestions failed: ${e.javaClass.simpleName}")
            }
        }
        return null
    }

    private fun computeSapisidHash(sapisid: String, origin: String): String {
        val timestamp = System.currentTimeMillis() / 1000L
        val raw = "$timestamp $sapisid $origin"
        val digest = java.security.MessageDigest.getInstance("SHA-1")
            .digest(raw.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
        return "SAPISIDHASH ${timestamp}_$digest"
    }

    /**
     * Parses the suggest endpoint's XSSI/JSONP envelope (`)]}'\n[...]`,
     * `window.google.ac.h([...])`, or bare JSON): entry 0 is the query, entry 1
     * the suggestion strings (some wrapped in small arrays).
     */
    private fun parseSuggestJsonp(body: String): List<String>? {
        var text = body.trim().removeSuffix(";")
        if (text.startsWith(")]}'")) {
            text = text.substring(4).trimStart()
        }
        val json = if (text.startsWith("window.google.ac.h(") && text.endsWith(")")) {
            text.substring("window.google.ac.h(".length, text.length - 1)
        } else {
            text
        }
        return try {
            val root = JsonParser.parseString(json).asJsonArray
            val suggestions = root.takeIf { it.size() > 1 }?.get(1)?.asJsonArray
                ?: return emptyList()
            suggestions.mapNotNull { element ->
                when {
                    element.isJsonPrimitive -> element.asString
                    element.isJsonArray && element.asJsonArray.size() > 0 &&
                        element.asJsonArray[0].isJsonPrimitive -> element.asJsonArray[0].asString
                    else -> null
                }
            }.distinct()
        } catch (e: Exception) {
            Log.w(TAG, "suggest parse failed: ${e.javaClass.simpleName}")
            null
        }
    }

    private fun searchItemJson(item: MediaItem): JsonObject? {
        return when (item.kind) {
            "channel" -> JsonObject().apply {
                putStr("url", "https://www.youtube.com/channel/${item.id}")
                putStr("name", item.title)
                putStr("thumbnailUrl", normalizeImageUrl(item.thumbnail))
                putStr("type", "CHANNEL")
                putNum(
                    "subscriberCount",
                    item.videoCountText?.let(::parseCount) ?: item.viewCount?.let(::parseCount),
                )
            }
            "playlist" -> JsonObject().apply {
                val listId = item.playlistId ?: item.id
                putStr("url", "https://www.youtube.com/playlist?list=$listId")
                putStr("name", item.title)
                putStr("thumbnailUrl", normalizeImageUrl(item.thumbnail))
                putStr("type", "PLAYLIST")
                putStr("uploaderName", item.author)
                putNum("streamCount", item.videoCountText?.let(::parseCount))
            }
            else -> {
                if (item.id.length != 11) return null
                val isShort = isShortKind(item.kind)
                JsonObject().apply {
                    putStr(
                        "url",
                        if (isShort) {
                            "https://www.youtube.com/shorts/${item.id}"
                        } else {
                            "https://www.youtube.com/watch?v=${item.id}"
                        },
                    )
                    putStr("name", item.title)
                    putStr("thumbnailUrl", normalizeImageUrl(item.thumbnail))
                    putStr("type", "STREAM")
                    putStr("uploaderName", item.author)
                    putStr(
                        "uploaderUrl",
                        item.channelId?.takeIf { it.isNotBlank() }?.let { "https://www.youtube.com/channel/$it" },
                    )
                    putStr(
                        "uploaderAvatarUrl",
                        resolvedChannelAvatar(item.channelId, item.author, item.authorThumbnail),
                    )
                    // Only emit positive durations; omitting unknown duration keeps
                    // consumers from mistaking -1 (the old sentinel) for a live stream.
                    parseDurationText(item.duration)?.takeIf { it > 0 }?.let {
                        putNum("duration", it)
                    }
                    putNum("viewCount", item.viewCount?.let(::parseCount) ?: -1)
                    putDate("uploadDate", item.published)
                    putBool("isLive", item.live)
                    putBool("isShort", isShort)
                    putStr("contentAvailability", "AVAILABLE")
                }
            }
        }
    }

    private fun isShortKind(kind: String?): Boolean {
        val k = kind?.lowercase(Locale.US) ?: return false
        return k == "short" || k == "shorts" || k == "reel"
    }

    // --- Stream resolution ---------------------------------------------------

    fun getStreamInfo(videoId: String, fast: Boolean): String {
        val started = System.currentTimeMillis()
        val context = requestContext()

        // Resolve playback AND the watch page in the very first response,
        // concurrently. The watch page carries relatedStreams/chapters; when
        // it was missing from the "fast" response, WatchBloc fired a second
        // full resolution AFTER the player had already started. That second
        // call re-entered the WebView-backed solver/minter on the main
        // thread - the same thread the Flutter texture-view player renders
        // on - and visibly stalled playback for a few seconds.
        // Parallel keeps startup at max(load, loadWatch), not the sum, and
        // the watch fetch never touches the WebViews.
        val watchFuture = CompletableFuture.supplyAsync<WatchPage?>({
            try {
                val watched = loadWatch(videoId, context, http = httpBridge)
                if (watched.ok) {
                    watched.value
                } else {
                    Log.w(TAG, "loadWatch failed (${watched.error?.code}); metadata-only response")
                    null
                }
            } catch (e: Exception) {
                Log.w(TAG, "loadWatch threw: ${e.message}; metadata-only response")
                null
            }
        }, watchExecutor)

        // When the user has completed SmartTube's OAuth2 TV device login
        // (youtube.com/activate), resolve via the real TV path first:
        // TV -> TV_SAMSUNG -> TV_DOWNGRADED with Authorization: Bearer +
        // living-room TV PoToken, matching yuliskov/SmartTube. Falls back
        // to the V2 web/cookie session when signed out or if all TV clients fail.
        var tvFallbackTrail = ""
        if (tvAuth.isLoggedIn()) {
            val tvOutcome = runCatching {
                tvPlayer.resolve(videoId, deviceLanguageCode(), deviceRegionCode()) { t ->
                    tvFallbackTrail = t
                }
            }.onFailure { e ->
                tvFallbackTrail = "tv_err:${e.javaClass.simpleName}"
                Log.w(TAG, "SmartTube TV resolver threw: ${e.javaClass.simpleName}: ${e.message}")
            }.getOrNull()
            if (tvOutcome != null) {
                val tvIsLive = runCatching {
                    com.google.gson.JsonParser.parseString(tvOutcome.responseJson)
                        .asJsonObject.get("isLive")?.asBoolean == true
                }.getOrDefault(false)
                // Live streams play reliably on the anonymous V2 pool (matching
                // smarttube-ref's unauthenticated HLS lookup), whereas signed-in
                // TV_SAMSUNG live responses frequently stall or omit manifests.
                // If anonymous V2 fails (e.g. members-only/age-restricted live),
                // keep the authenticated tvOutcome below.
                if (tvIsLive) {
                    val anonJson = tryResolveAnonymousLive(
                        videoId = videoId,
                        watchFuture = watchFuture,
                        noSabrPreference = PlaybackPreference(maxHeight = Int.MAX_VALUE, allowSabr = false),
                        priorTrail = tvOutcome.trail,
                        started = started,
                        fast = fast,
                    )
                    if (anonJson != null) return anonJson
                }
                val watch = awaitWatch(watchFuture)
                com.fazilvk.fluxtube.player.StreamClientRegistry.set(
                    videoId,
                    "TV_OAUTH_${tvOutcome.clientName}",
                    tvOutcome.userAgent,
                    null,
                )
                val mergedJson = mergeWatchMetadata(tvOutcome.responseJson, watch, videoId)
                Log.d(
                    TAG,
                    "getStreamInfo($videoId, fast=$fast) TV_OAUTH OK in " +
                        "${System.currentTimeMillis() - started}ms client=${tvOutcome.clientName} " +
                        "related=${watch?.related?.size ?: 0}",
                )
                return mergedJson
            }
            if (tvFallbackTrail.contains("live_no_manifest")) {
                val anonJson = tryResolveAnonymousLive(
                    videoId = videoId,
                    watchFuture = watchFuture,
                    noSabrPreference = PlaybackPreference(maxHeight = Int.MAX_VALUE, allowSabr = false),
                    priorTrail = tvFallbackTrail,
                    started = started,
                    fast = fast,
                )
                if (anonJson != null) return anonJson
            }
            Log.w(TAG, "TV_OAUTH fell through to V2 for $videoId: $tvFallbackTrail")
        }

        // session.load() trusts the first /player answer without ever
        // touching a media URL. Pass allowSabr = false (matching liTube) so
        // SABR-only responses are not accepted as playable and cached, then
        // verify a real playable URL with Origin/Referer/identity + POST 403
        // fallback before handing off to Dart.
        val excluded = mutableSetOf<PlayerClient>()
        val noSabrPreference = PlaybackPreference(maxHeight = Int.MAX_VALUE, allowSabr = false)
        var load: PlaybackLoad? = null
        var triedAnonLive = tvFallbackTrail.contains("live_no_manifest")
        attemptTrail.set(mutableListOf<String>().apply {
            if (tvFallbackTrail.isNotBlank()) add(tvFallbackTrail)
        })
        try {
            while (true) {
                val loadResult = session.load(
                    videoId,
                    context,
                    preference = noSabrPreference,
                    excluded = excluded,
                )
                if (!loadResult.ok) {
                    watchFuture.cancel(true)
                    throw IOException(
                        "SmartTube load failed: ${loadResult.error?.code} " +
                            "attempts=${attemptTrail.get()?.joinToString(",").orEmpty()}",
                    )
                }
                val candidate = loadResult.value!!
                val answer = candidate.answer ?: run {
                    watchFuture.cancel(true)
                    throw IOException("SmartTube load returned no answer")
                }
                var muxedWithUrl = 0
                for (format in answer.muxedFormats) {
                    if (!format.url.isNullOrBlank()) muxedWithUrl++
                }
                var videoOnlyWithUrl = 0
                var audioWithUrl = 0
                for (format in answer.adaptiveFormats) {
                    if (format.url.isNullOrBlank()) continue
                    val mime = format.mimeType.orEmpty()
                    when {
                        mime.startsWith("video/") -> videoOnlyWithUrl++
                        mime.startsWith("audio/") -> audioWithUrl++
                    }
                }
                val hls = candidate.playback.hlsUrl ?: answer.hlsUrl
                val dash = candidate.playback.dashUrl ?: answer.dashUrl
                val hasPlayable = muxedWithUrl > 0 || videoOnlyWithUrl > 0 ||
                    !hls.isNullOrBlank() || !dash.isNullOrBlank()
                if (!hasPlayable) {
                    val emptyClient = candidate.client
                    val hasSabr = !answer.sabrUrl.isNullOrBlank()
                    val diag = "empty($emptyClient:m=$muxedWithUrl/${answer.muxedFormats.size}," +
                        "v=$videoOnlyWithUrl/${answer.adaptiveFormats.size}," +
                        "a=$audioWithUrl,hls=${!hls.isNullOrBlank()},dash=${!dash.isNullOrBlank()}," +
                        "vurl=${!candidate.playback.videoUrl.isNullOrBlank()},sabr=$hasSabr)"
                    attemptTrail.get()?.add(diag)
                    Log.w(TAG, "SmartTube $diag; excluding and retrying")
                    if (emptyClient == null || !excluded.add(emptyClient) || excluded.size >= 5) {
                        watchFuture.cancel(true)
                        throw IOException(
                            "SmartTube returned no playable streams for clients $excluded " +
                                "attempts=${attemptTrail.get()?.joinToString(",").orEmpty()}",
                        )
                    }
                    continue
                }
                val candidateIsLive = isLiveAnswer(candidate)
                if (context.signedIn && candidateIsLive && !triedAnonLive) {
                    triedAnonLive = true
                    val anonJson = tryResolveAnonymousLive(
                        videoId = videoId,
                        watchFuture = watchFuture,
                        noSabrPreference = noSabrPreference,
                        priorTrail = attemptTrail.get()?.joinToString(",").orEmpty(),
                        started = started,
                        fast = fast,
                    )
                    if (anonJson != null) return anonJson
                }
                val hasLiveManifest = !hls.isNullOrBlank() || !dash.isNullOrBlank()
                if (candidateIsLive && !hasLiveManifest) {
                    val emptyClient = candidate.client
                    val diag = "live_no_manifest($emptyClient:m=$muxedWithUrl,v=$videoOnlyWithUrl," +
                        "a=$audioWithUrl,d=${answer.details?.durationSeconds ?: -1})"
                    attemptTrail.get()?.add(diag)
                    Log.w(TAG, "SmartTube $diag; excluding and retrying")
                    if (emptyClient == null || !excluded.add(emptyClient) || excluded.size >= 6) {
                        watchFuture.cancel(true)
                        throw IOException(
                            "SmartTube live stream has no HLS/DASH manifest for clients $excluded " +
                                "attempts=${attemptTrail.get()?.joinToString(",").orEmpty()}",
                        )
                    }
                    continue
                }
                val ua = userAgentForClient(candidate.client)
                val probeUrl = probeUrl(candidate)
                if (probeUrl == null || probeMedia(probeUrl, ua)) {
                    load = candidate
                    break
                }
                val rejected = candidate.client
                Log.w(TAG, "media probe rejected client=$rejected; excluding and retrying")
                if (rejected == null || !excluded.add(rejected) || excluded.size >= 5) {
                    watchFuture.cancel(true)
                    throw IOException(
                        "SmartTube media probes failed for clients $excluded " +
                            "attempts=${attemptTrail.get()?.joinToString(",").orEmpty()}",
                    )
                }
            }

            val readyLoad = load!!
            val watch = awaitWatch(watchFuture)
            val clientUa = userAgentForClient(readyLoad.client)
            // Muxed formats merged in from the reel floor were minted under the
            // ANDROID (reel_item_watch) identity, not the primary client - the
            // player must fetch progressive sources with that UA instead.
            val floorUa = if (readyLoad.floorClient != null) REEL_AGENT else null
            com.fazilvk.fluxtube.player.StreamClientRegistry.set(
                videoId,
                readyLoad.client?.name ?: "unknown",
                clientUa,
                floorUa,
            )
            val json = buildResponseJson(
                videoId, readyLoad, watch, clientUa, context.signedIn,
                attemptTrail.get()?.joinToString(",").orEmpty(),
            )
            Log.d(
                TAG,
                "getStreamInfo($videoId, fast=$fast) completed in " +
                    "${System.currentTimeMillis() - started}ms client=${readyLoad.client} " +
                    "related=${watch?.related?.size ?: 0}",
            )
            return json
        } finally {
            attemptTrail.remove()
        }
    }

    private fun anonymousContext(): RequestContext = RequestContext(
        visitor = identity().visitorData,
        language = deviceLanguageCode(),
        region = deviceRegionCode(),
        webSession = null,
    )

    /**
     * Resolves a live stream via the anonymous V2 pool (the same path used
     * when signed out, matching smarttube-ref's unauthenticated HLS lookup).
     * Returns null on any failure or if no HLS/DASH manifest is found so the
     * caller can fall back to the authenticated response (e.g. members-only
     * or age-restricted live streams).
     */
    private fun tryResolveAnonymousLive(
        videoId: String,
        watchFuture: CompletableFuture<WatchPage?>,
        noSabrPreference: PlaybackPreference,
        priorTrail: String,
        started: Long,
        fast: Boolean,
    ): String? {
        val anonCtx = runCatching { anonymousContext() }.getOrNull() ?: return null
        val excluded = mutableSetOf<PlayerClient>()
        val trail = mutableListOf<String>().apply {
            if (priorTrail.isNotBlank()) add(priorTrail)
            add("anon_live:start")
        }
        repeat(5) {
            val loadResult = runCatching {
                session.load(videoId, anonCtx, preference = noSabrPreference, excluded = excluded)
            }.getOrNull() ?: return null
            if (!loadResult.ok) {
                Log.w(TAG, "anon live load failed for $videoId: ${loadResult.error?.code}")
                return null
            }
            val candidate = loadResult.value ?: return null
            val answer = candidate.answer ?: return null
            val hls = candidate.playback.hlsUrl ?: answer.hlsUrl
            val dash = candidate.playback.dashUrl ?: answer.dashUrl
            val hasManifest = !hls.isNullOrBlank() || !dash.isNullOrBlank()
            if (!hasManifest) {
                val c = candidate.client ?: return null
                trail.add("anon_live:no_manifest(${c.name})")
                if (!excluded.add(c)) return null
                return@repeat
            }
            val ua = userAgentForClient(candidate.client)
            val probe = hls?.takeIf { it.isNotBlank() } ?: dash?.takeIf { it.isNotBlank() }
            if (probe != null && !probeMedia(probe, ua)) {
                val c = candidate.client ?: return null
                trail.add("anon_live:probe_fail(${c.name})")
                if (!excluded.add(c)) return null
                return@repeat
            }
            val watch = awaitWatch(watchFuture)
            val clientName = "ANON_LIVE_${candidate.client?.name ?: "unknown"}"
            com.fazilvk.fluxtube.player.StreamClientRegistry.set(videoId, clientName, ua, null)
            trail.add("anon_live:OK(${candidate.client?.name},hls=${!hls.isNullOrBlank()},dash=${!dash.isNullOrBlank()})")
            val json = buildResponseJson(
                videoId = videoId,
                load = candidate,
                watch = watch,
                clientUa = ua,
                signedIn = false,
                attempts = trail.joinToString(","),
                forceLive = true,
                clientOverride = clientName,
            )
            Log.d(
                TAG,
                "getStreamInfo($videoId, fast=$fast) $clientName OK in " +
                    "${System.currentTimeMillis() - started}ms related=${watch?.related?.size ?: 0}",
            )
            return json
        }
        return null
    }

    /** Never let a slow watch page hold up the first frame. */
    private fun awaitWatch(future: CompletableFuture<WatchPage?>): WatchPage? =
        try {
            future.get(8, TimeUnit.SECONDS)
        } catch (e: Exception) {
            Log.w(TAG, "loadWatch unavailable: ${e.javaClass.simpleName}; streams only")
            future.cancel(true)
            null
        }

    // --- Media probe (see getStreamInfo) ----------------------------------------

    private val probeClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(5, TimeUnit.SECONDS)
            .followRedirects(true)
            .followSslRedirects(true)
            .build()
    }

    private fun isLiveMediaUrl(url: String): Boolean =
        url.contains("live=1") || url.contains("yt_live_broadcast")

    private fun isLiveAnswer(load: PlaybackLoad): Boolean {
        val answer = load.answer ?: return false
        val details = answer.details
        val hls = load.playback.hlsUrl ?: answer.hlsUrl
        val dash = load.playback.dashUrl ?: answer.dashUrl
        val hasLiveManifest = !hls.isNullOrBlank() || !dash.isNullOrBlank()
        val hasLiveUrl = answer.muxedFormats.any { it.url?.let(::isLiveMediaUrl) == true } ||
            answer.adaptiveFormats.any { it.url?.let(::isLiveMediaUrl) == true }
        val durationSec = details?.durationSeconds?.toLong() ?: -1L
        return details?.live == true ||
            hasLiveUrl ||
            (details?.liveContent == true && (hasLiveManifest || durationSec <= 0L))
    }

    /** One representative media URL of the answer that buildResponseJson exports. */
    private fun probeUrl(load: PlaybackLoad): String? {
        val answer = load.answer ?: return null
        if (isLiveAnswer(load)) {
            return load.playback.hlsUrl?.takeIf { it.isNotBlank() }
                ?: answer.hlsUrl?.takeIf { it.isNotBlank() }
                ?: load.playback.dashUrl?.takeIf { it.isNotBlank() }
                ?: answer.dashUrl?.takeIf { it.isNotBlank() }
        }
        return answer.adaptiveFormats.firstOrNull {
            !it.url.isNullOrBlank() && it.mimeType.orEmpty().startsWith("video/")
        }?.url
            ?: answer.muxedFormats.firstOrNull { !it.url.isNullOrBlank() }?.url
            ?: load.playback.hlsUrl?.takeIf { it.isNotBlank() }
            ?: answer.hlsUrl?.takeIf { it.isNotBlank() }
            ?: load.playback.dashUrl?.takeIf { it.isNotBlank() }
            ?: answer.dashUrl?.takeIf { it.isNotBlank() }
    }

    /** Remembers an inline avatar and falls back to the persistent cache when absent. */
    private fun resolvedChannelAvatar(
        channelId: String?,
        name: String?,
        inlineAvatar: String?,
    ): String? {
        val inline = normalizeImageUrl(inlineAvatar?.trim()?.takeIf { it.isNotEmpty() })
        if (!inline.isNullOrBlank()) {
            avatarResolver.put(channelId, name, inline)
            return inline
        }
        return avatarResolver.get(channelId, name)
    }

    private fun mergeWatchMetadata(tvJson: String, watch: WatchPage?, videoId: String): String {
        if (watch == null) return tvJson
        return try {
            val root = com.google.gson.JsonParser.parseString(tvJson).asJsonObject
            watch.title?.takeIf { it.isNotBlank() }?.let { root.addProperty("title", it) }
            watch.description?.takeIf { it.isNotBlank() }?.let { root.addProperty("description", it) }
            watch.author?.takeIf { it.isNotBlank() }?.let { root.addProperty("uploaderName", it) }
            resolvedChannelAvatar(watch.channelId, watch.author, watch.authorThumbnail)
                ?.let { root.addProperty("uploaderAvatarUrl", it) }
            watch.likeCount?.let(::parseCount)?.let { root.addProperty("likeCount", it) }
            // TV clients omit videoDetails.viewCount on the player response, so
            // hydrate the count from the /next watch page ("23M views",
            // "3,2 mil visualizações") whenever the player answer carries none.
            watch.viewCount?.let(::parseCount)?.takeIf { it > 0 }?.let { count ->
                val playerCount = runCatching {
                    root.get("viewCount")?.takeIf { it.isJsonPrimitive }?.asInt
                }.getOrNull()
                if (playerCount == null || playerCount <= 0) root.addProperty("viewCount", count)
            }
            watch.published?.takeIf { it.isNotBlank() }?.let {
                root.addProperty("uploadDate", it)
                root.addProperty("textualUploadDate", it)
            }
            val related = JsonArray()
            for (item in watch.related) {
                if (item.id.length != 11 || item.kind in setOf("channel", "playlist", "post")) continue
                related.add(JsonObject().apply {
                    putStr("url", "https://www.youtube.com/watch?v=${item.id}")
                    putStr("name", item.title)
                    putStr("thumbnailUrl", item.thumbnail)
                    putStr("type", "STREAM")
                    putStr("uploaderName", item.author)
                    putStr("uploaderUrl", item.channelId?.takeIf { it.isNotBlank() }?.let { "https://www.youtube.com/channel/$it" })
                    putStr(
                        "uploaderAvatarUrl",
                        resolvedChannelAvatar(item.channelId, item.author, item.authorThumbnail),
                    )
                    putNum("duration", parseDurationText(item.duration) ?: -1)
                    putNum("viewCount", item.viewCount?.let(::parseCount) ?: -1)
                    putDate("uploadDate", item.published)
                    putBool("isLive", item.live)
                    putBool("isShort", isShortKind(item.kind))
                    putStr("contentAvailability", "AVAILABLE")
                })
            }
            root.add("relatedStreams", related)
            val chapters = JsonArray()
            for (chapter in watch.chapters) {
                chapters.add(JsonObject().apply {
                    putStr("title", chapter.title)
                    putNum("timeStartSeconds", (chapter.startMs / 1000).toInt())
                    putStr("previewUrl", chapter.thumbnail)
                })
            }
            root.add("chapters", chapters)
            attachCollaboratorsIfMissingOwner(root, videoId)
            gson.toJson(root)
        } catch (e: Exception) {
            Log.w(TAG, "mergeWatchMetadata failed: ${e.javaClass.simpleName}")
            tvJson
        }
    }

    private data class CollabChannel(
        val id: String,
        val name: String,
        val avatarUrl: String?,
        val subtitle: String?,
        val verified: Boolean,
    )

    /**
     * YouTube omits `videoOwnerRenderer.title` / `thumbnail` on multi-channel
     * collaborator videos (moving the owners into a Collaborators dialog under
     * `navigationEndpoint`). Only runs when owner name or avatar is missing,
     * so regular videos incur zero extra network cost.
     */
    private fun attachCollaboratorsIfMissingOwner(root: JsonObject, videoId: String) {
        val existingName = root.get("uploaderName")
            ?.takeIf { it.isJsonPrimitive }?.asString?.trim()
        val existingAvatar = root.get("uploaderAvatarUrl")
            ?.takeIf { it.isJsonPrimitive }?.asString?.trim()
        if (!existingName.isNullOrBlank() && !existingAvatar.isNullOrBlank()) return

        val collabs = fetchCollaborators(videoId)
        if (collabs.isEmpty()) return

        val primary = collabs.first()
        if (existingName.isNullOrBlank()) {
            root.addProperty("uploaderName", primary.name)
        }
        val existingUrl = root.get("uploaderUrl")
            ?.takeIf { it.isJsonPrimitive }?.asString?.trim()
        if (existingUrl.isNullOrBlank() && primary.id.isNotBlank()) {
            root.addProperty("uploaderUrl", "https://www.youtube.com/channel/${primary.id}")
        }
        if (existingAvatar.isNullOrBlank() && !primary.avatarUrl.isNullOrBlank()) {
            root.addProperty("uploaderAvatarUrl", primary.avatarUrl)
        }
        val existingVerified = root.get("uploaderVerified")
            ?.takeIf { it.isJsonPrimitive }?.asBoolean == true
        if (!existingVerified && primary.verified) {
            root.addProperty("uploaderVerified", true)
        }

        val arr = JsonArray()
        for (c in collabs) {
            arr.add(JsonObject().apply {
                putStr("id", c.id)
                putStr("name", c.name)
                putStr("avatarUrl", c.avatarUrl)
                putStr("subtitle", c.subtitle)
                putBool("verified", c.verified)
            })
        }
        root.add("collaborators", arr)
        Log.d(TAG, "attachCollaborators($videoId): ${collabs.size} found -> primary=${primary.name}")
    }

    private fun fetchCollaborators(videoId: String): List<CollabChannel> {
        return try {
            val lang = Locale.getDefault().language.ifBlank { "en" }
            val country = Locale.getDefault().country.ifBlank { "US" }
            val payload = JsonObject().apply {
                add("context", JsonObject().apply {
                    add("client", JsonObject().apply {
                        addProperty("clientName", "WEB")
                        addProperty("clientVersion", "2.20260101.00.00")
                        addProperty("hl", lang)
                        addProperty("gl", country)
                    })
                })
                addProperty("videoId", videoId)
            }
            val req = Request.Builder()
                .url("https://www.youtube.com/youtubei/v1/next")
                .header("User-Agent", "Mozilla/5.0")
                .header("Origin", "https://www.youtube.com")
                .post(gson.toJson(payload).toRequestBody("application/json; charset=utf-8".toMediaType()))
                .build()
            val body = contextClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return emptyList()
                resp.body?.string() ?: return emptyList()
            }
            val root = JsonParser.parseString(body).asJsonObject
            val owner = findFirstJsonObject(root, "videoOwnerRenderer") ?: return emptyList()

            val listItems = owner.getAsJsonObject("navigationEndpoint")
                ?.getAsJsonObject("showDialogCommand")
                ?.getAsJsonObject("panelLoadingStrategy")
                ?.getAsJsonObject("inlineContent")
                ?.getAsJsonObject("dialogViewModel")
                ?.getAsJsonObject("customContent")
                ?.getAsJsonObject("listViewModel")
                ?.getAsJsonArray("listItems")

            if (listItems != null && listItems.size() > 0) {
                val out = mutableListOf<CollabChannel>()
                for (el in listItems) {
                    val vm = el.takeIf { it.isJsonObject }?.asJsonObject
                        ?.getAsJsonObject("listItemViewModel") ?: continue
                    val titleObj = vm.getAsJsonObject("title") ?: continue
                    val name = titleObj.get("content")
                        ?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                    if (name.isNullOrBlank()) continue

                    var channelId = ""
                    val commandRuns = titleObj.getAsJsonArray("commandRuns")
                    if (commandRuns != null) {
                        for (cr in commandRuns) {
                            val browseId = cr.takeIf { it.isJsonObject }?.asJsonObject
                                ?.getAsJsonObject("onTap")
                                ?.getAsJsonObject("innertubeCommand")
                                ?.getAsJsonObject("browseEndpoint")
                                ?.get("browseId")
                                ?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                            if (!browseId.isNullOrBlank()) {
                                channelId = browseId
                                break
                            }
                        }
                    }

                    val rawAvatar = vm.getAsJsonObject("leadingAccessory")
                        ?.getAsJsonObject("avatarViewModel")
                        ?.getAsJsonObject("image")
                        ?.getAsJsonArray("sources")
                        ?.firstOrNull()?.takeIf { it.isJsonObject }?.asJsonObject
                        ?.get("url")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                    val avatar = rawAvatar?.takeIf { it.startsWith("http") }
                        ?.replace(Regex("=s\\d+-"), "=s176-")

                    val subtitle = vm.getAsJsonObject("subtitle")
                        ?.get("content")?.takeIf { it.isJsonPrimitive }?.asString
                        ?.let(::cleanBidiMarks)?.trim()?.takeIf { it.isNotEmpty() }

                    val hasBadge = titleObj.getAsJsonArray("attachmentRuns")?.let { it.size() > 0 } == true
                    out.add(
                        CollabChannel(
                            id = channelId,
                            name = name,
                            avatarUrl = avatar,
                            subtitle = subtitle,
                            verified = hasBadge,
                        ),
                    )
                }
                if (out.isNotEmpty()) return out
            }

            // Fallback for regular single-owner videos missing avatar/name in MediaServiceCore.
            val titleRuns = owner.getAsJsonObject("title")?.getAsJsonArray("runs")
            val singleName = titleRuns?.joinToString("") {
                it.takeIf { el -> el.isJsonObject }?.asJsonObject
                    ?.get("text")?.takeIf { t -> t.isJsonPrimitive }?.asString.orEmpty()
            }?.trim()
            val singleId = owner.getAsJsonObject("navigationEndpoint")
                ?.getAsJsonObject("browseEndpoint")
                ?.get("browseId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                ?: titleRuns?.firstOrNull()?.takeIf { it.isJsonObject }?.asJsonObject
                    ?.getAsJsonObject("navigationEndpoint")
                    ?.getAsJsonObject("browseEndpoint")
                    ?.get("browseId")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
            val singleAvatar = owner.getAsJsonObject("thumbnail")
                ?.getAsJsonArray("thumbnails")
                ?.lastOrNull()?.takeIf { it.isJsonObject }?.asJsonObject
                ?.get("url")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
                ?.let { if (it.startsWith("//")) "https:$it" else it }
                ?.takeIf { it.startsWith("http") }
            val singleSub = owner.getAsJsonObject("subscriberCountText")
                ?.get("simpleText")?.takeIf { it.isJsonPrimitive }?.asString?.trim()
            val singleVerified = owner.getAsJsonArray("badges")?.let { it.size() > 0 } == true
            if (!singleName.isNullOrBlank()) {
                listOf(
                    CollabChannel(
                        id = singleId.orEmpty(),
                        name = singleName,
                        avatarUrl = singleAvatar,
                        subtitle = singleSub,
                        verified = singleVerified,
                    ),
                )
            } else {
                emptyList()
            }
        } catch (e: Exception) {
            Log.w(TAG, "fetchCollaborators($videoId) failed: ${e.javaClass.simpleName}: ${e.message}")
            emptyList()
        }
    }

    private fun findFirstJsonObject(node: com.google.gson.JsonElement?, targetKey: String): JsonObject? {
        if (node == null) return null
        if (node.isJsonObject) {
            val obj = node.asJsonObject
            if (obj.has(targetKey) && obj.get(targetKey).isJsonObject) {
                return obj.getAsJsonObject(targetKey)
            }
            for ((_, value) in obj.entrySet()) {
                val found = findFirstJsonObject(value, targetKey)
                if (found != null) return found
            }
        } else if (node.isJsonArray) {
            for (el in node.asJsonArray) {
                val found = findFirstJsonObject(el, targetKey)
                if (found != null) return found
            }
        }
        return null
    }

    private fun cleanBidiMarks(value: String): String =
        value.replace(Regex("[\u200E\u200F\u202A-\u202E\u2066-\u2069]"), "")

    /**
     * True when the CDN serves media for [url] under [userAgent]. Sends the
     * same `Origin`/`Referer`/`Accept-Encoding: identity` posture as liTube
     * and retries `GET -> POST [0x78, 0x00]` on HTTP 403 for `/videoplayback`.
     */
    private fun probeMedia(url: String, userAgent: String): Boolean {
        var lastCause: String? = null
        fun buildReq(postFallback: Boolean): Request {
            val b = Request.Builder()
                .url(url)
                .header("User-Agent", userAgent)
                .header("Origin", "https://www.youtube.com")
                .header("Referer", "https://www.youtube.com/")
                .header("Accept-Encoding", "identity")
                .header("Range", "bytes=0-2097151")
            return if (postFallback) {
                b.post(byteArrayOf(0x78, 0x00).toRequestBody(null)).build()
            } else {
                b.get().build()
            }
        }
        repeat(2) {
            try {
                probeClient.newCall(buildReq(postFallback = false)).execute().use { resp ->
                    if (resp.code == 403 && url.contains("/videoplayback")) {
                        probeClient.newCall(buildReq(postFallback = true)).execute().use { postResp ->
                            val ok = postResp.code in 200..299
                            if (!ok) {
                                attemptTrail.get()?.add("probe#403->post#${postResp.code}")
                                Log.w(TAG, "media probe 403 -> POST ${postResp.code}")
                            }
                            return ok
                        }
                    }
                    val ok = resp.code in 200..299
                    if (!ok) {
                        attemptTrail.get()?.add("probe#${resp.code}")
                        Log.w(TAG, "media probe HTTP ${resp.code}")
                    }
                    return ok
                }
            } catch (e: Exception) {
                lastCause = e.javaClass.simpleName
            }
        }
        Log.w(TAG, "media probe inconclusive after retry: $lastCause")
        return true
    }

    /**
     * First live-chat page for [videoId]: resolves the chat continuation
     * from the watch page, then polls once. Used when the video is live.
     */
    fun getLiveChatStart(videoId: String): String {
        val context = requestContext()
        val watched = loadWatch(videoId, context, http = httpBridge)
        if (!watched.ok) {
            Log.w(TAG, "getLiveChatStart($videoId) loadWatch failed: ${watched.error?.code}")
            throw IOException("SmartTube loadWatch (chat) failed: ${watched.error?.code}")
        }
        val chatKey = watched.value!!.chatKey?.takeIf { it.isNotBlank() }
        if (chatKey == null) {
            Log.w(TAG, "getLiveChatStart($videoId) no chatKey in watch page")
            throw IOException("SmartTube no chat key for $videoId")
        }
        Log.d(TAG, "getLiveChatStart($videoId) chatKey=${chatKey.take(12)}…")
        return loadChatPage(chatKey, context)
    }

    /** Next live-chat page for an opaque continuation token. */
    fun getLiveChat(continuation: String): String =
        loadChatPage(continuation, requestContext())

    private fun loadChatPage(continuation: String, context: RequestContext): String {
        val result = loadChat(continuation, context, httpBridge)
        if (!result.ok) {
            Log.w(TAG, "loadChat failed: ${result.error?.code} ${result.error?.detail}")
            throw IOException("SmartTube loadChat failed: ${result.error?.code}")
        }
        val page = result.value!!
        Log.d(
            TAG,
            "loadChat ok: ${page.messages.size} messages, " +
                "nextKey=${page.nextKey != null}, waitMs=${page.waitMs}",
        )
        return chatPageJson(page)
    }

    private fun chatPageJson(page: ChatPage): String {
        val root = JsonObject()
        val messages = JsonArray()
        for (message in page.messages) {
            messages.add(JsonObject().apply {
                putStr("id", message.id)
                putStr("author", message.author)
                putStr("text", message.text)
                putStr("photo", message.photo)
                putNum("timestampUs", message.timestampUs)
                putStr("kind", message.kind)
                putStr("authorId", message.authorId)
            })
        }
        root.add("messages", messages)
        val removals = JsonArray()
        for (removal in page.removals) {
            removal.messageId?.let { removals.add(it) }
        }
        root.add("removals", removals)
        root.putStr("nextKey", page.nextKey)
        root.putNum("waitMs", page.waitMs.coerceIn(0L, Int.MAX_VALUE.toLong()).toInt())
        return gson.toJson(root)
    }

    // --- Comments ---------------------------------------------------------------

    private val commentCacheLock = Any()
    private val commentCreateKeys = LinkedHashMap<String, String>()
    private val cachedComments = LinkedHashMap<String, Comment>()

    private fun cacheCommentPage(videoId: String?, page: CommentPage) {
        synchronized(commentCacheLock) {
            if (!videoId.isNullOrBlank() && !page.createKey.isNullOrBlank()) {
                commentCreateKeys[videoId] = page.createKey!!
                while (commentCreateKeys.size > 50) {
                    val firstKey = commentCreateKeys.keys.firstOrNull() ?: break
                    commentCreateKeys.remove(firstKey)
                }
            }
            for (comment in page.comments) {
                val cid = comment.id?.takeIf { it.isNotBlank() } ?: continue
                cachedComments[cid] = comment
            }
            while (cachedComments.size > 1200) {
                val firstKey = cachedComments.keys.firstOrNull() ?: break
                cachedComments.remove(firstKey)
            }
        }
    }

    /**
     * Comment page for [videoId]. Without a continuation this resolves the
     * comments key from the watch page internally (same shape as the live
     * chat: the source of truth is the SmartTube V2 core, and the language
     * follows the device context). [continuation] must come from a previous
     * SmartTube page - GrayJay and core tokens are not interchangeable.
     */
    fun getComments(videoId: String, continuation: String?): String {
        val started = System.currentTimeMillis()
        val context = requestContext()
        val page = if (continuation.isNullOrBlank()) {
            loadComments(videoId, context, http = httpBridge).okOrThrow("getComments($videoId)")
        } else {
            loadComments(videoId, context, continuation, http = httpBridge)
                .okOrThrow("getComments($videoId) continuation")
        }
        cacheCommentPage(videoId, page)
        val json = commentsJson(page)
        Log.d(
            TAG,
            "getComments($videoId) ok: ${page.comments.size} comments, " +
                "nextKey=${page.nextKey != null}, canCreate=${!page.createKey.isNullOrBlank()}, " +
                "total=${page.total ?: "n/a"} (${System.currentTimeMillis() - started}ms)",
        )
        return json
    }

    /** Replies for a token taken from a SmartTube comment ([Comment.replyKey]). */
    fun getCommentReplies(replyKey: String): String {
        val started = System.currentTimeMillis()
        val page = loadCommentReplies(replyKey, requestContext(), httpBridge)
            .okOrThrow("getCommentReplies")
        cacheCommentPage(null, page)
        Log.d(
            TAG,
            "getCommentReplies ok: ${page.comments.size} replies, " +
                "nextKey=${page.nextKey != null} (${System.currentTimeMillis() - started}ms)",
        )
        return commentsJson(page)
    }

    /**
     * Returns whether comment write actions (create/reply/rate/delete via
     * MediaServiceCore, matching LiTube) are available for [videoId].
     * Comment writes require the complementary FUTO/GrayJay WebSession cookies.
     */
    fun getCommentWriteStatus(videoId: String): String {
        val signedIn = requestContext().signedIn
        val canCreate = synchronized(commentCacheLock) {
            !commentCreateKeys[videoId].isNullOrBlank()
        }
        val out = JsonObject().apply {
            addProperty("signedIn", signedIn)
            addProperty("canCreate", signedIn && canCreate)
        }
        return gson.toJson(out)
    }

    /** Posts a new top-level comment on [videoId] using MediaServiceCore (same as LiTube). */
    fun createComment(videoId: String, text: String): String {
        val context = requestContext()
        if (!context.signedIn) throw IOException("COMMENT_AUTH_REQUIRED")
        var createKey = synchronized(commentCacheLock) { commentCreateKeys[videoId] }
        if (createKey.isNullOrBlank()) {
            val page = loadComments(videoId, context, http = httpBridge)
                .okOrThrow("createComment loadComments($videoId)")
            cacheCommentPage(videoId, page)
            createKey = page.createKey
        }
        val reply = createVideoComment(videoId, text.trim(), createKey, context, httpBridge)
            .okOrThrow("createComment($videoId)")
        if (!reply.action.confirmed) {
            throw IOException("COMMENT_CREATE_UNCONFIRMED_HTTP_${reply.action.httpStatus}")
        }
        val created = reply.comment
        if (created != null && !created.id.isNullOrBlank()) {
            synchronized(commentCacheLock) { cachedComments[created.id!!] = created }
        }
        val out = JsonObject().apply {
            addProperty("ok", true)
            if (created != null) add("comment", commentJson(created))
        }
        return gson.toJson(out)
    }

    /** Replies to [parentCommentId] on [videoId] using MediaServiceCore (same as LiTube). */
    fun replyToComment(videoId: String, parentCommentId: String, text: String): String {
        val context = requestContext()
        if (!context.signedIn) throw IOException("COMMENT_AUTH_REQUIRED")
        val parent = synchronized(commentCacheLock) { cachedComments[parentCommentId] }
            ?: throw IOException("COMMENT_NOT_CACHED")
        val reply = replyVideoComment(
            videoId,
            parentCommentId,
            text.trim(),
            parent.replyCreateKey,
            context,
            httpBridge,
        ).okOrThrow("replyToComment($parentCommentId)")
        if (!reply.action.confirmed) {
            throw IOException("COMMENT_REPLY_UNCONFIRMED_HTTP_${reply.action.httpStatus}")
        }
        val created = reply.comment
        if (created != null && !created.id.isNullOrBlank()) {
            synchronized(commentCacheLock) { cachedComments[created.id!!] = created }
        }
        val out = JsonObject().apply {
            addProperty("ok", true)
            if (created != null) add("comment", commentJson(created))
        }
        return gson.toJson(out)
    }

    /** Deletes a comment owned by the signed-in user using MediaServiceCore. */
    fun deleteOwnComment(commentId: String): Boolean {
        val context = requestContext()
        if (!context.signedIn) throw IOException("COMMENT_AUTH_REQUIRED")
        val target = synchronized(commentCacheLock) { cachedComments[commentId] }
            ?: throw IOException("COMMENT_NOT_CACHED")
        val reply = deleteComment(target, context, httpBridge)
            .okOrThrow("deleteComment($commentId)")
        if (reply.action.confirmed) {
            synchronized(commentCacheLock) { cachedComments.remove(commentId) }
        }
        return reply.action.confirmed
    }

    /** Likes/unlikes/dislikes/undislikes a comment using MediaServiceCore. */
    fun rateCommentById(commentId: String, vote: String): Boolean {
        val context = requestContext()
        if (!context.signedIn) throw IOException("COMMENT_AUTH_REQUIRED")
        val target = synchronized(commentCacheLock) { cachedComments[commentId] }
            ?: throw IOException("COMMENT_NOT_CACHED")
        val commentVote = when (vote.uppercase(Locale.US)) {
            "LIKE" -> CommentVote.LIKE
            "UNLIKE" -> CommentVote.UNLIKE
            "DISLIKE" -> CommentVote.DISLIKE
            "UNDISLIKE" -> CommentVote.UNDISLIKE
            else -> throw IllegalArgumentException("Unsupported vote: $vote")
        }
        val reply = rateComment(target, commentVote, context, httpBridge)
            .okOrThrow("rateComment($commentId, $vote)")
        reply.comment?.let { updated ->
            if (!updated.id.isNullOrBlank()) {
                synchronized(commentCacheLock) { cachedComments[updated.id!!] = updated }
            }
        }
        return reply.action.confirmed
    }

    /**
     * Maps the V2 core CommentPage onto the NewPipe comments JSON the Dart
     * side already parses (same field names as the GrayJay/NewPipe handlers).
     * Counts arrive as localized display strings ("1,2 mil"), so they go
     * through the same parseCount used for video metadata.
     */
    private fun commentsJson(page: CommentPage): String {
        val root = JsonObject()
        val comments = JsonArray()
        for (comment in page.comments) {
            comments.add(commentJson(comment))
        }
        root.add("comments", comments)
        root.putStr("nextPage", page.nextKey)
        root.putNum("commentCount", page.total?.let(::parseCount))
        root.putBool("isDisabled", page.turnedOff)
        return gson.toJson(root)
    }

    private fun commentJson(comment: Comment): JsonObject = JsonObject().apply {
        putStr("id", comment.id)
        putStr("text", comment.text)
        putStr("authorName", comment.author)
        putStr("authorUrl", comment.authorId?.let { "https://www.youtube.com/channel/$it" })
        putStr("authorAvatarUrl", comment.authorPhoto)
        putBool("authorVerified", comment.isVerified)
        putNum("likeCount", comment.likeCount?.let(::parseCount))
        putNum("replyCount", comment.replyCount?.let(::parseCount))
        putBool("isPinned", comment.isPinned)
        putBool("isHearted", comment.isHearted == true)
        putBool("isEdited", false)
        putStr("uploadDate", comment.published)
        putStr("repliesPage", comment.replyKey)
    }

    private fun <T> ReadResult<T>.okOrThrow(what: String): T {
        if (!ok) {
            val code = error?.code
            Log.w(TAG, "$what failed: $code")
            throw IOException("$what failed: $code")
        }
        return value!!
    }

    private fun buildResponseJson(
        videoId: String,
        load: PlaybackLoad,
        watch: WatchPage?,
        clientUa: String,
        signedIn: Boolean,
        attempts: String,
        forceLive: Boolean = false,
        clientOverride: String? = null,
    ): String {
        val answer = load.answer!!
        val details = answer.details
        val channelId = details?.channelId ?: watch?.channelId
        val root = JsonObject()
        root.putStr("client", clientOverride ?: load.client?.name)
        root.putStr("userAgent", clientUa)
        root.putBool("signedIn", signedIn)
        root.putStr("attempts", attempts)
        root.putStr("id", details?.videoId ?: videoId)
        root.putStr("title", watch?.title ?: details?.title)
        root.putStr("description", watch?.description ?: details?.description)
        root.putStr("uploaderName", watch?.author ?: details?.author)
        root.putStr("uploaderUrl", channelId?.takeIf { it.isNotBlank() }?.let { "https://www.youtube.com/channel/$it" })
        root.putStr(
            "uploaderAvatarUrl",
            resolvedChannelAvatar(channelId, watch?.author ?: details?.author, watch?.authorThumbnail),
        )
        root.putStr("thumbnailUrl", details?.thumbnail ?: "https://i.ytimg.com/vi/$videoId/hqdefault.jpg")
        root.putNum("duration", details?.durationSeconds?.toInt())
        root.putNum("viewCount", details?.viewCount?.coerceAtMost(Int.MAX_VALUE.toLong())?.toInt() ?: watch?.viewCount?.let(::parseCount))
        root.putNum("likeCount", watch?.likeCount?.let(::parseCount))
        root.putStr("uploadDate", watch?.published ?: details?.published)
        root.putStr("textualUploadDate", watch?.published ?: details?.published)
        val hlsUrl = load.playback.hlsUrl ?: answer.hlsUrl
        val dashUrl = load.playback.dashUrl ?: answer.dashUrl
        val isActuallyLive = forceLive || isLiveAnswer(load)
        root.putBool("isLive", isActuallyLive)
        root.putStr("hlsUrl", hlsUrl)
        root.putStr("dashMpdUrl", dashUrl)

        val videoStreams = JsonArray()
        val videoOnlyStreams = JsonArray()
        val audioStreams = JsonArray()
        for (format in answer.muxedFormats) {
            if (!format.url.isNullOrBlank()) videoStreams.add(videoFormatJson(format, isVideoOnly = false))
        }
        for (format in answer.adaptiveFormats) {
            if (format.url.isNullOrBlank()) continue
            val mime = format.mimeType.orEmpty()
            when {
                mime.startsWith("audio/") -> audioStreams.add(audioFormatJson(format))
                mime.startsWith("video/") -> videoOnlyStreams.add(videoFormatJson(format, isVideoOnly = true))
            }
        }
        root.add("videoStreams", videoStreams)
        root.add("videoOnlyStreams", videoOnlyStreams)
        root.add("audioStreams", audioStreams)

        val subtitles = JsonArray()
        for (caption in answer.captions) {
            val url = caption.url?.takeIf { it.isNotBlank() } ?: continue
            subtitles.add(JsonObject().apply {
                putStr("url", url)
                putStr("mimeType", "text/vtt")
                putStr("languageCode", caption.language)
                putBool("autoGenerated", caption.automatic)
            })
        }
        root.add("subtitles", subtitles)

        val related = JsonArray()
        for (item in watch?.related.orEmpty()) {
            if (item.id.length != 11 || item.kind in setOf("channel", "playlist", "post")) continue
            related.add(JsonObject().apply {
                putStr("url", "https://www.youtube.com/watch?v=${item.id}")
                putStr("name", item.title)
                putStr("thumbnailUrl", item.thumbnail)
                putStr("type", "STREAM")
                putStr("uploaderName", item.author)
                putStr(
                    "uploaderUrl",
                    item.channelId?.takeIf { it.isNotBlank() }?.let { "https://www.youtube.com/channel/$it" },
                )
                putStr(
                    "uploaderAvatarUrl",
                    resolvedChannelAvatar(item.channelId, item.author, item.authorThumbnail),
                )
                putNum("duration", parseDurationText(item.duration) ?: -1)
                putNum("viewCount", item.viewCount?.let(::parseCount) ?: -1)
                putDate("uploadDate", item.published)
                putBool("isLive", item.live)
                putBool("isShort", isShortKind(item.kind))
                putStr("contentAvailability", "AVAILABLE")
            })
        }
        root.add("relatedStreams", related)

        val chapters = JsonArray()
        for (chapter in watch?.chapters.orEmpty()) {
            chapters.add(JsonObject().apply {
                putStr("title", chapter.title)
                putNum("timeStartSeconds", (chapter.startMs / 1000).toInt())
                putStr("previewUrl", chapter.thumbnail)
            })
        }
        root.add("chapters", chapters)
        attachCollaboratorsIfMissingOwner(root, videoId)

        return gson.toJson(root)
    }

    private fun videoFormatJson(format: PlayerFormat, isVideoOnly: Boolean): JsonObject {
        val mime = format.mimeType
        val container = mime?.substringAfter('/')?.substringBefore(';')
        val resolution = format.qualityLabel
            ?: if (format.width != null && format.height != null) "${format.width}x${format.height}" else null
        return JsonObject().apply {
            putStr("url", format.url)
            putStr("resolution", resolution)
            putStr("format", container)
            putStr("mimeType", mime)
            putStr("codec", format.codecs.firstOrNull())
            putStr("quality", resolution)
            putNum("width", format.width)
            putNum("height", format.height)
            putNum("fps", format.fps)
            putBool("isVideoOnly", isVideoOnly)
            putStr("id", format.itag?.toString())
            putNum("itag", format.itag)
            putNum("contentLength", format.contentLength?.let { fitsInt(it) })
            putNum("bitrate", format.bitrate)
            putNum("approxDurationMs", format.approxDurationMs?.let { fitsInt(it) })
        }
    }

    private fun audioFormatJson(format: PlayerFormat): JsonObject {
        val mime = format.mimeType
        val container = mime?.substringAfter('/')?.substringBefore(';')
        val track = format.audioTrack
        val trackType = when {
            track?.autoDubbed == true -> "DUBBED"
            track?.isDefault == true -> "ORIGINAL"
            else -> null
        }
        return JsonObject().apply {
            putStr("url", format.url)
            putNum("averageBitrate", format.bitrate?.let { it / 1000 })
            putStr("format", container)
            putStr("mimeType", mime)
            putStr("codec", format.codecs.firstOrNull())
            putStr("quality", format.bitrate?.let { "${it / 1000}kbps" })
            putStr("id", format.itag?.toString())
            putNum("itag", format.itag)
            putNum("contentLength", format.contentLength?.let { fitsInt(it) })
            putNum("bitrate", format.bitrate)
            putNum("approxDurationMs", format.approxDurationMs?.let { fitsInt(it) })
            putNum("audioChannels", format.audioChannels)
            putNum("sampleRate", format.sampleRate)
            putStr("audioTrackId", track?.id)
            putStr("audioTrackName", track?.name)
            putStr("audioTrackType", trackType)
            putStr("audioLocale", track?.language?.takeIf { it != "unknown" })
        }
    }

    private fun fitsInt(value: Long): Int =
        if (value > Int.MAX_VALUE) Int.MAX_VALUE else value.toInt()

    /**
     * Parses abbreviated counts in en-US ("8.45K views") and pt-BR
     * ("8,45 mil visualizações", "1,2 mi") formats. Full numbers
     * ("1,234,567") have all separators stripped.
     */
    private fun parseCount(text: String): Int? {
        val match = Regex("""([0-9][0-9.,]*)""").find(text) ?: return null
        val token = match.groupValues[1]
        val suffix = text.substring(match.range.last + 1).trimStart().lowercase(Locale.US)
        val multiplier: Double = when {
            suffix.startsWith("milh") -> 1_000_000.0 // milhão/milhões
            suffix.startsWith("mil") -> 1_000.0 // mil (pt-BR thousand)
            suffix.startsWith("mi") && (suffix.length == 2 || !suffix[2].isLetter()) -> 1_000_000.0
            suffix.startsWith("k") -> 1_000.0
            suffix.startsWith("m") -> 1_000_000.0
            suffix.startsWith("b") -> 1_000_000_000.0
            else -> 1.0
        }
        val value: Double = if (multiplier > 1.0) {
            // Abbreviated: the last separator is the decimal mark
            // ("8.45K" -> 8.45, "8,45 mil" -> 8.45).
            val normalized = normalizeAbbreviated(token)
            normalized.toDoubleOrNull() ?: return null
        } else {
            token.filter { it.isDigit() }.toDoubleOrNull() ?: return null
        }
        return (value * multiplier).toInt()
    }

    private fun normalizeAbbreviated(token: String): String {
        val lastDot = token.lastIndexOf('.')
        val lastComma = token.lastIndexOf(',')
        val decimalIndex = maxOf(lastDot, lastComma)
        if (decimalIndex < 0) return token.filter { it.isDigit() }
        val intPart = token.substring(0, decimalIndex).filter { it.isDigit() }
        val fracPart = token.substring(decimalIndex + 1).filter { it.isDigit() }
        return "$intPart.$fracPart"
    }

    /** Parses "12:34" / "1:02:03" style durations into seconds. */
    private fun parseDurationText(text: String?): Int? {
        if (text.isNullOrBlank()) return null
        val parts = text.trim().split(":")
        if (parts.any { it.toIntOrNull() == null }) return null
        return parts.fold(0) { acc, part -> acc * 60 + (part.toIntOrNull() ?: 0) }
    }

    // --- Host bridges ----------------------------------------------------------

    private inner class HttpBridge : HttpClient {
        override fun execute(request: HttpRequest): HttpReply {
            val builder = Request.Builder().url(request.url)
            for ((name, value) in request.headers) builder.header(name, value)
            when (request.method) {
                "POST" -> builder.post(request.body.toRequestBody(null))
                "HEAD" -> builder.head()
            }
            bridgeClient.newCall(builder.build()).execute().use { response ->
                var bytes = response.body?.bytes() ?: ByteArray(0)
                if (response.header("Content-Encoding").equals("gzip", true)) {
                    bytes = GZIPInputStream(bytes.inputStream()).use { input ->
                        val out = ByteArrayOutputStream()
                        input.copyTo(out)
                        out.toByteArray()
                    }
                }
                val headers = response.headers.toMultimap().mapValues { it.value.joinToString(", ") }
                return HttpReply(response.code, bytes.toString(Charsets.UTF_8), headers)
            }
        }
    }

    private inner class SolverAdapter : PlayerSolver {
        override fun solve(request: PlayerChallengeRequest): PlayerChallenge =
            cipherSolver.solve(request)
    }

    private inner class TokenAdapter : PlayerTokenProvider {
        override fun token(request: PlayerTokenRequest): PlayerToken? {
            val client = request.client
            if (client != PlayerClient.WEB && client != PlayerClient.WEB_EMBED &&
                client != PlayerClient.WEB_SAFARI
            ) {
                return null
            }
            val id = identity()
            val binding: PoBinding
            val identifier: String
            when (request.purpose) {
                TokenPurpose.MEDIA -> when {
                    id.videoBoundGvs -> {
                        binding = PoBinding.VIDEO
                        identifier = request.videoId
                    }
                    // Signed-in media tokens bind to the account's DATASYNC
                    // id (LiTube mapping); the anonymous visitorData is not
                    // the identity the signed-in /player response was issued
                    // under. Falls back to VISITOR when no DATASYNC_ID cookie.
                    request.context.webSession?.signedIn == true &&
                        futoCookie("DATASYNC_ID") != null -> {
                        binding = PoBinding.DATA_SYNC
                        identifier = futoCookie("DATASYNC_ID")!!
                    }
                    else -> {
                        binding = PoBinding.VISITOR
                        identifier = request.context.visitor?.takeIf { it.isNotBlank() }
                            ?: id.visitorData
                    }
                }

                // PLAYER and SUBTITLE tokens bind to the video (LiTube mapping).
                else -> {
                    binding = PoBinding.VIDEO
                    identifier = request.videoId
                }
            }
            val minted = minter.token(request.purpose, binding, identifier)
            // Record the mint outcome on the attempt trail: a silently
            // failing minter (null token) makes every WEB attempt take a
            // bot-check, which is otherwise indistinguishable from an
            // IP-level block in the console.
            attemptTrail.get()?.add(
                "pot:${request.purpose}=${if (minted == null) "null:${minter.lastError ?: "?"}" else "ok"}",
            )
            return minted
        }
    }

    private inner class Scripts : PlayerScriptProvider {
        override fun cacheKey(videoId: String, context: RequestContext): String? =
            identity().playerUrl

        override fun script(videoId: String, context: RequestContext, fresh: Boolean): ReadResult<PlayerScript> =
            try {
                val url = identity().playerUrl
                ReadResult(PlayerScript(url, scriptText(url)))
            } catch (failure: Exception) {
                ReadResult(error = transportError(failure))
            }
    }

    @Volatile
    private var cachedScript: Pair<String, String>? = null
    private val scriptLock = Any()

    private fun scriptText(url: String): String {
        cachedScript?.let { if (it.first == url) return it.second }
        synchronized(scriptLock) {
            cachedScript?.let { if (it.first == url) return it.second }
            val resp = smartContext().get(url, mapOf("User-Agent" to listOf(DESKTOP_UA)))
            if (resp.code != 200 || resp.body.isBlank()) {
                throw IOException("PLAYER_SCRIPT_HTTP_${resp.code}")
            }
            return resp.body.also { cachedScript = url to it }
        }
    }

    // --- Anonymous identity (visitorData + player script URL) ------------------

    private data class Identity(
        val visitorData: String,
        val playerUrl: String,
        val pageConfig: JsonObject?,
        val videoBoundGvs: Boolean,
    )

    @Volatile
    private var cachedIdentity: Identity? = null
    private val identityLock = Any()

    private fun identity(): Identity {
        cachedIdentity?.let { return it }
        synchronized(identityLock) {
            cachedIdentity?.let { return it }
            val loaded = loadPersistedIdentity() ?: bootstrapIdentity()
            cachedIdentity = loaded
            return loaded
        }
    }

    private fun smartContext(): SmartTubeContext {
        val id = identity()
        return SmartTubeContext(contextClient, id.visitorData, DESKTOP_UA, id.pageConfig)
    }

    /**
     * Flattened FUTO login cookies (youtube.com + google.com) for the core's
     * [WebSession], or null when signed out. The GrayJay login WebView
     * captures the same SAPISID-family cookies the FUTO account sync signs
     * with; presenting them makes SmartTube resolve as SIGNED_IN (WEB_SAFARI
     * queue head + PoToken), which is what keeps playback working when the
     * egress IP is bot-flagged (anonymous /player answers LOGIN_REQUIRED
     * and the odd slipped-through answer still 403s at the CDN). Read with
     * a short TTL so a fresh login/logout propagates without a restart.
     * Never logged: cookie values stay out of LogCollector/logcat.
     */
    @Volatile
    private var cachedFutoCookies: String? = null

    @Volatile
    private var futoCookiesAtMs = 0L

    private fun futoCookies(): String? {
        val now = System.currentTimeMillis()
        if (now - futoCookiesAtMs < 15_000) return cachedFutoCookies
        val flat = try {
            com.fazilvk.fluxtube.grayjay.GrayJayAuthStore(appContext)
                .flattenedAuthCookies()
        } catch (e: Exception) {
            Log.w(TAG, "FUTO cookie read failed: ${e.javaClass.simpleName}")
            null
        }
        cachedFutoCookies = flat
        futoCookiesAtMs = now
        return flat
    }

    private fun futoCookie(name: String): String? {
        val flat = futoCookies() ?: return null
        return flat.split(';')
            .map { it.trim() }
            .firstOrNull { it.startsWith("$name=") }
            ?.substringAfter('=')
            ?.takeIf { it.isNotBlank() }
    }

    @Volatile
    private var cachedAccountVisitor: String? = null

    @Volatile
    private var cachedAccountVisitorDigest: String? = null

    /**
     * The logged-in account's visitorData, fetched once from a cookie-bearing
     * homepage load and cached against a digest of the cookie set (persisted
     * in smarttube_identity prefs). Signed-in /player requests must present
     * THIS visitorData: pairing account cookies with the anonymous bootstrap
     * visitorData mixes two identities and the WEB attempts get bot-checked
     * (LOGIN_REQUIRED), leaving only the anonymous VISIONOS/VR pool - whose
     * media the CDN then rejects from flagged IPs. Returns null on any
     * failure; callers fall back to the anonymous visitorData.
     */
    private fun accountVisitorData(cookies: String): String? {
        val digest = try {
            java.security.MessageDigest.getInstance("SHA-256")
                .digest(cookies.toByteArray(Charsets.UTF_8))
                .joinToString("") { "%02x".format(it.toInt() and 0xFF) }
        } catch (_: Exception) {
            return null
        }
        if (digest == cachedAccountVisitorDigest) return cachedAccountVisitor
        val sp = prefs()
        if (sp.getString("account_visitor_digest", null) == digest) {
            sp.getString("account_visitor_data", null)
                ?.takeIf { it.isNotBlank() }
                ?.let {
                    cachedAccountVisitor = it
                    cachedAccountVisitorDigest = digest
                    return it
                }
        }
        return try {
            val bootstrapContext = SmartTubeContext(contextClient, "", DESKTOP_UA)
            val page = bootstrapContext.get(
                "https://www.youtube.com/",
                mapOf(
                    "User-Agent" to listOf(DESKTOP_UA),
                    "Cookie" to listOf(cookies),
                ),
            )
            if (page.code != 200) null else {
                val config = parseYoutubePageConfig(page.body)
                val visitor = config.getAsJsonObject("INNERTUBE_CONTEXT")
                    ?.getAsJsonObject("client")
                    ?.get("visitorData")?.takeIf { it.isJsonPrimitive }?.asString?.takeIf { it.isNotBlank() }
                    ?: Regex(""""visitorData":"([^"]+)"""").find(page.body)?.groupValues?.get(1)
                        ?.takeIf { it.isNotBlank() }
                if (visitor != null) {
                    cachedAccountVisitor = visitor
                    cachedAccountVisitorDigest = digest
                    sp.edit()
                        .putString("account_visitor_data", visitor)
                        .putString("account_visitor_digest", digest)
                        .apply()
                }
                visitor
            }
        } catch (e: Exception) {
            Log.w(TAG, "account visitorData fetch failed: ${e.javaClass.simpleName}")
            null
        }
    }

    private fun requestContext(): RequestContext {
        val cookies = futoCookies()
        val webSession = cookies
            ?.let { WebSession(it) }
            ?.takeIf { it.signedIn }
        return RequestContext(
            // Signed-in requests present the ACCOUNT visitorData (cookies and
            // visitor must be the same identity; see accountVisitorData).
            // Anonymous requests keep the bootstrap visitorData.
            visitor = if (webSession != null && cookies != null) {
                accountVisitorData(cookies) ?: identity().visitorData
            } else {
                identity().visitorData
            },
            // Match the device language so localized titles/metadata agree with
            // the (pt-BR) logged home feed instead of always coming back in
            // English. The V2 core parses structured JSON, so a non-English
            // hl/gl is safe here (unlike the GrayJay plugin's text parsers).
            language = deviceLanguageCode(),
            region = deviceRegionCode(),
            // Signed-in when the FUTO login session exists: the core then sends
            // SAPISIDHASH authorization and starts from the cookie-bearing
            // WEB_SAFARI client instead of the anonymous queue whose media the
            // CDN rejects from bot-flagged IPs.
            webSession = webSession,
        )
    }

    private fun prefs() = appContext.getSharedPreferences("smarttube_identity", Context.MODE_PRIVATE)

    private fun loadPersistedIdentity(): Identity? {
        val prefs = prefs()
        val visitor = prefs.getString("visitor_data", null)?.takeIf { it.isNotBlank() }
        // Older installs persisted PLAYER_JS_URL verbatim; when YouTube began
        // serving it as a path-relative reference that left a scheme-less
        // URL here, which OkHttp rejects on every script fetch. An
        // unnormalizable legacy value is discarded so the next bootstrap
        // persists a usable absolute URL.
        val playerUrl = normalizePlayerUrl(prefs.getString("player_url", null))
        if (visitor == null || playerUrl == null) return null
        return Identity(
            visitorData = visitor,
            playerUrl = playerUrl,
            pageConfig = null,
            videoBoundGvs = prefs.getBoolean("video_bound_gvs", false),
        )
    }

    private fun bootstrapIdentity(): Identity {
        val bootstrapContext = SmartTubeContext(contextClient, "", DESKTOP_UA)
        val page = bootstrapContext.get(
            "https://www.youtube.com/",
            mapOf("User-Agent" to listOf(DESKTOP_UA)),
        )
        if (page.code != 200) throw IOException("SMARTTUBE_BOOTSTRAP_HTTP_${page.code}")
        val config = parseYoutubePageConfig(page.body)
        val visitor = config.getAsJsonObject("INNERTUBE_CONTEXT")
            ?.getAsJsonObject("client")
            ?.get("visitorData")?.takeIf { it.isJsonPrimitive }?.asString?.takeIf { it.isNotBlank() }
            ?: Regex(""""visitorData":"([^"]+)"""").find(page.body)?.groupValues?.get(1)
            ?.takeIf { it.isNotBlank() }
            ?: throw IOException("SMARTTUBE_BOOTSTRAP_NO_VISITOR")
        // YouTube serves PLAYER_JS_URL as a path-relative reference
        // ("/s/player/...") now; every shape is normalized to an absolute
        // https URL before persisting. A scheme-less value used to reach
        // OkHttp's Request.Builder.url() directly, which threw
        // IllegalArgumentException before any network I/O - killing every
        // script-bearing client (WEB_SAFARI, TV_TIZEN, WEB, WEB_EMBED, TV)
        // instantly with transport_failed while the script-less
        // VISIONOS/ANDROID_VR pool kept answering.
        val playerUrl = normalizePlayerUrl(
            config.get("PLAYER_JS_URL")?.takeIf { it.isJsonPrimitive }?.asString
                ?.takeIf { it.isNotBlank() },
        )
            ?: normalizePlayerUrl(
                Regex("""(https://www\.youtube\.com/s/player/[^"]+?\.js)""")
                    .find(page.body)?.groupValues?.get(1),
            )
            ?: normalizePlayerUrl(
                Regex("""(/s/player/[^"/]+/[^"/]+?\.js)""").find(page.body)?.groupValues?.get(1),
            )
            ?: throw IOException("SMARTTUBE_BOOTSTRAP_NO_PLAYER")
        val videoBound = computeVideoBoundGvs(config) ||
            Regex(
                """html5_generate_content_po_token(?:=|%3D|\\u003d)true""",
                RegexOption.IGNORE_CASE,
            ).containsMatchIn(page.body)
        prefs().edit()
            .putString("visitor_data", visitor)
            .putString("player_url", playerUrl)
            .putBoolean("video_bound_gvs", videoBound)
            .apply()
        Log.d(TAG, "bootstrapped identity (videoBoundGvs=$videoBound)")
        return Identity(visitor, playerUrl, config, videoBound)
    }

    private fun computeVideoBoundGvs(config: JsonObject): Boolean {
        val configs = config.getAsJsonObject("WEB_PLAYER_CONTEXT_CONFIGS") ?: return false
        return configs.entrySet().any { (_, value) ->
            value.isJsonObject &&
                value.asJsonObject.get("serializedExperimentFlags")
                    ?.takeIf { it.isJsonPrimitive }?.asString
                    ?.contains("html5_generate_content_po_token=true") == true
        }
    }

    private fun deviceRegionCode(): String {
        val code = Locale.getDefault().country.orEmpty().uppercase(Locale.US)
        return if (code.length == 2) code else "BR"
    }

    private fun deviceLanguageCode(): String {
        val lang = Locale.getDefault().language.orEmpty().lowercase(Locale.US)
        return if (lang.length in 2..3) lang else "pt"
    }

    /**
     * YouTube's googlevideo.com CDN enforces User-Agent alignment with the
     * client that issued the /player response. Mirrors MediaServiceCore's
     * PlayerRequest.kt specs without requiring a newer library symbol.
     */
    private fun userAgentForClient(client: PlayerClient?): String = when (client?.name) {
        "VISIONOS" ->
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 " +
                "(KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        "WEB" ->
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
        "WEB_EMBED", "WEB_SAFARI" ->
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 " +
                "(KHTML, like Gecko) Version/15.5 Safari/605.1.15,gzip(gfe)"
        "TV" ->
            "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold " +
                "(unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)"
        "TV_TIZEN" ->
            "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 " +
                "(KHTML, like Gecko) Version/2.4.0 TV Safari/538.1"
        "ANDROID_VR" ->
            "com.google.android.apps.youtube.vr.oculus/1.65.10 " +
                "(Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
        else -> DESKTOP_UA
    }

    private companion object {
        const val TAG = "SmartTubeEngine"
        const val SMARTTUBE_TOKEN_PREFIX = "st:"
        /** UA of the ANDROID reel_item_watch identity that mints muxed floor formats. */
        const val REEL_AGENT =
            "com.google.android.youtube/21.03.36 (Linux; U; Android 16; US) gzip"
        const val DESKTOP_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
    }
}

/**
 * Normalizes every PLAYER_JS_URL shape YouTube has served - absolute
 * ("https://www.youtube.com/s/player/..."), protocol-relative
 * ("//www.youtube.com/s/player/...") and path-relative
 * ("/s/player/...") - to an absolute https URL on a youtube.com host.
 * A scheme-less value used to reach OkHttp's Request.Builder.url()
 * directly and threw IllegalArgumentException before any network I/O,
 * surfacing as instant transport_failed failures on every script-bearing
 * playback client. Returns null when [raw] is absent or not a youtube.com
 * player URL.
 */
internal fun normalizePlayerUrl(raw: String?): String? {
    val candidate = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
    val absolute = when {
        candidate.startsWith("https://") -> candidate
        candidate.startsWith("//") -> "https:$candidate"
        candidate.startsWith("/") -> "https://www.youtube.com$candidate"
        else -> return null
    }
    val host = absolute.removePrefix("https://").substringBefore('/')
    return if (host == "www.youtube.com" || host == "youtube.com") absolute else null
}

private fun normalizeImageUrl(raw: String?): String? {
    val candidate = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
    return when {
        candidate.startsWith("//") -> "https:$candidate"
        candidate.startsWith("http://") -> "https://${candidate.removePrefix("http://")}"
        else -> candidate
    }
}

private fun JsonObject.putStr(name: String, value: String?) {
    if (value != null) addProperty(name, value)
}

/**
 * Date-slot writer that refuses a stats line. Some responses merge views and
 * age on one line ("6,6 mi de visualizações · há 4 dias"); if such a line ends
 * up in the date slot the card shows the view count twice and buries the
 * relative date. Rendering nothing beats rendering a duplicated view count.
 */
private fun JsonObject.putDate(name: String, value: String?) {
    if (value != null && !looksLikeViewCount(value)) addProperty(name, value)
}

private fun looksLikeViewCount(text: String): Boolean {
    val lower = text.lowercase(Locale.US)
    return lower.contains("view") || lower.contains("visualiza") ||
        lower.contains("watching") || lower.contains("assistindo")
}

private fun JsonObject.putNum(name: String, value: Number?) {
    if (value != null) addProperty(name, value)
}

private fun JsonObject.putBool(name: String, value: Boolean?) {
    if (value != null) addProperty(name, value)
}
