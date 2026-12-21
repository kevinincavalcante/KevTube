package com.fazilvk.fluxtube.grayjay

import android.content.Context
import android.util.Log
import com.dokar.quickjs.QuickJs
import com.dokar.quickjs.binding.asyncFunction
import com.dokar.quickjs.binding.function
import com.google.gson.Gson
import com.google.gson.JsonParser
import com.google.gson.reflect.TypeToken
import io.flutter.FlutterInjector
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import okhttp3.Cache
import okhttp3.Headers
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.File
import java.security.SecureRandom
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Embedded QuickJS runtime hosting FUTO's GrayJay YouTube plugin (`YoutubeScript.js`).
 * Produces JSON payloads directly compatible with FluxTube's NewPipe*Resp models.
 */
class GrayJayEngine(private val appContext: Context) {

    val authStore = GrayJayAuthStore(appContext)

    private val gson = Gson()
    private val secureRandom = SecureRandom()
    private val initMutex = Mutex()
    private val evalMutex = Mutex()
    private val pendingAsync = ConcurrentHashMap<Long, CompletableDeferred<String>>()
    private val nextAsyncId = AtomicLong(1L)

    private val okHttp = OkHttpClient.Builder()
        .cache(Cache(File(appContext.cacheDir, "grayjay_http_cache"), 50L * 1024L * 1024L))
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(25, TimeUnit.SECONDS)
        .writeTimeout(20, TimeUnit.SECONDS)
        .followRedirects(true)
        .followSslRedirects(true)
        .build()

    @Volatile
    private var cipherWarmedUp = false

    private val streamCache = ConcurrentHashMap<String, CachedPayload>()
    private val streamCacheTtlMs = 5 * 60 * 1000L

    // Concurrent getStreamInfo callers for the same video (tap prefetch +
    // watch screen) share one resolution instead of queueing the evalMutex
    // twice.
    private val streamInFlight =
        ConcurrentHashMap<String, CompletableDeferred<String>>()

    // Set when a real video resolution begins; the background warm-up
    // (dummy "Me at the zoo" stream) becomes pointless at that point and
    // must not queue a 10-20s BotGuard resolution behind the user's video.
    @Volatile
    private var realStreamRequested = false

    // Guards against two warm-up triggers (Home-done and the init backstop)
    // queueing a second dummy resolution behind the first one.
    private val warmupInFlight = AtomicBoolean(false)

    // --- Plugin saveState persistence -----------------------------------------
    // The plugin's enable() fetches YouTube's context pages with
    // Accept-Language: en-US and pre-fetches the home page from them; the first
    // getHome() then returns that global en-US feed. When a saveState is passed,
    // enable() skips that fetch entirely and marks the prefetch as consumed, so
    // getHome() fetches the real authenticated home (personalized feed) instead
    // of the en-US prefetch. Persist the state across engine restarts, gated on
    // the login session and a max age so stale contexts self-heal.
    private val saveStateMaxAgeMs = 7L * 24 * 60 * 60 * 1000L

    private fun statePrefs() =
        appContext.getSharedPreferences("grayjay_plugin_state", Context.MODE_PRIVATE)

    private fun loadSaveState(): String? {
        val prefs = statePrefs()
        val stateWasAuth = prefs.getBoolean("save_state_auth", false)
        if (stateWasAuth != authStore.isLoggedIn()) return null
        val ts = prefs.getLong("save_state_ts", 0L)
        if (ts <= 0L || System.currentTimeMillis() - ts > saveStateMaxAgeMs) return null
        return prefs.getString("save_state", null)
    }

    private fun persistSaveState(saveStateJson: String?) {
        val prefs = statePrefs()
        if (saveStateJson.isNullOrBlank()) {
            prefs.edit().remove("save_state").apply()
            return
        }
        prefs.edit()
            .putString("save_state", saveStateJson)
            .putBoolean("save_state_auth", authStore.isLoggedIn())
            .putLong("save_state_ts", System.currentTimeMillis())
            .apply()
    }

    fun clearSavedState() {
        statePrefs().edit().clear().apply()
    }

