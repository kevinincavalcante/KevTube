package com.fazilvk.fluxtube.grayjay

import android.util.Log
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import okhttp3.Headers
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.TimeUnit

/**
 * Authenticated YouTube InnerTube client backed by the cookies captured in
 * [GrayJayAuthStore] during FUTO login. Uses standard `SAPISIDHASH` signing
 * (same mechanism as YouTube web / LiTube) for:
 * - Reading private playlists (including `WL` / Watch Later)
 * - Adding/removing videos in `WL` and user playlists
 * - Creating new playlists
 * - Subscribing / unsubscribing channels
 */
class GrayJayAccountClient(
    private val authStore: GrayJayAuthStore,
) {
    private val gson = Gson()
    private val jsonMediaType = "application/json; charset=utf-8".toMediaType()
    private val httpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(25, TimeUnit.SECONDS)
        .writeTimeout(25, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    fun getAuthenticatedPlaylist(playlistId: String): String {
        val cleanId = playlistId.removePrefix("VL").trim()
        val browseId = "VL$cleanId"
        val body = baseContext().apply {
            addProperty("browseId", browseId)
        }
        val root = postInnerTube("browse", body)

        val header = findFirstObject(root, "playlistHeaderRenderer")
            ?: findFirstObject(root, "playlistSidebarPrimaryInfoRenderer")
        val metadata = findFirstObject(root, "playlistMetadataRenderer")
        val pageHeader = findFirstObject(root, "pageHeaderViewModel")

        val title = readText(header?.get("title"))
            ?: readText(pageHeader?.getAsJsonObject("title")?.getAsJsonObject("dynamicTextViewModel")?.get("text"))
            ?: pageHeader?.getAsJsonObject("title")?.getAsJsonObject("dynamicTextViewModel")?.getAsJsonObject("text")?.get("content")?.asString
            ?: metadata?.get("title")?.asString
            ?: if (cleanId == "WL") "Watch Later" else cleanId
        val uploader = readText(header?.get("ownerText"))
            ?: readText(header?.get("ownerName"))
        val uploaderUrl = header
            ?.getAsJsonObject("ownerEndpoint")
            ?.getAsJsonObject("browseEndpoint")
            ?.get("browseId")
            ?.asString
            ?.let { "https://www.youtube.com/channel/$it" }
        val thumb = bestThumbnail(header?.getAsJsonObject("playlistHeaderBanner"))
            ?: bestThumbnail(header?.getAsJsonObject("thumbnail"))

        val videoRenderers = ArrayList<JsonObject>()
        collectObjects(root, "playlistVideoRenderer", videoRenderers)

        val videos = JsonArray()
        for (vr in videoRenderers) {
            val videoId = vr.get("videoId")?.asString?.takeIf { it.length == 11 } ?: continue
            val vTitle = readText(vr.get("title")) ?: continue
            val vThumb = bestThumbnail(vr.getAsJsonObject("thumbnail"))
                ?: "https://i.ytimg.com/vi/$videoId/hqdefault.jpg"
            val vUploader = readText(vr.get("shortBylineText"))
            val vUploaderId = vr.getAsJsonObject("shortBylineText")
                ?.getAsJsonArray("runs")
                ?.firstOrNull()
                ?.asJsonObject
                ?.getAsJsonObject("navigationEndpoint")
                ?.getAsJsonObject("browseEndpoint")
                ?.get("browseId")
                ?.asString
            val durationSec = vr.get("lengthSeconds")?.asString?.toIntOrNull()
                ?: parseDurationText(readText(vr.get("lengthText")))
                ?: -1
            val vObj = JsonObject().apply {
                addProperty("url", "https://www.youtube.com/watch?v=$videoId")
                addProperty("name", vTitle)
                addProperty("thumbnailUrl", vThumb)
                addProperty("type", "STREAM")
                if (vUploader != null) addProperty("uploaderName", vUploader)
                if (vUploaderId != null) {
                    addProperty("uploaderUrl", "https://www.youtube.com/channel/$vUploaderId")
                }
                addProperty("duration", durationSec)
                addProperty("viewCount", -1)
            }
            videos.add(vObj)
        }

        val countFromHeader = readText(header?.get("numVideosText"))
            ?.filter { it.isDigit() }
            ?.toIntOrNull()
        val streamCount = countFromHeader ?: videos.size()

        val result = JsonObject().apply {
            addProperty("id", cleanId)
            addProperty("name", title)
            if (thumb != null) addProperty("thumbnailUrl", thumb)
            if (uploader != null) addProperty("uploaderName", uploader)
            if (uploaderUrl != null) addProperty("uploaderUrl", uploaderUrl)
            addProperty("streamCount", streamCount)
            add("videos", videos)
        }
        Log.d(TAG, "getAuthenticatedPlaylist($cleanId) -> title='$title', videos=${videos.size()}")
        return gson.toJson(result)
    }

    fun editPlaylistVideo(playlistId: String, videoId: String, add: Boolean): Boolean {
        val cleanId = playlistId.removePrefix("VL").trim()
        val action = JsonObject().apply {
            if (add) {
                addProperty("action", "ACTION_ADD_VIDEO")
                addProperty("addedVideoId", videoId)
            } else {
                addProperty("action", "ACTION_REMOVE_VIDEO_BY_VIDEO_ID")
                addProperty("removedVideoId", videoId)
            }
        }
        val body = baseContext().apply {
            addProperty("playlistId", cleanId)
            add("actions", JsonArray().apply { add(action) })
        }
        val root = postInnerTube("browse/edit_playlist", body)
        val status = root.get("status")?.asString
        val ok = status == null || status.equals("STATUS_SUCCEEDED", ignoreCase = true)
        Log.d(TAG, "editPlaylistVideo($cleanId, $videoId, add=$add) -> ok=$ok status=$status")
        return ok
    }

    fun createPlaylist(title: String, firstVideoId: String?): String {
        val body = baseContext().apply {
            addProperty("title", title)
            addProperty("privacyStatus", "PRIVATE")
            if (!firstVideoId.isNullOrBlank()) {
                add("videoIds", JsonArray().apply { add(firstVideoId) })
            }
        }
        val root = postInnerTube("playlist/create", body)
        val playlistId = root.get("playlistId")?.asString
            ?: throw IOException("No playlistId returned by YouTube")
        Log.d(TAG, "createPlaylist('$title') -> $playlistId")
        return playlistId
    }

    fun setSubscribed(channelId: String, subscribe: Boolean): Boolean {
        val endpoint = if (subscribe) "subscription/subscribe" else "subscription/unsubscribe"
        val body = baseContext().apply {
            add("channelIds", JsonArray().apply { add(channelId) })
        }
        postInnerTube(endpoint, body)
        Log.d(TAG, "setSubscribed($channelId, subscribe=$subscribe) OK")
        return true
    }

    /**
     * Fetches YouTube's official notification inbox using Web cookies +
     * `SAPISIDHASH` (the TV OAuth2 client is refused this endpoint),
     * matching MeeTube's `MobileNotificationsActivity`.
     */
    fun getNotifications(ctoken: String? = null): String {
        if (!authStore.isLoggedIn()) {
            return gson.toJson(
                JsonObject().apply {
                    addProperty("needsWebLogin", true)
                    add("items", JsonArray())
                },
            )
        }
        val body = baseContext().apply {
            if (ctoken.isNullOrBlank()) {
                addProperty(
                    "notificationsMenuRequestType",
                    "NOTIFICATIONS_MENU_REQUEST_TYPE_INBOX",
                )
            } else {
                addProperty("ctoken", ctoken)
            }
        }
        val root = postInnerTube("notification/get_notification_menu", body)
        val items = JsonArray()
        var nextToken: String? = null

        fun walk(node: JsonElement?) {
            if (node == null || node.isJsonNull) return
            if (node.isJsonArray) {
                for (el in node.asJsonArray) walk(el)
                return
            }
            if (!node.isJsonObject) return
            val obj = node.asJsonObject
            val renderer = obj.get("notificationRenderer")?.takeIf { it.isJsonObject }?.asJsonObject
            if (renderer != null) {
                parseNotification(renderer)?.let { items.add(it) }
                return
            }
            if (nextToken == null && obj.has("ctoken") && obj.get("ctoken").isJsonPrimitive) {
                val candidate = obj.get("ctoken").asString.trim()
                if (candidate.isNotEmpty() && candidate != ctoken) {
                    nextToken = candidate
                }
            }
            for ((_, v) in obj.entrySet()) walk(v)
        }

        walk(root)
        return gson.toJson(
            JsonObject().apply {
                addProperty("needsWebLogin", false)
                add("items", items)
                if (!nextToken.isNullOrBlank()) addProperty("nextToken", nextToken)
            },
        )
    }

    private fun parseNotification(renderer: JsonObject): JsonObject? {
        val message = readText(renderer.get("shortMessage")) ?: return null
        val notificationId = renderer.get("notificationId")?.takeIf { it.isJsonPrimitive }?.asString
        val timeText = readText(renderer.get("sentTimeText")).orEmpty()
        val avatar = bestThumbnail(renderer.getAsJsonObject("thumbnail"))
        val thumb = bestThumbnail(renderer.getAsJsonObject("videoThumbnail"))
        val unread = renderer.get("read")?.takeIf { it.isJsonPrimitive }?.asBoolean == false
        val recordParams = findFirstObject(renderer, "recordNotificationInteractionsEndpoint")
            ?.get("serializedInteractionsRequest")?.takeIf { it.isJsonPrimitive }?.asString
            ?: renderer.get("serializedRecordInteractionsRequest")?.takeIf { it.isJsonPrimitive }?.asString

        val endpoint = renderer.getAsJsonObject("navigationEndpoint")
        var videoId: String? = null
        var postChannelId: String? = null
        var postId: String? = null
        var isComment = false
        var webUrl = ""

        if (endpoint != null) {
            val watch = endpoint.getAsJsonObject("watchEndpoint")
                ?: endpoint.getAsJsonObject("reelWatchEndpoint")
            if (watch != null) {
                videoId = watch.get("videoId")?.takeIf { it.isJsonPrimitive }?.asString
            }
            val inbox = endpoint.getAsJsonObject("getCommentsFromInboxCommand")
            if (inbox != null) {
                isComment = true
                if (videoId.isNullOrBlank()) {
                    videoId = inbox.get("videoId")?.takeIf { it.isJsonPrimitive }?.asString
                }
                if (videoId.isNullOrBlank()) {
                    postChannelId = inbox.get("externalChannelId")?.takeIf { it.isJsonPrimitive }?.asString
                    postId = inbox.get("postId")?.takeIf { it.isJsonPrimitive }?.asString
                }
            }
            webUrl = endpoint.getAsJsonObject("commandMetadata")
                ?.getAsJsonObject("webCommandMetadata")
                ?.get("url")?.takeIf { it.isJsonPrimitive }?.asString.orEmpty()
        }

        val lower = message.lowercase(Locale.ROOT)
        val isMention = lower.contains("mentioned you") ||
            lower.contains("mencionou você") ||
            lower.contains("mencionou voce") ||
            lower.contains("@you") ||
            lower.contains("@você")
        isComment = isComment || isMention ||
            webUrl.contains("lc=") ||
            lower.contains("comment") ||
            lower.contains("coment") ||
            lower.contains("replied") ||
            lower.contains("respond")

        if (videoId.isNullOrBlank() && postChannelId.isNullOrBlank()) {
            val commMatch = Regex("^/channel/(UC[\\w-]{22})/(?:community|posts)\\?lb=([\\w-]+)").find(webUrl)
            if (commMatch != null) {
                postChannelId = commMatch.groupValues[1]
                postId = commMatch.groupValues[2]
            } else if (webUrl.startsWith("/post/")) {
                val postMatch = Regex("^/post/([\\w-]+)").find(webUrl)
                val browseParams = endpoint?.getAsJsonObject("browseEndpoint")
                    ?.get("params")?.takeIf { it.isJsonPrimitive }?.asString
                if (postMatch != null && !browseParams.isNullOrBlank()) {
                    runCatching {
                        val decoded = java.net.URLDecoder.decode(browseParams, "UTF-8")
                        val bytes = android.util.Base64.decode(decoded, android.util.Base64.URL_SAFE)
                        val asText = String(bytes, Charsets.ISO_8859_1)
                        val ch = Regex("UC[\\w-]{22}").find(asText)?.value
                        if (ch != null) {
                            postChannelId = ch
                            postId = postMatch.groupValues[1]
                        }
                    }
                }
            }
        }

        val commentId = Regex("[?&]lc=([\\w.-]+)").find(webUrl)?.groupValues?.get(1)
            ?: endpoint?.getAsJsonObject("getCommentsFromInboxCommand")
                ?.get("commentId")?.takeIf { it.isJsonPrimitive }?.asString

        return JsonObject().apply {
            if (!notificationId.isNullOrBlank()) addProperty("notificationId", notificationId)
            if (!recordParams.isNullOrBlank()) addProperty("recordParams", recordParams)
            if (!commentId.isNullOrBlank()) addProperty("commentId", commentId)
            addProperty("text", message)
            addProperty("time", timeText)
            if (!avatar.isNullOrBlank()) addProperty("avatar", avatar)
            if (!thumb.isNullOrBlank()) addProperty("thumb", thumb)
            addProperty("unread", unread)
            addProperty("comment", isComment)
            addProperty("mention", isMention)
            if (!videoId.isNullOrBlank()) addProperty("videoId", videoId)
            if (!postChannelId.isNullOrBlank()) addProperty("postChannelId", postChannelId)
            if (!postId.isNullOrBlank()) addProperty("postId", postId)
        }
    }

    /**
     * Best-effort server-side interaction ping so YouTube marks the item read
     * when the renderer provided a `serializedInteractionsRequest` token.
     */
    fun markNotificationRead(recordParams: String?): Boolean {
        if (!authStore.isLoggedIn() || recordParams.isNullOrBlank()) return false
        return runCatching {
            val body = baseContext().apply {
                addProperty("serializedRecordNotificationInteractionsRequest", recordParams)
            }
            postInnerTube("notification/record_interactions", body)
            true
        }.getOrDefault(false)
    }

    /**
     * Sends a message into a live stream's chat using Web cookies +
     * `SAPISIDHASH` (same auth mechanism as MeeTube's `LiveChatSheet`).
     */
    fun sendLiveChatMessage(videoId: String, text: String): String {
        val clean = text.trim()
        if (clean.isEmpty()) {
            return gson.toJson(JsonObject().apply {
                addProperty("ok", false)
                addProperty("error", "Mensagem vazia")
            })
        }
        if (!authStore.isLoggedIn()) {
            return gson.toJson(JsonObject().apply {
                addProperty("ok", false)
                addProperty("needsWebLogin", true)
                addProperty("error", "Conecte sua conta Web (YouTube) para enviar no chat")
            })
        }
        return runCatching {
            val nextBody = baseContext().apply {
                addProperty("videoId", videoId)
            }
            val nextRoot = postInnerTubeWithRetry("next", nextBody)
            val visitorData = nextRoot.getAsJsonObject("responseContext")
                ?.get("visitorData")?.takeIf { it.isJsonPrimitive }?.asString

            var sendParams = findFirstObject(nextRoot, "sendLiveChatMessageEndpoint")
                ?.get("params")?.takeIf { it.isJsonPrimitive }?.asString

            if (sendParams.isNullOrBlank()) {
                val liveChatCont = findFirstObject(nextRoot, "liveChatRenderer")
                    ?.getAsJsonArray("continuations")
                    ?.firstOrNull()?.asJsonObject
                    ?.let {
                        it.getAsJsonObject("reloadContinuationData")?.get("continuation")?.asString
                            ?: it.getAsJsonObject("invalidationContinuationData")?.get("continuation")?.asString
                            ?: it.getAsJsonObject("timedContinuationData")?.get("continuation")?.asString
                    }
                if (!liveChatCont.isNullOrBlank()) {
                    val chatBody = baseContext().apply {
                        if (!visitorData.isNullOrBlank()) {
                            getAsJsonObject("context")?.getAsJsonObject("client")
                                ?.addProperty("visitorData", visitorData)
                        }
                        addProperty("continuation", liveChatCont)
                    }
                    val chatRoot = postInnerTubeWithRetry(
                        "live_chat/get_live_chat",
                        chatBody,
                        visitorData = visitorData,
                    )
                    sendParams = findFirstObject(chatRoot, "sendLiveChatMessageEndpoint")
                        ?.get("params")?.takeIf { it.isJsonPrimitive }?.asString
                    if (sendParams.isNullOrBlank()) {
                        val chatText = chatRoot.toString().lowercase(Locale.US)
                        val restricted = findFirstObject(chatRoot, "liveChatRestrictedParticipationRenderer") != null ||
                            chatText.contains("members-only") ||
                            chatText.contains("only members") ||
                            chatText.contains("apenas para membros") ||
                            chatText.contains("somente membros") ||
                            chatText.contains("sponsoronly")
                        if (restricted) {
                            throw IOException("Este chat é exclusivo para membros do canal.")
                        }
                    }
                }
            }

            if (sendParams.isNullOrBlank()) {
                // Fallback: fetch the popout live_chat HTML (with Web cookies)
                // and read sendLiveChatMessageEndpoint.params directly.
                sendParams = fetchLiveChatSendParamsFromPage(videoId)
            }

            if (sendParams.isNullOrBlank()) {
                throw IOException("Sessão Web não liberou envio neste chat (verifique se está logado ou se o chat está ativo)")
            }

            val sendBody = baseContext().apply {
                if (!visitorData.isNullOrBlank()) {
                    getAsJsonObject("context")?.getAsJsonObject("client")
                        ?.addProperty("visitorData", visitorData)
                }
                addProperty("params", sendParams)
                addProperty("clientMessageId", java.util.UUID.randomUUID().toString())
                add(
                    "richMessage",
                    JsonObject().apply {
                        add(
                            "textSegments",
                            JsonArray().apply {
                                add(JsonObject().apply { addProperty("text", clean.take(200)) })
                            },
                        )
                    },
                )
            }
            postInnerTubeWithRetry(
                "live_chat/send_message",
                sendBody,
                visitorData = visitorData,
            )
            gson.toJson(JsonObject().apply { addProperty("ok", true) })
        }.getOrElse { err ->
            val msg = err.message ?: "Falha ao enviar mensagem"
            val needsWebLogin = msg.contains("Not logged in", ignoreCase = true) ||
                msg.contains("HTTP 401") ||
                msg.contains("HTTP 403") ||
                msg.contains("Cookies Web ausentes", ignoreCase = true)
            Log.w(TAG, "sendLiveChatMessage($videoId) failed: $msg")
            gson.toJson(JsonObject().apply {
                addProperty("ok", false)
                if (needsWebLogin) addProperty("needsWebLogin", true)
                addProperty("error", msg)
            })
        }
    }

    private fun fetchLiveChatSendParamsFromPage(videoId: String): String? {
        return runCatching {
            val url = "https://www.youtube.com/live_chat?is_popout=1&v=$videoId"
            val headersBuilder = Headers.Builder()
                .add("User-Agent", DESKTOP_UA)
                .add("Accept-Language", "pt-BR,pt;q=0.9,en-US;q=0.8,en;q=0.7")
                .add("Referer", "https://www.youtube.com/watch?v=$videoId")
            authStore.attachCookiesAndAuth(
                clientId = "account",
                url = url,
                useAuth = false,
                headersBuilder = headersBuilder,
                existingHeaderNames = setOf("referer"),
            )
            if (headersBuilder["Cookie"].isNullOrBlank()) {
                throw IOException("Cookies Web ausentes — entre na conta Google (Web)")
            }
            val request = Request.Builder()
                .url(url)
                .headers(headersBuilder.build())
                .get()
                .build()
            httpClient.newCall(request).execute().use { response ->
                if (!response.isSuccessful) {
                    throw IOException("live_chat page HTTP ${response.code}")
                }
                val html = response.body?.string().orEmpty()
                val match = Regex("\"sendLiveChatMessageEndpoint\"\\s*:\\s*\\{\\s*\"params\"\\s*:\\s*\"([^\"]+)\"")
                    .find(html)
                val found = match?.groupValues?.getOrNull(1)
                if (found.isNullOrBlank()) {
                    val lower = html.lowercase(Locale.US)
                    if (lower.contains("members-only") ||
                        lower.contains("apenas para membros") ||
                        lower.contains("somente membros") ||
                        lower.contains("only members")
                    ) {
                        throw IOException("Este chat é exclusivo para membros do canal.")
                    }
                }
                found
            }
        }.onFailure {
            if (it.message?.contains("exclusivo para membros") == true) throw it
            Log.w(TAG, "fetchLiveChatSendParamsFromPage($videoId) failed: ${it.message}")
        }.getOrNull()
    }

    private fun postInnerTubeWithRetry(
        endpoint: String,
        bodyJson: JsonObject,
        visitorData: String? = null,
    ): JsonObject {
        var lastError: Throwable? = null
        for (attempt in 0..1) {
            try {
                return postInnerTube(endpoint, bodyJson, visitorData = visitorData)
            } catch (e: IOException) {
                lastError = e
                val msg = e.message.orEmpty()
                val retryable = msg.contains("HTTP 500") ||
                    msg.contains("HTTP 502") ||
                    msg.contains("HTTP 503") ||
                    msg.contains("HTTP 504")
                if (!retryable || attempt == 1) throw e
                Thread.sleep(600L)
            }
        }
        throw lastError ?: IOException("InnerTube $endpoint failed")
    }

    private fun postInnerTube(
        endpoint: String,
        bodyJson: JsonObject,
        visitorData: String? = null,
    ): JsonObject {
        if (!authStore.isLoggedIn()) {
            throw IOException("Not logged in via FUTO")
        }
        val url = "https://www.youtube.com/youtubei/v1/$endpoint?prettyPrint=false"
        val headersBuilder = Headers.Builder()
            .add("User-Agent", DESKTOP_UA)
            .add("Content-Type", "application/json")
            .add("Origin", "https://www.youtube.com")
            .add("X-Origin", "https://www.youtube.com")
            .add("Referer", "https://www.youtube.com/")
            .add("X-Goog-AuthUser", "0")
            .add("X-YouTube-Client-Name", "1")
            .add("X-YouTube-Client-Version", CLIENT_VERSION)
        if (!visitorData.isNullOrBlank()) {
            headersBuilder.add("X-Goog-Visitor-Id", visitorData)
        }

        authStore.attachCookiesAndAuth(
            clientId = "account",
            url = url,
            useAuth = true,
            headersBuilder = headersBuilder,
            existingHeaderNames = setOf("content-type", "origin", "referer", "authorization"),
        )

        // Always compute a fresh SAPISIDHASH from the current cookies instead
        // of reusing a potentially stale Authorization header saved at login time.
        val cookieHeader = headersBuilder["Cookie"].orEmpty()
        val sapisid = extractCookie(cookieHeader, "SAPISID")
            ?: extractCookie(cookieHeader, "__Secure-3PAPISID")
            ?: extractCookie(cookieHeader, "__Secure-1PAPISID")
        if (!sapisid.isNullOrBlank()) {
            val ts = System.currentTimeMillis() / 1000L
            val hash = sha1Hex("$ts $sapisid https://www.youtube.com")
            headersBuilder.set("Authorization", "SAPISIDHASH ${ts}_$hash")
        } else {
            val fallbackAuth = authStore.getAuthHeader()
            if (!fallbackAuth.isNullOrBlank()) {
                headersBuilder.set("Authorization", fallbackAuth)
            }
        }

        val request = Request.Builder()
            .url(url)
            .headers(headersBuilder.build())
            .post(bodyJson.toString().toRequestBody(jsonMediaType))
            .build()

        httpClient.newCall(request).execute().use { response ->
            val raw = response.body?.string().orEmpty()
            if (!response.isSuccessful) {
                throw IOException("InnerTube $endpoint HTTP ${response.code}: ${raw.take(200)}")
            }
            return JsonParser.parseString(raw).asJsonObject
        }
    }

    private fun baseContext(): JsonObject {
        val locale = Locale.getDefault()
        val lang = locale.language.ifBlank { "pt" }
        val country = locale.country.uppercase(Locale.US).ifBlank { "BR" }
        val hl = if (locale.country.isNotBlank()) "$lang-$country" else lang
        val client = JsonObject().apply {
            addProperty("clientName", "WEB")
            addProperty("clientVersion", CLIENT_VERSION)
            addProperty("hl", hl)
            addProperty("gl", country)
        }
        val context = JsonObject().apply {
            add("client", client)
        }
        return JsonObject().apply {
            add("context", context)
        }
    }

    private fun extractCookie(header: String, name: String): String? {
        for (part in header.split(";")) {
            val trimmed = part.trim()
            val eq = trimmed.indexOf('=')
            if (eq > 0 && trimmed.substring(0, eq).trim() == name) {
                return trimmed.substring(eq + 1).trim()
            }
        }
        return null
    }

    private fun sha1Hex(input: String): String {
        val digest = MessageDigest.getInstance("SHA-1").digest(input.toByteArray(Charsets.UTF_8))
        return buildString(digest.size * 2) {
            for (b in digest) {
                append(String.format(Locale.US, "%02x", b))
            }
        }
    }

    private fun findFirstObject(element: JsonElement?, key: String): JsonObject? {
        if (element == null || element.isJsonNull) return null
        if (element.isJsonObject) {
            val obj = element.asJsonObject
            val hit = obj.get(key)
            if (hit != null && hit.isJsonObject) return hit.asJsonObject
            for ((_, value) in obj.entrySet()) {
                val nested = findFirstObject(value, key)
                if (nested != null) return nested
            }
        } else if (element.isJsonArray) {
            for (item in element.asJsonArray) {
                val nested = findFirstObject(item, key)
                if (nested != null) return nested
            }
        }
        return null
    }

    private fun collectObjects(element: JsonElement?, key: String, out: MutableList<JsonObject>) {
        if (element == null || element.isJsonNull) return
        if (element.isJsonObject) {
            val obj = element.asJsonObject
            val hit = obj.get(key)
            if (hit != null && hit.isJsonObject) out.add(hit.asJsonObject)
            for ((_, value) in obj.entrySet()) {
                collectObjects(value, key, out)
            }
        } else if (element.isJsonArray) {
            for (item in element.asJsonArray) {
                collectObjects(item, key, out)
            }
        }
    }

    private fun readText(el: JsonElement?): String? {
        if (el == null || !el.isJsonObject) return null
        val obj = el.asJsonObject
        obj.get("simpleText")?.asString?.takeIf { it.isNotBlank() }?.let { return it }
        val runs = obj.getAsJsonArray("runs") ?: return null
        val joined = buildString {
            for (r in runs) {
                if (r.isJsonObject) {
                    r.asJsonObject.get("text")?.asString?.let { append(it) }
                }
            }
        }.trim()
        return joined.ifEmpty { null }
    }

    private fun bestThumbnail(container: JsonObject?): String? {
        if (container == null) return null
        val arr = container.getAsJsonArray("thumbnails")
            ?: container.getAsJsonObject("heroPlaylistThumbnailRenderer")
                ?.getAsJsonObject("thumbnail")
                ?.getAsJsonArray("thumbnails")
            ?: return null
        var bestUrl: String? = null
        var bestArea = -1
        for (el in arr) {
            if (!el.isJsonObject) continue
            val o = el.asJsonObject
            val u = o.get("url")?.asString ?: continue
            val w = o.get("width")?.asInt ?: 0
            val h = o.get("height")?.asInt ?: 0
            val area = w * h
            if (area >= bestArea) {
                bestArea = area
                bestUrl = u
            }
        }
        return bestUrl?.let { if (it.startsWith("//")) "https:$it" else it }
    }

    private fun parseDurationText(text: String?): Int? {
        if (text.isNullOrBlank()) return null
        val parts = text.trim().split(":").mapNotNull { it.toIntOrNull() }
        return when (parts.size) {
            2 -> parts[0] * 60 + parts[1]
            3 -> parts[0] * 3600 + parts[1] * 60 + parts[2]
            else -> null
        }
    }

    private companion object {
        const val TAG = "GrayJayAccount"
        const val CLIENT_VERSION = "2.20250115.01.00"
        const val DESKTOP_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
    }
}
