package com.fazilvk.fluxtube.newpipe

import com.google.gson.JsonParser
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.schabi.newpipe.extractor.downloader.Downloader
import org.schabi.newpipe.extractor.downloader.Request as ExtractorRequest
import org.schabi.newpipe.extractor.downloader.Response
import org.schabi.newpipe.extractor.exceptions.ReCaptchaException
import java.util.Locale
import java.util.concurrent.TimeUnit

/**
 * Custom OkHttp-based downloader for NewPipe Extractor.
 * Handles HTTP requests needed by the extractor to fetch YouTube data.
 */
class FluxTubeDownloader private constructor(
    private val client: OkHttpClient
) : Downloader() {

    companion object {
        private const val USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

        @Volatile
        private var instance: FluxTubeDownloader? = null

        fun getInstance(): FluxTubeDownloader {
            return instance ?: synchronized(this) {
                instance ?: createInstance().also { instance = it }
            }
        }

        private fun createInstance(): FluxTubeDownloader {
            val client = OkHttpClient.Builder()
                .connectTimeout(30, TimeUnit.SECONDS)
                .readTimeout(30, TimeUnit.SECONDS)
                .writeTimeout(30, TimeUnit.SECONDS)
                .followRedirects(true)
                .followSslRedirects(true)
                .build()

            return FluxTubeDownloader(client)
        }

        /**
         * Initialize the downloader. Call this once at app startup.
         */
        fun init() {
            getInstance()
        }
    }

    override fun execute(request: ExtractorRequest): Response {
        val url = request.url()
        val httpMethod = request.httpMethod()
        val dataToSend = request.dataToSend()
        val headers = request.headers()

        val requestBuilder = Request.Builder()
            .url(url)
            .header("User-Agent", USER_AGENT)

        // Add custom headers
        var hasAcceptLanguage = false
        var existingCookie: String? = null
        val isYouTube = url.contains("youtube.com", ignoreCase = true)
        for ((headerName, headerValueList) in headers) {
            if (headerValueList.isNotEmpty()) {
                val value = headerValueList[0]
                if (headerName.equals("Accept-Language", ignoreCase = true)) {
                    if (isYouTube) continue
                    hasAcceptLanguage = true
                }
                if (headerName.equals("Cookie", ignoreCase = true)) {
                    existingCookie = value
                    continue
                }
                requestBuilder.header(headerName, value)
            }
        }

        // Pin YouTube HTML/API responses to the device locale even when the
        // extractor supplies a default English Accept-Language or PREF cookie.
        val locale = Locale.getDefault()
        val lang = locale.language.ifBlank { "en" }
        val country = locale.country.uppercase(Locale.US).ifBlank { "US" }
        val langTag = if (locale.country.isNotBlank()) "$lang-$country" else lang
        if (isYouTube || !hasAcceptLanguage) {
            requestBuilder.header("Accept-Language", "$langTag,$lang;q=0.9")
        }
        if (isYouTube) {
            val prefCookie = "PREF=hl=$langTag&gl=$country"
            val cookieHeader = when {
                existingCookie.isNullOrBlank() -> prefCookie
                Regex("""(?:^|;\s*)PREF=""").containsMatchIn(existingCookie) ->
                    existingCookie.replace(Regex("""PREF=[^;]*"""), prefCookie)
                else -> "$existingCookie; $prefCookie"
            }
            requestBuilder.header("Cookie", cookieHeader)
        } else if (!existingCookie.isNullOrBlank()) {
            requestBuilder.header("Cookie", existingCookie)
        }

        // Set HTTP method and body
        when (httpMethod) {
            "GET" -> requestBuilder.get()
            "HEAD" -> requestBuilder.head()
            "POST" -> {
                val effectiveBody = if (
                    isYouTube &&
                    url.contains("/youtubei/v1/", ignoreCase = true) &&
                    dataToSend != null &&
                    !lang.equals("en", ignoreCase = true)
                ) {
                    rewriteYoutubeClientHl(dataToSend, langTag)
                } else {
                    dataToSend
                }
                val body = effectiveBody?.toRequestBody() ?: "".toRequestBody()
                requestBuilder.post(body)
            }
            else -> {
                val body = dataToSend?.toRequestBody()
                requestBuilder.method(httpMethod, body)
            }
        }

        val response = client.newCall(requestBuilder.build()).execute()
        val responseCode = response.code

        // Check for reCAPTCHA
        if (responseCode == 429) {
            response.close()
            throw ReCaptchaException("Rate limited by YouTube", url)
        }

        val responseBody = response.body?.string() ?: ""
        val responseHeaders: MutableMap<String, MutableList<String>> = response.headers.toMultimap()
            .mapValues { (_, values) -> values.toMutableList() }
            .toMutableMap()

        val latestUrl = response.request.url.toString()
        val responseMessage = response.message

        response.close()

        return Response(
            responseCode,
            responseMessage,
            responseHeaders,
            responseBody,
            latestUrl
        )
    }

    /**
     * YouTube InnerTube POST endpoints prioritize `context.client.hl` in the
     * JSON body over Accept-Language / PREF cookies. Rewrite it to the device
     * locale tag when the extractor leaves it in English or language-only.
     */
    private fun rewriteYoutubeClientHl(rawBytes: ByteArray, langTag: String): ByteArray {
        return try {
            val text = rawBytes.toString(Charsets.UTF_8)
            val root = JsonParser.parseString(text).asJsonObject
            val client = root.getAsJsonObject("context")?.getAsJsonObject("client")
                ?: return rawBytes
            val currentHl = client.get("hl")?.asString.orEmpty()
            if (currentHl.equals(langTag, ignoreCase = true)) {
                return rawBytes
            }
            client.addProperty("hl", langTag)
            root.toString().toByteArray(Charsets.UTF_8)
        } catch (_: Exception) {
            rawBytes
        }
    }
}
