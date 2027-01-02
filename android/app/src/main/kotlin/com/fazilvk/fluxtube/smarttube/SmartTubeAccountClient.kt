package com.fazilvk.fluxtube.smarttube

import android.util.Log
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.net.URLEncoder
import java.security.SecureRandom
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit

/**
 * Authenticated YouTube TV InnerTube client backed by [SmartTubeTvAuth]
 * (`Authorization: Bearer <access_token>`), mirroring `yuliskov/SmartTube`
 * (`BrowseApiHelper`, `BrowseService2`, `PlaylistApi`, `PlaylistApiHelper`,
 * `ActionsApi`, `ActionsApiHelper`):
 *
 * - Personalized Home feed (`browseId: "default"` + `tv:` continuation)
 * - User playlists (`FEplaylist_aggregation`, with `WL`/`LL` support)
 * - Playlist items including private playlists & `WL` (`VL<id>`)
 * - Check which playlists contain a video (`playlist/get_add_to_playlist`)
 * - Add/remove video in playlist (`browse/edit_playlist`)
 * - Create/delete playlist (`playlist/create`, `playlist/delete` via `WEB`
 *   context with the same Bearer token, matching `PlaylistApiHelper.java`)
 * - User subscriptions (`FEsubscriptions`) & history (`FEhistory`)
 * - Subscribe/unsubscribe channels & like/unlike videos
 */
