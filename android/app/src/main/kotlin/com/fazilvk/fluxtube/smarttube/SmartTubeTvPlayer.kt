package com.fazilvk.fluxtube.smarttube

import android.content.Context
import android.util.Log
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerChallengeRequest
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerScript
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.SecureRandom
import java.util.Locale
import java.util.concurrent.TimeUnit

/**
 * Direct YouTube TV playback resolver mirroring yuliskov/SmartTube:
 * - Authenticates `/youtubei/v1/player` with OAuth2 `Authorization: Bearer`
 *   from [SmartTubeTvAuth] (NOT web cookies / SAPISIDHASH).
 * - Walks TV clients: `TV` -> `TV_SAMSUNG` -> `TV_DOWNGRADED`.
 * - Mints the living-room TV session PoToken using `tv_config`'s
 *   `challengeRequestKey` + `/tv`'s `LIVING_ROOM_PO_TOKEN_ID` (reusing
 *   [HiddenWebRuntime] + `assets/smarttube/bgutils.js`).
 * - Deciphers `signatureCipher`/`cipher` + `n` using the existing
 *   [SmartTubeCipherSolver] (EJS).
 * - Probes media with `Origin`/`Referer`/`Accept-Encoding: identity`,
 *   `&range=` for adaptive streams, and `GET -> POST [0x78, 0x00]` on 403.
 */