    private fun enableExpression(configJson: String, settingsJson: String): String {
        val saveState = loadSaveState()
        val saveStateArg = saveState?.let { ", ${gson.toJson(it)}" } ?: ""
        return "__kevEnable(${gson.toJson(configJson)}, ${gson.toJson(settingsJson)}$saveStateArg);"
    }

    private suspend fun captureAndPersistSaveState(qjs: QuickJs) {
        runCatching {
            val state = qjs.evaluate<String>("__kevSaveState();", "saveState")
            persistSaveState(state)
        }.onFailure { Log.w(TAG, "Failed to capture plugin saveState: ${it.message}") }
    }

    /**
     * Persists the plugin saveState (which now embeds any freshly minted
     * BotGuard PoTokens, see the adapter) when it changed. No-op when the
     * adapter reports no changes.
     */
    private suspend fun snapshotPoTokens() {
        runCatching { runJsString("__kevSnapshotPoTokens();", "snapPo") }
            .getOrNull()
            ?.takeIf { it.isNotEmpty() }
            ?.let { persistSaveState(it) }
    }

    /**
     * Drops restored PoTokens after a failed resolution (e.g. the server
     * rejected a restored token) and persists the clean state, so the next
     * cold start initializes the real BotGuard again.
     */
    private suspend fun invalidatePoTokens() {
        runCatching { runJsString("__kevInvalidatePoTokens();", "invalidatePo") }
            .getOrNull()
            ?.takeIf { it.isNotEmpty() }
            ?.let { persistSaveState(it) }
    }
    // ---------------------------------------------------------------------------

    @Volatile
    private var quickJs: QuickJs? = null

    @Volatile
    private var lastErrorMessage: String? = null

    private fun readAsset(assetPath: String): String {
        val loader = FlutterInjector.instance().flutterLoader()
        val key = loader.getLookupKeyForAsset(assetPath)
        return appContext.assets.open(key).bufferedReader(Charsets.UTF_8).use { it.readText() }
    }