class SmartTubeAccountClient(
    private val tvAuth: SmartTubeTvAuth,
    private val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(25, TimeUnit.SECONDS)
        .writeTimeout(25, TimeUnit.SECONDS)
        .followRedirects(true)
        .build(),
    private val avatarResolver: ChannelAvatarResolver? = null,
) {
    private val gson = Gson()
    private val jsonMedia = "application/json; charset=utf-8".toMediaType()
    private val channelMetaCache = ConcurrentHashMap<String, ChannelMeta>()
    private val videoMetaCache = ConcurrentHashMap<String, VideoChannelMeta>()
    private val enrichExecutor = Executors.newFixedThreadPool(6)

    private data class ChannelMeta(
        val avatarUrl: String?,
        val isVerified: Boolean,
    )

    private data class VideoChannelMeta(
        val channelId: String?,
        val avatarUrl: String?,
        val isVerified: Boolean,
        val channelName: String?,
    )

    // --- Home feed ------------------------------------------------------------

    /**
     * Fetches one page of the TV OAuth2 personalized Home feed
     * (`browseId: "default"`), returning `{videos: [...], nextPage: "tv:..."}`
     * matching [NewPipeTrendingResp] on the Dart side.
     */
    fun getHomeFeed(continuation: String?): String {
        val rawToken = continuation?.removePrefix(TV_TOKEN_PREFIX)?.takeIf { it.isNotBlank() }
        val body = tvBrowseContext().apply {
            if (rawToken != null) {
                addProperty("continuation", rawToken)
            } else {
                addProperty("browseId", "default")
            }
        }
        val root = postInnerTube("browse", body, useWebClient = false)
        val videos = JsonArray()
        val seen = HashSet<String>()
        collectVideos(root, videos, seen, includeTileVideos = true)
        enrichVideosWithChannelMeta(videos)

        val nextToken = findContinuationToken(root)
            ?.takeIf { it.isNotBlank() && it != rawToken }
            ?.let { "$TV_TOKEN_PREFIX$it" }

        val out = JsonObject().apply {
            add("videos", videos)
            if (nextToken != null) addProperty("nextPage", nextToken)
        }
        Log.d(
            TAG,
            "TV getHomeFeed(cont=${rawToken != null}) -> ${videos.size()} videos, next=${nextToken != null}",
        )
        return gson.toJson(out)
    }

    /**
     * Fetches a personalized YouTube TV topic feed (e.g. `FEtopics_live`,
     * `FEtopics_gaming`, `FEtopics_news`) authenticated via TV OAuth2 — matching
     * MeeTube's `BrowseService2.getLive()` / `getGaming()` / `getNews()`.
     *
     * When [includeSubscribedLive] is true, active live streams (`isLive == true`)
     * from `FEsubscriptions` are fetched best-effort and placed at the top,
     * returning `subscribedLiveCount` so Flutter can render a dedicated header.
     */
    fun getTopicFeed(browseId: String, includeSubscribedLive: Boolean = false): String {
        val videos = JsonArray()
        val seen = HashSet<String>()
        var subscribedLiveCount = 0

        fun itemKey(obj: JsonObject): String? {
            obj.str("videoId")?.takeIf { it.isNotBlank() }?.let { return it }
            obj.str("_videoId")?.takeIf { it.isNotBlank() }?.let { return it }
            val url = obj.str("url")?.takeIf { it.isNotBlank() } ?: return null
            // collectVideos removes "_videoId" and leaves "url" (watch?v=ID or /shorts/ID).
            val vIdx = url.indexOf("v=")
            if (vIdx >= 0) {
                return url.substring(vIdx + 2).substringBefore("&").takeIf { it.isNotBlank() }
            }
            return url.substringAfterLast("/").substringBefore("?").takeIf { it.isNotBlank() }
        }

        if (includeSubscribedLive) {
            runCatching {
                val subsBody = tvBrowseContext().apply {
                    addProperty("browseId", "FEsubscriptions")
                }
                val subsRoot = postInnerTube("browse", subsBody, useWebClient = false)
                val allSubs = JsonArray()
                val subsSeen = HashSet<String>()
                collectVideos(subsRoot, allSubs, subsSeen, includeTileVideos = true)
                for (el in allSubs) {
                    val obj = el.asJsonObject
                    val isLive = obj.get("isLive")?.takeIf { it.isJsonPrimitive }?.asBoolean == true
                    val id = itemKey(obj)
                    if (isLive && !id.isNullOrBlank() && seen.add(id)) {
                        videos.add(obj)
                        subscribedLiveCount++
                    }
                }
            }.onFailure {
                Log.w(TAG, "TV subscribed live supplement failed: ${it.message}")
            }
        }

        val topicBody = tvBrowseContext().apply {
            addProperty("browseId", browseId)
        }
        val topicRoot = postInnerTube("browse", topicBody, useWebClient = false)
        val topicItems = JsonArray()
        val topicSeen = HashSet<String>()
        collectVideos(topicRoot, topicItems, topicSeen, includeTileVideos = true)
        for (el in topicItems) {
            val obj = el.asJsonObject
            val id = itemKey(obj)
            if (!id.isNullOrBlank() && seen.add(id)) {
                videos.add(obj)
            }
        }

        enrichVideosWithChannelMeta(videos)

        val out = JsonObject().apply {
            add("videos", videos)
            addProperty("subscribedLiveCount", subscribedLiveCount)
        }
        Log.d(
            TAG,
            "TV getTopicFeed($browseId) -> total=${videos.size()}, subLive=$subscribedLiveCount",
        )
        return gson.toJson(out)
    }

    // --- Shorts ---------------------------------------------------------------

    /**
     * Shorts feed backed by SmartTube TV OAuth2:
     * - Page 1: combines Shorts from TV `FEsubscriptions` + `default` Home
     *   (matching `smarttube-ref` `BrowseService2.getShortsTV()`), PLUS a
     *   seedless `reel/reel_item_watch` -> `reel/reel_watch_sequence` batch
     *   so even a brand-new account with 0 subscriptions gets a rich,
     *   infinite Shorts feed instead of 1 random video with no next page.
     * - Page 2+: walks `reel/reel_watch_sequence` using the `tv:`-prefixed
     *   continuation token.
     */
    fun getShorts(continuation: String?): String {
        val rawToken = continuation?.removePrefix(TV_TOKEN_PREFIX)?.takeIf { it.isNotBlank() }
        val videos = JsonArray()
        val seen = HashSet<String>()
        var nextContinuation: String? = null

        if (rawToken != null) {
            nextContinuation = fetchReelSequence(rawToken, videos, seen)
        } else {
            // 1) Personalized Shorts from TV Subscriptions & TV Home (best-effort)
            for (browseId in listOf("FEsubscriptions", "default")) {
                runCatching {
                    val body = tvBrowseContext().apply {
                        addProperty("browseId", browseId)
                    }
                    val root = postInnerTube("browse", body, useWebClient = false)
                    collectShortsOnly(root, videos, seen)
                }.onFailure {
                    Log.w(TAG, "TV Shorts browse($browseId) failed: ${it.message}")
                }
            }

            // 2) Infinite Shorts sequence via reel_item_watch -> reel_watch_sequence
            runCatching {
                val seedBody = webContext().apply {
                    addProperty("disablePlayerResponse", true)
                    addProperty("inputType", "REEL_WATCH_INPUT_TYPE_SEEDLESS")
                    addProperty("params", "CA8%3D")
                }
                val seedRoot = postInnerTube("reel/reel_item_watch", seedBody, useWebClient = true)
                val firstEndpoint = seedRoot.getAsJsonObject("replacementEndpoint")
                    ?.getAsJsonObject("reelWatchEndpoint")
                parseReelEndpoint(firstEndpoint, seedRoot)?.let { parsed ->
                    val id = parsed.str("_videoId")
                    if (id != null && seen.add(id)) {
                        parsed.remove("_videoId")
                        videos.add(parsed)
                    }
                }
                val seqToken = seedRoot.str("sequenceContinuation")
                    ?: seedRoot.getAsJsonObject("sequenceContinuation")
                        ?.str("continuation")
                    ?: findContinuationToken(seedRoot)
                if (!seqToken.isNullOrBlank()) {
                    nextContinuation = fetchReelSequence(seqToken, videos, seen)
                }
            }.onFailure {
                Log.w(TAG, "TV reel_item_watch seed failed: ${it.message}")
            }
        }

        val nextToken = nextContinuation
            ?.takeIf { it.isNotBlank() && it != rawToken }
            ?.let { "$TV_TOKEN_PREFIX$it" }

        val out = JsonObject().apply {
            add("videos", videos)
            if (nextToken != null) addProperty("nextPage", nextToken)
        }
        Log.d(
            TAG,
            "TV getShorts(cont=${rawToken != null}) -> ${videos.size()} items, next=${nextToken != null}",
        )
        return gson.toJson(out)
    }

    private fun fetchReelSequence(
        sequenceParams: String,
        out: JsonArray,
        seen: MutableSet<String>,
    ): String? {
        val body = webContext().apply {
            addProperty("sequenceParams", sequenceParams)
        }
        val root = postInnerTube("reel/reel_watch_sequence", body, useWebClient = true)
        val entries = root.getAsJsonArray("entries")
        if (entries != null) {
            for (el in entries) {
                val endpoint = el?.takeIf { it.isJsonObject }?.asJsonObject
                    ?.getAsJsonObject("command")
                    ?.getAsJsonObject("reelWatchEndpoint")
                    ?: continue
                parseReelEndpoint(endpoint, null)?.let { parsed ->
                    val id = parsed.str("_videoId")
                    if (id != null && seen.add(id)) {
                        parsed.remove("_videoId")
                        out.add(parsed)
                    }
                }
            }
        }
        return root.str("continuation")
            ?: findContinuationToken(root)
    }

    private fun parseReelEndpoint(endpoint: JsonObject?, fallbackRoot: JsonObject?): JsonObject? {
        val videoId = endpoint?.str("videoId")?.takeIf { it.length == 11 } ?: return null
        val overlay = endpoint.getAsJsonObject("overlay")
            ?: fallbackRoot?.getAsJsonObject("overlay")
        val header = overlay
            ?.getAsJsonObject("reelPlayerOverlayRenderer")
            ?.getAsJsonObject("reelPlayerHeaderSupportedRenderers")
            ?.getAsJsonObject("reelPlayerHeaderRenderer")

        val title = readText(header?.get("reelTitleText"))
            ?: readText(
                header?.getAsJsonObject("reelTitleOnClickCommand")
                    ?.getAsJsonObject("showEngagementPanelEndpoint")
                    ?.get("title"),
            )
            ?: "Short"
        val author = readText(header?.get("channelTitleText"))
        val channelId = header?.getAsJsonObject("channelNavigationEndpoint")
            ?.getAsJsonObject("browseEndpoint")
            ?.str("browseId")
        val inlineAvatar = bestThumbnail(header?.getAsJsonObject("channelThumbnail"))
        val avatar = inlineAvatar ?: avatarResolver?.get(channelId, author)
        if (!inlineAvatar.isNullOrBlank()) {
            avatarResolver?.put(channelId, author, inlineAvatar)
        }
        val uploadDate = readText(header?.get("timestampText"))
        val thumb = bestThumbnail(endpoint.getAsJsonObject("thumbnail"))
            ?: "https://i.ytimg.com/vi/$videoId/hqdefault.jpg"

        return JsonObject().apply {
            addProperty("_videoId", videoId)
            addProperty("url", "https://www.youtube.com/shorts/$videoId")
            addProperty("name", title)
            addProperty("thumbnailUrl", thumb)
            addProperty("type", "STREAM")
            if (!author.isNullOrBlank()) addProperty("uploaderName", author)
            if (!channelId.isNullOrBlank()) {
                addProperty("uploaderUrl", "https://www.youtube.com/channel/$channelId")
            }
            if (!avatar.isNullOrBlank()) addProperty("uploaderAvatarUrl", avatar)
            if (!uploadDate.isNullOrBlank()) addProperty("uploadDate", uploadDate)
            addProperty("duration", -1)
            addProperty("viewCount", -1)
            addProperty("isLive", false)
            addProperty("isShort", true)
            addProperty("contentAvailability", "AVAILABLE")
        }
    }

    private fun collectShortsOnly(
        element: JsonElement?,
        out: JsonArray,
        seen: MutableSet<String>,
    ) {
        if (element == null || element.isJsonNull) return
        if (element.isJsonArray) {
            for (item in element.asJsonArray) collectShortsOnly(item, out, seen)
            return
        }
        if (!element.isJsonObject) return
        val obj = element.asJsonObject

        obj.getAsJsonObject("tileRenderer")?.let { tile ->
            val style = tile.str("style")
            val onSelect = tile.getAsJsonObject("onSelectCommand")
            val isShort = style == "TILE_STYLE_YTLR_SHORTS" ||
                onSelect?.getAsJsonObject("reelWatchEndpoint") != null
            if (isShort) {
                parseTileVideo(tile)?.let { parsed ->
                    val id = parsed.str("_videoId")
                    if (id != null && seen.add(id)) {
                        parsed.remove("_videoId")
                        parsed.addProperty("isShort", true)
                        out.add(parsed)
                    }
                }
            }
        }
        obj.getAsJsonObject("reelItemRenderer")?.let { reel ->
            val videoId = reel.str("videoId")?.takeIf { it.length == 11 }
            if (videoId != null && seen.add(videoId)) {
                val title = readText(reel.get("headline")) ?: "Short"
                val thumb = bestThumbnail(reel.getAsJsonObject("thumbnail"))
                    ?: "https://i.ytimg.com/vi/$videoId/hqdefault.jpg"
                val viewText = readText(reel.get("viewCountText"))
                out.add(
                    JsonObject().apply {
                        addProperty("url", "https://www.youtube.com/shorts/$videoId")
                        addProperty("name", title)
                        addProperty("thumbnailUrl", thumb)
                        addProperty("type", "STREAM")
                        addProperty("duration", -1)
                        addProperty("viewCount", viewText?.let(::parseApproxCount) ?: -1)
                        addProperty("isLive", false)
                        addProperty("isShort", true)
                        addProperty("contentAvailability", "AVAILABLE")
                    },
                )
            }
        }
        for ((_, value) in obj.entrySet()) {
            collectShortsOnly(value, out, seen)
        }
    }

    // --- Playlists ------------------------------------------------------------

    /** Returns JSON array of playlist URLs (`https://www.youtube.com/playlist?list=...`). */
    fun getUserPlaylists(): String {
        val summaries = fetchUserPlaylistSummaries()
        val urls = JsonArray()
        for (s in summaries) {
            urls.add("https://www.youtube.com/playlist?list=${s.id}")
        }
        return gson.toJson(urls)
    }

    /**
     * Returns JSON array of `{id, title, thumbnailUrl, videoCount}` directly
     * from `FEplaylist_aggregation` (plus `WL`/`LL` if available) without
     * firing N extra `getPlaylist` calls.
     */
    fun getUserPlaylistSummaries(): String {
        val summaries = fetchUserPlaylistSummaries()
        val arr = JsonArray()
        for (s in summaries) {
            arr.add(
                JsonObject().apply {
                    addProperty("id", s.id)
                    addProperty("title", s.title)
                    if (!s.thumbnailUrl.isNullOrBlank()) addProperty("thumbnailUrl", s.thumbnailUrl)
                    addProperty("videoCount", s.videoCount)
                },
            )
        }
        Log.d(TAG, "TV getUserPlaylistSummaries -> ${summaries.size} playlists")
        return gson.toJson(arr)
    }

    private data class PlaylistSummary(
        val id: String,
        val title: String,
        val thumbnailUrl: String?,
        val videoCount: Int,
    )

    private fun fetchUserPlaylistSummaries(): List<PlaylistSummary> {
        val result = LinkedHashMap<String, PlaylistSummary>()

        // Primary TV playlists aggregation matching BrowseApiHelper.MY_PLAYLISTS.
        val body = tvBrowseContext().apply {
            addProperty("browseId", "FEplaylist_aggregation")
        }
        val root = postInnerTube("browse", body, useWebClient = false)
        collectPlaylists(root, result)

        // Watch Later / Liked Videos sometimes live in the library root on TV.
        if (!result.containsKey("WL") || !result.containsKey("LL")) {
            runCatching {
                val libBody = tvBrowseContext().apply {
                    addProperty("browseId", "FElibrary")
                }
                val libRoot = postInnerTube("browse", libBody, useWebClient = false)
                collectPlaylists(libRoot, result)
            }.onFailure {
                Log.w(TAG, "TV FElibrary supplemental fetch failed: ${it.message}")
            }
        }

        // If WL is still absent, probe VLWL lightly so users always see Watch Later when populated.
        if (!result.containsKey("WL")) {
            runCatching {
                val wl = fetchPlaylistSummary("WL")
                if (wl != null && wl.videoCount > 0) {
                    val ordered = LinkedHashMap<String, PlaylistSummary>()
                    ordered["WL"] = wl
                    ordered.putAll(result)
                    return ordered.values.toList()
                }
            }
        }

        return result.values.toList()
    }

    private fun fetchPlaylistSummary(playlistId: String): PlaylistSummary? {
        val cleanId = playlistId.removePrefix("VL").trim()
        val body = tvBrowseContext().apply {
            addProperty("browseId", "VL$cleanId")
        }
        val root = postInnerTube("browse", body, useWebClient = false)
        val parsed = parsePlaylistResponse(root, cleanId)
        val count = parsed.get("streamCount")?.asInt ?: 0
        if (count <= 0) return null
        return PlaylistSummary(
            id = cleanId,
            title = parsed.str("name") ?: if (cleanId == "WL") "Watch Later" else cleanId,
            thumbnailUrl = parsed.str("thumbnailUrl"),
            videoCount = count,
        )
    }

    /**
     * Fetches a playlist (including private lists, `WL`, and `LL`) using TV OAuth2.
     * Matches the exact JSON shape parsed by `PlaylistImpl._parseNativePlaylist`.
     */
    fun getAuthenticatedPlaylist(playlistId: String): String {
        val cleanId = playlistId.removePrefix("VL").trim()
        val body = tvBrowseContext().apply {
            addProperty("browseId", "VL$cleanId")
        }
        val root = postInnerTube("browse", body, useWebClient = false)
        val parsed = parsePlaylistResponse(root, cleanId)
        val count = parsed.getAsJsonArray("videos")?.size() ?: 0
        Log.d(TAG, "TV getAuthenticatedPlaylist($cleanId) -> title='${parsed.str("name")}', videos=$count")
        return gson.toJson(parsed)
    }

    private fun parsePlaylistResponse(root: JsonObject, cleanId: String): JsonObject {
        val header = findFirstObject(root, "playlistHeaderRenderer")
            ?: findFirstObject(root, "playlistSidebarPrimaryInfoRenderer")
            ?: findFirstObject(root, "tvSurfaceContentRenderer")
                ?.getAsJsonObject("header")
                ?.getAsJsonObject("playlistHeaderRenderer")
        val metadata = findFirstObject(root, "playlistMetadataRenderer")
        val pageHeader = findFirstObject(root, "pageHeaderViewModel")

        val title = readText(header?.get("title"))
            ?: readText(pageHeader?.getAsJsonObject("title")?.getAsJsonObject("dynamicTextViewModel")?.get("text"))
            ?: pageHeader?.getAsJsonObject("title")?.getAsJsonObject("dynamicTextViewModel")
                ?.getAsJsonObject("text")?.str("content")
            ?: metadata?.str("title")
            ?: when (cleanId) {
                "WL" -> "Watch Later"
                "LL" -> "Liked Videos"
                else -> cleanId
            }

        val uploader = readText(header?.get("ownerText"))
            ?: readText(header?.get("ownerName"))
        val uploaderUrl = header
            ?.getAsJsonObject("ownerEndpoint")
            ?.getAsJsonObject("browseEndpoint")
            ?.str("browseId")
            ?.takeIf { it.isNotBlank() }
            ?.let { "https://www.youtube.com/channel/$it" }
        val thumb = bestThumbnail(header?.getAsJsonObject("playlistHeaderBanner"))
            ?: bestThumbnail(header?.getAsJsonObject("thumbnail"))

        val videos = JsonArray()
        val seen = HashSet<String>()
        collectVideos(root, videos, seen, includeTileVideos = true)

        val resolvedThumb = thumb
            ?: videos.firstOrNull()?.asJsonObject?.str("thumbnailUrl")
        val countFromHeader = readText(header?.get("numVideosText"))
            ?.filter { it.isDigit() }
            ?.toIntOrNull()
        val streamCount = countFromHeader ?: videos.size()
        val nextToken = findContinuationToken(root)
            ?.takeIf { it.isNotBlank() }
            ?.let { "$TV_TOKEN_PREFIX$it" }

        return JsonObject().apply {
            addProperty("id", cleanId)
            addProperty("name", title)
            if (!resolvedThumb.isNullOrBlank()) addProperty("thumbnailUrl", resolvedThumb)
            if (!uploader.isNullOrBlank()) addProperty("uploaderName", uploader)
            if (!uploaderUrl.isNullOrBlank()) addProperty("uploaderUrl", uploaderUrl)
            addProperty("streamCount", streamCount)
            add("videos", videos)
            if (nextToken != null) addProperty("nextPage", nextToken)
        }
    }

    /**
     * Checks which playlists contain [videoId] via `playlist/get_add_to_playlist`.
     * Returns JSON array of `{id, title, isSelected}`.
     */
    fun getPlaylistsForVideo(videoId: String): String {
        val body = tvBrowseContext().apply {
            add("videoIds", JsonArray().apply { add(videoId) })
        }
        val root = postInnerTube("playlist/get_add_to_playlist", body, useWebClient = false)
        val options = ArrayList<JsonObject>()
        collectObjects(root, "playlistAddToOptionRenderer", options)

        val out = JsonArray()
        for (opt in options) {
            val id = opt.str("playlistId")?.takeIf { it.isNotBlank() } ?: continue
            val title = readText(opt.get("title")) ?: id
            val containsStatus = opt.str("containsSelectedVideos")
            val isSelected = containsStatus.equals("ALL", ignoreCase = true) ||
                containsStatus.equals("SOME", ignoreCase = true)
            out.add(
                JsonObject().apply {
                    addProperty("id", id)
                    addProperty("title", title)
                    addProperty("isSelected", isSelected)
                },
            )
        }
        return gson.toJson(out)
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
        val body = tvBrowseContext().apply {
            addProperty("playlistId", cleanId)
            add("actions", JsonArray().apply { add(action) })
        }
        val root = postInnerTube("browse/edit_playlist", body, useWebClient = false)
        val status = root.str("status")
        val ok = status == null || status.equals("STATUS_SUCCEEDED", ignoreCase = true)
        Log.d(TAG, "TV editPlaylistVideo($cleanId, $videoId, add=$add) -> ok=$ok status=$status")
        return ok
    }

    /**
     * Creates a private playlist. Mirrors `smarttube-ref`'s `PlaylistApiHelper`:
     * sends a `WEB` client context with the TV OAuth2 `Bearer` token.
     */
    fun createPlaylist(title: String, firstVideoId: String?): String {
        val body = webContext().apply {
            addProperty("title", title)
            addProperty("privacyStatus", "PRIVATE")
            if (!firstVideoId.isNullOrBlank()) {
                add("videoIds", JsonArray().apply { add(firstVideoId) })
            }
        }
        val root = postInnerTube("playlist/create", body, useWebClient = true)
        val playlistId = root.str("playlistId")
            ?: throw IOException("No playlistId returned by YouTube")
        Log.d(TAG, "TV createPlaylist('$title') -> $playlistId")
        return playlistId
    }

    /**
     * Deletes a user-owned playlist. Mirrors `smarttube-ref`'s `PlaylistApiHelper`:
     * sends a `WEB` client context with the TV OAuth2 `Bearer` token.
     */
    fun deletePlaylist(playlistId: String): Boolean {
        val cleanId = playlistId.removePrefix("VL").trim()
        if (cleanId.length < 5) {
            throw IllegalArgumentException("Built-in playlists cannot be deleted")
        }
        val body = webContext().apply {
            addProperty("playlistId", cleanId)
        }
        val root = postInnerTube("playlist/delete", body, useWebClient = true)
        val status = root.str("status")
        val ok = status == null || status.equals("STATUS_SUCCEEDED", ignoreCase = true)
        Log.d(TAG, "TV deletePlaylist($cleanId) -> ok=$ok status=$status")
        return ok
    }

    // --- Subscriptions & History ---------------------------------------------

    /**
     * Returns JSON array of subscribed channel URLs (`https://www.youtube.com/channel/UC...`)
     * from `FEsubscriptions`, matching [GrayJayChannel.getUserSubscriptions].
     */
    fun getUserSubscriptions(): String {
        val body = tvBrowseContext().apply {
            addProperty("browseId", "FEsubscriptions")
        }
        val root = postInnerTube("browse", body, useWebClient = false)
        val channelIds = LinkedHashSet<String>()
        collectSubscribedChannelIds(root, channelIds)

        val urls = JsonArray()
        for (cid in channelIds) {
            urls.add("https://www.youtube.com/channel/$cid")
        }
        Log.d(TAG, "TV getUserSubscriptions -> ${urls.size()} channels")
        return gson.toJson(urls)
    }

    /**
     * Returns JSON `{videos: [...]}` from `FEhistory`, matching
     * `NewPipeChannelResp` on the Dart side.
     */
    fun getUserHistory(): String {
        val body = tvBrowseContext().apply {
            addProperty("browseId", "FEhistory")
        }
        val root = postInnerTube("browse", body, useWebClient = false)
        val videos = JsonArray()
        val seen = HashSet<String>()
        collectVideos(root, videos, seen, includeTileVideos = true)

        val out = JsonObject().apply {
            add("videos", videos)
        }
        Log.d(TAG, "TV getUserHistory -> ${videos.size()} videos")
        return gson.toJson(out)
    }

    // --- Actions --------------------------------------------------------------

    fun setSubscribed(channelId: String, subscribe: Boolean): Boolean {
        val endpoint = if (subscribe) "subscription/subscribe" else "subscription/unsubscribe"
        val body = tvBrowseContext().apply {
            add("channelIds", JsonArray().apply { add(channelId) })
            if (subscribe) addProperty("params", "")
        }
        postInnerTube(endpoint, body, useWebClient = false)
        Log.d(TAG, "TV setSubscribed($channelId, subscribe=$subscribe) OK")
        return true
    }

    fun setLike(videoId: String, like: Boolean): Boolean {
        val endpoint = if (like) "like/like" else "like/removelike"
        val body = tvBrowseContext().apply {
            add(
                "target",
                JsonObject().apply {
                    addProperty("videoId", videoId)
                },
            )
        }
        postInnerTube(endpoint, body, useWebClient = false)
        Log.d(TAG, "TV setLike($videoId, like=$like) OK")
        return true
    }

    // --- HTTP & Context -------------------------------------------------------

    private data class TrackingSession(
        val videoId: String,
        val playbackUrl: String?,
        val watchtimeUrl: String?,
        val cpn: String,
        val lengthSeconds: Float,
        val createdAtMs: Long,
        @Volatile var playbackPingSent: Boolean = false,
    )

    private val trackingSessions = ConcurrentHashMap<String, TrackingSession>()
    private val trackingRandom = SecureRandom()

    /**
     * Reports playback start / watch-time progress back to the signed-in TV
     * OAuth2 YouTube account via `playbackTracking.videostatsPlaybackUrl` and
     * `videostatsWatchtimeUrl` so watch history and Home recommendations stay
     * in sync with the official YouTube account.
     */
    fun reportPlaybackHistory(
        videoId: String,
        positionSec: Float,
        durationSec: Float,
        isStart: Boolean,
        state: String,
    ): Boolean {
        val cleanId = videoId.trim()
        if (cleanId.length != 11 || !tvAuth.isLoggedIn()) return false

        val now = System.currentTimeMillis()
        val cached = trackingSessions[cleanId]
        val session = if (cached != null && now - cached.createdAtMs < 30L * 60_000L) {
            cached
        } else {
            val body = tvBrowseContext().apply {
                addProperty("videoId", cleanId)
                addProperty("racyCheckOk", true)
                addProperty("contentCheckOk", true)
            }
            val playerRoot = runCatching {
                postInnerTube("player", body, useWebClient = false)
            }.onFailure {
                Log.w(TAG, "reportPlaybackHistory($cleanId) /player failed: ${it.message}")
            }.getOrNull() ?: return false

            val tracking = playerRoot.getAsJsonObject("playbackTracking")
            val playbackUrl = tracking?.getAsJsonObject("videostatsPlaybackUrl")?.str("baseUrl")
            val watchtimeUrl = tracking?.getAsJsonObject("videostatsWatchtimeUrl")?.str("baseUrl")
            if (playbackUrl.isNullOrBlank() && watchtimeUrl.isNullOrBlank()) {
                Log.d(TAG, "reportPlaybackHistory($cleanId): no tracking URLs returned")
                return false
            }
            val lenFromApi = playerRoot.getAsJsonObject("videoDetails")
                ?.str("lengthSeconds")
                ?.toFloatOrNull()
                ?: 0f
            val lengthSec = if (lenFromApi > 0f) lenFromApi else durationSec.coerceAtLeast(0f)
            val created = TrackingSession(
                videoId = cleanId,
                playbackUrl = playbackUrl,
                watchtimeUrl = watchtimeUrl,
                cpn = generateCpn(),
                lengthSeconds = lengthSec,
                createdAtMs = now,
            )
            if (trackingSessions.size > 40) trackingSessions.clear()
            trackingSessions[cleanId] = created
            created
        }

        var ok = false
        if ((isStart || !session.playbackPingSent) && !session.playbackUrl.isNullOrBlank()) {
            val sep = if (session.playbackUrl.contains("?")) "&" else "?"
            val url = "${session.playbackUrl}${sep}ver=2&c=TVHTML5&cpn=${session.cpn}&final=0"
            if (sendAuthenticatedTrackingPing(url)) {
                session.playbackPingSent = true
                ok = true
            }
        }

        if (positionSec >= 0f && !session.watchtimeUrl.isNullOrBlank()) {
            val pos = String.format(Locale.US, "%.2f", positionSec.coerceAtLeast(0f))
            val len = String.format(
                Locale.US,
                "%.2f",
                if (session.lengthSeconds > 0f) session.lengthSeconds else durationSec.coerceAtLeast(positionSec),
            )
            val rt = String.format(Locale.US, "%.2f", ((now - session.createdAtMs).coerceAtLeast(0L)) / 1000f)
            val safeState = URLEncoder.encode(
                if (state == "paused") "paused" else "playing",
                "UTF-8",
            )
            val sep = if (session.watchtimeUrl.contains("?")) "&" else "?"
            val url = "${session.watchtimeUrl}${sep}ver=2&c=TVHTML5&cpn=${session.cpn}" +
                "&st=$pos&et=$pos&cmt=$pos&len=$len&state=$safeState&rt=$rt&ns=yt&el=detailpage"
            if (sendAuthenticatedTrackingPing(url)) {
                ok = true
            }
        }
        Log.d(
            TAG,
            "reportPlaybackHistory($cleanId, pos=$positionSec, start=$isStart, state=$state) -> $ok",
        )
        return ok
    }

    private fun generateCpn(): String {
        val alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"
        return buildString(16) {
            repeat(16) {
                append(alphabet[trackingRandom.nextInt(alphabet.length)])
            }
        }
    }

    private fun sendAuthenticatedTrackingPing(url: String): Boolean {
        var token = tvAuth.getAccessToken(forceRefresh = false) ?: return false
        fun executeOnce(bearer: String): Int {
            val req = Request.Builder()
                .url(url)
                .header("Authorization", "Bearer $bearer")
                .header("Origin", "https://www.youtube.com")
                .header("Referer", "https://www.youtube.com/tv")
                .header("User-Agent", SmartTubeTvAuth.TV_UA)
                .header("X-Youtube-Client-Name", TV_CLIENT_ID)
                .header("X-Youtube-Client-Version", TV_CLIENT_VERSION)
                .get()
                .build()
            return http.newCall(req).execute().use { it.code }
        }
        return runCatching {
            var code = executeOnce(token)
            if (code == 401) {
                val renewed = tvAuth.getAccessToken(forceRefresh = true)
                if (!renewed.isNullOrBlank()) {
                    token = renewed
                    code = executeOnce(token)
                }
            }
            code in 200..299
        }.getOrElse {
            Log.w(TAG, "Tracking ping failed: ${it.javaClass.simpleName}: ${it.message}")
            false
        }
    }

    private fun postInnerTube(
        endpoint: String,
        bodyJson: JsonObject,
        useWebClient: Boolean,
    ): JsonObject {
        var accessToken = tvAuth.getAccessToken(forceRefresh = false)
            ?: throw IOException("Not logged in via SmartTube TV OAuth2")
        val url = "https://www.youtube.com/youtubei/v1/$endpoint?prettyPrint=false"
        val payload = gson.toJson(bodyJson)

        fun executeOnce(token: String): Pair<Int, String> {
            val builder = Request.Builder()
                .url(url)
                .header("Content-Type", "application/json")
                .header("Authorization", "Bearer $token")
                .header("Origin", "https://www.youtube.com")
            if (useWebClient) {
                builder
                    .header("User-Agent", WEB_UA)
                    .header("Referer", "https://www.youtube.com/")
                    .header("X-Youtube-Client-Name", "1")
                    .header("X-Youtube-Client-Version", WEB_CLIENT_VERSION)
            } else {
                builder
                    .header("User-Agent", SmartTubeTvAuth.TV_UA)
                    .header("Referer", "https://www.youtube.com/tv")
                    .header("X-Youtube-Client-Name", TV_CLIENT_ID)
                    .header("X-Youtube-Client-Version", TV_CLIENT_VERSION)
            }
            builder.post(payload.toRequestBody(jsonMedia))
            http.newCall(builder.build()).execute().use { resp ->
                return resp.code to (resp.body?.string().orEmpty())
            }
        }

        var (code, raw) = executeOnce(accessToken)
        if (code == 401) {
            val renewed = tvAuth.getAccessToken(forceRefresh = true)
            if (!renewed.isNullOrBlank()) {
                accessToken = renewed
                val retried = executeOnce(accessToken)
                code = retried.first
                raw = retried.second
            }
        }
        if (code !in 200..299) {
            throw IOException("TV InnerTube $endpoint HTTP $code: ${raw.take(240)}")
        }
        return if (raw.isBlank()) JsonObject() else JsonParser.parseString(raw).asJsonObject
    }

    private fun postAnonymousWebInnerTube(
        endpoint: String,
        bodyJson: JsonObject,
    ): JsonObject {
        val req = Request.Builder()
            .url("https://www.youtube.com/youtubei/v1/$endpoint?prettyPrint=false")
            .header("Content-Type", "application/json")
            .header("Origin", "https://www.youtube.com")
            .header("Referer", "https://www.youtube.com/")
            .header("User-Agent", WEB_UA)
            .header("X-Youtube-Client-Name", "1")
            .header("X-Youtube-Client-Version", WEB_CLIENT_VERSION)
            .post(gson.toJson(bodyJson).toRequestBody(jsonMedia))
            .build()
        http.newCall(req).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            if (!resp.isSuccessful) {
                throw IOException("Anon WEB InnerTube $endpoint HTTP ${resp.code}")
            }
            return if (raw.isBlank()) JsonObject() else JsonParser.parseString(raw).asJsonObject
        }
    }

    private fun tvBrowseContext(): JsonObject {
        val locale = Locale.getDefault()
        val lang = locale.language.ifBlank { "pt" }
        val country = locale.country.uppercase(Locale.US).ifBlank { "BR" }
        val utcOffsetMinutes = TimeZone.getDefault().getOffset(System.currentTimeMillis()) / 60_000
        val client = JsonObject().apply {
            addProperty("clientName", "TVHTML5")
            addProperty("clientVersion", TV_CLIENT_VERSION)
            addProperty("clientScreen", "WATCH")
            addProperty("userAgent", SmartTubeTvAuth.TV_UA)
            addProperty("hl", lang)
            addProperty("gl", country)
            addProperty("acceptLanguage", lang)
            addProperty("acceptRegion", country)
            addProperty("utcOffsetMinutes", utcOffsetMinutes)
            add(
                "tvAppInfo",
                JsonObject().apply {
                    addProperty("appQuality", "TV_APP_QUALITY_FULL_ANIMATION")
                    addProperty("zylonLeftNav", true)
                },
            )
            addProperty("webpSupport", false)
            addProperty("animatedWebpSupport", true)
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
        return JsonObject().apply {
            add("context", context)
            addProperty("racyCheckOk", true)
            addProperty("contentCheckOk", true)
        }
    }

    private fun webContext(): JsonObject {
        val locale = Locale.getDefault()
        val lang = locale.language.ifBlank { "pt" }
        val country = locale.country.uppercase(Locale.US).ifBlank { "BR" }
        val hl = if (locale.country.isNotBlank()) "$lang-$country" else lang
        val client = JsonObject().apply {
            addProperty("clientName", "WEB")
            addProperty("clientVersion", WEB_CLIENT_VERSION)
            addProperty("hl", hl)
            addProperty("gl", country)
        }
        return JsonObject().apply {
            add("context", JsonObject().apply { add("client", client) })
        }
    }

    // --- Renderer Parsing -----------------------------------------------------

    private fun collectVideos(
        element: JsonElement?,
        out: JsonArray,
        seen: MutableSet<String>,
        includeTileVideos: Boolean,
    ) {
        if (element == null || element.isJsonNull) return
        if (element.isJsonArray) {
            for (item in element.asJsonArray) {
                collectVideos(item, out, seen, includeTileVideos)
            }
            return
        }
        if (!element.isJsonObject) return
        val obj = element.asJsonObject

        if (includeTileVideos) {
            obj.getAsJsonObject("tileRenderer")?.let { tile ->
                parseTileVideo(tile)?.let { parsed ->
                    val id = parsed.str("_videoId")
                    if (id != null && seen.add(id)) {
                        parsed.remove("_videoId")
                        out.add(parsed)
                    }
                }
            }
        }
        for (key in VIDEO_RENDERER_KEYS) {
            obj.getAsJsonObject(key)?.let { vr ->
                parseStandardVideo(vr)?.let { parsed ->
                    val id = parsed.str("_videoId")
                    if (id != null && seen.add(id)) {
                        parsed.remove("_videoId")
                        out.add(parsed)
                    }
                }
            }
        }
        for ((_, value) in obj.entrySet()) {
            collectVideos(value, out, seen, includeTileVideos)
        }
    }

    private fun parseTileVideo(tile: JsonObject): JsonObject? {
        val contentType = tile.str("contentType")
        if (contentType == "TILE_CONTENT_TYPE_PLAYLIST" ||
            contentType == "TILE_CONTENT_TYPE_CHANNEL" ||
            contentType == "TILE_CONTENT_TYPE_EDU"
        ) {
            return null
        }
        val onSelect = tile.getAsJsonObject("onSelectCommand")
        val watchEndpoint = onSelect?.getAsJsonObject("watchEndpoint")
        val reelEndpoint = onSelect?.getAsJsonObject("reelWatchEndpoint")
        val videoId = watchEndpoint?.str("videoId")
            ?: reelEndpoint?.str("videoId")
            ?: return null
        if (videoId.length != 11) return null

        val isShort = tile.str("style") == "TILE_STYLE_YTLR_SHORTS" ||
            reelEndpoint?.str("overlay")?.contains("SHORTS") == true ||
            reelEndpoint != null

        val header = tile.getAsJsonObject("header")
        val tileHeader = header?.getAsJsonObject("tileHeaderRenderer")
            ?: header?.getAsJsonObject("trackTileHeaderRenderer")
        val meta = tile.getAsJsonObject("metadata")?.getAsJsonObject("tileMetadataRenderer")

        val title = readText(meta?.get("title"))
            ?: readText(tileHeader?.get("title"))
            ?: readText(
                tile.getAsJsonObject("onLongPressCommand")
                    ?.getAsJsonObject("showMenuCommand")
                    ?.get("title"),
            )
            ?: return null

        val thumb = bestThumbnail(tileHeader?.getAsJsonObject("thumbnail"))
            ?: "https://i.ytimg.com/vi/$videoId/hqdefault.jpg"

        var durationSec = -1
        var isLive = false
        val overlays = tileHeader?.getAsJsonArray("thumbnailOverlays")
        if (overlays != null) {
            for (ov in overlays) {
                val ts = ov?.takeIf { it.isJsonObject }?.asJsonObject
                    ?.getAsJsonObject("thumbnailOverlayTimeStatusRenderer")
                    ?: continue
                val style = ts.str("style")
                if (style == "LIVE") isLive = true
                if (durationSec < 0) {
                    durationSec = parseDurationText(readText(ts.get("text"))) ?: -1
                }
            }
        }
        if (durationSec < 0) {
            durationSec = parseDurationText(readText(tileHeader?.get("duration"))) ?: -1
        }

        val lineTexts = extractTileLines(meta)
        // TV tiles put views AND age on ONE line ("6,6 mi de visualizações · há 4
        // dias"). Handing that whole line to the date slot rendered it raw on the
        // Home card — the views count appeared twice and the relative date was
        // buried inside it. Split every line into atomic parts and classify each:
        // the date slot gets only an age string, the author never falls back to a
        // stats line.
        val parts = lineTexts.flatMap { line ->
            line.split(" · ", " • ", "•")
                .map(String::trim)
                .filter(String::isNotEmpty)
        }
        val uploader = parts.firstOrNull { !looksLikeViewCount(it) && !looksLikeAgeText(it) }
        val channelId = findChannelIdInMenu(tile) ?: findChannelIdDeep(tile)
        val uploadDate = parts.firstOrNull(::looksLikeAgeText)
        val viewText = parts.firstOrNull(::looksLikeViewCount)
        val inlineAvatar = bestThumbnail(tileHeader?.getAsJsonObject("channelThumbnail"))
            ?: bestThumbnail(meta?.getAsJsonObject("channelThumbnail"))
            ?: bestThumbnail(findFirstObject(tile, "channelThumbnail"))
        val inlineVerified = hasVerifiedBadge(meta) || hasVerifiedBadge(tileHeader)
        val cachedMeta = channelId?.let { channelMetaCache[it] }
        val avatarUrl = inlineAvatar
            ?: cachedMeta?.avatarUrl
            ?: avatarResolver?.get(channelId, uploader)
        val isVerified = inlineVerified || (cachedMeta?.isVerified == true)
        if (!channelId.isNullOrBlank() && !inlineAvatar.isNullOrBlank()) {
            channelMetaCache[channelId] = ChannelMeta(inlineAvatar, isVerified)
        }
        if (!inlineAvatar.isNullOrBlank()) {
            avatarResolver?.put(channelId?.takeIf { it.isNotBlank() }, uploader, inlineAvatar)
        }

        return JsonObject().apply {
            addProperty("_videoId", videoId)
            addProperty(
                "url",
                if (isShort) "https://www.youtube.com/shorts/$videoId"
                else "https://www.youtube.com/watch?v=$videoId",
            )
            addProperty("name", title)
            addProperty("thumbnailUrl", thumb)
            addProperty("type", "STREAM")
            if (!uploader.isNullOrBlank()) addProperty("uploaderName", uploader)
            if (!channelId.isNullOrBlank()) {
                addProperty("uploaderUrl", "https://www.youtube.com/channel/$channelId")
            }
            if (!avatarUrl.isNullOrBlank()) addProperty("uploaderAvatarUrl", avatarUrl)
            addProperty("uploaderVerified", isVerified)
            addProperty("duration", durationSec)
            addProperty("viewCount", viewText?.let(::parseApproxCount) ?: -1)
            if (!uploadDate.isNullOrBlank()) addProperty("uploadDate", uploadDate)
            addProperty("isLive", isLive)
            addProperty("isShort", isShort)
            addProperty("contentAvailability", detectContentAvailability(tile))
        }
    }

    private fun parseStandardVideo(vr: JsonObject): JsonObject? {
        val videoId = vr.str("videoId")?.takeIf { it.length == 11 } ?: return null
        val title = readText(vr.get("title")) ?: readText(vr.get("headline")) ?: return null
        val thumb = bestThumbnail(vr.getAsJsonObject("thumbnail"))
            ?: "https://i.ytimg.com/vi/$videoId/hqdefault.jpg"
        val uploader = readText(vr.get("shortBylineText"))
            ?: readText(vr.get("longBylineText"))
            ?: readText(vr.get("ownerText"))
        val uploaderId = vr.getAsJsonObject("shortBylineText")
            ?.getAsJsonArray("runs")
            ?.firstOrNull()?.asJsonObject
            ?.getAsJsonObject("navigationEndpoint")
            ?.getAsJsonObject("browseEndpoint")
            ?.str("browseId")
            ?: vr.getAsJsonObject("longBylineText")
                ?.getAsJsonArray("runs")
                ?.firstOrNull()?.asJsonObject
                ?.getAsJsonObject("navigationEndpoint")
                ?.getAsJsonObject("browseEndpoint")
                ?.str("browseId")
            ?: vr.getAsJsonObject("ownerText")
                ?.getAsJsonArray("runs")
                ?.firstOrNull()?.asJsonObject
                ?.getAsJsonObject("navigationEndpoint")
                ?.getAsJsonObject("browseEndpoint")
                ?.str("browseId")
        val inlineAvatar = bestThumbnail(
            vr.getAsJsonObject("channelThumbnailSupportedRenderers")
                ?.getAsJsonObject("channelThumbnailWithLinkRenderer")
                ?.getAsJsonObject("thumbnail"),
        ) ?: bestThumbnail(vr.getAsJsonObject("channelThumbnail"))
        val inlineVerified = hasVerifiedBadge(vr.getAsJsonArray("ownerBadges"))
        val cachedMeta = uploaderId?.let { channelMetaCache[it] }
        val avatarUrl = inlineAvatar
            ?: cachedMeta?.avatarUrl
            ?: avatarResolver?.get(uploaderId, uploader)
        val isVerified = inlineVerified || (cachedMeta?.isVerified == true)
        if (!uploaderId.isNullOrBlank() && !inlineAvatar.isNullOrBlank()) {
            channelMetaCache[uploaderId] = ChannelMeta(inlineAvatar, isVerified)
        }
        if (!inlineAvatar.isNullOrBlank()) {
            avatarResolver?.put(uploaderId, uploader, inlineAvatar)
        }
        val durationSec = vr.str("lengthSeconds")?.toIntOrNull()
            ?: parseDurationText(readText(vr.get("lengthText")))
            ?: -1
        // A few clients swap the two stat fields (views text in publishedTimeText
        // or the reverse); classify both before trusting either slot.
        val rawViewText = readText(vr.get("shortViewCountText")) ?: readText(vr.get("viewCountText"))
        val rawPublished = readText(vr.get("publishedTimeText"))
        val viewText = rawViewText?.takeUnless(::looksLikeAgeText)
            ?: rawPublished?.takeIf(::looksLikeViewCount)
        val isLive = viewText?.lowercase(Locale.US)?.contains("watching") == true ||
            viewText?.lowercase(Locale.US)?.contains("assistindo") == true ||
            vr.getAsJsonArray("badges")?.any {
                it.toString().contains("LIVE")
            } == true
        val uploadDate = rawPublished?.takeUnless(::looksLikeViewCount)

        return JsonObject().apply {
            addProperty("_videoId", videoId)
            addProperty("url", "https://www.youtube.com/watch?v=$videoId")
            addProperty("name", title)
            addProperty("thumbnailUrl", thumb)
            addProperty("type", "STREAM")
            if (!uploader.isNullOrBlank()) addProperty("uploaderName", uploader)
            if (!uploaderId.isNullOrBlank()) {
                addProperty("uploaderUrl", "https://www.youtube.com/channel/$uploaderId")
            }
            if (!avatarUrl.isNullOrBlank()) addProperty("uploaderAvatarUrl", avatarUrl)
            addProperty("uploaderVerified", isVerified)
            addProperty("duration", durationSec)
            addProperty("viewCount", viewText?.let(::parseApproxCount) ?: -1)
            if (!uploadDate.isNullOrBlank()) addProperty("uploadDate", uploadDate)
            addProperty("isLive", isLive)
            addProperty("isShort", false)
            addProperty("contentAvailability", detectContentAvailability(vr))
        }
    }

    /**
     * Detects `MEMBERSHIP` / `PAID` badges inside TV `tileRenderer` and
     * standard `videoRenderer` JSON so Home can hide videos the user cannot
     * play without a paid membership or purchase. Checks badge/overlay nodes
     * only (not the video title) to avoid false positives.
     */
    private fun detectContentAvailability(node: JsonObject): String {
        val badgeText = buildString {
            node.get("badges")?.let { append(it.toString()) }
            node.get("ownerBadges")?.let { append(' ').append(it.toString()) }
            node.get("thumbnailOverlays")?.let { append(' ').append(it.toString()) }
            node.getAsJsonObject("metadata")
                ?.getAsJsonObject("tileMetadataRenderer")
                ?.get("lines")
                ?.let { append(' ').append(it.toString()) }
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

    /**
     * YouTube TV `tileRenderer` Home items frequently omit `channelId`,
     * `channelThumbnail`, and the verified badge.
     * - If a video lacks `uploaderUrl` (`channelId`), fetch its exact owner
     *   metadata via `/youtubei/v1/next` (`videoOwnerRenderer`), matching the
     *   watch screen's related/owner cards.
     * - If a video already has `channelId` (`UC...`) but lacks `avatarUrl`,
     *   fetch channel metadata via `/youtubei/v1/browse`.
     * Results are cached in memory by both `videoId` and `channelId`.
     */
    private fun enrichVideosWithChannelMeta(videos: JsonArray) {
        val missingVideoIds = LinkedHashSet<String>()

        // Apply any cached values first (in-memory + persistent avatar cache).
        for (el in videos) {
            val obj = el?.takeIf { it.isJsonObject }?.asJsonObject ?: continue
            val videoId = extractVideoIdFromUrl(obj.str("url"))
            var cid = extractChannelIdFromUrl(obj.str("uploaderUrl"))
            var name = obj.str("uploaderName")

            val inlineAvatar = obj.str("uploaderAvatarUrl")?.takeIf { it.isNotBlank() }
            if (!inlineAvatar.isNullOrBlank()) {
                avatarResolver?.put(cid.takeIf { it.isNotBlank() }, name, inlineAvatar)
            }

            if (cid.isBlank() && videoId != null) {
                val cachedV = videoMetaCache[videoId]
                if (cachedV != null) {
                    cid = cachedV.channelId.orEmpty()
                    if (cid.isNotBlank()) {
                        obj.addProperty("uploaderUrl", "https://www.youtube.com/channel/$cid")
                    }
                    if (obj.str("uploaderAvatarUrl").isNullOrBlank() && !cachedV.avatarUrl.isNullOrBlank()) {
                        obj.addProperty("uploaderAvatarUrl", cachedV.avatarUrl)
                    }
                    if (obj.str("uploaderName").isNullOrBlank() && !cachedV.channelName.isNullOrBlank()) {
                        obj.addProperty("uploaderName", cachedV.channelName)
                        name = cachedV.channelName
                    }
                    if (cachedV.isVerified) obj.addProperty("uploaderVerified", true)
                    if (!cachedV.avatarUrl.isNullOrBlank()) {
                        avatarResolver?.put(cid, name, cachedV.avatarUrl)
                    }
                }
            }

            if (obj.str("uploaderAvatarUrl").isNullOrBlank()) {
                val cachedAvatar = avatarResolver?.get(cid.takeIf { it.isNotBlank() }, name)
                if (!cachedAvatar.isNullOrBlank()) {
                    obj.addProperty("uploaderAvatarUrl", cachedAvatar)
                }
            }

            if (cid.isBlank() && videoId != null && !videoMetaCache.containsKey(videoId)) {
                missingVideoIds.add(videoId)
            }
            // A tile that already has channelId only misses the avatar: it's
            // resolved lazily by ChannelAvatarResolver when the card binds
            // (persisted, deduped, /next brings related avatars too). No
            // blocking /browse burst here — that was being starved by the
            // global deadline and throttled on slow connections.
        }

        val deadlineNs = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(7000)
        val videoFutures = ArrayList<Pair<String, Future<VideoChannelMeta?>>>()

        for (vid in missingVideoIds.take(24)) {
            videoFutures.add(
                vid to enrichExecutor.submit<VideoChannelMeta?> {
                    runCatching { fetchVideoChannelMeta(vid) }.getOrNull()
                },
            )
        }

        for ((vid, future) in videoFutures) {
            val remainingMs = TimeUnit.NANOSECONDS.toMillis(deadlineNs - System.nanoTime())
            if (remainingMs <= 0) {
                future.cancel(true)
                continue
            }
            val meta = try {
                future.get(remainingMs, TimeUnit.MILLISECONDS)
            } catch (e: Exception) {
                future.cancel(true)
                null
            }
            if (meta != null) {
                videoMetaCache[vid] = meta
                if (!meta.channelId.isNullOrBlank() && (!meta.avatarUrl.isNullOrBlank() || meta.isVerified)) {
                    channelMetaCache[meta.channelId] = ChannelMeta(meta.avatarUrl, meta.isVerified)
                }
                if (!meta.avatarUrl.isNullOrBlank()) {
                    avatarResolver?.put(meta.channelId, meta.channelName, meta.avatarUrl)
                }
            }
        }

        var withChannel = 0
        var withAvatar = 0
        var verifiedCount = 0
        for (el in videos) {
            val obj = el?.takeIf { it.isJsonObject }?.asJsonObject ?: continue
            val videoId = extractVideoIdFromUrl(obj.str("url"))
            var cid = extractChannelIdFromUrl(obj.str("uploaderUrl"))

            if (cid.isBlank() && videoId != null) {
                val vm = videoMetaCache[videoId]
                if (vm != null) {
                    if (!vm.channelId.isNullOrBlank()) {
                        cid = vm.channelId
                        obj.addProperty("uploaderUrl", "https://www.youtube.com/channel/$cid")
                    }
                    if (obj.str("uploaderAvatarUrl").isNullOrBlank() && !vm.avatarUrl.isNullOrBlank()) {
                        obj.addProperty("uploaderAvatarUrl", vm.avatarUrl)
                    }
                    if (obj.str("uploaderName").isNullOrBlank() && !vm.channelName.isNullOrBlank()) {
                        obj.addProperty("uploaderName", vm.channelName)
                    }
                    if (vm.isVerified) obj.addProperty("uploaderVerified", true)
                }
            }

            if (cid.isNotBlank()) {
                withChannel++
                val cm = channelMetaCache[cid]
                if (cm != null) {
                    if (obj.str("uploaderAvatarUrl").isNullOrBlank() && !cm.avatarUrl.isNullOrBlank()) {
                        obj.addProperty("uploaderAvatarUrl", cm.avatarUrl)
                        avatarResolver?.put(cid, obj.str("uploaderName"), cm.avatarUrl)
                    }
                    if (cm.isVerified) obj.addProperty("uploaderVerified", true)
                }
            }
            if (obj.str("uploaderAvatarUrl").isNullOrBlank()) {
                val cachedAvatar = avatarResolver?.get(cid.takeIf { it.isNotBlank() }, obj.str("uploaderName"))
                if (!cachedAvatar.isNullOrBlank()) {
                    obj.addProperty("uploaderAvatarUrl", cachedAvatar)
                }
            }
            if (!obj.str("uploaderAvatarUrl").isNullOrBlank()) withAvatar++
            if (obj.get("uploaderVerified")?.takeIf { it.isJsonPrimitive }?.asBoolean == true) verifiedCount++
        }
        Log.d(
            TAG,
            "TV enrichHome(${videos.size()}) -> channel=$withChannel, avatar=$withAvatar, verified=$verifiedCount " +
                "(fetchedVid=${videoFutures.size})",
        )
    }

    /**
     * Resolves exact owner channelId, avatar URL, and verified badge for a
     * video via `/youtubei/v1/next` (`videoOwnerRenderer`), matching the
     * watch screen's related/owner metadata source.
     */
    private fun fetchVideoChannelMeta(videoId: String): VideoChannelMeta? {
        val body = webContext().apply {
            addProperty("videoId", videoId)
        }
        val root = runCatching {
            postInnerTube("next", body, useWebClient = true)
        }.getOrElse {
            postAnonymousWebInnerTube("next", body)
        }
        val owner = findFirstObject(root, "videoOwnerRenderer") ?: return null
        val channelId = owner.getAsJsonObject("navigationEndpoint")
            ?.getAsJsonObject("browseEndpoint")
            ?.str("browseId")
            ?.takeIf { it.isNotBlank() }
            ?: owner.getAsJsonObject("title")
                ?.getAsJsonArray("runs")
                ?.firstOrNull()?.asJsonObject
                ?.getAsJsonObject("navigationEndpoint")
                ?.getAsJsonObject("browseEndpoint")
                ?.str("browseId")
                ?.takeIf { it.isNotBlank() }
        val channelName = readText(owner.get("title"))
        val avatar = bestThumbnail(owner.getAsJsonObject("thumbnail"))
        val verified = hasVerifiedBadge(owner.getAsJsonArray("badges"))
        if (channelId.isNullOrBlank() && avatar.isNullOrBlank()) return null
        return VideoChannelMeta(
            channelId = channelId,
            avatarUrl = avatar,
            isVerified = verified,
            channelName = channelName,
        )
    }

    private fun extractVideoIdFromUrl(url: String?): String? {
        if (url.isNullOrBlank()) return null
        val vIdx = url.indexOf("v=")
        if (vIdx != -1) {
            return url.substring(vIdx + 2).substringBefore("&").takeIf { it.length == 11 }
        }
        val sIdx = url.indexOf("/shorts/")
        if (sIdx != -1) {
            return url.substring(sIdx + 8).substringBefore("?").substringBefore("/").takeIf { it.length == 11 }
        }
        return null
    }

    private fun extractChannelIdFromUrl(url: String?): String {
        if (url.isNullOrBlank()) return ""
        return url.substringAfter("/channel/", "").substringBefore("/").trim()
    }

    private fun fetchChannelMeta(channelId: String): ChannelMeta? {
        val body = webContext().apply {
            addProperty("browseId", channelId)
        }
        val root = runCatching {
            postInnerTube("browse", body, useWebClient = true)
        }.getOrElse {
            postAnonymousWebInnerTube("browse", body)
        }
        val metadata = findFirstObject(root, "channelMetadataRenderer")
        val avatar = bestThumbnail(metadata?.getAsJsonObject("avatar"))
            ?: bestThumbnail(findFirstObject(root, "c4TabbedHeaderRenderer")?.getAsJsonObject("avatar"))
            ?: bestThumbnail(findFirstObject(root, "decoratedAvatarViewModel")?.getAsJsonObject("avatar")?.getAsJsonObject("avatarViewModel")?.getAsJsonObject("image"))
        val header = findFirstObject(root, "c4TabbedHeaderRenderer")
            ?: findFirstObject(root, "pageHeaderViewModel")
        val verified = hasVerifiedBadge(header) ||
            hasVerifiedBadge(findFirstObject(root, "channelHeaderLinksViewModel"))
        if (avatar.isNullOrBlank() && !verified) return null
        return ChannelMeta(avatar, verified)
    }

    private fun hasVerifiedBadge(element: JsonElement?): Boolean {
        if (element == null || element.isJsonNull) return false
        val raw = element.toString()
        return raw.contains("BADGE_STYLE_TYPE_VERIFIED") ||
            raw.contains("CHECK_CIRCLE_THICK") ||
            raw.contains("CHECK_CIRCLE_FILLED")
    }

    private fun collectPlaylists(
        element: JsonElement?,
        out: MutableMap<String, PlaylistSummary>,
    ) {
        if (element == null || element.isJsonNull) return
        if (element.isJsonArray) {
            for (item in element.asJsonArray) collectPlaylists(item, out)
            return
        }
        if (!element.isJsonObject) return
        val obj = element.asJsonObject

        obj.getAsJsonObject("tileRenderer")?.let { tile ->
            parseTilePlaylist(tile)?.let { summary ->
                out.putIfAbsent(summary.id, summary)
            }
        }
        for (key in PLAYLIST_RENDERER_KEYS) {
            obj.getAsJsonObject(key)?.let { pr ->
                val rawId = pr.str("playlistId") ?: return@let
                val cleanId = rawId.removePrefix("VL").trim()
                if (cleanId.isBlank() || isBuiltInNoiseId(cleanId)) return@let
                val title = readText(pr.get("title")) ?: cleanId
                val thumb = bestThumbnail(pr.getAsJsonObject("thumbnail"))
                    ?: pr.getAsJsonArray("thumbnails")?.firstOrNull()
                        ?.takeIf { it.isJsonObject }?.asJsonObject
                        ?.let(::bestThumbnail)
                val count = readText(pr.get("videoCountText"))
                    ?.filter { it.isDigit() }?.toIntOrNull()
                    ?: pr.str("videoCount")?.filter { it.isDigit() }?.toIntOrNull()
                    ?: readText(pr.get("videoCountShortText"))
                        ?.filter { it.isDigit() }?.toIntOrNull()
                    ?: 1
                out.putIfAbsent(cleanId, PlaylistSummary(cleanId, title, thumb, count))
            }
        }
        for ((_, value) in obj.entrySet()) {
            collectPlaylists(value, out)
        }
    }

    private fun parseTilePlaylist(tile: JsonObject): PlaylistSummary? {
        val contentType = tile.str("contentType")
        val onSelect = tile.getAsJsonObject("onSelectCommand")
        val browseId = onSelect?.getAsJsonObject("browseEndpoint")?.str("browseId")
        val watchPlaylistId = onSelect?.getAsJsonObject("watchEndpoint")?.str("playlistId")
            ?: onSelect?.getAsJsonObject("watchPlaylistEndpoint")?.str("playlistId")

        val isPlaylist = contentType == "TILE_CONTENT_TYPE_PLAYLIST" ||
            (browseId != null && browseId.startsWith("VL")) ||
            (!watchPlaylistId.isNullOrBlank() &&
                onSelect?.getAsJsonObject("watchEndpoint")?.str("videoId").isNullOrBlank())
        if (!isPlaylist) return null

        val rawId = when {
            !watchPlaylistId.isNullOrBlank() -> watchPlaylistId
            browseId != null && browseId.startsWith("VL") -> browseId.removePrefix("VL")
            else -> return null
        }.trim()
        if (rawId.isBlank() || isBuiltInNoiseId(rawId)) return null

        val header = tile.getAsJsonObject("header")?.getAsJsonObject("tileHeaderRenderer")
        val meta = tile.getAsJsonObject("metadata")?.getAsJsonObject("tileMetadataRenderer")
        val title = readText(meta?.get("title"))
            ?: readText(header?.get("title"))
            ?: when (rawId) {
                "WL" -> "Watch Later"
                "LL" -> "Liked Videos"
                else -> rawId
            }
        val thumb = bestThumbnail(header?.getAsJsonObject("thumbnail"))

        var count = 0
        header?.getAsJsonArray("thumbnailOverlays")?.forEach { ov ->
            val txt = ov?.takeIf { it.isJsonObject }?.asJsonObject
                ?.getAsJsonObject("thumbnailOverlayTimeStatusRenderer")
                ?.get("text")
            val parsed = readText(txt)?.filter { it.isDigit() }?.toIntOrNull()
            if (parsed != null && parsed > count) count = parsed
        }
        if (count == 0) {
            extractTileLines(meta).forEach { line ->
                val digits = line.filter { it.isDigit() }
                val lower = line.lowercase(Locale.US)
                if (digits.isNotEmpty() && (lower.contains("video") || lower.contains("vídeo"))) {
                    digits.toIntOrNull()?.let { if (it > count) count = it }
                }
            }
        }
        // Keep the playlist visible even if TV didn't echo the numeric count.
        if (count == 0) count = 1

        return PlaylistSummary(rawId, title, thumb, count)
    }

    private fun isBuiltInNoiseId(id: String): Boolean =
        id.startsWith("RD") || id == "LM"

    private fun collectSubscribedChannelIds(element: JsonElement?, out: MutableSet<String>) {
        if (element == null || element.isJsonNull) return
        if (element.isJsonArray) {
            for (item in element.asJsonArray) collectSubscribedChannelIds(item, out)
            return
        }
        if (!element.isJsonObject) return
        val obj = element.asJsonObject

        for (key in CHANNEL_RENDERER_KEYS) {
            obj.getAsJsonObject(key)?.let { ch ->
                val cid = ch.str("channelId")
                    ?: ch.getAsJsonObject("navigationEndpoint")
                        ?.getAsJsonObject("browseEndpoint")
                        ?.str("browseId")
                if (cid != null && cid.startsWith("UC")) out.add(cid)
            }
        }
        obj.getAsJsonObject("tileRenderer")?.let { tile ->
            val browseId = tile.getAsJsonObject("onSelectCommand")
                ?.getAsJsonObject("browseEndpoint")
                ?.str("browseId")
            val isChannel = tile.str("contentType") == "TILE_CONTENT_TYPE_CHANNEL"
            if (browseId != null && browseId.startsWith("UC") && isChannel) {
                out.add(browseId)
            }
        }
        for ((_, value) in obj.entrySet()) {
            collectSubscribedChannelIds(value, out)
        }
    }

    private fun findContinuationToken(element: JsonElement?): String? {
        if (element == null || element.isJsonNull) return null
        if (element.isJsonArray) {
            for (item in element.asJsonArray) {
                findContinuationToken(item)?.let { return it }
            }
            return null
        }
        if (!element.isJsonObject) return null
        val obj = element.asJsonObject

        obj.getAsJsonObject("nextContinuationData")?.str("continuation")?.takeIf { it.isNotBlank() }?.let { return it }
        obj.getAsJsonObject("reloadContinuationData")?.str("continuation")?.takeIf { it.isNotBlank() }?.let { return it }
        obj.getAsJsonObject("continuationCommand")?.str("token")?.takeIf { it.isNotBlank() }?.let { return it }

        for ((_, value) in obj.entrySet()) {
            findContinuationToken(value)?.let { return it }
        }
        return null
    }

    private fun extractTileLines(meta: JsonObject?): List<String> {
        val lines = meta?.getAsJsonArray("lines") ?: return emptyList()
        val result = ArrayList<String>()
        for (lineEl in lines) {
            val items = lineEl?.takeIf { it.isJsonObject }?.asJsonObject
                ?.getAsJsonObject("lineRenderer")
                ?.getAsJsonArray("items")
                ?: continue
            val parts = ArrayList<String>()
            for (itemEl in items) {
                val item = itemEl?.takeIf { it.isJsonObject }?.asJsonObject
                    ?.getAsJsonObject("lineItemRenderer")
                    ?: continue
                readText(item.get("text"))?.let { parts.add(it) }
            }
            val joined = parts.joinToString(" · ").trim()
            if (joined.isNotEmpty()) result.add(joined)
        }
        return result
    }

    private fun findChannelIdInMenu(tile: JsonObject): String? {
        val items = tile.getAsJsonObject("menu")?.getAsJsonObject("menuRenderer")
            ?.getAsJsonArray("items")
            ?: tile.getAsJsonObject("onLongPressCommand")
                ?.getAsJsonObject("showMenuCommand")
                ?.getAsJsonObject("menu")
                ?.getAsJsonObject("menuRenderer")
                ?.getAsJsonArray("items")
            ?: return null
        for (el in items) {
            val browseId = el?.takeIf { it.isJsonObject }?.asJsonObject
                ?.getAsJsonObject("menuNavigationItemRenderer")
                ?.getAsJsonObject("navigationEndpoint")
                ?.getAsJsonObject("browseEndpoint")
                ?.str("browseId")
            if (browseId != null && browseId.startsWith("UC")) return browseId
        }
        return null
    }

    /** Last resort: any UC browseId reachable inside the tile. */
    private fun findChannelIdDeep(tile: JsonObject): String? {
        val endpoints = ArrayList<JsonObject>()
        collectObjects(tile, "browseEndpoint", endpoints)
        return endpoints.firstNotNullOfOrNull { it.str("browseId")?.takeIf { id -> id.startsWith("UC") } }
    }

    /** "6,6 mi de visualizações", "1.2M views", "23 watching", "3 assistindo"... */
    private fun looksLikeViewCount(text: String): Boolean {
        val lower = text.lowercase(Locale.US)
        return lower.contains("view") || lower.contains("visualiza") ||
            lower.contains("watching") || lower.contains("assistindo")
    }

    /** "2 days ago", "há 4 dias", "Streamed 1 year ago", "hace 3 meses"... */
    private fun looksLikeAgeText(text: String): Boolean {
        val lower = text.lowercase(Locale.US)
        return lower.contains("ago") || lower.contains("há ") || lower.contains("atrás") ||
            lower.contains("streamed") || lower.contains("premiered") ||
            lower.contains("hace ") || lower.contains("il y a ") || lower.contains("назад") ||
            lower.contains("vor ") || lower.contains("전") || lower.contains("前")
    }

    // --- Generic JSON helpers -------------------------------------------------

    private fun findFirstObject(element: JsonElement?, key: String): JsonObject? {
        if (element == null || element.isJsonNull) return null
        if (element.isJsonObject) {
            val obj = element.asJsonObject
            val hit = obj.get(key)
            if (hit != null && hit.isJsonObject) return hit.asJsonObject
            for ((_, value) in obj.entrySet()) {
                findFirstObject(value, key)?.let { return it }
            }
        } else if (element.isJsonArray) {
            for (item in element.asJsonArray) {
                findFirstObject(item, key)?.let { return it }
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
            for ((_, value) in obj.entrySet()) collectObjects(value, key, out)
        } else if (element.isJsonArray) {
            for (item in element.asJsonArray) collectObjects(item, key, out)
        }
    }

    private fun readText(el: JsonElement?): String? {
        if (el == null || el.isJsonNull) return null
        if (el.isJsonPrimitive) return el.asString.takeIf { it.isNotBlank() }
        if (!el.isJsonObject) return null
        val obj = el.asJsonObject
        obj.str("simpleText")?.takeIf { it.isNotBlank() }?.let { return it }
        obj.str("content")?.takeIf { it.isNotBlank() }?.let { return it }
        val runs = obj.getAsJsonArray("runs") ?: return null
        val joined = buildString {
            for (r in runs) {
                if (r.isJsonObject) r.asJsonObject.str("text")?.let { append(it) }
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
            val u = o.str("url") ?: continue
            val w = o.get("width")?.takeIf { it.isJsonPrimitive }?.asInt ?: 0
            val h = o.get("height")?.takeIf { it.isJsonPrimitive }?.asInt ?: 0
            val area = w * h
            if (area >= bestArea) {
                bestArea = area
                bestUrl = if (u.startsWith("//")) "https:$u" else u
            }
        }
        return bestUrl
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

    private fun parseApproxCount(raw: String): Int {
        val cleaned = raw.lowercase(Locale.US)
            .replace("views", "")
            .replace("visualizações", "")
            .replace("visualizacoes", "")
            .replace("de", "")
            .trim()
        val match = COUNT_REGEX.find(cleaned) ?: return -1
        val numStr = match.groupValues[1].replace(",", ".").replace(" ", "")
        val num = numStr.toDoubleOrNull() ?: return -1
        val suffix = match.groupValues[2].trim()
        val mult = when (suffix) {
            "k", "mil" -> 1_000.0
            "m", "mi", "mln" -> 1_000_000.0
            "b", "bi" -> 1_000_000_000.0
            else -> 1.0
        }
        return (num * mult).toLong().coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
    }

    private fun JsonObject.str(key: String): String? =
        get(key)?.takeIf { it.isJsonPrimitive }?.asString

    companion object {
        private const val TAG = "SmartTubeAccount"
        const val TV_TOKEN_PREFIX = "tv:"
        private const val TV_CLIENT_ID = "7"
        private const val TV_CLIENT_VERSION = "7.20260901.15.00"
        private const val WEB_CLIENT_VERSION = "2.20250115.01.00"
        private const val WEB_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"

        private val COUNT_REGEX = Regex("""(\d+(?:[.,]\d+)?)\s*(k|m|b|mil|mi|bi|mln)?""")

        private val VIDEO_RENDERER_KEYS = listOf(
            "playlistVideoRenderer",
            "gridVideoRenderer",
            "compactVideoRenderer",
            "videoRenderer",
            "pivotVideoRenderer",
            "reelItemRenderer",
        )
        private val PLAYLIST_RENDERER_KEYS = listOf(
            "gridPlaylistRenderer",
            "pivotPlaylistRenderer",
            "compactPlaylistRenderer",
            "playlistRenderer",
        )
        private val CHANNEL_RENDERER_KEYS = listOf(
            "pivotChannelRenderer",
            "gridChannelRenderer",
            "compactChannelRenderer",
        )
    }
}