class SmartTubeTvPlayer(
    private val appContext: Context,
    private val tvAuth: SmartTubeTvAuth,
    private val cipherSolver: SmartTubeCipherSolver,
    private val http: OkHttpClient,
    private val probeClient: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(5, TimeUnit.SECONDS)
        .readTimeout(5, TimeUnit.SECONDS)
        .followRedirects(true)
        .followSslRedirects(true)
        .build(),
) {
    private val gson = Gson()
    private val jsonMedia = "application/json; charset=utf-8".toMediaType()
    private val random = SecureRandom()
    private val stateLock = Any()

    @Volatile
    private var cachedTvInfo: TvAppInfo? = null

    @Volatile
    private var cachedTvInfoAtMs = 0L

    @Volatile
    private var cachedScript: Pair<String, String>? = null

    @Volatile
    private var cachedTvPot: CachedTvPoToken? = null

    private data class TvAppInfo(
        val playerUrl: String?,
        val visitorData: String?,
        val livingRoomPoTokenId: String?,
        val challengeRequestKey: String?,
    )

    private data class CachedTvPoToken(
        val value: String,
        val livingRoomId: String,
        val visitorData: String,
        val expiresAtMs: Long,
        val refreshAtMs: Long,
    )

    data class TvClientSpec(
        val name: String,
        val clientName: String,
        val clientVersion: String,
        val clientId: String,
        val userAgent: String,
        val useTvPot: Boolean,
        val samsungDevice: Boolean = false,
        val downgradedTs: Boolean = false,
    )

    data class ResolveOutcome(
        val clientName: String,
        val userAgent: String,
        val responseJson: String,
        val trail: String,
    )

    fun resolve(
        videoId: String,
        language: String,
        region: String,
        onTrail: (String) -> Unit = {},
    ): ResolveOutcome? {
        val trail = mutableListOf<String>()
        var accessToken = tvAuth.getAccessToken(forceRefresh = false) ?: run {
            Log.w(TAG, "TV auth has no access token; skipping TV resolver")
            onTrail("tv:no_token")
            return null
        }

        val tvInfo = runCatching { fetchTvAppInfo(forceRefresh = false) }.getOrElse { e ->
            trail.add("TV_INFO_ERR:${e.javaClass.simpleName}")
            Log.w(TAG, "fetchTvAppInfo failed: ${e.message}")
            TvAppInfo(null, null, null, null)
        }

        val tvPot = if (!tvInfo.livingRoomPoTokenId.isNullOrBlank() &&
            !tvInfo.challengeRequestKey.isNullOrBlank() &&
            !tvInfo.visitorData.isNullOrBlank()
        ) {
            runCatching { getOrMintTvPoToken(tvInfo) }.onFailure { e ->
                trail.add("tvpot:err[${e.message ?: e.javaClass.simpleName}]")
                Log.w(TAG, "TV PoToken mint failed: ${e.message}")
            }.getOrNull()?.also {
                trail.add("tvpot:ok(len=${it.value.length})")
            }
        } else {
            trail.add("tvpot:skip")
            null
        }

        val scriptPair = tvInfo.playerUrl?.let { url ->
            runCatching { url to fetchScript(url) }.onFailure { e ->
                trail.add("tvjs:err[${e.javaClass.simpleName}]")
                Log.w(TAG, "TV script fetch failed: ${e.message}")
            }.getOrNull()
        }
        val scriptSource = scriptPair?.second
        val fullTimestamp = scriptSource?.let(::extractSignatureTimestamp)
        val shortTimestamp = fullTimestamp?.let { ts ->
            if (ts > 999_999) ts / 1000 else ts
        }

        val utcOffsetMinutes = java.util.TimeZone.getDefault().getOffset(System.currentTimeMillis()) / 60_000
        var refreshedOnce = false

        for (spec in TV_CLIENTS) {
            val usePot = spec.useTvPot && tvPot != null
            val sts = if (spec.downgradedTs) (shortTimestamp ?: fullTimestamp) else (fullTimestamp ?: shortTimestamp)
            val body = buildPlayerBody(
                spec = spec,
                videoId = videoId,
                language = language,
                region = region,
                utcOffsetMinutes = utcOffsetMinutes,
                visitorData = tvPot?.visitorData ?: tvInfo.visitorData,
                signatureTimestamp = sts,
                livingRoomPoTokenId = if (usePot) tvPot?.livingRoomId else null,
                poToken = if (usePot) tvPot?.value else null,
            )

            var (code, rawBody) = postPlayer(spec, accessToken, body, tvPot?.visitorData ?: tvInfo.visitorData)
            if (code == 401 && !refreshedOnce) {
                refreshedOnce = true
                val renewed = tvAuth.getAccessToken(forceRefresh = true)
                if (!renewed.isNullOrBlank()) {
                    accessToken = renewed
                    val retried = postPlayer(spec, accessToken, body, tvPot?.visitorData ?: tvInfo.visitorData)
                    code = retried.first
                    rawBody = retried.second
                }
            }
            if (code != 200 || rawBody.isBlank()) {
                trail.add("${spec.name}:HTTP_$code")
                continue
            }
            val root = runCatching { JsonParser.parseString(rawBody).asJsonObject }.getOrNull()
            if (root == null) {
                trail.add("${spec.name}:PARSE_ERR")
                continue
            }
            val playability = root.getAsJsonObject("playabilityStatus")
            val status = playability?.str("status") ?: "UNKNOWN"
            if (status != "OK") {
                trail.add("${spec.name}:$status")
                continue
            }

            val streaming = root.getAsJsonObject("streamingData")
            val rawMuxed = parseFormats(streaming?.getAsJsonArray("formats"))
            val rawAdaptive = parseFormats(streaming?.getAsJsonArray("adaptiveFormats"))
            val hlsUrl = streaming?.str("hlsManifestUrl")?.takeIf { it.isNotBlank() }
            val dashUrl = streaming?.str("dashManifestUrl")?.takeIf { it.isNotBlank() }
            val sabrUrl = streaming?.str("serverAbrStreamingUrl")?.takeIf { it.isNotBlank() }

            val needsSolve = (rawMuxed + rawAdaptive).any { it.cipher != null || hasThrottleParam(it.url) }
            val solvedFormats = if (needsSolve && scriptPair != null) {
                runCatching {
                    decipherAll(rawMuxed, rawAdaptive, scriptPair.first, scriptPair.second)
                }.onFailure { e ->
                    trail.add("${spec.name}:solver_err[${e.javaClass.simpleName}]")
                    Log.w(TAG, "${spec.name} cipher solve failed: ${e.message}")
                }.getOrElse {
                    rawMuxed to rawAdaptive
                }
            } else {
                rawMuxed to rawAdaptive
            }

            val potValue = if (usePot) tvPot?.value else null
            val muxed = solvedFormats.first.mapNotNull { fmt ->
                val url = fmt.url?.takeIf { it.isNotBlank() } ?: return@mapNotNull null
                fmt.copy(url = potValue?.let { appendQueryParam(url, "pot", it) } ?: url)
            }
            val adaptive = solvedFormats.second.mapNotNull { fmt ->
                val url = fmt.url?.takeIf { it.isNotBlank() } ?: return@mapNotNull null
                fmt.copy(url = potValue?.let { appendQueryParam(url, "pot", it) } ?: url)
            }

            val videoOnly = adaptive.filter { it.mimeType.orEmpty().startsWith("video/") }
            val audioOnly = adaptive.filter { it.mimeType.orEmpty().startsWith("audio/") }
            // YouTube HLS manifests use path-segment params (`/key/value/...`),
            // not query strings — appending `?pot=` breaks live playlist reloads.
            val finalHls = hlsUrl
            val hasPlayable = muxed.isNotEmpty() || videoOnly.isNotEmpty() ||
                !finalHls.isNullOrBlank() || !dashUrl.isNullOrBlank()

            if (!hasPlayable) {
                trail.add(
                    "empty(${spec.name}:m=${muxed.size}/${rawMuxed.size}," +
                        "v=${videoOnly.size}/${rawAdaptive.size},a=${audioOnly.size}," +
                        "hls=${!finalHls.isNullOrBlank()},dash=${!dashUrl.isNullOrBlank()}," +
                        "sabr=${!sabrUrl.isNullOrBlank()})",
                )
                continue
            }

            // Probe representative media URLs using liTube's exact headers + POST [0x78, 0x00] fallback.
            val detailsObj = root.getAsJsonObject("videoDetails")
            val microLiveNow = root.getAsJsonObject("microformat")
                ?.getAsJsonObject("playerMicroformatRenderer")
                ?.getAsJsonObject("liveBroadcastDetails")
                ?.bool("isLiveNow") == true
            val hasLiveManifest = !finalHls.isNullOrBlank() || !dashUrl.isNullOrBlank()
            val hasLiveUrl = hasLiveMediaUrl(muxed) || hasLiveMediaUrl(adaptive)
            val durationSec = detailsObj?.str("lengthSeconds")?.toIntOrNull() ?: -1
            val isLiveFlag = detailsObj?.bool("isLive") == true || microLiveNow
            val isLiveContentFlag = detailsObj?.bool("isLiveContent") == true
            val isLiveAnswer = isLiveFlag ||
                hasLiveUrl ||
                (isLiveContentFlag && (hasLiveManifest || durationSec <= 0))
            val liveDiag = if (isLiveAnswer || isLiveContentFlag || hasLiveManifest) {
                "[l=${if (isLiveFlag) 1 else 0},lc=${if (isLiveContentFlag) 1 else 0}," +
                    "hls=${if (!finalHls.isNullOrBlank()) 1 else 0},dash=${if (!dashUrl.isNullOrBlank()) 1 else 0}," +
                    "lu=${if (hasLiveUrl) 1 else 0},d=$durationSec]"
            } else {
                ""
            }

            // Never return live byte-range formats without an HLS/DASH manifest:
            // ExoPlayer would otherwise fall back to VoD MergingMediaSource with
            // isLive=false and freeze on the first chunk.
            if (isLiveAnswer && !hasLiveManifest) {
                trail.add("${spec.name}:live_no_manifest$liveDiag")
                Log.w(TAG, "TV client ${spec.name} returned live without HLS/DASH manifest $liveDiag; trying next client")
                continue
            }

            val videoProbe = if (isLiveAnswer) {
                finalHls ?: dashUrl
            } else {
                videoOnly.firstOrNull()?.url ?: muxed.firstOrNull()?.url ?: finalHls ?: dashUrl
            }
            val videoAdaptive = !isLiveAnswer && videoOnly.firstOrNull() != null
            val probeCode = videoProbe?.let { probeMediaCode(it, spec.userAgent, isAdaptive = videoAdaptive) }
            if (probeCode != null && probeCode !in 200..299 && probeCode != -1) {
                trail.add("${spec.name}:probe#$probeCode$liveDiag")
                Log.w(TAG, "TV client ${spec.name} media probe failed with HTTP $probeCode")
                continue
            }
            val audioProbe = if (videoAdaptive) audioOnly.firstOrNull()?.url else null
            if (audioProbe != null) {
                val audioCode = probeMediaCode(audioProbe, spec.userAgent, isAdaptive = true)
                if (audioCode !in 200..299 && audioCode != -1) {
                    trail.add("${spec.name}:aprobe#$audioCode$liveDiag")
                    Log.w(TAG, "TV client ${spec.name} audio probe failed with HTTP $audioCode")
                    continue
                }
            }

            trail.add("${spec.name}:OK${if (probeCode != null) "#$probeCode" else ""}$liveDiag")
            val json = buildJson(
                videoId = videoId,
                root = root,
                spec = spec,
                muxed = muxed,
                videoOnly = videoOnly,
                audioOnly = audioOnly,
                hlsUrl = finalHls,
                dashUrl = dashUrl,
                attempts = trail.joinToString(","),
                isLiveOverride = isLiveAnswer,
            )
            return ResolveOutcome(
                clientName = spec.name,
                userAgent = spec.userAgent,
                responseJson = json,
                trail = trail.joinToString(","),
            )
        }

        val fullTrail = trail.joinToString(",")
        onTrail(fullTrail)
        Log.w(TAG, "All TV clients failed for $videoId: $fullTrail")
        return null
    }

    private fun fetchTvAppInfo(forceRefresh: Boolean): TvAppInfo {
        val now = System.currentTimeMillis()
        cachedTvInfo?.takeIf { !forceRefresh && now - cachedTvInfoAtMs < TV_INFO_TTL_MS }?.let {
            return it
        }
        return synchronized(stateLock) {
            val nowLocked = System.currentTimeMillis()
            cachedTvInfo?.takeIf { !forceRefresh && nowLocked - cachedTvInfoAtMs < TV_INFO_TTL_MS }?.let {
                return@synchronized it
            }
            val tvHtml = http.newCall(
                Request.Builder()
                    .url("https://www.youtube.com/tv")
                    .header("User-Agent", SmartTubeTvAuth.TV_UA)
                    .get()
                    .build(),
            ).execute().use { resp ->
                if (!resp.isSuccessful) throw IOException("TV_PAGE_HTTP_${resp.code}")
                resp.body?.string().orEmpty()
            }
            val playerRaw = PLAYER_URL_REGEX.find(tvHtml)?.groupValues?.get(1)
                ?.replace("\\/", "/")
                ?.replace("\\u0026", "&")
            val playerUrl = normalizePlayerUrl(playerRaw)
            val visitorData = VISITOR_DATA_REGEX.find(tvHtml)?.groupValues?.get(1)
            val livingRoomId = LIVING_ROOM_ID_REGEX.find(tvHtml)?.groupValues?.get(1)
                ?.replace("\\u003d", "=")

            var requestKey: String? = null
            runCatching {
                http.newCall(
                    Request.Builder()
                        .url("https://www.youtube.com/tv_config?action_get_config=true&client=lb4&theme=cl")
                        .header("User-Agent", SmartTubeTvAuth.TV_UA)
                        .get()
                        .build(),
                ).execute().use { resp ->
                    if (resp.isSuccessful) {
                        val body = resp.body?.string().orEmpty()
                        requestKey = CHALLENGE_REQUEST_KEY_REGEX.find(body)?.groupValues?.get(1)
                    }
                }
            }
            TvAppInfo(playerUrl, visitorData, livingRoomId, requestKey).also {
                cachedTvInfo = it
                cachedTvInfoAtMs = nowLocked
            }
        }
    }

    private fun fetchScript(url: String): String {
        cachedScript?.let { if (it.first == url) return it.second }
        synchronized(stateLock) {
            cachedScript?.let { if (it.first == url) return it.second }
            val body = http.newCall(
                Request.Builder()
                    .url(url)
                    .header("User-Agent", SmartTubeTvAuth.TV_UA)
                    .get()
                    .build(),
            ).execute().use { resp ->
                if (!resp.isSuccessful) throw IOException("TV_PLAYER_JS_HTTP_${resp.code}")
                resp.body?.string().orEmpty()
            }
            if (body.isBlank()) throw IOException("TV_PLAYER_JS_EMPTY")
            cachedScript = url to body
            return body
        }
    }

    private fun getOrMintTvPoToken(info: TvAppInfo): CachedTvPoToken {
        val livingRoomId = info.livingRoomPoTokenId ?: throw IOException("NO_LIVING_ROOM_ID")
        val requestKey = info.challengeRequestKey ?: throw IOException("NO_TV_REQUEST_KEY")
        val visitorData = info.visitorData ?: throw IOException("NO_TV_VISITOR")
        val now = System.currentTimeMillis()
        cachedTvPot?.takeIf {
            it.livingRoomId == livingRoomId && it.visitorData == visitorData && now < it.refreshAtMs
        }?.let { return it }

        val ctx = SmartTubeContext(http, visitorData, SmartTubeTvAuth.TV_UA).withTimeLimit(25_000)
        fun remaining(): Long = ctx.remainingMillis().also {
            if (it <= 0) throw IOException("TV_POT_TIMEOUT")
        }

        // SmartTube retries up to 3x if BotGuard produces an untrusted token (>120 chars).
        var lastToken: CachedTvPoToken? = null
        repeat(3) {
            val runtime = HiddenWebRuntime(appContext, SmartTubeTvAuth.TV_UA)
            try {
                val bundle = appContext.assets.open("smarttube/bgutils.js")
                    .bufferedReader().use { it.readText() }
                runtime.evaluate(bundle + "\n'loaded'", remaining(), ctx)

                val attBody = gson.toJson(
                    JsonObject().apply {
                        add(
                            "context",
                            JsonObject().apply {
                                add(
                                    "client",
                                    JsonObject().apply {
                                        addProperty("clientName", "TVHTML5")
                                        addProperty("clientVersion", TV_CLIENT_VERSION)
                                    },
                                )
                            },
                        )
                        addProperty("engagementType", "ENGAGEMENT_TYPE_UNBOUND")
                    },
                )
                val attResp = ctx.post(
                    "https://www.youtube.com/youtubei/v1/att/get?prettyPrint=false",
                    mapOf(
                        "User-Agent" to listOf(SmartTubeTvAuth.TV_UA),
                        "Content-Type" to listOf("application/json"),
                    ),
                    attBody.toByteArray(Charsets.UTF_8),
                )
                if (attResp.code != 200) throw IOException("TV_ATT_HTTP_${attResp.code}")
                val challenge = JsonParser.parseString(attResp.body).asJsonObject
                    .getAsJsonObject("bgChallenge")
                    ?: throw IOException("TV_ATT_NO_CHALLENGE")

                val interpRaw = challenge.getAsJsonObject("interpreterUrl")
                    ?.get("privateDoNotAccessOrElseTrustedResourceUrlWrappedValue")?.asString
                    ?: throw IOException("TV_ATT_NO_INTERPRETER")
                val interpUrl = if (interpRaw.startsWith("//")) "https:$interpRaw" else interpRaw
                val uri = URI(interpUrl)
                if (uri.scheme != "https" ||
                    uri.host !in setOf("www.youtube.com", "www.google.com", "www.gstatic.com")
                ) {
                    throw IOException("TV_INTERPRETER_ORIGIN")
                }
                val program = ctx.get(interpUrl, mapOf("User-Agent" to listOf(SmartTubeTvAuth.TV_UA)))
                if (program.code != 200) throw IOException("TV_INTERPRETER_HTTP_${program.code}")

                runtime.evaluate("globalThis.yt={config_:{}};\n${program.body}\n'loaded'", remaining(), ctx)
                val snapshot = runtime.evaluate("WebPo.snapshot(${gson.toJson(challenge)})", remaining(), ctx)

                val genBody = gson.toJson(listOf(requestKey, snapshot))
                val genResp = ctx.post(
                    "https://www.youtube.com/api/jnn/v1/GenerateIT",
                    mapOf(
                        "User-Agent" to listOf(SmartTubeTvAuth.TV_UA),
                        "Content-Type" to listOf("application/json+protobuf"),
                        "x-goog-api-key" to listOf("AIzaSyDy" + "T5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw"),
                        "x-user-agent" to listOf("grpc-web-javascript/0.1"),
                    ),
                    genBody.toByteArray(Charsets.UTF_8),
                )
                if (genResp.code != 200) throw IOException("TV_GENERATEIT_HTTP_${genResp.code}")
                val arr = JsonParser.parseString(genResp.body).asJsonArray
                val integrityToken = arr.get(0).asString
                val ttlSecs = arr.get(1).asLong.coerceAtLeast(120L)
                val thresholdSecs = if (arr.size() > 2 && !arr.get(2).isJsonNull) arr.get(2).asLong else 0L
                val initObj = JsonObject().apply {
                    addProperty("integrityToken", integrityToken)
                    addProperty("estimatedTtlSecs", ttlSecs)
                    addProperty("mintRefreshThreshold", thresholdSecs)
                }
                runtime.evaluate("WebPo.initialize(${gson.toJson(initObj)})", remaining(), ctx)
                val minted = runtime.evaluate("WebPo.mint(${gson.toJson(livingRoomId)})", remaining(), ctx)
                if (minted.isBlank()) throw IOException("TV_POT_EMPTY")
                val issuedAt = System.currentTimeMillis()
                val expiresAt = issuedAt + ttlSecs * 1000L
                val refreshAt = expiresAt - maxOf(60_000L, thresholdSecs * 1000L)
                val result = CachedTvPoToken(minted, livingRoomId, visitorData, expiresAt, refreshAt)
                lastToken = result
                if (minted.length <= 120) {
                    cachedTvPot = result
                    return result
                }
            } finally {
                runtime.close()
            }
        }
        return lastToken ?: throw IOException("TV_POT_FAILED")
    }

    private fun buildPlayerBody(
        spec: TvClientSpec,
        videoId: String,
        language: String,
        region: String,
        utcOffsetMinutes: Int,
        visitorData: String?,
        signatureTimestamp: Int?,
        livingRoomPoTokenId: String?,
        poToken: String?,
    ): String {
        val client = JsonObject().apply {
            addProperty("clientName", spec.clientName)
            addProperty("clientVersion", spec.clientVersion)
            addProperty("clientScreen", "WATCH")
            addProperty("userAgent", spec.userAgent)
            addProperty("hl", language)
            addProperty("gl", region)
            addProperty("acceptLanguage", language)
            addProperty("acceptRegion", region)
            addProperty("utcOffsetMinutes", utcOffsetMinutes)
            if (!visitorData.isNullOrBlank()) addProperty("visitorData", visitorData)
            if (spec.samsungDevice) {
                addProperty("deviceMake", "Samsung")
                addProperty("deviceModel", "UKS9800")
                addProperty("osName", "Tizen")
                addProperty("osVersion", "2.4.0")
                addProperty("browserName", "Safari")
                addProperty("browserVersion", "538.1")
            }
            if (!livingRoomPoTokenId.isNullOrBlank()) {
                add(
                    "tvAppInfo",
                    JsonObject().apply {
                        addProperty("livingRoomPoTokenId", livingRoomPoTokenId)
                    },
                )
            }
        }
        val context = JsonObject().apply {
            add("client", client)
            add(
                "user",
                JsonObject().apply {
                    addProperty("enableSafetyMode", false)
                    addProperty("lockedSafetyMode", false)
                },
            )
        }
        val root = JsonObject().apply {
            add("context", context)
            addProperty("videoId", videoId)
            addProperty("cpn", nonce(16))
            addProperty("racyCheckOk", true)
            addProperty("contentCheckOk", true)
            if (signatureTimestamp != null) {
                add(
                    "playbackContext",
                    JsonObject().apply {
                        add(
                            "contentPlaybackContext",
                            JsonObject().apply {
                                addProperty("signatureTimestamp", signatureTimestamp)
                                if (spec.samsungDevice) {
                                    addProperty("html5Preference", "HTML5_PREF_WANTS")
                                    addProperty("lactMilliseconds", 60000)
                                    addProperty("isInlinePlaybackNoAd", true)
                                }
                            },
                        )
                        if (spec.samsungDevice) {
                            add(
                                "devicePlaybackCapabilities",
                                JsonObject().apply {
                                    addProperty("supportsVp9Encoding", true)
                                    addProperty("supportXhr", false)
                                },
                            )
                        }
                    },
                )
            }
            if (!poToken.isNullOrBlank()) {
                add(
                    "serviceIntegrityDimensions",
                    JsonObject().apply {
                        addProperty("poToken", poToken)
                    },
                )
            }
        }
        return gson.toJson(root)
    }

    private fun postPlayer(
        spec: TvClientSpec,
        accessToken: String,
        body: String,
        visitorData: String?,
    ): Pair<Int, String> {
        val builder = Request.Builder()
            .url("https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
            .header("Content-Type", "application/json")
            .header("User-Agent", spec.userAgent)
            .header("Authorization", "Bearer $accessToken")
            .header("X-Youtube-Client-Name", spec.clientId)
            .header("X-Youtube-Client-Version", spec.clientVersion)
            .header("Origin", "https://www.youtube.com")
            .header("Referer", "https://www.youtube.com/tv")
        if (!visitorData.isNullOrBlank()) {
            builder.header("X-Goog-Visitor-Id", visitorData)
        }
        builder.post(body.toRequestBody(jsonMedia))
        http.newCall(builder.build()).execute().use { resp ->
            return resp.code to (resp.body?.string().orEmpty())
        }
    }

    private data class RawFormat(
        val obj: JsonObject,
        val url: String?,
        val cipher: String?,
        val mimeType: String?,
    )

    private fun parseFormats(arr: JsonArray?): List<RawFormat> {
        if (arr == null) return emptyList()
        val out = ArrayList<RawFormat>(arr.size())
        for (el in arr) {
            if (!el.isJsonObject) continue
            val obj = el.asJsonObject
            val url = obj.str("url")?.takeIf { it.isNotBlank() }
            val cipher = obj.str("signatureCipher")?.takeIf { it.isNotBlank() }
                ?: obj.str("cipher")?.takeIf { it.isNotBlank() }
            if (url == null && cipher == null) continue
            out.add(RawFormat(obj, url, cipher, obj.str("mimeType")))
        }
        return out
    }

    private fun decipherAll(
        muxed: List<RawFormat>,
        adaptive: List<RawFormat>,
        playerUrl: String,
        playerSource: String,
    ): Pair<List<RawFormat>, List<RawFormat>> {
        data class Pending(val fmt: RawFormat, val baseUrl: String?, val sig: String?, val sp: String, val n: String?)
        fun toPending(list: List<RawFormat>): List<Pending> = list.map { fmt ->
            var base = fmt.url
            var sig: String? = null
            var sp = "sig"
            if (!fmt.cipher.isNullOrBlank()) {
                val params = parseQuery(fmt.cipher)
                params["url"]?.takeIf { it.isNotBlank() }?.let { base = it }
                params["s"]?.takeIf { it.isNotBlank() }?.let { sig = it }
                params["sp"]?.takeIf { it.isNotBlank() }?.let { sp = it }
            }
            val n = base?.let { queryParam(it, "n") }
            Pending(fmt, base, sig, sp, n)
        }
        val mp = toPending(muxed)
        val ap = toPending(adaptive)
        val sigs = LinkedHashSet<String>()
        val ns = LinkedHashSet<String>()
        for (p in mp + ap) {
            p.sig?.let { sigs.add(it) }
            p.n?.let { ns.add(it) }
        }
        val challenge = if (sigs.isNotEmpty() || ns.isNotEmpty()) {
            cipherSolver.solve(PlayerChallengeRequest(PlayerScript(playerUrl, playerSource), sigs, ns))
        } else {
            null
        }
        fun apply(list: List<Pending>): List<RawFormat> = list.map { p ->
            var url = p.baseUrl
            if (p.sig != null) {
                val solvedSig = challenge?.signatures?.get(p.sig)
                url = if (url != null && !solvedSig.isNullOrBlank()) appendQueryParam(url, p.sp, solvedSig) else null
            }
            if (url != null && p.n != null) {
                val solvedN = challenge?.throttles?.get(p.n)
                if (!solvedN.isNullOrBlank()) url = replaceQueryParam(url, "n", solvedN)
            }
            p.fmt.copy(url = url)
        }
        return apply(mp) to apply(ap)
    }

    /**
     * Probes one media URL using liTube's posture: `Origin`, `Referer`,
     * `Accept-Encoding: identity`, `&range=` for adaptive streams, and
     * `GET -> POST [0x78, 0x00]` fallback when googlevideo replies 403.
     * Returns HTTP code, or -1 on inconclusive transport error.
     */
    private fun probeMediaCode(url: String, userAgent: String, isAdaptive: Boolean): Int {
        val parsed = url.toHttpUrlOrNull()
        val probeUrl = if (isAdaptive && parsed != null && parsed.encodedPath.startsWith("/videoplayback")) {
            parsed.newBuilder().removeAllQueryParameters("range")
                .addQueryParameter("range", "0-2097151").build().toString()
        } else {
            url
        }
        fun buildReq(postFallback: Boolean): Request {
            val b = Request.Builder()
                .url(probeUrl)
                .header("User-Agent", userAgent)
                .header("Origin", "https://www.youtube.com")
                .header("Referer", "https://www.youtube.com/")
                .header("Accept-Encoding", "identity")
            if (!isAdaptive || parsed?.encodedPath?.startsWith("/videoplayback") != true) {
                b.header("Range", "bytes=0-2097151")
            }
            return if (postFallback) {
                b.post(byteArrayOf(0x78, 0x00).toRequestBody(null)).build()
            } else {
                b.get().build()
            }
        }
        repeat(2) {
            try {
                probeClient.newCall(buildReq(postFallback = false)).execute().use { resp ->
                    if (resp.code == 403 && probeUrl.contains("/videoplayback")) {
                        probeClient.newCall(buildReq(postFallback = true)).execute().use { postResp ->
                            return postResp.code
                        }
                    }
                    return resp.code
                }
            } catch (_: Exception) {
            }
        }
        return -1
    }

    private fun hasLiveMediaUrl(formats: List<RawFormat>): Boolean =
        formats.any { fmt ->
            val u = fmt.url ?: return@any false
            u.contains("live=1") || u.contains("yt_live_broadcast")
        }

    private fun buildJson(
        videoId: String,
        root: JsonObject,
        spec: TvClientSpec,
        muxed: List<RawFormat>,
        videoOnly: List<RawFormat>,
        audioOnly: List<RawFormat>,
        hlsUrl: String?,
        dashUrl: String?,
        attempts: String,
        isLiveOverride: Boolean,
    ): String {
        val details = root.getAsJsonObject("videoDetails")
        val out = JsonObject()
        out.addProperty("client", "TV_OAUTH_${spec.name}")
        out.addProperty("userAgent", spec.userAgent)
        out.addProperty("signedIn", true)
        out.addProperty("attempts", attempts)
        out.addProperty("id", details?.str("videoId") ?: videoId)
        details?.str("title")?.let { out.addProperty("title", it) }
        details?.str("shortDescription")?.let { out.addProperty("description", it) }
        details?.str("author")?.let { out.addProperty("uploaderName", it) }
        details?.str("channelId")?.let { out.addProperty("uploaderUrl", "https://www.youtube.com/channel/$it") }
        out.addProperty("thumbnailUrl", "https://i.ytimg.com/vi/$videoId/hqdefault.jpg")
        details?.str("lengthSeconds")?.toIntOrNull()?.let { out.addProperty("duration", it) }
        details?.str("viewCount")?.toIntOrNull()?.let { out.addProperty("viewCount", it) }
        out.addProperty("isLive", isLiveOverride)
        hlsUrl?.let { out.addProperty("hlsUrl", it) }
        dashUrl?.let { out.addProperty("dashMpdUrl", it) }

        val videoStreams = JsonArray()
        for (f in muxed) videoStreams.add(videoJson(f, isVideoOnly = false))
        val videoOnlyStreams = JsonArray()
        for (f in videoOnly) videoOnlyStreams.add(videoJson(f, isVideoOnly = true))
        val audioStreams = JsonArray()
        for (f in audioOnly) audioStreams.add(audioJson(f))
        out.add("videoStreams", videoStreams)
        out.add("videoOnlyStreams", videoOnlyStreams)
        out.add("audioStreams", audioStreams)

        val subtitles = JsonArray()
        val tracks = root.getAsJsonObject("captions")
            ?.getAsJsonObject("playerCaptionsTracklistRenderer")
            ?.getAsJsonArray("captionTracks")
        if (tracks != null) {
            for (el in tracks) {
                if (!el.isJsonObject) continue
                val t = el.asJsonObject
                val baseUrl = t.str("baseUrl")?.takeIf { it.isNotBlank() } ?: continue
                val vtt = if (baseUrl.contains("fmt=")) baseUrl else appendQueryParam(baseUrl, "fmt", "vtt")
                subtitles.add(
                    JsonObject().apply {
                        addProperty("url", vtt)
                        addProperty("mimeType", "text/vtt")
                        t.str("languageCode")?.let { addProperty("languageCode", it) }
                        addProperty("autoGenerated", t.str("kind") == "asr")
                    },
                )
            }
        }
        out.add("subtitles", subtitles)
        out.add("relatedStreams", JsonArray())
        out.add("chapters", JsonArray())
        return gson.toJson(out)
    }

    private fun videoJson(f: RawFormat, isVideoOnly: Boolean): JsonObject {
        val o = f.obj
        val mime = f.mimeType
        val container = mime?.substringAfter('/')?.substringBefore(';')
        val codec = mime?.substringAfter("codecs=\"", "")?.substringBefore('"')?.substringBefore(',')
            ?.trim()?.takeIf { it.isNotEmpty() }
        val width = o.num("width")?.toInt()
        val height = o.num("height")?.toInt()
        val resolution = o.str("qualityLabel") ?: if (width != null && height != null) "${width}x${height}" else null
        return JsonObject().apply {
            addProperty("url", f.url)
            resolution?.let { addProperty("resolution", it); addProperty("quality", it) }
            container?.let { addProperty("format", it) }
            mime?.let { addProperty("mimeType", it) }
            codec?.let { addProperty("codec", it) }
            width?.let { addProperty("width", it) }
            height?.let { addProperty("height", it) }
            o.num("fps")?.toInt()?.let { addProperty("fps", it) }
            addProperty("isVideoOnly", isVideoOnly)
            o.num("itag")?.toInt()?.let { addProperty("id", it.toString()); addProperty("itag", it) }
            o.str("contentLength")?.toLongOrNull()?.let { addProperty("contentLength", minOf(it, Int.MAX_VALUE.toLong()).toInt()) }
            o.num("bitrate")?.toInt()?.let { addProperty("bitrate", it) }
            o.str("approxDurationMs")?.toLongOrNull()?.let { addProperty("approxDurationMs", minOf(it, Int.MAX_VALUE.toLong()).toInt()) }
        }
    }

    private fun audioJson(f: RawFormat): JsonObject {
        val o = f.obj
        val mime = f.mimeType
        val container = mime?.substringAfter('/')?.substringBefore(';')
        val codec = mime?.substringAfter("codecs=\"", "")?.substringBefore('"')?.substringBefore(',')
            ?.trim()?.takeIf { it.isNotEmpty() }
        val bitrate = o.num("bitrate")?.toInt()
        val track = o.getAsJsonObject("audioTrack")
        val trackId = track?.str("id")
        val trackName = track?.str("displayName")
        val isDefault = track?.bool("audioIsDefault") == true
        return JsonObject().apply {
            addProperty("url", f.url)
            bitrate?.let {
                addProperty("bitrate", it)
                addProperty("averageBitrate", it / 1000)
                addProperty("quality", "${it / 1000}kbps")
            }
            container?.let { addProperty("format", it) }
            mime?.let { addProperty("mimeType", it) }
            codec?.let { addProperty("codec", it) }
            o.num("itag")?.toInt()?.let { addProperty("id", it.toString()); addProperty("itag", it) }
            o.str("contentLength")?.toLongOrNull()?.let { addProperty("contentLength", minOf(it, Int.MAX_VALUE.toLong()).toInt()) }
            o.str("approxDurationMs")?.toLongOrNull()?.let { addProperty("approxDurationMs", minOf(it, Int.MAX_VALUE.toLong()).toInt()) }
            o.num("audioChannels")?.toInt()?.let { addProperty("audioChannels", it) }
            o.str("audioSampleRate")?.toIntOrNull()?.let { addProperty("sampleRate", it) }
            trackId?.let { addProperty("audioTrackId", it) }
            trackName?.let { addProperty("audioTrackName", it) }
            if (isDefault) addProperty("audioTrackType", "ORIGINAL")
        }
    }

    private fun extractSignatureTimestamp(script: String): Int? =
        STS_REGEX.find(script)?.groupValues?.get(1)?.toIntOrNull()

    private fun hasThrottleParam(url: String?): Boolean =
        url != null && queryParam(url, "n") != null

    private fun queryParam(url: String, name: String): String? {
        val main = url.substringBefore('#')
        val q = main.indexOf('?')
        if (q < 0) return null
        return parseQuery(main.substring(q + 1))[name]?.takeIf { it.isNotEmpty() }
    }

    private fun parseQuery(qs: String): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        for (part in qs.split('&')) {
            if (part.isEmpty()) continue
            val eq = part.indexOf('=')
            val k = decode(if (eq < 0) part else part.substring(0, eq))
            val v = decode(if (eq < 0) "" else part.substring(eq + 1))
            out[k] = v
        }
        return out
    }

    private fun appendQueryParam(url: String, name: String, value: String): String {
        val main = url.substringBefore('#')
        val frag = if ('#' in url) "#" + url.substringAfter('#') else ""
        val sep = if ('?' in main) "&" else "?"
        return main + sep + URLEncoder.encode(name, "UTF-8") + "=" + URLEncoder.encode(value, "UTF-8") + frag
    }

    private fun replaceQueryParam(url: String, name: String, value: String): String {
        val main = url.substringBefore('#')
        val frag = if ('#' in url) "#" + url.substringAfter('#') else ""
        val q = main.indexOf('?')
        if (q < 0) return appendQueryParam(url, name, value)
        val base = main.substring(0, q)
        val pairs = main.substring(q + 1).split('&').filter { it.isNotEmpty() }.map { part ->
            val eq = part.indexOf('=')
            val k = decode(if (eq < 0) part else part.substring(0, eq))
            if (k == name) {
                URLEncoder.encode(name, "UTF-8") + "=" + URLEncoder.encode(value, "UTF-8")
            } else {
                part
            }
        }
        return base + "?" + pairs.joinToString("&") + frag
    }

    private fun decode(s: String): String = try {
        URLDecoder.decode(s, "UTF-8")
    } catch (_: Exception) {
        s
    }

    private fun nonce(len: Int): String {
        val alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
        return buildString(len) {
            repeat(len) { append(alphabet[random.nextInt(alphabet.length)]) }
        }
    }

    private fun JsonObject.str(key: String): String? =
        get(key)?.takeIf { it.isJsonPrimitive }?.asString

    private fun JsonObject.bool(key: String): Boolean? =
        get(key)?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isBoolean }?.asBoolean

    private fun JsonObject.num(key: String): Number? =
        get(key)?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asNumber

    companion object {
        private const val TAG = "SmartTubeTvPlayer"
        private const val TV_INFO_TTL_MS = 6L * 60L * 60L * 1000L
        private const val TV_CLIENT_VERSION = "7.20260901.15.00"

        private val PLAYER_URL_REGEX = Regex(""""player_url":"(.*?)"""")
        private val VISITOR_DATA_REGEX = Regex(""""visitorData":"(.*?)"""")
        private val LIVING_ROOM_ID_REGEX = Regex(""""LIVING_ROOM_PO_TOKEN_ID":"(.*?)"""")
        private val CHALLENGE_REQUEST_KEY_REGEX = Regex(""""challengeRequestKey":"(.*?)"""")
        private val STS_REGEX = Regex("""signatureTimestamp[:=]\s*(\d{4,10})""")

        private const val SAMSUNG_UA =
            "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 " +
                "(KHTML, like Gecko) Version/2.4.0 TV Safari/538.1"
        private const val COBALT_DOWNGRADED_UA =
            "Mozilla/5.0 (DirectFB; Linux x86_64) Cobalt/4.13031-qa (unlike Gecko) Starboard/1"

        private val TV_CLIENTS = listOf(
            TvClientSpec(
                name = "TV",
                clientName = "TVHTML5",
                clientVersion = TV_CLIENT_VERSION,
                clientId = "7",
                userAgent = SmartTubeTvAuth.TV_UA,
                useTvPot = true,
            ),
            TvClientSpec(
                name = "TV_SAMSUNG",
                clientName = "TVHTML5",
                clientVersion = "5.20260707",
                clientId = "7",
                userAgent = SAMSUNG_UA,
                useTvPot = false,
                samsungDevice = true,
            ),
            TvClientSpec(
                name = "TV_DOWNGRADED",
                clientName = "TVHTML5",
                clientVersion = "5.20260901",
                clientId = "7",
                userAgent = COBALT_DOWNGRADED_UA,
                useTvPot = false,
                downgradedTs = true,
            ),
        )
    }
}
