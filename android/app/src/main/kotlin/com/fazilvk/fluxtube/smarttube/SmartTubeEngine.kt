package com.fazilvk.fluxtube.smarttube

import android.content.Context
import android.util.Log
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonObject
import com.liskovsoft.youtubeapi.videoinfo.V2.HttpClient
import com.liskovsoft.youtubeapi.videoinfo.V2.HttpReply
import com.liskovsoft.youtubeapi.videoinfo.V2.HttpRequest
import com.liskovsoft.youtubeapi.videoinfo.V2.PlaybackLoad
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
import com.liskovsoft.youtubeapi.videoinfo.V2.loadWatch
import com.liskovsoft.youtubeapi.videoinfo.V2.transportError
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.Locale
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
class SmartTubeEngine(private val appContext: Context) {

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
    private val httpBridge = HttpBridge()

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
                        "status=${attempt.status} err=${attempt.error?.code}",
                )
            },
        )
    }

    fun close() {
        cipherSolver.releaseRuntime()
        minter.invalidate()
    }

    // --- Stream resolution ---------------------------------------------------

    fun getStreamInfo(videoId: String, fast: Boolean): String {
        val started = System.currentTimeMillis()
        val context = requestContext()
        val loadResult = session.load(videoId, context)
        if (!loadResult.ok) {
            throw IOException("SmartTube load failed: ${loadResult.error?.code}")
        }
        val load = loadResult.value!!
        val answer = load.answer ?: throw IOException("SmartTube load returned no answer")

        var watch: WatchPage? = null
        if (!fast) {
            val watched = loadWatch(videoId, context, http = httpBridge)
            if (watched.ok) {
                watch = watched.value
            } else {
                Log.w(TAG, "loadWatch failed (${watched.error?.code}); metadata-only response")
            }
        }

        val json = buildResponseJson(videoId, load, watch)
        Log.d(
            TAG,
            "getStreamInfo($videoId, fast=$fast) completed in " +
                "${System.currentTimeMillis() - started}ms client=${load.client}",
        )
        return json
    }

    private fun buildResponseJson(videoId: String, load: PlaybackLoad, watch: WatchPage?): String {
        val answer = load.answer!!
        val details = answer.details
        val channelId = details?.channelId ?: watch?.channelId
        val root = JsonObject()
        root.putStr("id", details?.videoId ?: videoId)
        root.putStr("title", watch?.title ?: details?.title)
        root.putStr("description", watch?.description ?: details?.description)
        root.putStr("uploaderName", watch?.author ?: details?.author)
        root.putStr("uploaderUrl", channelId?.let { "https://www.youtube.com/channel/$it" })
        root.putStr("uploaderAvatarUrl", watch?.authorThumbnail)
        root.putStr("thumbnailUrl", details?.thumbnail ?: "https://i.ytimg.com/vi/$videoId/hqdefault.jpg")
        root.putNum("duration", details?.durationSeconds?.toInt())
        root.putNum("viewCount", details?.viewCount?.toInt() ?: watch?.viewCount?.let(::parseCount))
        root.putNum("likeCount", watch?.likeCount?.let(::parseCount))
        root.putStr("uploadDate", watch?.published ?: details?.published)
        root.putStr("textualUploadDate", watch?.published ?: details?.published)
        root.putBool("isLive", details?.live == true || details?.liveContent == true)
        root.putStr("hlsUrl", load.playback.hlsUrl ?: answer.hlsUrl)
        root.putStr("dashMpdUrl", load.playback.dashUrl ?: answer.dashUrl)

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
                    item.channelId?.let { "https://www.youtube.com/channel/$it" },
                )
                putStr("uploaderAvatarUrl", item.authorThumbnail)
                putNum("duration", parseDurationText(item.duration) ?: -1)
                putNum("viewCount", item.viewCount?.let(::parseCount) ?: -1)
                putStr("uploadDate", item.published)
                putBool("isLive", item.live)
                putBool("isShort", item.kind == "shorts")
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

    /** Parses "1,234,567 views" / "1.2M views" style counts (context is en-US). */
    private fun parseCount(text: String): Int? {
        val match = Regex("""([0-9][0-9.,]*)""").find(text) ?: return null
        val numberText = match.groupValues[1].replace(",", "")
        val multiplier = when (text.getOrNull(match.range.last + 1)) {
            'K', 'k' -> 1_000.0
            'M', 'm' -> 1_000_000.0
            'B', 'b' -> 1_000_000_000.0
            else -> 1.0
        }
        val value = numberText.toDoubleOrNull() ?: return null
        return (value * multiplier).toInt()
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
                TokenPurpose.MEDIA -> if (id.videoBoundGvs) {
                    binding = PoBinding.VIDEO
                    identifier = request.videoId
                } else {
                    binding = PoBinding.VISITOR
                    identifier = id.visitorData
                }

                // PLAYER and SUBTITLE tokens bind to the video (LiTube mapping).
                else -> {
                    binding = PoBinding.VIDEO
                    identifier = request.videoId
                }
            }
            return minter.token(request.purpose, binding, identifier)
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

    private fun requestContext(): RequestContext = RequestContext(
        visitor = identity().visitorData,
        language = "en",
        region = deviceRegionCode(),
    )

    private fun prefs() = appContext.getSharedPreferences("smarttube_identity", Context.MODE_PRIVATE)

    private fun loadPersistedIdentity(): Identity? {
        val prefs = prefs()
        val visitor = prefs.getString("visitor_data", null)?.takeIf { it.isNotBlank() }
        val playerUrl = prefs.getString("player_url", null)?.takeIf { it.isNotBlank() }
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
        val playerUrl = config.get("PLAYER_JS_URL")?.takeIf { it.isJsonPrimitive }?.asString
            ?.takeIf { it.isNotBlank() }
            ?: Regex(""""(https://www\.youtube\.com/s/player/[^"]+?\.js)"""").find(page.body)?.groupValues?.get(1)
            ?: Regex("""(/s/player/[^"/]+/[^"/]+?\.js)""").find(page.body)?.groupValues?.get(1)
                ?.let { "https://www.youtube.com$it" }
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

    private companion object {
        const val TAG = "SmartTubeEngine"
        const val DESKTOP_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
    }
}

private fun JsonObject.putStr(name: String, value: String?) {
    if (value != null) addProperty(name, value)
}

private fun JsonObject.putNum(name: String, value: Number?) {
    if (value != null) addProperty(name, value)
}

private fun JsonObject.putBool(name: String, value: Boolean?) {
    if (value != null) addProperty(name, value)
}
