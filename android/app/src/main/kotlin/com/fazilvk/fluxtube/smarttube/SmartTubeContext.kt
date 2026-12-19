package com.fazilvk.fluxtube.smarttube

import com.google.gson.JsonObject
import com.google.gson.JsonParser
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.GZIPInputStream

/** HTTP response snapshot used by the solver/minter bridges. */
data class SmartHttpResponse(val code: Int, val body: String, val headers: Map<String, String>) {
    fun header(name: String): String? =
        headers.entries.firstOrNull { it.key.equals(name, true) }?.value
}

/**
 * Minimal execution context for the SmartTube bridges (cipher solver and
 * PoToken minter): synchronous HTTP through a shared OkHttp client, a
 * cooperative deadline, and the anonymous session identity (visitorData,
 * desktop UA, parsed youtube.com page config) they share.
 */
class SmartTubeContext(
    val client: OkHttpClient,
    val visitorData: String,
    val userAgent: String,
    val pageConfig: JsonObject? = null,
    deadlineNanos: Long = System.nanoTime() + TimeUnit.SECONDS.toNanos(60),
) {
    private val deadline = AtomicLong(deadlineNanos)

    val scope: String get() = visitorData

    fun withTimeLimit(timeoutMs: Long): SmartTubeContext = SmartTubeContext(
        client = client,
        visitorData = visitorData,
        userAgent = userAgent,
        pageConfig = pageConfig,
        deadlineNanos = minOf(deadline.get(), System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)),
    )

    fun remainingMillis(): Long =
        TimeUnit.NANOSECONDS.toMillis(deadline.get() - System.nanoTime()).coerceAtLeast(0)

    fun check() {
        if (Thread.currentThread().isInterrupted) throw IOException("INTERRUPTED")
        if (System.nanoTime() > deadline.get()) throw IOException("DEADLINE_EXCEEDED")
    }

    fun get(url: String, headers: Map<String, List<String>> = emptyMap()): SmartHttpResponse =
        execute("GET", url, headers, null)

    fun post(url: String, headers: Map<String, List<String>>, body: ByteArray): SmartHttpResponse =
        execute("POST", url, headers, body)

    private fun execute(
        method: String,
        url: String,
        headers: Map<String, List<String>>,
        body: ByteArray?,
    ): SmartHttpResponse {
        check()
        val builder = Request.Builder().url(url)
        for ((name, values) in headers) {
            for (value in values) builder.header(name, value)
        }
        if (method == "POST") {
            // An explicit Content-Type header from the caller wins over the
            // body's media type (the GenerateIT integrity call relies on it).
            val hasContentType = headers.keys.any { it.equals("Content-Type", true) }
            val mediaType = if (hasContentType) null else "application/json".toMediaTypeOrNull()
            builder.post((body ?: ByteArray(0)).toRequestBody(mediaType))
        }
        client.newCall(builder.build()).execute().use { response ->
            var bytes = response.body?.bytes() ?: ByteArray(0)
            if (response.header("Content-Encoding").equals("gzip", true)) {
                bytes = GZIPInputStream(bytes.inputStream()).use { input ->
                    val out = ByteArrayOutputStream()
                    input.copyTo(out)
                    out.toByteArray()
                }
            }
            val headerMap = response.headers.toMultimap().mapValues { it.value.joinToString(", ") }
            return SmartHttpResponse(response.code, bytes.toString(Charsets.UTF_8), headerMap)
        }
    }
}

/** Extracts and parses the `ytcfg.set({...})` object from a youtube.com page. */
fun parseYtcfgObject(html: String): JsonObject? {
    val payloads = extractBracedPayloads(html, Regex("""ytcfg\.set\(\s*\{"""))
    val first = payloads.firstOrNull() ?: return null
    return runCatching { JsonParser.parseString(first).asJsonObject }.getOrNull()
}

/** Index of the `}` matching the `{` at [openIndex], respecting JSON strings. */
private fun matchingBraceEnd(html: String, openIndex: Int): Int? {
    var depth = 0
    var inString = false
    var escaped = false
    for (i in openIndex until html.length) {
        val c = html[i]
        if (inString) {
            if (escaped) {
                escaped = false
            } else if (c == '\\') {
                escaped = true
            } else if (c == '"') {
                inString = false
            }
            continue
        }
        when (c) {
            '"' -> inString = true
            '{' -> depth++
            '}' -> {
                depth--
                if (depth == 0) return i
            }
        }
    }
    return null
}

/**
 * Captures every balanced `{...}` payload following [marker] (the marker
 * regex must end with the opening brace), mirroring LiTube's page parsing:
 * youtube.com splits its config across several `ytcfg.set({...})` calls
 * and puts the BotGuard challenge in `window.ytAtN({...})`.
 */
fun extractBracedPayloads(html: String, marker: Regex): List<String> {
    val out = mutableListOf<String>()
    for (match in marker.findAll(html)) {
        val open = match.range.last
        val end = matchingBraceEnd(html, open) ?: continue
        out.add(html.substring(open, end + 1))
    }
    return out
}

/**
 * Merges every `ytcfg.set({...})` payload on the page into one config
 * object and folds in the `window.ytAtN` BotGuard challenge (as
 * `_BG_CHALLENGE`, or `_BG_CHALLENGE_RAW` when it is not plain JSON).
 */
fun parseYoutubePageConfig(html: String): JsonObject {
    val merged = LinkedHashMap<String, com.google.gson.JsonElement>()
    for (payload in extractBracedPayloads(html, Regex("""ytcfg\.set\(\s*\{"""))) {
        val obj = runCatching { JsonParser.parseString(payload).asJsonObject }.getOrNull()
            ?: continue
        for ((key, value) in obj.entrySet()) merged[key] = value
    }
    val config = JsonObject()
    for ((key, value) in merged) config.add(key, value)

    val rawChallenge = extractBracedPayloads(html, Regex("""window\.ytAtN\(\s*\{"""))
        .firstOrNull()
    if (rawChallenge != null && rawChallenge.length <= 256 * 1024) {
        val challenge = runCatching {
            JsonParser.parseString(rawChallenge).asJsonObject
        }.getOrNull()?.getAsJsonObject("R")?.getAsJsonObject("bgChallenge")
        if (challenge != null && challenge.size() > 0) {
            config.add("_BG_CHALLENGE", challenge)
        } else {
            config.addProperty("_BG_CHALLENGE_RAW", rawChallenge)
        }
    }
    return config
}
