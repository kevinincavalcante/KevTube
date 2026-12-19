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
    val marker = "ytcfg.set("
    val start = html.indexOf(marker)
    if (start < 0) return null
    var depth = 0
    var inString = false
    var escaped = false
    for (i in start + marker.length until html.length) {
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
                if (depth == 0) {
                    return runCatching {
                        JsonParser.parseString(html.substring(start + marker.length, i + 1)).asJsonObject
                    }.getOrNull()
                }
            }
        }
    }
    return null
}
