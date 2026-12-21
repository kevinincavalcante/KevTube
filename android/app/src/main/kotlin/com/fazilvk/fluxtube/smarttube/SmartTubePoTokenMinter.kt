package com.fazilvk.fluxtube.smarttube

import android.content.Context
import android.util.Log
import com.google.gson.Gson
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerToken
import com.liskovsoft.youtubeapi.videoinfo.V2.TokenPurpose
import java.io.IOException
import java.net.URI
import java.util.concurrent.TimeUnit

/** How a PoToken is bound: to one video (content), to the visitor (session), or to the account (DATASYNC_ID). */
enum class PoBinding { VIDEO, VISITOR, DATA_SYNC }

/**
 * BotGuard PoToken minter mirroring LiTube's PoTokenProvider: BgUtils
 * (`WebPo`) runs in a hidden WebView; the challenge comes from the
 * youtube.com page config (`_BG_CHALLENGE`) or the `youtubei/v1/att/get`
 * fallback, the interpreter program is fetched from Google's servers and
 * evaluated host-side, and the integrity token is exchanged through
 * `GenerateIT`. Tokens are cached per purpose/binding/identifier until
 * the minter's refresh threshold.
 */
class SmartTubePoTokenMinter(
    private val app: Context,
    private val contextProvider: () -> SmartTubeContext,
) {
    private val gson = Gson()
    private val lock = Any()
    private var runtime: HiddenWebRuntime? = null
    private var scope = ""
    private var expiresAtMs = 0L
    private var refreshAtMs = 0L
    private val tokens = LinkedHashMap<String, PlayerToken>(128, .75f, true)

    /** Last mint failure message (diagnostics; token values are never exposed). */
    @Volatile
    var lastError: String? = null
        private set

    fun token(purpose: TokenPurpose, binding: PoBinding, identifier: String): PlayerToken? =
        synchronized(lock) {
            if (identifier.isBlank()) return null
            val context = contextProvider()
            val cacheKey = "$purpose:$binding:$identifier"
            val now = System.currentTimeMillis()
            tokens[cacheKey]?.takeIf { now + 30_000 < it.expiresAtMs }?.let { return it }
            try {
                if (runtime == null || scope != context.scope || now >= refreshAtMs) {
                    initializeMinter(context.withTimeLimit(25_000))
                }
                val result = runtime!!.evaluate(
                    "WebPo.mint(${gson.toJson(identifier)})",
                    10_000,
                    context,
                )
                if (result.isBlank()) throw IOException("PO_EMPTY_TOKEN")
                lastError = null
                PlayerToken(result, expiresAtMs).also {
                    tokens[cacheKey] = it
                    while (tokens.size > 256) tokens.remove(tokens.keys.first())
                }
            } catch (failure: Throwable) {
                lastError = failure.message ?: failure.javaClass.simpleName
                Log.w(TAG, "PoToken mint failed (${failure.message}); continuing without a token")
                clearLocked()
                null
            }
        }

    fun invalidate() = synchronized(lock) { clearLocked() }

    private fun clearLocked() {
        tokens.clear()
        runtime?.close()
        runtime = null
        scope = ""
        expiresAtMs = 0L
        refreshAtMs = 0L
    }

    private fun initializeMinter(context: SmartTubeContext) {
        clearLocked()
        val start = System.nanoTime()
        fun remaining(): Long = context.remainingMillis().also {
            if (it <= 0) throw IOException("PO_INITIALIZATION_TIMEOUT")
        }

        fun rt(): HiddenWebRuntime = runtime ?: HiddenWebRuntime(app, context.userAgent).also {
            runtime = it
            val bundle = readAsset("smarttube/bgutils.js")
            it.evaluate(bundle + "\n'loaded'", remaining(), context)
        }

        var config = context.pageConfig ?: fetchHomepageConfig(context)
        var challenge = pairedChallenge(config, context) { rt() }
        if (challenge == null) {
            val inner = config.getAsJsonObject("INNERTUBE_CONTEXT")
                ?: throw IOException("PO_NO_CONFIG")
            val body = "{\"context\":${gson.toJson(inner)}," +
                "\"engagementType\":\"ENGAGEMENT_TYPE_UNBOUND\"}"
            val resp = context.post(
                "https://www.youtube.com/youtubei/v1/att/get?prettyPrint=false",
                mapOf(
                    "User-Agent" to listOf(context.userAgent),
                    "Content-Type" to listOf("application/json"),
                ),
                body.toByteArray(Charsets.UTF_8),
            )
            requireResponse(resp, "PO_ATTESTATION")
            challenge = JsonParser.parseString(resp.body).asJsonObject.getAsJsonObject("bgChallenge")
                ?: throw IOException("PO_NO_CHALLENGE")
        }

        val interpRaw = challenge.getAsJsonObject("interpreterUrl")
            ?.get("privateDoNotAccessOrElseTrustedResourceUrlWrappedValue")?.asString
            ?: throw IOException("PO_NO_CHALLENGE")
        val interpUrl = if (interpRaw.startsWith("//")) "https:$interpRaw" else interpRaw
        val uri = URI(interpUrl)
        if (uri.scheme != "https" ||
            uri.host !in setOf("www.youtube.com", "www.google.com", "www.gstatic.com")
        ) {
            throw IOException("PO_INTERPRETER_ORIGIN")
        }
        val program = context.get(interpUrl, mapOf("User-Agent" to listOf(context.userAgent)))
        requireResponse(program, "PO_INTERPRETER")

        rt().evaluate(
            "globalThis.yt={config_:${gson.toJson(stripChallengeMarkers(config))}};\n" +
                program.body + "\n'loaded'",
            remaining(),
            context,
        )
        val snapshot = rt().evaluate(
            "WebPo.snapshot(${gson.toJson(challenge)})",
            remaining(),
            context,
        )

        val headers = mapOf(
            "User-Agent" to listOf(context.userAgent),
            "Content-Type" to listOf("application/json+protobuf"),
            "x-goog-api-key" to listOf("AIzaSyDy" + "T5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw"),
            "x-user-agent" to listOf("grpc-web-javascript/0.1"),
        )
        val genBody = gson.toJson(listOf("O43z0dpjhgX20SCx4KAo", snapshot))
        val genResp = context.post(
            "https://www.youtube.com/api/jnn/v1/GenerateIT",
            headers,
            genBody.toByteArray(Charsets.UTF_8),
        )
        requireResponse(genResp, "PO_INTEGRITY")
        val integrity = parseIntegrity(genResp.body)
        val integrityJson = JsonObject().apply {
            addProperty("integrityToken", integrity.token)
            addProperty("estimatedTtlSecs", integrity.ttlSecs)
            addProperty("mintRefreshThreshold", integrity.refreshThresholdSecs)
        }
        rt().evaluate("WebPo.initialize(${gson.toJson(integrityJson)})", remaining(), context)

        scope = context.scope
        expiresAtMs = System.currentTimeMillis() + integrity.ttlSecs * 1000
        refreshAtMs = expiresAtMs - maxOf(30_000L, integrity.refreshThresholdSecs * 1000)
        Log.d(TAG, "minter initialized in ${TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - start)}ms")
    }

    private fun pairedChallenge(
        config: JsonObject,
        context: SmartTubeContext,
        runtime: () -> HiddenWebRuntime,
    ): JsonObject? {
        config.getAsJsonObject("_BG_CHALLENGE")?.let { return it }
        val raw = config.get("_BG_CHALLENGE_RAW")?.takeIf { it.isJsonPrimitive }?.asString
            ?: return null
        val parsed = runtime().evaluate(
            "WebPo.challenge(${gson.toJson(raw)})",
            context.remainingMillis(),
            context,
        )
        return runCatching {
            JsonParser.parseString(parsed).takeIf { it.isJsonObject }?.asJsonObject
        }.getOrNull()
    }

    private fun fetchHomepageConfig(context: SmartTubeContext): JsonObject {
        val page = context.get(
            "https://www.youtube.com/",
            mapOf("User-Agent" to listOf(context.userAgent)),
        )
        requireResponse(page, "PO_PAGE")
        return parseYoutubePageConfig(page.body)
    }

    private fun stripChallengeMarkers(config: JsonObject): JsonObject {
        val copy = JsonParser.parseString(gson.toJson(config)).asJsonObject
        copy.remove("_BG_CHALLENGE")
        copy.remove("_BG_CHALLENGE_RAW")
        return copy
    }

    private fun requireResponse(response: SmartHttpResponse, stage: String) {
        if (response.code != 200) throw IOException("${stage}_HTTP_${response.code}")
    }

    private data class Integrity(val token: String, val ttlSecs: Long, val refreshThresholdSecs: Long)

    private fun parseIntegrity(body: String): Integrity {
        try {
            val data = JsonParser.parseString(body).asJsonArray
            fun item(index: Int) =
                if (index < data.size()) data.get(index).takeUnless { it.isJsonNull } else null
            val token = item(0)?.takeIf { it.isJsonPrimitive }?.asString?.takeIf { it.isNotBlank() }
                ?: throw IOException("PO_INVALID_INTEGRITY")
            val ttl = item(1)?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asLong
                ?.takeIf { it in 1..(Long.MAX_VALUE / 1000) }
                ?: throw IOException("PO_INVALID_INTEGRITY")
            val threshold = item(2)?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }
                ?.asLong?.coerceAtLeast(0) ?: 0
            return Integrity(token, ttl, threshold)
        } catch (failure: RuntimeException) {
            throw IOException("PO_INVALID_INTEGRITY", failure)
        }
    }

    private fun readAsset(path: String): String =
        app.assets.open(path).bufferedReader().use { it.readText() }

    private companion object {
        const val TAG = "SmartTubePoToken"
    }
}
