package com.fazilvk.fluxtube.smarttube

import android.content.Context
import android.os.SystemClock
import android.util.Log
import com.google.gson.Gson
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.util.Locale
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingDeque
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * Persistent channel-avatar cache + lazy lookup ported from MeetTube's
 * `ChannelAvatars` (reference/meete/mobile/.../ui/common/ChannelAvatars.java).
 *
 * The TV/YouTube feed tiles often carry no channel avatar. Instead of firing
 * a big synchronous burst during feed loading (which times out on slow
 * connections and gets throttled by YouTube), cards ask for their channel
 * lazily once they are bound and visible. The resolver:
 *  - keeps found avatars forever in SharedPreferences, keyed by channel id
 *    and by lowercased channel name;
 *  - dedupes concurrent lookups and queues them LIFO (visible cards first);
 *  - fetches the card's video page via anonymous MWEB `/next`, which carries
 *    the owner avatar AND the avatars of a dozen related videos (all kept);
 *  - falls back to a channels-only search when the video page didn't answer;
 *  - never caches network failures (so the next bind retries), only a
 *    confirmed "no such channel" for the current run;
 *  - backs off 10 minutes on HTTP 403/429 per endpoint instead of hammering.
 */
class ChannelAvatarResolver(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private val missing = ConcurrentHashMap.newKeySet<String>()
    private val refusedUntil = ConcurrentHashMap<String, Long>()
    private val flights = ConcurrentHashMap<String, CompletableFuture<String?>>()

    private val http = OkHttpClient.Builder()
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(12, TimeUnit.SECONDS)
        .writeTimeout(12, TimeUnit.SECONDS)
        .callTimeout(15, TimeUnit.SECONDS)
        .build()

    private val gson = Gson()
    private val jsonMedia = "application/json; charset=utf-8".toMediaType()

    private class LifoQueue : LinkedBlockingDeque<Runnable>() {
        override fun offer(e: Runnable): Boolean = offerFirst(e)
    }

    private val executor = ThreadPoolExecutor(
        4,
        4,
        30,
        TimeUnit.SECONDS,
        LifoQueue(),
    ) { runnable ->
        Thread(runnable, "KevTubeChannelAvatars").apply { isDaemon = true }
    }

    // --- Cache -----------------------------------------------------------------

    private fun idKey(channelId: String?): String? {
        val id = channelId?.trim().orEmpty()
        return if (id.startsWith("UC")) "id:$id" else null
    }

    private fun nameKey(name: String?): String? {
        val clean = name?.trim().orEmpty()
        return if (clean.isEmpty()) null else "name:${clean.lowercase(Locale.ROOT)}"
    }

    private fun queryKey(id: String?, name: String?): String? =
        id?.takeIf { it.isNotEmpty() }
            ?: name?.trim()?.lowercase(Locale.ROOT)?.takeIf { it.isNotEmpty() }

    /** Cached avatar URL for the channel, or null. Safe on any thread. */
    fun get(channelId: String?, name: String?): String? {
        val key = idKey(channelId) ?: nameKey(name) ?: return null
        val url = prefs.getString(key, null)
        return url?.let(::normalizeAvatarUrl)?.takeIf { it.startsWith("http") }
    }

    /** Persists an avatar URL under both channel id and channel name. */
    fun put(channelId: String?, name: String?, url: String?) {
        val normalized = normalizeAvatarUrl(url.orEmpty())
        if (!normalized.startsWith("http")) return
        val keys = listOfNotNull(idKey(channelId), nameKey(name))
        if (keys.isEmpty()) return
        val editor = prefs.edit()
        var changed = false
        for (key in keys) {
            if (prefs.getString(key, null) != normalized) {
                editor.putString(key, normalized)
                changed = true
            }
        }
        if (changed) editor.apply()
        idKey(channelId)?.removePrefix("id:")?.let { missing.remove(it) }
        name?.trim()?.lowercase(Locale.ROOT)?.takeIf { it.isNotEmpty() }?.let { missing.remove(it) }
    }

    /** Batch-seeds the cache with one SharedPreferences commit. */
    fun seed(entries: List<Triple<String?, String?, String?>>): Int {
        val editor = prefs.edit()
        var changed = false
        var count = 0
        for ((channelId, name, url) in entries) {
            val normalized = normalizeAvatarUrl(url.orEmpty())
            if (!normalized.startsWith("http")) continue
            val keys = listOfNotNull(idKey(channelId), nameKey(name))
            if (keys.isEmpty()) continue
            for (key in keys) {
                if (prefs.getString(key, null) != normalized) {
                    editor.putString(key, normalized)
                    changed = true
                }
            }
            idKey(channelId)?.removePrefix("id:")?.let { missing.remove(it) }
            name?.trim()?.lowercase(Locale.ROOT)?.takeIf { it.isNotEmpty() }?.let { missing.remove(it) }
            count++
        }
        if (changed) editor.apply()
        return count
    }

    // --- Lazy lookup -----------------------------------------------------------

    /**
     * Returns the channel avatar URL: from the persistent cache when present,
     * otherwise a lazy network lookup (video page first, channel search
     * fallback). Returns null when there is no answer right now (network
     * failure / refused); callers may retry on a later bind. Blocking: call
     * from a worker thread.
     */
    fun fetch(channelId: String?, name: String?, videoId: String?): String? {
        val id = channelId?.trim()?.takeIf { it.startsWith("UC") }
        val cleanName = name?.trim()?.takeIf { it.isNotEmpty() }
        val query = queryKey(id, cleanName) ?: return null
        get(id, cleanName)?.let { return it }
        if (missing.contains(query)) return null

        val promise = CompletableFuture<String?>()
        val existing = flights.putIfAbsent(query, promise)
        if (existing != null) {
            return runCatching { existing.get(15, TimeUnit.SECONDS) }.getOrNull()
        }

        var resolved: String? = null
        try {
            val future = executor.submit<String?> { find(id, cleanName, videoId) }
            val result = try {
                future.get(15, TimeUnit.SECONDS)
            } catch (e: Exception) {
                future.cancel(true)
                Log.d(TAG, "lookup $query: no answer (${e.javaClass.simpleName})")
                null
            }
            if (result == null) {
                // Network failure / refused: don't cache a negative answer.
            } else if (result.isEmpty()) {
                missing.add(query)
                Log.d(TAG, "lookup $query: no match")
            } else {
                put(id, cleanName, result)
                resolved = result
                Log.d(TAG, "lookup $query: found $result")
            }
        } finally {
            promise.complete(resolved)
            flights.remove(query, promise)
        }
        return resolved
    }

    /** Worker thread. Empty string = YouTube answered and has no match; null = no answer. */
    private fun find(id: String?, name: String?, videoId: String?): String? {
        get(id, name)?.let { return it }
        if (!videoId.isNullOrBlank()) {
            try {
                val page = mweb("next", JsonObject().apply { addProperty("videoId", videoId) })
                if (page != null) {
                    keepAll(page)
                    val owner = ownerAvatar(page)
                    if (owner != null) {
                        put(id, name, owner)
                        return owner
                    }
                    get(id, name)?.let { return it }
                }
            } catch (e: Exception) {
                Log.w(TAG, "video $videoId: ${e.message}")
            }
        }
        return lookup(id, name)
    }

    /** Channels-only search fallback. Empty string = no match, null = no answer. */
    private fun lookup(id: String?, name: String?): String? {
        val query = id ?: name?.trim().orEmpty()
        if (query.isEmpty()) return null
        val page = mweb(
            "search",
            JsonObject().apply {
                addProperty("query", query)
                addProperty("params", "EgIQAg==") // channels only
            },
        ) ?: return null
        val matched = matchChannelAvatar(page, id, name)
        return matched ?: ""
    }

    // --- Anonymous MWEB requests ----------------------------------------------

    private fun mweb(endpoint: String, fields: JsonObject): JsonObject? {
        val now = SystemClock.elapsedRealtime()
        val refusedAt = refusedUntil[endpoint]
        if (refusedAt != null && now < refusedAt) return null

        val body = JsonObject().apply {
            add(
                "context",
                JsonObject().apply {
                    add(
                        "client",
                        JsonObject().apply {
                            addProperty("clientName", "MWEB")
                            addProperty("clientVersion", "2.20251015.01.00")
                            addProperty("hl", "en")
                        },
                    )
                    add(
                        "user",
                        JsonObject().apply {
                            addProperty("enableSafetyMode", false)
                            addProperty("lockedSafetyMode", false)
                        },
                    )
                },
            )
            for ((key, value) in fields.entrySet()) add(key, value)
        }

        val request = Request.Builder()
            .url("https://www.youtube.com/youtubei/v1/$endpoint?prettyPrint=false")
            .header("Content-Type", "application/json")
            .header("Origin", "https://www.youtube.com")
            .header("Referer", "https://www.youtube.com/")
            .header(
                "User-Agent",
                "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 " +
                    "(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36",
            )
            .post(gson.toJson(body).toRequestBody(jsonMedia))
            .build()

        return try {
            http.newCall(request).execute().use { response ->
                val raw = response.body?.string().orEmpty()
                if (!response.isSuccessful) {
                    Log.w(TAG, "$endpoint: HTTP ${response.code}")
                    if (response.code == 403 || response.code == 429) {
                        refusedUntil[endpoint] =
                            SystemClock.elapsedRealtime() + REFUSED_PAUSE_MS
                    }
                    return null
                }
                runCatching { JsonParser.parseString(raw).asJsonObject }.getOrNull()
            }
        } catch (e: Exception) {
            Log.w(TAG, "$endpoint failed: ${e.message}")
            null
        }
    }

    // --- Response parsing ------------------------------------------------------

    /**
     * Keeps the avatar of every video card under [node]; returns how many were
     * stored. `/next` responses carry the owner channel plus a dozen related
     * cards, so one lookup warms many channels.
     */
    private fun keepAll(root: JsonElement?): Int {
        var count = 0

        fun store(avatar: String?, channelId: String?, channelName: String?) {
            if (avatar.isNullOrBlank() || channelName.isNullOrBlank()) return
            if (idKey(channelId) == null && nameKey(channelName) == null) return
            put(channelId, channelName, avatar)
            count++
        }

        fun visit(node: JsonElement?) {
            if (node == null || node.isJsonNull) return
            if (node.isJsonArray) {
                for (item in node.asJsonArray) visit(item)
                return
            }
            if (!node.isJsonObject) return
            val obj = node.asJsonObject
            var handled = false

            obj.getAsJsonObject("videoWithContextRenderer")?.let { card ->
                handled = true
                val avatar = extractThumbnailUrl(card.get("channelThumbnail"))
                val runs = card.getAsJsonObject("shortBylineText")?.getAsJsonArray("runs")
                if (runs != null && runs.size() == 1) {
                    val run = runs.firstOrNull()?.takeIf { it.isJsonObject }?.asJsonObject
                    val channelId = run?.getAsJsonObject("navigationEndpoint")
                        ?.getAsJsonObject("browseEndpoint")
                        ?.get("browseId")?.takeIf { it.isJsonPrimitive }?.asString
                    store(avatar, channelId, readText(run?.get("text")))
                }
            }

            if (!handled) {
                for (key in VIDEO_RENDERER_KEYS) {
                    val card = obj.getAsJsonObject(key) ?: continue
                    handled = true
                    val avatar = extractThumbnailUrl(card.get("channelThumbnail"))
                        ?: extractThumbnailUrl(
                            card.getAsJsonObject("channelThumbnailSupportedRenderers")
                                ?.getAsJsonObject("channelThumbnailWithLinkRenderer")
                                ?.get("thumbnail"),
                        )
                    val runs = card.getAsJsonObject("shortBylineText")?.getAsJsonArray("runs")
                        ?: card.getAsJsonObject("longBylineText")?.getAsJsonArray("runs")
                        ?: card.getAsJsonObject("ownerText")?.getAsJsonArray("runs")
                    if (runs != null && runs.size() == 1) {
                        val run = runs.firstOrNull()?.takeIf { it.isJsonObject }?.asJsonObject
                        val channelId = run?.getAsJsonObject("navigationEndpoint")
                            ?.getAsJsonObject("browseEndpoint")
                            ?.get("browseId")?.takeIf { it.isJsonPrimitive }?.asString
                        store(avatar, channelId, readText(run?.get("text")))
                    }
                }
            }

            if (!handled) {
                for ((_, value) in obj.entrySet()) visit(value)
            }
        }

        visit(root)
        return count
    }

    /** Owner avatar of a MWEB `/next` page, from either header shape. */
    private fun ownerAvatar(root: JsonObject): String? {
        findFirstObject(root, "videoOwnerRenderer")?.let { owner ->
            extractThumbnailUrl(owner.get("thumbnail"))?.let { return it }
        }
        findFirstObject(root, "videoDescriptionHeaderRenderer")?.let { header ->
            extractThumbnailUrl(header.get("channelThumbnail"))?.let { return it }
        }
        return null
    }

    /**
     * Finds the channel result matching [channelId] (or exact name when no id)
     * in a channel search response. Also stores every listed channel's avatar.
     */
    private fun matchChannelAvatar(root: JsonObject, channelId: String?, name: String?): String? {
        var matched: String? = null

        fun visit(node: JsonElement?) {
            if (node == null || node.isJsonNull) return
            if (node.isJsonArray) {
                for (item in node.asJsonArray) visit(item)
                return
            }
            if (!node.isJsonObject) return
            val obj = node.asJsonObject
            obj.getAsJsonObject("channelRenderer")?.let { channel ->
                val avatar = extractThumbnailUrl(channel.get("thumbnail"))
                val cid = channel.get("channelId")?.takeIf { it.isJsonPrimitive }?.asString
                val cname = readText(channel.get("title"))
                if (!avatar.isNullOrBlank()) {
                    put(cid, cname, avatar)
                    val matches = if (channelId != null) {
                        cid == channelId
                    } else {
                        name != null && cname != null &&
                            cname.trim().equals(name.trim(), ignoreCase = true)
                    }
                    if (matches && matched == null) matched = avatar
                }
                return
            }
            for ((_, value) in obj.entrySet()) visit(value)
        }

        visit(root)
        return matched
    }

    private fun extractThumbnailUrl(node: JsonElement?): String? {
        val obj = node?.takeIf { it.isJsonObject }?.asJsonObject ?: return null
        val arr = obj.getAsJsonArray("thumbnails") ?: obj.getAsJsonArray("sources")
        if (arr != null) {
            var bestUrl: String? = null
            var bestArea = -1L
            for (el in arr) {
                val item = el?.takeIf { it.isJsonObject }?.asJsonObject ?: continue
                val url = item.get("url")?.takeIf { it.isJsonPrimitive }?.asString
                    ?.takeIf { it.isNotBlank() } ?: continue
                val width = item.get("width")?.takeIf { it.isJsonPrimitive }?.asInt ?: 0
                val height = item.get("height")?.takeIf { it.isJsonPrimitive }?.asInt ?: 0
                val area = width.toLong() * height.toLong()
                if (area >= bestArea) {
                    bestArea = area
                    bestUrl = url
                }
            }
            if (bestUrl != null) return normalizeAvatarUrl(bestUrl)
        }
        for (key in listOf("thumbnail", "image", "avatar")) {
            obj.get(key)?.let { child ->
                extractThumbnailUrl(child)?.let { return it }
            }
        }
        return null
    }

    private fun findFirstObject(root: JsonElement?, key: String): JsonObject? {
        if (root == null || root.isJsonNull) return null
        if (root.isJsonArray) {
            for (item in root.asJsonArray) {
                findFirstObject(item, key)?.let { return it }
            }
            return null
        }
        if (!root.isJsonObject) return null
        val obj = root.asJsonObject
        obj.getAsJsonObject(key)?.let { return it }
        for ((_, value) in obj.entrySet()) {
            findFirstObject(value, key)?.let { return it }
        }
        return null
    }

    private fun readText(node: JsonElement?): String? {
        if (node == null || node.isJsonNull) return null
        if (node.isJsonPrimitive) return node.asString
        if (!node.isJsonObject) return null
        val obj = node.asJsonObject
        obj.get("simpleText")?.takeIf { it.isJsonPrimitive }?.asString?.let { return it }
        obj.get("content")?.takeIf { it.isJsonPrimitive }?.asString?.let { return it }
        obj.get("text")?.takeIf { it.isJsonPrimitive }?.asString?.let { return it }
        val runs = obj.getAsJsonArray("runs") ?: return null
        val joined = buildString {
            for (run in runs) {
                val text = run?.takeIf { it.isJsonObject }?.asJsonObject
                    ?.get("text")?.takeIf { it.isJsonPrimitive }?.asString
                if (text != null) append(text)
            }
        }.trim()
        return joined.ifEmpty { null }
    }

    private fun normalizeAvatarUrl(raw: String): String {
        var url = raw.trim()
        if (url.startsWith("//")) url = "https:$url"
        if (url.startsWith("http://")) url = "https://${url.substring(7)}"
        // Request a card-sized image instead of the largest variant.
        return url.replaceFirst(AVATAR_SIZE_REGEX, "=s176-")
    }

    companion object {
        private const val TAG = "ChannelAvatars"
        private const val PREFS = "kevtube_channel_avatars"
        private const val REFUSED_PAUSE_MS = 10 * 60 * 1000L
        private val AVATAR_SIZE_REGEX = Regex("""=s\d+-""")
        private val VIDEO_RENDERER_KEYS = listOf(
            "videoRenderer",
            "compactVideoRenderer",
            "gridVideoRenderer",
        )
    }
}