    private suspend fun ensureReady(): QuickJs {
        quickJs?.let { if (!it.isClosed) return it }

        return initMutex.withLock {
            quickJs?.let { if (!it.isClosed) return@withLock it }

            withContext(Dispatchers.IO) {
                val t0 = System.currentTimeMillis()
                val bootstrap = readAsset("assets/grayjay/qjs-bootstrap.js")
                val bridge = readAsset("assets/grayjay/host-bridge.js")
                val pluginSrc = readAsset("assets/grayjay/YoutubeScript.js")
                val adapter = readAsset("assets/grayjay/kev-adapter.js")
                val configJson = readAsset("assets/grayjay/YoutubeConfig.json")

                val qjs = QuickJs.create(Dispatchers.IO).apply {
                    maxStackSize = 4L * 1024L * 1024L
                    evaluationTimeoutMillis = 60_000L
                }

                bindHostFunctions(qjs)

                qjs.evaluate<Any?>(bootstrap, "qjs-bootstrap.js")
                qjs.evaluate<Any?>(bridge, "host-bridge.js")

                val cacheFile = File(appContext.filesDir, "grayjay_youtube_${pluginSrc.length}.qjs")
                val evaluatedFromCache = if (cacheFile.exists()) {
                    try {
                        qjs.evaluate<Any?>(cacheFile.readBytes())
                        true
                    } catch (e: Exception) {
                        Log.w(TAG, "Cached bytecode invalid, recompiling: ${e.message}")
                        cacheFile.delete()
                        false
                    }
                } else {
                    false
                }

                if (!evaluatedFromCache) {
                    try {
                        val bytecode = qjs.compile(pluginSrc, "YoutubeScript.js")
                        runCatching { cacheFile.writeBytes(bytecode) }
                        qjs.evaluate<Any?>(bytecode)
                    } catch (e: Exception) {
                        Log.w(TAG, "Bytecode compile failed, evaluating source: ${e.message}")
                        qjs.evaluate<Any?>(pluginSrc, "YoutubeScript.js")
                    }
                }

                qjs.evaluate<Any?>(adapter, "kev-adapter.js")
                val settingsJson = gson.toJson(mapOf("region" to deviceRegionCode()))
                qjs.evaluate<String>(enableExpression(configJson, settingsJson), "enable")
                captureAndPersistSaveState(qjs)

                quickJs = qjs
                Log.d(TAG, "ensureReady() finished in ${System.currentTimeMillis() - t0}ms (bytecodeCache=$evaluatedFromCache, region=${deviceRegionCode()})")
                qjs
            }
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

    private fun deviceAcceptLanguage(): String {
        val lang = deviceLanguageCode()
        val region = deviceRegionCode()
        return "$lang-$region,$lang;q=0.9"
    }

    private fun localizeFeedBody(rawBody: String?): String? {
        if (rawBody.isNullOrBlank()) return rawBody
        return try {
            val root = JsonParser.parseString(rawBody).asJsonObject
            val client = root.getAsJsonObject("context")?.getAsJsonObject("client")
            if (client != null) {
                val hl = "${deviceLanguageCode()}-${deviceRegionCode()}"
                val gl = deviceRegionCode()
                client.addProperty("hl", hl)
                client.addProperty("gl", gl)
            }
            gson.toJson(root)
        } catch (_: Exception) {
            rawBody
        }
    }

    /**
     * The plugin's HTML page requests (home/context) carry the cookie
     * "PREF=hl=en&gl=US", which forces US/global content even for logged-in
     * users in other regions. Keep hl=en (the plugin's parsers rely on
     * English text) but point gl at the device region so home/trending pages
     * return regional content.
     */
    private fun localizePrefCookie(headersBuilder: okhttp3.Headers.Builder) {
        val cookie = headersBuilder["Cookie"] ?: return
        if (!cookie.contains("gl=US")) return
        val region = deviceRegionCode()
        val localized = cookie.replace(Regex("(PREF=[^;]*?)gl=US"), "$1gl=$region")
        if (localized != cookie) {
            headersBuilder.set("Cookie", localized)
        }
    }

    suspend fun warmUp() {
        runCatching { ensureReady() }
    }

    /**
     * Pre-warms YouTube's player JS, remote cipher solver, and BotGuard PoToken
     * in the background so the user's first video opens in ~1-2s instead of ~19s.
     */
    suspend fun warmUpCipher() {
        if (cipherWarmedUp || realStreamRequested) return
        if (!warmupInFlight.compareAndSet(false, true)) return
        try {
            runCatching {
                ensureReady()
                if (cipherWarmedUp || realStreamRequested) return
                val t0 = System.currentTimeMillis()
                // "Me at the zoo" — permanent lightweight YouTube video
                runJsAsyncString(
                    "__kevGetStreamInfo(\"jNQXAC9IVRw\", true)",
                    "warmUpCipher",
                    timeoutMs = 55_000L,
                )
                cipherWarmedUp = true
                snapshotPoTokens()
                Log.d(TAG, "warmUpCipher() finished in ${System.currentTimeMillis() - t0}ms")
            }.onFailure { e ->
                Log.w(TAG, "warmUpCipher() failed: ${e.message}")
            }
        } finally {
            warmupInFlight.set(false)
        }
    }

    private fun bindHostFunctions(qjs: QuickJs) {
        qjs.function<Unit>("__hostLog") { args ->
            val msg = args.firstOrNull()?.toString() ?: ""
            Log.d(TAG, msg)
        }

        qjs.function<Unit>("__hostSleep") { args ->
            val ms = ((args.firstOrNull() as? Number)?.toLong() ?: 0L).coerceIn(0L, 10_000L)
            if (ms > 0L) Thread.sleep(ms)
        }

        qjs.function<String>("__hostRandomBytes") { args ->
            val len = ((args.firstOrNull() as? Number)?.toInt() ?: 0).coerceIn(0, 65536)
            val bytes = ByteArray(len)
            secureRandom.nextBytes(bytes)
            gson.toJson(bytes.map { it.toInt() and 0xFF })
        }

        qjs.function<Boolean>("__hostIsLoggedIn") { _ ->
            authStore.isLoggedIn()
        }

        qjs.function<Boolean>("__hostRenewAuth") { _ ->
            authStore.isLoggedIn()
        }

        qjs.asyncFunction<Unit>("__hostDelay") { args ->
            val ms = ((args.firstOrNull() as? Number)?.toLong() ?: 0L).coerceIn(0L, 60_000L)
            if (ms > 0L) delay(ms)
        }

        qjs.function<Unit>("__hostResolveAsync") { args ->
            val id = (args.getOrNull(0) as? Number)?.toLong() ?: return@function
            val payload = args.getOrNull(1)?.toString() ?: ""
            pendingAsync.remove(id)?.complete(payload)
        }

        qjs.function<Unit>("__hostRejectAsync") { args ->
            val id = (args.getOrNull(0) as? Number)?.toLong() ?: return@function
            val errMsg = args.getOrNull(1)?.toString() ?: "Async JS error"
            pendingAsync.remove(id)?.completeExceptionally(RuntimeException(errMsg))
        }

        qjs.function<String>("__hostHttp") { args ->
            val opsJson = args.firstOrNull()?.toString() ?: "[]"
            val listType = object : TypeToken<List<HttpOp>>() {}.type
            val ops: List<HttpOp> = gson.fromJson(opsJson, listType) ?: emptyList()

            val responses = runBlocking(Dispatchers.IO) {
                ops.map { op ->
                    async { executeHttpOp(op) }
                }.awaitAll()
            }
            gson.toJson(responses)
        }
    }

    private fun executeHttpOp(op: HttpOp): Map<String, Any?>? {
        if (op.method.equals("DUMMY", ignoreCase = true)) {
            return null
        }

        val url = op.url ?: return mapOf(
            "isOk" to false,
            "code" to 0,
            "body" to "Missing URL",
            "headers" to emptyMap<String, String>(),
        )

        val clientId = op.clientId ?: "root"
        val useAuth = op.useAuth == true
        val method = (op.method ?: if (op.body != null) "POST" else "GET").uppercase()
        val rawHeaders = op.headers ?: emptyMap()
        // Feed/browse/reel were already localized to the device hl/gl.
        // Search was missing, so result titles came back in the plugin's
        // en context - i.e. YouTube's creator-provided English (or
        // auto-translated) title variant, which can differ wildly from
        // the original title the watch page shows (e.g. a generic
        // "COMPILATION 1412" instead of the real Portuguese title).
        // The plugin parses search and browse results through the same
        // video item parsers, so localizing search the same way is safe.
        val isLocalizedFeedApi = url.contains("/youtubei/v1/reel/") ||
            url.contains("/youtubei/v1/browse") ||
            url.contains("/youtubei/v1/search")

        val headersBuilder = Headers.Builder()
        val existingNames = HashSet<String>()
        for ((k, v) in rawHeaders) {
            if (v == null) continue
            if (isLocalizedFeedApi && k.equals("accept-language", ignoreCase = true)) {
                continue
            }
            headersBuilder.add(k, v)
            existingNames.add(k)
        }
        if (isLocalizedFeedApi) {
            val acceptLang = deviceAcceptLanguage()
            headersBuilder.add("Accept-Language", acceptLang)
            existingNames.add("Accept-Language")
            Log.d(TAG, "Feed API $method useAuth=$useAuth acceptLang=$acceptLang $url")
        }
        if (existingNames.none { it.equals("user-agent", ignoreCase = true) }) {
            headersBuilder.add("User-Agent", DEFAULT_USER_AGENT)
        }

        authStore.attachCookiesAndAuth(
            clientId = clientId,
            url = url,
            useAuth = useAuth,
            headersBuilder = headersBuilder,
            existingHeaderNames = existingNames,
        )
        // Regionalize the plugin's PREF cookie (gl=US -> device region) on
        // YouTube page/API requests; no-op when no Cookie header is present.
        if (url.contains("youtube.com")) {
            localizePrefCookie(headersBuilder)
        }

        val contentType = rawHeaders.entries
            .firstOrNull { it.key.equals("content-type", ignoreCase = true) }
            ?.value
            ?.toMediaTypeOrNull()
            ?: "application/json; charset=utf-8".toMediaTypeOrNull()

        val effectiveBody = if (isLocalizedFeedApi) localizeFeedBody(op.body) else op.body
        val requestBody = when {
            method == "GET" || method == "HEAD" -> null
            effectiveBody != null -> effectiveBody.toRequestBody(contentType)
            method == "POST" || method == "PUT" || method == "PATCH" ->
                ByteArray(0).toRequestBody(contentType)
            else -> null
        }

        return try {
            val t0 = System.currentTimeMillis()
            val request = Request.Builder()
                .url(url)
                .headers(headersBuilder.build())
                .method(method, requestBody)
                .build()

            okHttp.newCall(request).execute().use { resp ->
                val setCookies = resp.headers("Set-Cookie")
                authStore.storeResponseCookies(
                    clientId = clientId,
                    url = url,
                    useAuth = useAuth,
                    setCookieHeaders = setCookies,
                )

                val bodyStr = if (method == "HEAD") "" else (resp.body?.string() ?: "")
                val elapsed = System.currentTimeMillis() - t0
                if (elapsed >= 500L) {
                    Log.d(TAG, "HTTP $method ${resp.code} (${elapsed}ms) $url")
                }
                val respHeaders = LinkedHashMap<String, String>()
                for (name in resp.headers.names()) {
                    respHeaders[name.lowercase()] = resp.headers(name).joinToString(", ")
                }
                mapOf(
                    "isOk" to resp.isSuccessful,
                    "code" to resp.code,
                    "body" to bodyStr,
                    "headers" to respHeaders,
                )
            }
        } catch (e: Exception) {
            mapOf(
                "isOk" to false,
                "code" to 0,
                "body" to (e.message ?: "HTTP error"),
                "headers" to emptyMap<String, String>(),
            )
        }
    }

    private suspend fun runJsString(code: String, name: String, timeoutMs: Long = 45_000L): String {
        val qjs = ensureReady()
        return evalMutex.withLock {
            withContext(Dispatchers.IO) {
                withTimeout(timeoutMs) {
                    try {
                        qjs.evaluate<String>(code, name)
                    } catch (e: Exception) {
                        lastErrorMessage = e.message ?: e.toString()
                        throw e
                    }
                }
            }
        }
    }

    private suspend fun runJsAsyncString(expr: String, name: String, timeoutMs: Long = 50_000L): String {
        val qjs = ensureReady()
        val reqId = nextAsyncId.getAndIncrement()
        val deferred = CompletableDeferred<String>()
        pendingAsync[reqId] = deferred
        return evalMutex.withLock {
            withContext(Dispatchers.IO) {
                try {
                    withTimeout(timeoutMs) {
                        val wrapped = """
                            (function() {
                              try {
                                Promise.resolve($expr).then(
                                  function(val) {
                                    __hostResolveAsync($reqId, typeof val === 'string' ? val : JSON.stringify(val));
                                  },
                                  function(err) {
                                    __hostRejectAsync($reqId, (err && ((err.message ? err.message + "\n" : "") + (err.stack || ""))) || String(err));
                                  }
                                );
                              } catch (err) {
                                __hostRejectAsync($reqId, (err && ((err.message ? err.message + "\n" : "") + (err.stack || ""))) || String(err));
                              }
                            })();
                        """.trimIndent()
                        qjs.evaluate<Any?>(wrapped, name)
                        deferred.await()
                    }
                } catch (e: Exception) {
                    pendingAsync.remove(reqId)
                    lastErrorMessage = e.message ?: e.toString()
                    throw e
                }
            }
        }
    }

    suspend fun reEnable() {
        streamCache.clear()
        val existing = quickJs
        if (existing == null || existing.isClosed) {
            ensureReady()
            return
        }
        val configJson = withContext(Dispatchers.IO) { readAsset("assets/grayjay/YoutubeConfig.json") }
        val settingsJson = gson.toJson(mapOf("region" to deviceRegionCode()))
        runJsString(enableExpression(configJson, settingsJson), "reEnable")
        // reEnable happens after login/logout: persist a fresh state so the next
        // engine start restores the matching (auth or anon) plugin context.
        runCatching { runJsString("__kevSaveState();", "saveState") }
            .getOrNull()?.let { persistSaveState(it) }
    }

    suspend fun getStreamInfo(videoId: String, fast: Boolean): String {
        val now = System.currentTimeMillis()
        val cached = streamCache[videoId]
        if (cached != null && now - cached.timestampMs <= streamCacheTtlMs) {
            if (fast || cached.isFull) {
                Log.d(TAG, "getStreamInfo($videoId, fast=$fast) cache HIT (isFull=${cached.isFull})")
                return cached.json
            }
        }

        val key = "$videoId|$fast"
        while (true) {
            val existing = streamInFlight[key]
            if (existing != null) {
                Log.d(TAG, "getStreamInfo($videoId, fast=$fast) joined in-flight resolution")
                return existing.await()
            }
            val own = CompletableDeferred<String>()
            if (streamInFlight.putIfAbsent(key, own) != null) continue

            realStreamRequested = true
            val t0 = System.currentTimeMillis()
            try {
                val json = runJsAsyncString(
                    "__kevGetStreamInfo(${gson.toJson(videoId)}, ${if (fast) "true" else "false"})",
                    "getStreamInfo",
                    timeoutMs = 50_000L,
                )
                Log.d(TAG, "getStreamInfo($videoId, fast=$fast) completed in ${System.currentTimeMillis() - t0}ms")
                cipherWarmedUp = true
                val existingCache = streamCache[videoId]
                if (!fast || existingCache == null || !existingCache.isFull ||
                    (now - existingCache.timestampMs > streamCacheTtlMs)
                ) {
                    streamCache[videoId] = CachedPayload(json, now, isFull = !fast)
                }
                own.complete(json)
                snapshotPoTokens()
                return json
            } catch (e: Exception) {
                invalidatePoTokens()
                own.completeExceptionally(e)
                throw e
            } finally {
                streamInFlight.remove(key)
            }
        }
    }

    suspend fun search(query: String, filter: String, nextPage: String?): String {
        val nextArg = nextPage?.let { gson.toJson(it) } ?: "null"
        return runJsString(
            "__kevSearch(${gson.toJson(query)}, ${gson.toJson(filter)}, $nextArg)",
            "search",
        )
    }

    suspend fun getSearchSuggestions(query: String): String {
        return runJsString("__kevSearchSuggestions(${gson.toJson(query)})", "searchSuggestions")
    }

    suspend fun getChannel(channelIdOrUrl: String): String {
        return runJsString("__kevGetChannel(${gson.toJson(channelIdOrUrl)})", "getChannel")
    }

    suspend fun getChannelTab(tabUrl: String, tabId: String?, nextPage: String?): String {
        val tabIdArg = tabId?.let { gson.toJson(it) } ?: "null"
        val nextArg = nextPage?.let { gson.toJson(it) } ?: "null"
        return runJsString(
            "__kevGetChannelTab(${gson.toJson(tabUrl)}, $tabIdArg, $nextArg)",
            "getChannelTab",
        )
    }

    suspend fun getComments(videoId: String, nextPage: String?): String {
        val nextArg = nextPage?.let { gson.toJson(it) } ?: "null"
        return runJsString(
            "__kevGetComments(${gson.toJson(videoId)}, $nextArg)",
            "getComments",
        )
    }

    suspend fun getCommentReplies(repliesPage: String): String {
        return runJsString(
            "__kevGetCommentReplies(${gson.toJson(repliesPage)})",
            "getCommentReplies",
        )
    }

    suspend fun getHomeFeed(): String {
        return runJsString("__kevGetHomeFeed()", "getHomeFeed")
    }

    suspend fun getShorts(nextPage: String?): String {
        val nextArg = nextPage?.let { gson.toJson(it) } ?: "null"
        return runJsString("__kevGetShorts($nextArg)", "getShorts")
    }

    suspend fun getUserSubscriptions(): String {
        return runJsString("__kevGetUserSubscriptions()", "getUserSubscriptions")
    }

    suspend fun getUserPlaylists(): String {
        return runJsString("__kevGetUserPlaylists()", "getUserPlaylists")
    }

    suspend fun getUserHistory(): String {
        return runJsString("__kevGetUserHistory()", "getUserHistory")
    }

    fun getLastError(): String? = lastErrorMessage

    fun dispose() {
        runCatching { quickJs?.close() }
        quickJs = null
    }

    private data class HttpOp(
        val clientId: String? = null,
        val method: String? = null,
        val url: String? = null,
        val headers: Map<String, String?>? = null,
        val body: String? = null,
        val useAuth: Boolean? = null,
    )

    private data class CachedPayload(
        val json: String,
        val timestampMs: Long,
        val isFull: Boolean,
    )

    companion object {
        private const val TAG = "GrayJayEngine"
        private const val DEFAULT_USER_AGENT =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    }
}
