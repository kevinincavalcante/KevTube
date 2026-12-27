package com.fazilvk.fluxtube.kevtune

import android.content.Context
import android.util.Log
import com.fazilvk.fluxtube.grayjay.GrayJayAuthStore
import com.fazilvk.fluxtube.smarttube.SmartTubeAccountClient
import com.fazilvk.fluxtube.smarttube.SmartTubeTvAuth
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
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * Hybrid YouTube Music InnerTube client (`WEB_REMIX` at `music.youtube.com`),
 * modeled after MeeTube's `MusicApi.java`:
 *
 * 1. **Web sign-in mode (`web`)**: When [GrayJayAuthStore] has `.youtube.com`
 *    cookies containing `SAPISID`, sends them with `Origin: https://music.youtube.com`
 *    and `Authorization: SAPISIDHASH ...` for full YouTube Music personalization,
 *    library, mixes, likes and history.
 * 2. **TV OAuth2 fallback mode (`tv`)**: When only [SmartTubeTvAuth] is signed in,
 *    keeps catalog/search/explore/albums/artists/radio/lyrics on anonymous
 *    `WEB_REMIX` (with `visitorData`), and pulls user playlists, liked music,
 *    history and like actions from [SmartTubeAccountClient].
 * 3. **Anonymous mode (`anonymous`)**: Full YouTube Music browsing, search,
 *    albums, artists, playlists, radio and lyrics using persisted `visitorData`.
 */
class KevTuneMusicClient(
    private val appContext: Context,
    private val tvAuth: SmartTubeTvAuth,
    private val tvAccountClient: SmartTubeAccountClient,
    private val webAuthStore: GrayJayAuthStore = GrayJayAuthStore(appContext),
) {
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val gson = Gson()
    private val jsonMedia = "application/json; charset=utf-8".toMediaType()
    // Dedicated client: never inherits TV interceptors or www.youtube.com cookies.
    private val http = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(25, TimeUnit.SECONDS)
        .writeTimeout(25, TimeUnit.SECONDS)
        .callTimeout(30, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    private data class CachedPage(
        val timestampMs: Long,
        val shelves: JsonArray,
        val continuation: String?,
        val chips: JsonArray = JsonArray(),
    )

    private val pageCache = ConcurrentHashMap<String, CachedPage>()

    @Volatile
    private var cachedVisitor: String? = prefs.getString(KEY_VISITOR, null)

    @Volatile
    private var rejectedGl: String? = null

    fun isWebSignedIn(): Boolean {
        val cookies = webAuthStore.flattenedAuthCookies() ?: return false
        return extractSapisid(cookies) != null
    }

    fun isTvSignedIn(): Boolean = tvAuth.isLoggedIn()

    fun getAuthStatus(): String {
        val web = isWebSignedIn()
        val tv = isTvSignedIn()
        val mode = when {
            web -> "web"
            tv -> "tv"
            else -> "anonymous"
        }
        return gson.toJson(
            JsonObject().apply {
                addProperty("webSignedIn", web)
                addProperty("tvSignedIn", tv)
                addProperty("mode", mode)
            },
        )
    }

    // --- Home & Explore -------------------------------------------------------

    fun getHome(params: String?, continuation: String?): String {
        val response = if (continuation.isNullOrBlank()) {
            val body = JsonObject().apply {
                addProperty("browseId", "FEmusic_home")
                if (!params.isNullOrBlank()) addProperty("params", params)
            }
            post("browse", body)
        } else {
            val encoded = URLEncoder.encode(continuation, "UTF-8")
            post("browse?ctoken=$encoded&continuation=$encoded&type=next", JsonObject())
        }

        val shelves = JsonArray()
        val targetNode = if (continuation.isNullOrBlank()) {
            response.get("contents")
        } else {
            response.get("continuationContents")
        }
        walkShelves(targetNode, shelves)

        val list = findFirst(response, "sectionListRenderer", "sectionListContinuation")
        val nextToken = list?.getAsJsonArray("continuations")
            ?.firstOrNull()?.asObj()
            ?.getAsJsonObject("nextContinuationData")
            ?.str("continuation")

        val chips = parseChips(response)

        val out = JsonObject().apply {
            add("shelves", shelves)
            add("chips", chips)
            if (!nextToken.isNullOrBlank()) addProperty("nextPage", nextToken)
        }
        return gson.toJson(out)
    }

    /**
     * Filter chips (All / Songs / Albums / Singles & EPs / Videos on an artist
     * page, the mood chips on Home): each navigates the same browseId with its
     * own params. The currently-selected chip carries no navigationEndpoint, so
     * it is naturally absent - callers prepend their own "All".
     */
    private fun parseChips(response: JsonElement): JsonArray {
        val chips = JsonArray()
        val cloud = findFirst(response, "chipCloudRenderer")
        val chipArr = cloud?.getAsJsonArray("chips") ?: return chips
        for (el in chipArr) {
            val chip = el.asObj()?.getAsJsonObject("chipCloudChipRenderer") ?: continue
            val title = readText(chip.get("text")) ?: continue
            val chipParams = chip.objAt("navigationEndpoint", "browseEndpoint")?.str("params")
                ?: continue
            chips.add(
                JsonObject().apply {
                    addProperty("title", title)
                    addProperty("params", chipParams)
                },
            )
        }
        return chips
    }

    fun getExplore(): String = browse("FEmusic_explore", null)

    // --- Browse (Album / Artist / Playlist / Moods / Library) -----------------

    fun browse(browseId: String, params: String?): String {
        val webSigned = isWebSignedIn()
        val cacheKey = "$browseId|${params.orEmpty()}|$webSigned"
        val cacheable = shouldCache(browseId)
        if (cacheable) {
            pageCache[cacheKey]?.let { cached ->
                if (System.currentTimeMillis() - cached.timestampMs < PAGE_TTL_MS) {
                    return gson.toJson(
                        JsonObject().apply {
                            add("shelves", cached.shelves)
                            add("chips", cached.chips)
                            if (!cached.continuation.isNullOrBlank()) {
                                addProperty("continuation", cached.continuation)
                            }
                        },
                    )
                }
            }
        }

        val body = JsonObject().apply {
            addProperty("browseId", browseId)
            if (!params.isNullOrBlank()) addProperty("params", params)
        }
        val response = runCatching { post("browse", body) }.getOrElse { err ->
            if (!webSigned && isTvSignedIn() && browseId.startsWith("VL")) {
                fetchTvPlaylistAsShelves(browseId.removePrefix("VL"))?.let { return gson.toJson(it) }
            }
            throw err
        }
        // InterTune-style incremental pagination: return page 1 immediately
        // plus the continuation token instead of blocking on up to 25 serial
        // HTTP round-trips before the first frame renders.
        val nextContinuation = if (browseId.startsWith("VL")) {
            extractPlaylistContinuation(response)
        } else {
            null
        }
        if (browseId.startsWith("FEmusic_library") || browseId.startsWith("FEmusic_liked")) {
            runCatching { fetchRestOfLibrary(response) }
                .onFailure { Log.w(TAG, "Library continuation failed: ${it.message}") }
        }

        val shelves = JsonArray()
        val header = extractHeader(response)
        var headItem: JsonObject? = null
        if (header != null) {
            headItem = header.getAsJsonArray("items")?.firstOrNull()?.asObj()
            if (headItem != null && headItem.str("saveId") == null &&
                browseId.startsWith("VL") && browseId != "VLLM"
            ) {
                headItem.addProperty("saveId", browseId.removePrefix("VL"))
            }
            shelves.add(header)
        }

        walkShelves(response.get("contents"), shelves, null)

        // Fallback for private TV playlists when WEB_REMIX anonymous returns no tracks.
        val hasTracks = shelves.any {
            val s = it.asObj()
            s != null && !s.bool("header") && (s.getAsJsonArray("items")?.size() ?: 0) > 0
        }
        if (!hasTracks && !webSigned && isTvSignedIn() && browseId.startsWith("VL")) {
            fetchTvPlaylistAsShelves(browseId.removePrefix("VL"))?.let { return gson.toJson(it) }
        }

        if (headItem != null && browseId.startsWith("MPRE")) {
            enrichAlbumSongs(headItem, browseId, shelves)
        }

        val chips = parseChips(response)
        if (cacheable) {
            val now = System.currentTimeMillis()
            pageCache.entries.removeIf { now - it.value.timestampMs >= PAGE_TTL_MS }
            pageCache[cacheKey] = CachedPage(now, shelves, nextContinuation, chips)
        }
        return gson.toJson(
            JsonObject().apply {
                add("shelves", shelves)
                add("chips", chips)
                if (!nextContinuation.isNullOrBlank()) {
                    addProperty("continuation", nextContinuation)
                }
            },
        )
    }

    /**
     * Fetches one incremental page of playlist items using the [continuation]
     * token returned by [browse] or a previous [browseContinuation] call.
     */
    fun browseContinuation(continuation: String): String {
        val body = JsonObject().apply { addProperty("continuation", continuation) }
        val response = post("browse", body)
        val items = JsonArray()
        val actionRows = findFirst(
            response.get("onResponseReceivedActions"),
            "appendContinuationItemsAction",
        )?.getAsJsonArray("continuationItems")
        val legacyShelf = findFirst(
            response.get("continuationContents"),
            "musicPlaylistShelfContinuation",
            "musicShelfContinuation",
        )
        val rows = actionRows ?: legacyShelf?.getAsJsonArray("contents")
        parseItems(rows, items)

        val nextToken = (
            extractContinuationFromRows(rows)
                ?: legacyShelf?.getAsJsonArray("continuations")
                    ?.firstOrNull()?.asObj()
                    ?.getAsJsonObject("nextContinuationData")
                    ?.str("continuation")
            )?.takeIf { it.isNotBlank() && it != continuation }

        return gson.toJson(
            JsonObject().apply {
                add("items", items)
                if (!nextToken.isNullOrBlank()) {
                    addProperty("continuation", nextToken)
                }
            },
        )
    }

    private fun fetchTvPlaylistAsShelves(playlistId: String): JsonObject? {
        return runCatching {
            val cleanId = playlistId.removePrefix("VL").trim()
            val raw = tvAccountClient.getAuthenticatedPlaylist(cleanId)
            val root = JsonParser.parseString(raw).asJsonObject
            val vids = root.getAsJsonArray("videos") ?: return null
            val shelves = JsonArray()
            val title = root.str("name") ?: cleanId
            val uploader = root.str("uploaderName")
            val thumb = root.str("thumbnailUrl")

            shelves.add(
                JsonObject().apply {
                    addProperty("header", true)
                    add(
                        "items",
                        JsonArray().apply {
                            add(
                                JsonObject().apply {
                                    addProperty("kind", KIND_CARD)
                                    addProperty("title", title)
                                    uploader?.let { addProperty("subtitle", it) }
                                    thumb?.let { addProperty("art", it) }
                                    addProperty("saveId", cleanId)
                                },
                            )
                        },
                    )
                },
            )

            val trackItems = JsonArray()
            for (el in vids) {
                val v = el.asObj() ?: continue
                val vid = extractVideoId(v.str("url").orEmpty()) ?: continue
                trackItems.add(
                    JsonObject().apply {
                        addProperty("kind", KIND_SONG)
                        addProperty("videoId", vid)
                        addProperty("playlistId", cleanId)
                        addProperty("title", v.str("name") ?: "Track")
                        v.str("uploaderName")?.let {
                            addProperty("subtitle", it)
                            addProperty("artist", it)
                        }
                        v.str("thumbnailUrl")?.let { addProperty("art", it) }
                    },
                )
            }
            if (trackItems.size() > 0) {
                shelves.add(
                    JsonObject().apply {
                        add("items", trackItems)
                    },
                )
            }
            JsonObject().apply { add("shelves", shelves) }
        }.onFailure {
            Log.w(TAG, "TV playlist fallback($playlistId) failed: ${it.message}")
        }.getOrNull()
    }

    /**
     * Hybrid Library:
     * - In `web` mode, loads YouTube Music's real Library landing, playlists,
     *   albums, artists and liked music via `WEB_REMIX`.
     * - In `tv` mode (OAuth2 TV only), builds music-friendly shelves from
     *   [SmartTubeAccountClient] (playlists, Liked Music `LL`, History).
     * - In `anonymous` mode, returns empty shelves with `mode: "anonymous"`.
     */
    fun getLibrary(): String {
        val web = isWebSignedIn()
        val tv = isTvSignedIn()
        val shelves = JsonArray()

        if (web) {
            // Pull dedicated Library shelves from YT Music without the raw
            // `FEmusic_library_landing` shelf (which has no title, duplicates
            // playlists, and mixes regular YouTube profiles with artists).
            val librarySections = listOf(
                "FEmusic_liked_playlists" to "Playlists",
                "FEmusic_liked_albums" to "Álbuns",
            )
            for ((id, fallbackTitle) in librarySections) {
                runCatching {
                    val root = JsonParser.parseString(browse(id, null)).asJsonObject
                    val arr = root.getAsJsonArray("shelves") ?: return@runCatching
                    val seenIds = mutableSetOf<String>()
                    for (el in arr) {
                        val shelf = el.asObj() ?: continue
                        if (shelf.bool("header")) continue
                        if (shelf.str("title").isNullOrBlank()) {
                            shelf.addProperty("title", fallbackTitle)
                        }
                        val rawItems = shelf.getAsJsonArray("items") ?: continue
                        val filtered = JsonArray()
                        for (itEl in rawItems) {
                            val itObj = itEl.asObj() ?: continue
                            val browseId = itObj.str("browseId")
                            if (isHiddenVideoPlaylist(browseId, itObj.str("title"))) continue
                            val dedupeKey = browseId?.removePrefix("VL")?.trim().orEmpty()
                            if (dedupeKey.isNotEmpty() && !seenIds.add(dedupeKey)) continue
                            filtered.add(itObj)
                        }
                        if (filtered.size() > 0) {
                            shelf.add("items", filtered)
                            shelves.add(shelf)
                        }
                    }
                }.onFailure { Log.w(TAG, "WEB_REMIX library($id) failed: ${it.message}") }
            }

            // Artists: merge followed artists (`corpus_artists`) and library
            // track artists (`corpus_track_artists`), excluding regular YouTube
            // user channels/profiles (`MUSIC_PAGE_TYPE_USER_CHANNEL`, "Perfil • @...").
            val artistItems = JsonArray()
            val seenArtists = mutableSetOf<String>()
            val artistSources = listOf(
                "FEmusic_library_corpus_artists" to true,
                "FEmusic_library_corpus_track_artists" to false,
            )
            for ((id, requireArtistPageType) in artistSources) {
                runCatching {
                    val root = JsonParser.parseString(browse(id, null)).asJsonObject
                    val arr = root.getAsJsonArray("shelves") ?: return@runCatching
                    for (el in arr) {
                        val shelf = el.asObj() ?: continue
                        if (shelf.bool("header")) continue
                        val rawItems = shelf.getAsJsonArray("items") ?: continue
                        for (itEl in rawItems) {
                            val itObj = itEl.asObj() ?: continue
                            if (isNonArtistUserChannel(itObj)) continue
                            val pageType = itObj.str("pageType")?.uppercase(Locale.ROOT).orEmpty()
                            if (requireArtistPageType && !pageType.contains("ARTIST")) continue
                            val browseId = itObj.str("browseId") ?: continue
                            val dedupeKey = browseId.removePrefix("MPLA").trim()
                            if (dedupeKey.isNotEmpty() && !seenArtists.add(dedupeKey)) continue
                            artistItems.add(itObj)
                        }
                    }
                }.onFailure { Log.w(TAG, "WEB_REMIX library($id) failed: ${it.message}") }
            }
            if (artistItems.size() > 0) {
                shelves.add(
                    JsonObject().apply {
                        addProperty("title", "Artistas")
                        add("items", artistItems)
                    },
                )
            }

            // History
            runCatching {
                val root = JsonParser.parseString(browse("FEmusic_history", null)).asJsonObject
                val arr = root.getAsJsonArray("shelves") ?: return@runCatching
                for (el in arr) {
                    val shelf = el.asObj() ?: continue
                    if (shelf.bool("header")) continue
                    if (shelf.str("title").isNullOrBlank()) {
                        shelf.addProperty("title", "Histórico")
                    }
                    val rawItems = shelf.getAsJsonArray("items") ?: continue
                    val filtered = JsonArray()
                    for (itEl in rawItems) {
                        val itObj = itEl.asObj() ?: continue
                        if (isHiddenVideoPlaylist(itObj.str("browseId"), itObj.str("title"))) continue
                        filtered.add(itObj)
                    }
                    if (filtered.size() > 0) {
                        shelf.add("items", filtered)
                        shelves.add(shelf)
                    }
                }
            }.onFailure { Log.w(TAG, "WEB_REMIX library(FEmusic_history) failed: ${it.message}") }

            return gson.toJson(
                JsonObject().apply {
                    addProperty("mode", "web")
                    add("shelves", shelves)
                },
            )
        }

        if (tv) {
            // Playlists from TV OAuth2 (excluding video-only WL / LL)
            runCatching {
                val raw = tvAccountClient.getUserPlaylistSummaries()
                val arr = JsonParser.parseString(raw).asJsonArray
                val items = JsonArray()
                for (el in arr) {
                    val obj = el.asObj() ?: continue
                    val pid = obj.str("id") ?: continue
                    val title = obj.str("title") ?: continue
                    val browseId = if (pid.startsWith("VL")) pid else "VL$pid"
                    if (isHiddenVideoPlaylist(browseId, title)) continue
                    val thumb = obj.str("thumbnailUrl")
                    val count = obj.str("videoCount") ?: obj.get("videoCount")?.toString()
                    items.add(
                        JsonObject().apply {
                            addProperty("kind", KIND_CARD)
                            addProperty("title", title)
                            if (!count.isNullOrBlank() && count != "-1") {
                                addProperty("subtitle", "$count tracks")
                            }
                            if (!thumb.isNullOrBlank()) addProperty("art", thumb)
                            addProperty("browseId", browseId)
                        },
                    )
                }
                if (items.size() > 0) {
                    shelves.add(
                        JsonObject().apply {
                            addProperty("title", "Your playlists")
                            add("items", items)
                        },
                    )
                }
            }.onFailure { Log.w(TAG, "TV library playlists failed: ${it.message}") }

            // History from TV OAuth2
            runCatching {
                val raw = tvAccountClient.getUserHistory()
                val root = JsonParser.parseString(raw).asJsonObject
                val vids = root.getAsJsonArray("videos")
                val items = JsonArray()
                if (vids != null) {
                    val max = minOf(vids.size(), 25)
                    for (i in 0 until max) {
                        val v = vids[i].asObj() ?: continue
                        val url = v.str("url") ?: continue
                        val videoId = extractVideoId(url) ?: continue
                        items.add(
                            JsonObject().apply {
                                addProperty("kind", KIND_SONG)
                                addProperty("videoId", videoId)
                                addProperty("playlistId", "RDAMVM$videoId")
                                addProperty("title", v.str("name") ?: "Track")
                                addProperty("subtitle", v.str("uploaderName") ?: "")
                                addProperty("artist", v.str("uploaderName") ?: "")
                                v.str("thumbnailUrl")?.let { addProperty("art", it) }
                            },
                        )
                    }
                }
                if (items.size() > 0) {
                    shelves.add(
                        JsonObject().apply {
                            addProperty("title", "Recently played (TV account)")
                            add("items", items)
                        },
                    )
                }
            }.onFailure { Log.w(TAG, "TV library history failed: ${it.message}") }

            return gson.toJson(
                JsonObject().apply {
                    addProperty("mode", "tv")
                    add("shelves", shelves)
                },
            )
        }

        return gson.toJson(
            JsonObject().apply {
                addProperty("mode", "anonymous")
                add("shelves", shelves)
            },
        )
    }

    // --- Search & Suggestions -------------------------------------------------

    fun search(query: String, filter: String?): String {
        val body = JsonObject().apply {
            addProperty("query", query)
            val params = FILTER_PARAMS[filter?.lowercase(Locale.ROOT) ?: "all"]
            if (!params.isNullOrBlank()) addProperty("params", params)
        }
        val response = post("search", body)
        val shelves = JsonArray()
        walkShelves(response.get("contents"), shelves)
        return gson.toJson(JsonObject().apply { add("shelves", shelves) })
    }

    fun getSuggestions(input: String): String {
        val body = JsonObject().apply { addProperty("input", input) }
        val response = post("music/get_search_suggestions", body)
        val words = JsonArray()
        val items = JsonArray()
        val sections = response.getAsJsonArray("contents")
        if (sections != null) {
            for (sec in sections) {
                val rows = sec.asObj()
                    ?.objAt("searchSuggestionsSectionRenderer")
                    ?.getAsJsonArray("contents") ?: continue
                for (rowEl in rows) {
                    val wrapper = rowEl.asObj() ?: continue
                    val sug = wrapper.getAsJsonObject("searchSuggestionRenderer")
                        ?: wrapper.getAsJsonObject("historySuggestionRenderer")
                    if (sug != null) {
                        val txt = readText(sug.get("suggestion"))
                        if (!txt.isNullOrBlank()) words.add(txt)
                    } else {
                        parseItem(wrapper)?.let { items.add(it) }
                    }
                }
            }
        }
        return gson.toJson(
            JsonObject().apply {
                add("words", words)
                add("items", items)
            },
        )
    }

    // --- Radio / Up Next Queue ------------------------------------------------

    fun getRadio(videoId: String, playlistId: String?): String {
        val listId = playlistId?.takeIf { it.isNotBlank() } ?: "RDAMVM$videoId"
        val body = JsonObject().apply {
            addProperty("videoId", videoId)
            addProperty("playlistId", listId)
            addProperty("isAudioOnly", true)
        }
        val response = post("next", body)
        val panels = mutableListOf<JsonObject>()
        collectQueuePanels(response, panels, 0)
        val seen = HashSet<String>()
        val items = JsonArray()
        for (renderer in panels) {
            val id = renderer.str("videoId") ?: continue
            if (!seen.add(id)) continue
            val title = readText(renderer.get("title")) ?: continue
            val byline = renderer.get("longBylineText")
            val item = JsonObject().apply {
                addProperty("kind", KIND_SONG)
                addProperty("videoId", id)
                addProperty("playlistId", listId)
                addProperty("title", title)
                readText(byline)?.let { addProperty("subtitle", it) }
                readText(renderer.get("lengthText"))?.let { addProperty("duration", it) }
                bestThumb(renderer)?.let { addProperty("art", it) }
                attachLinks(this, byline)
                if (str("artistId") != null) {
                    extractArtists(byline)?.let { addProperty("artist", it) }
                }
            }
            items.add(item)
        }
        return gson.toJson(JsonObject().apply { add("items", items) })
    }

    // --- Lyrics (LRCLIB synced LRC first, YT Music plain fallback) ------------

    fun getLyrics(
        videoId: String,
        title: String? = null,
        artist: String? = null,
        durationSec: Int = 0,
    ): String {
        val nextBody = JsonObject().apply {
            addProperty("videoId", videoId)
            addProperty("isAudioOnly", true)
        }
        val nextResp = runCatching { post("next", nextBody) }.getOrNull()

        // Prefer explicit title/artist from caller, fall back to /next metadata.
        val resolvedTitle = title?.takeIf { it.isNotBlank() }
            ?: nextResp?.let { extractCurrentTrackTitle(it, videoId) }
        val resolvedArtist = artist?.takeIf { it.isNotBlank() }
            ?: nextResp?.let { extractCurrentTrackArtist(it, videoId) }

        // 1) Try LRCLIB for timestamped synced lyrics (like MeeTube's Lyrics.java).
        if (!resolvedTitle.isNullOrBlank()) {
            runCatching {
                fetchLrclibSyncedLyrics(resolvedTitle, resolvedArtist, durationSec)
            }.getOrNull()?.let { return gson.toJson(it) }
        }

        // 2) Fallback: YouTube Music's own plain lyrics (MPLYt... browseId).
        val lyricsBrowseId = nextResp?.let { findLyricsBrowseId(it, 0) }
            ?: return gson.toJson(JsonObject().apply { addProperty("available", false) })

        val browseResp = post(
            "browse",
            JsonObject().apply { addProperty("browseId", lyricsBrowseId) },
        )
        val shelf = findFirst(browseResp, "musicDescriptionShelfRenderer")
        val text = readText(shelf?.get("description"))
        val footer = readText(shelf?.get("footer"))
        if (text.isNullOrBlank()) {
            return gson.toJson(JsonObject().apply { addProperty("available", false) })
        }
        return gson.toJson(
            JsonObject().apply {
                addProperty("available", true)
                addProperty("synced", false)
                addProperty("text", text)
                if (!footer.isNullOrBlank()) addProperty("source", footer)
            },
        )
    }

    private fun fetchLrclibSyncedLyrics(
        rawTitle: String,
        rawArtist: String?,
        durationSec: Int,
    ): JsonObject? {
        val cleanTitle = cleanLyricsNoise(rawTitle).trim()
        if (cleanTitle.isBlank()) return null
        val primaryArtist = rawArtist
            ?.replace(Regex("\\s*-\\s*Topic$", RegexOption.IGNORE_CASE), "")
            ?.split(Regex("\\s*(?:,|&|/|\\band\\b|\\bfeat\\.?|\\bft\\.?|\\bx\\b|•)\\s*", RegexOption.IGNORE_CASE))
            ?.firstOrNull()
            ?.trim()
            .orEmpty()

        val encodedTrack = URLEncoder.encode(cleanTitle, "UTF-8")
        val url = buildString {
            append("https://lrclib.net/api/search?track_name=")
            append(encodedTrack)
            if (primaryArtist.isNotBlank()) {
                append("&artist_name=")
                append(URLEncoder.encode(primaryArtist, "UTF-8"))
            }
        }
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", "KevTube/KevTune (https://github.com/kevinincavalcante/KevTube)")
            .get()
            .build()

        val candidates = http.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) return null
            val body = resp.body?.string().orEmpty()
            if (body.isBlank()) return null
            runCatching { JsonParser.parseString(body).asJsonArray }.getOrNull() ?: return null
        }

        // Pick best synced match (duration within 8s preferred; otherwise first synced).
        var bestSynced: JsonObject? = null
        var bestDiff = Int.MAX_VALUE
        var fallbackPlain: JsonObject? = null

        for (el in candidates) {
            val obj = el.asObj() ?: continue
            val synced = obj.str("syncedLyrics")
            val plain = obj.str("plainLyrics")
            val candDur = obj.get("duration")?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asInt ?: 0
            val diff = if (durationSec > 0 && candDur > 0) kotlin.math.abs(candDur - durationSec) else 999

            if (!synced.isNullOrBlank()) {
                val parsed = parseLrcLines(synced)
                if (parsed.size() >= 4) {
                    if (durationSec > 0 && candDur > 0 && diff <= 8 && diff < bestDiff) {
                        bestDiff = diff
                        bestSynced = obj
                    } else if (bestSynced == null && (durationSec <= 0 || candDur <= 0 || diff <= 15)) {
                        bestSynced = obj
                    }
                }
            } else if (fallbackPlain == null && !plain.isNullOrBlank() && plain.lines().size >= 4) {
                fallbackPlain = obj
            }
        }

        bestSynced?.let { chosen ->
            val lrc = chosen.str("syncedLyrics").orEmpty()
            val lines = parseLrcLines(lrc)
            if (lines.size() >= 4) {
                val plainJoin = buildString {
                    for (i in 0 until lines.size()) {
                        val txt = lines[i].asObj()?.str("text").orEmpty()
                        if (i > 0) append('\n')
                        append(txt)
                    }
                }
                return JsonObject().apply {
                    addProperty("available", true)
                    addProperty("synced", true)
                    add("syncedLines", lines)
                    addProperty("text", plainJoin)
                    addProperty("source", "Sincronizada • LRCLIB")
                }
            }
        }

        fallbackPlain?.let { chosen ->
            val plain = chosen.str("plainLyrics").orEmpty()
            return JsonObject().apply {
                addProperty("available", true)
                addProperty("synced", false)
                addProperty("text", plain)
                addProperty("source", "LRCLIB")
            }
        }
        return null
    }

    private fun parseLrcLines(lrc: String): JsonArray {
        val stampRegex = Regex("""\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?]""")
        val entries = mutableListOf<Pair<Long, String>>()
        for (rawLine in lrc.lines()) {
            val matches = stampRegex.findAll(rawLine).toList()
            if (matches.isEmpty()) continue
            val text = rawLine.substring(matches.last().range.last + 1)
                .replace(Regex("""<\d{1,3}:\d{2}[.:]\d{1,3}>"""), "")
                .trim()
            if (text.isBlank()) continue
            for (m in matches) {
                val min = m.groupValues[1].toLongOrNull() ?: 0L
                val sec = m.groupValues[2].toLongOrNull() ?: 0L
                val fracRaw = m.groupValues[3]
                val fracMs = when (fracRaw.length) {
                    1 -> (fracRaw.toLongOrNull() ?: 0L) * 100L
                    2 -> (fracRaw.toLongOrNull() ?: 0L) * 10L
                    3 -> fracRaw.toLongOrNull() ?: 0L
                    else -> 0L
                }
                val timeMs = (min * 60_000L) + (sec * 1_000L) + fracMs
                entries.add(timeMs to text)
            }
        }
        entries.sortBy { it.first }
        val arr = JsonArray()
        for ((timeMs, text) in entries) {
            arr.add(
                JsonObject().apply {
                    addProperty("timeMs", timeMs)
                    addProperty("text", text)
                },
            )
        }
        return arr
    }

    private fun cleanLyricsNoise(raw: String): String {
        return raw
            .replace(Regex("""[({\[]\s*(?:from|feat|ft|featuring|with|official|lyric|lyrical|video|audio|full|clipe|ao vivo)\b[^)}\]]*[)}\]]""", RegexOption.IGNORE_CASE), "")
            .replace(Regex("""\s(?:feat|ft|featuring)\.?\s.*$""", RegexOption.IGNORE_CASE), "")
            .replace(Regex("""\s*-\s*(?:remaster(?:ed)?|radio edit|single version|ao vivo).*$""", RegexOption.IGNORE_CASE), "")
            .replace(Regex("""\s{2,}"""), " ")
            .trim()
    }

    private fun extractCurrentTrackTitle(nextResp: JsonObject, videoId: String): String? {
        val panels = mutableListOf<JsonObject>()
        collectQueuePanels(nextResp, panels, 0)
        val match = panels.firstOrNull { it.str("videoId") == videoId } ?: panels.firstOrNull()
        return readText(match?.get("title"))
    }

    private fun extractCurrentTrackArtist(nextResp: JsonObject, videoId: String): String? {
        val panels = mutableListOf<JsonObject>()
        collectQueuePanels(nextResp, panels, 0)
        val match = panels.firstOrNull { it.str("videoId") == videoId } ?: panels.firstOrNull()
        val byline = match?.get("longBylineText")
        return extractArtists(byline) ?: readText(byline)?.substringBefore("•")?.trim()
    }

    fun deletePlaylist(playlistId: String): Boolean {
        val cleanId = playlistId.removePrefix("VL").trim()
        if (cleanId.length < 5 || cleanId == "WL" || cleanId == "LL") return false
        if (isWebSignedIn()) {
            post("playlist/delete", JsonObject().apply { addProperty("playlistId", cleanId) })
            pageCache.entries.removeIf { it.key.startsWith("VL$cleanId|") }
            return true
        }
        if (isTvSignedIn()) {
            return tvAccountClient.deletePlaylist(cleanId)
        }
        throw IOException("Sign in to delete playlists")
    }

    private fun findLyricsBrowseId(node: JsonElement?, depth: Int): String? {
        if (node == null || depth > 25) return null
        if (node.isJsonArray) {
            for (el in node.asJsonArray) {
                findLyricsBrowseId(el, depth + 1)?.let { return it }
            }
        } else if (node.isJsonObject) {
            val obj = node.asJsonObject
            val browseId = obj.objAt("endpoint", "browseEndpoint")?.str("browseId")
            if (browseId != null && browseId.startsWith("MPLYt")) return browseId
            val direct = obj.objAt("browseEndpoint")?.str("browseId")
            if (direct != null && direct.startsWith("MPLYt")) return direct
            for ((_, v) in obj.entrySet()) {
                findLyricsBrowseId(v, depth + 1)?.let { return it }
            }
        }
        return null
    }

    // --- Actions (Rate / Save Playlist) --------------------------------------

    fun rate(videoId: String, action: String): Boolean {
        val safeAction = when (action) {
            "like", "dislike", "removelike" -> action
            else -> "like"
        }
        if (isWebSignedIn()) {
            val body = JsonObject().apply {
                add("target", JsonObject().apply { addProperty("videoId", videoId) })
            }
            post("like/$safeAction", body)
            return true
        }
        if (isTvSignedIn()) {
            return tvAccountClient.setLike(videoId, like = safeAction == "like")
        }
        throw IOException("Sign in to like tracks")
    }

    fun savePlaylist(playlistId: String, save: Boolean): Boolean {
        if (!isWebSignedIn()) {
            throw IOException("YouTube Music web login required to save albums/playlists")
        }
        val body = JsonObject().apply {
            add("target", JsonObject().apply { addProperty("playlistId", playlistId) })
        }
        post(if (save) "like/like" else "like/removelike", body)
        return save
    }

    /**
     * InterTune semantics: favoriting an artist is the account's subscription
     * to the artist's channel (InnerTube subscription/subscribe), so the heart
     * mirrors YouTube Music both ways. TV OAuth2 falls back to its own
     * subscription endpoint.
     */
    fun subscribeChannel(channelId: String, subscribe: Boolean): Boolean {
        if (isWebSignedIn()) {
            val body = JsonObject().apply {
                add("channelIds", JsonArray().apply { add(channelId) })
            }
            post(
                if (subscribe) "subscription/subscribe" else "subscription/unsubscribe",
                body,
            )
            // The artist page caches its shelves for a few minutes: evict the
            // channel's entries so the next open reads the new subscribed
            // state straight from the account.
            pageCache.entries.removeIf { it.key.startsWith("$channelId|") }
            return subscribe
        }
        if (isTvSignedIn()) {
            return tvAccountClient.setSubscribed(channelId, subscribe)
        }
        throw IOException("Sign in to favorite artists")
    }

    fun isLiked(videoId: String): Boolean {
        if (!isWebSignedIn()) return false
        return runCatching {
            val raw = gson.toJson(
                post(
                    "next",
                    JsonObject().apply {
                        addProperty("videoId", videoId)
                        addProperty("isAudioOnly", true)
                    },
                ),
            )
            val key = "\"likeButtonRenderer\""
            var at = raw.indexOf(key)
            while (at >= 0) {
                val near = raw.substring(at, minOf(raw.length, at + 800))
                if (near.contains("\"videoId\":\"$videoId\"")) {
                    return@runCatching near.contains("\"likeStatus\":\"LIKE\"")
                }
                at = raw.indexOf(key, at + 1)
            }
            false
        }.getOrDefault(false)
    }

    // --- HTTP & InnerTube Auth ------------------------------------------------

    private fun post(endpoint: String, body: JsonObject): JsonObject {
        val day = SimpleDateFormat("yyyyMMdd", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }
        val version = "1.${day.format(Date())}.01.00"
        val locale = Locale.getDefault()
        val hl = locale.language.ifBlank { "en" }
        val rawCountry = locale.country.uppercase(Locale.ROOT)
        val webSigned = isWebSignedIn()

        val clientObj = JsonObject().apply {
            addProperty("clientName", "WEB_REMIX")
            addProperty("clientVersion", version)
            addProperty("hl", hl)
            if (rawCountry.matches(Regex("[A-Z]{2}")) && rawCountry != rejectedGl) {
                addProperty("gl", rawCountry)
            } else if (rejectedGl != null) {
                addProperty("gl", "US")
            }
        }
        var visitor = if (webSigned) null else cachedVisitor
        if (!visitor.isNullOrBlank()) {
            clientObj.addProperty("visitorData", visitor)
        }
        body.add("context", JsonObject().apply { add("client", clientObj) })

        val url = "$ORIGIN/youtubei/v1/$endpoint${if (endpoint.contains("?")) "&" else "?"}prettyPrint=false"
        var attempt = 0
        while (attempt < 3) {
            attempt++
            val reqBuilder = Request.Builder()
                .url(url)
                .post(gson.toJson(body).toRequestBody(jsonMedia))
                .header("Origin", ORIGIN)
                .header("X-Origin", ORIGIN)
                .header("Referer", "$ORIGIN/")
                .header("User-Agent", WEB_UA)
                .header("X-Youtube-Client-Name", "67")
                .header("X-Youtube-Client-Version", version)

            if (!visitor.isNullOrBlank()) {
                reqBuilder.header("X-Goog-Visitor-Id", visitor)
            }

            if (webSigned) {
                val cookies = webAuthStore.flattenedAuthCookies()
                val auth = buildSapisidHash(cookies, ORIGIN)
                if (cookies != null && auth != null) {
                    reqBuilder
                        .header("Cookie", cookies)
                        .header("Authorization", auth)
                        .header("X-Goog-AuthUser", "0")
                }
            }

            http.newCall(reqBuilder.build()).execute().use { resp ->
                val raw = resp.body?.string().orEmpty()
                if (resp.isSuccessful) {
                    val json = if (raw.isBlank()) JsonObject() else JsonParser.parseString(raw).asJsonObject
                    if (visitor.isNullOrBlank() && !webSigned) {
                        val freshVisitor = json.objAt("responseContext")?.str("visitorData")
                        if (!freshVisitor.isNullOrBlank()) {
                            cachedVisitor = freshVisitor
                            prefs.edit().putString(KEY_VISITOR, freshVisitor).apply()
                        }
                    }
                    return json
                }
                if (resp.code == 400) {
                    if (!visitor.isNullOrBlank()) {
                        visitor = null
                        cachedVisitor = null
                        prefs.edit().remove(KEY_VISITOR).apply()
                        clientObj.remove("visitorData")
                        continue
                    }
                    val currentGl = clientObj.str("gl")
                    if (currentGl != null && currentGl != "US") {
                        rejectedGl = currentGl
                        clientObj.addProperty("gl", "US")
                        continue
                    }
                }
                throw IOException("YouTube Music HTTP ${resp.code}: ${raw.take(200)}")
            }
        }
        throw IOException("YouTube Music request failed after retries")
    }

    private fun buildSapisidHash(cookies: String?, origin: String): String? {
        val sapisid = extractSapisid(cookies) ?: return null
        val timestamp = System.currentTimeMillis() / 1000L
        val digest = MessageDigest.getInstance("SHA-1")
            .digest("$timestamp $sapisid $origin".toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
        return "SAPISIDHASH ${timestamp}_$digest"
    }

    private fun extractSapisid(cookies: String?): String? {
        if (cookies.isNullOrBlank()) return null
        for (part in cookies.split(';')) {
            val trimmed = part.trim()
            if (trimmed.startsWith("SAPISID=")) {
                return trimmed.removePrefix("SAPISID=").takeIf { it.isNotBlank() }
            }
        }
        return null
    }

    // --- Playlist & Library continuations ------------------------------------

    private fun extractPlaylistContinuation(response: JsonObject): String? {
        val shelf = findFirst(response.get("contents"), "musicPlaylistShelfRenderer") ?: return null
        val rows = shelf.getAsJsonArray("contents")
        return extractContinuationFromRows(rows)
            ?: shelf.getAsJsonArray("continuations")
                ?.firstOrNull()?.asObj()
                ?.getAsJsonObject("nextContinuationData")
                ?.str("continuation")
                ?.takeIf { it.isNotBlank() }
    }

    private fun extractContinuationFromRows(rows: JsonArray?): String? {
        if (rows == null || rows.size() == 0) return null
        val last = rows[rows.size() - 1].asObj() ?: return null
        return last.objAt("continuationItemRenderer", "continuationEndpoint", "continuationCommand")
            ?.str("token")
            ?.takeIf { it.isNotBlank() }
    }

    private fun fetchRestOfLibrary(response: JsonObject) {
        val list = findFirst(response.get("contents"), "gridRenderer", "musicShelfRenderer") ?: return
        val key = if (list.has("items")) "items" else "contents"
        val items = list.getAsJsonArray(key) ?: return
        var next = list.getAsJsonArray("continuations")
        for (page in 0 until 10) {
            val last = if (items.size() > 0) items[items.size() - 1].asObj() else null
            val cmdToken = last?.objAt("continuationItemRenderer", "continuationEndpoint", "continuationCommand")
                ?.str("token")
            val more: JsonArray?
            if (!cmdToken.isNullOrBlank()) {
                items.remove(items.size() - 1)
                val nextResp = post("browse", JsonObject().apply { addProperty("continuation", cmdToken) })
                more = findFirst(nextResp.get("onResponseReceivedActions"), "appendContinuationItemsAction")
                    ?.getAsJsonArray("continuationItems")
            } else {
                val token = next?.firstOrNull()?.asObj()
                    ?.getAsJsonObject("nextContinuationData")
                    ?.str("continuation") ?: return
                val enc = URLEncoder.encode(token, "UTF-8")
                val nextResp = post("browse?ctoken=$enc&continuation=$enc&type=next", JsonObject())
                val rest = findFirst(
                    nextResp.get("continuationContents"),
                    "gridContinuation",
                    "musicShelfContinuation",
                )
                more = rest?.getAsJsonArray(key)
                next = rest?.getAsJsonArray("continuations")
            }
            if (more == null || more.size() == 0) return
            for (el in more) items.add(el)
        }
    }

    // --- Parsing --------------------------------------------------------------

    private fun walkShelves(
        node: JsonElement?,
        out: JsonArray,
        extraPlaylistItems: JsonArray? = null,
    ) {
        if (node == null) return
        if (node.isJsonArray) {
            for (el in node.asJsonArray) walkShelves(el, out, extraPlaylistItems)
            return
        }
        if (!node.isJsonObject) return
        val o = node.asJsonObject

        val carousel = firstChild(o, "musicCarouselShelfRenderer", "musicImmersiveCarouselShelfRenderer")
        if (carousel != null) {
            val header = firstChild(
                carousel.getAsJsonObject("header"),
                "musicCarouselShelfBasicHeaderRenderer",
                "musicImmersiveCarouselShelfBasicHeaderRenderer",
            )
            val items = JsonArray()
            parseItems(carousel.getAsJsonArray("contents"), items)
            if (items.size() > 0) {
                val shelf = JsonObject().apply {
                    header?.let {
                        readText(it.get("title"))?.let { t -> addProperty("title", t) }
                        readText(it.get("strapline"))?.let { s -> addProperty("strapline", s) }
                        it.objAt("moreContentButton", "buttonRenderer", "navigationEndpoint", "browseEndpoint")?.let { more ->
                            more.str("browseId")?.let { id -> addProperty("moreBrowseId", id) }
                            more.str("params")?.let { p -> addProperty("moreParams", p) }
                        }
                    }
                    add("items", items)
                }
                out.add(shelf)
            }
            return
        }

        val list = firstChild(o, "musicShelfRenderer", "musicPlaylistShelfRenderer")
        if (list != null) {
            val items = JsonArray()
            parseItems(list.getAsJsonArray("contents"), items)
            if (o.has("musicPlaylistShelfRenderer") && extraPlaylistItems != null && extraPlaylistItems.size() > 0) {
                for (el in extraPlaylistItems) items.add(el)
            }
            if (items.size() > 0) {
                val shelf = JsonObject().apply {
                    readText(list.get("title"))?.let { addProperty("title", it) }
                    val more = list.objAt("bottomEndpoint", "browseEndpoint")
                        ?: firstRunEndpoint(list.get("title"))?.getAsJsonObject("browseEndpoint")
                    more?.let {
                        it.str("browseId")?.let { id -> addProperty("moreBrowseId", id) }
                        it.str("params")?.let { p -> addProperty("moreParams", p) }
                    }
                    add("items", items)
                }
                out.add(shelf)
            }
            return
        }

        val section = o.getAsJsonObject("itemSectionRenderer")
        val secItems = section?.getAsJsonArray("contents")
        if (secItems != null && secItems.size() > 0 && parseItem(secItems[0].asObj()) != null) {
            val last = if (out.size() > 0) out[out.size() - 1].asObj() else null
            val reuseLast = last != null && !last.has("title") && !last.bool("top") && !last.bool("header")
            val targetItems = if (reuseLast) last!!.getAsJsonArray("items") else JsonArray()
            parseItems(secItems, targetItems)
            if (!reuseLast && targetItems.size() > 0) {
                out.add(JsonObject().apply { add("items", targetItems) })
            }
            return
        }

        val grid = o.getAsJsonObject("gridRenderer")
        if (grid != null) {
            val items = JsonArray()
            parseItems(grid.getAsJsonArray("items"), items)
            if (items.size() > 0) {
                out.add(
                    JsonObject().apply {
                        readText(grid.objAt("header", "gridHeaderRenderer")?.get("title"))
                            ?.let { addProperty("title", it) }
                        add("items", items)
                    },
                )
            }
            return
        }

        val card = o.getAsJsonObject("musicCardShelfRenderer")
        if (card != null) {
            val topItems = JsonArray()
            val item = JsonObject().apply {
                readText(card.get("title"))?.let { addProperty("title", it) }
                readText(card.get("subtitle"))?.let { addProperty("subtitle", it) }
                bestThumb(card.objAt("thumbnail", "musicThumbnailRenderer"))?.let { addProperty("art", it) }
                attachEndpoint(this, card.getAsJsonObject("onTap"))
                attachEndpoint(this, firstRunEndpoint(card.get("title")))
                extractArtists(card.get("subtitle"))?.let { addProperty("artist", it) }
                attachLinks(this, card.get("subtitle"))
                addProperty("explicit", isExplicit(card.getAsJsonArray("subtitleBadges")))
                addProperty("kind", if (str("videoId") != null) KIND_SONG else KIND_CARD)
            }
            if (item.str("title") != null && (item.str("videoId") != null || item.str("browseId") != null)) {
                topItems.add(item)
            }
            parseItems(card.getAsJsonArray("contents"), topItems)
            if (topItems.size() > 0) {
                out.add(
                    JsonObject().apply {
                        addProperty("top", true)
                        readText(card.objAt("header", "musicCardShelfHeaderBasicRenderer")?.get("title"))
                            ?.let { addProperty("title", it) }
                        add("items", topItems)
                    },
                )
            }
            return
        }

        val descShelf = o.getAsJsonObject("musicDescriptionShelfRenderer")
        if (descShelf != null) {
            val descText = readText(descShelf.get("description"))
            if (!descText.isNullOrBlank()) {
                val shelf = JsonObject().apply {
                    addProperty("title", readText(descShelf.get("header")) ?: "Sobre")
                    readText(descShelf.get("subheader"))?.let { addProperty("strapline", it) }
                    addProperty("description", descText)
                    add("items", JsonArray())
                }
                out.add(shelf)
            }
            return
        }

        for ((k, v) in o.entrySet()) {
            if (!k.endsWith("HeaderRenderer") && k != "header") {
                walkShelves(v, out, extraPlaylistItems)
            }
        }
    }

    private fun parseItems(arr: JsonArray?, out: JsonArray) {
        if (arr == null) return
        for (el in arr) {
            val wrapper = el.asObj() ?: continue
            val parsed = parseItem(wrapper) ?: continue
            extractVideoType(wrapper)?.let { parsed.addProperty("videoType", it) }
            out.add(parsed)
        }
    }

    private fun parseItem(wrapper: JsonObject?): JsonObject? {
        if (wrapper == null) return null
        val item = JsonObject()

        val twoRow = wrapper.getAsJsonObject("musicTwoRowItemRenderer")
        if (twoRow != null) {
            item.addProperty("kind", KIND_CARD)
            val aspectRatio = twoRow.str("aspectRatio").orEmpty()
            val isWide = aspectRatio.contains("RECTANGLE_16_9", ignoreCase = true)
            if (isWide) item.addProperty("wide", true)
            readText(twoRow.get("title"))?.let { item.addProperty("title", it) }
            readText(twoRow.get("subtitle"))?.let { item.addProperty("subtitle", it) }
            bestThumb(twoRow.objAt("thumbnailRenderer", "musicThumbnailRenderer"), keepAspect = isWide)
                ?.let { item.addProperty("art", it) }
            attachLinks(item, twoRow.get("subtitle"))
            attachEndpoint(item, twoRow.getAsJsonObject("navigationEndpoint"))
            return item.takeIfValid()
        }

        val listRow = wrapper.getAsJsonObject("musicResponsiveListItemRenderer")
        if (listRow != null) {
            val cols = listRow.getAsJsonArray("flexColumns")
            val subBuilder = StringBuilder()
            if (cols != null) {
                for (i in 0 until cols.size()) {
                    val textEl = cols[i].asObj()
                        ?.objAt("musicResponsiveListItemFlexColumnRenderer")
                        ?.get("text")
                    val valStr = readText(textEl)
                    if (i == 0) {
                        valStr?.let { item.addProperty("title", it) }
                        attachEndpoint(item, firstRunEndpoint(textEl))
                    } else if (!valStr.isNullOrBlank()) {
                        attachLinks(item, textEl)
                        if (item.str("artist") == null) {
                            extractArtists(textEl)?.let { item.addProperty("artist", it) }
                        }
                        if (subBuilder.isNotEmpty()) subBuilder.append(" • ")
                        subBuilder.append(valStr)
                    }
                }
            }
            if (subBuilder.isNotEmpty()) item.addProperty("subtitle", subBuilder.toString())
            val fixed = listRow.getAsJsonArray("fixedColumns")
            if (fixed != null && fixed.size() > 0) {
                readText(
                    fixed[0].asObj()
                        ?.objAt("musicResponsiveListItemFixedColumnRenderer")
                        ?.get("text"),
                )?.let { item.addProperty("duration", it) }
            }
            bestThumb(listRow.objAt("thumbnail", "musicThumbnailRenderer"))
                ?.let { item.addProperty("art", it) }
            item.addProperty("explicit", isExplicit(listRow.getAsJsonArray("badges")))
            if (item.str("videoId") == null) {
                listRow.getAsJsonObject("playlistItemData")?.str("videoId")
                    ?.let { item.addProperty("videoId", it) }
            }
            attachEndpoint(
                item,
                listRow.objAt(
                    "overlay",
                    "musicItemThumbnailOverlayRenderer",
                    "content",
                    "musicPlayButtonRenderer",
                    "playNavigationEndpoint",
                ),
            )
            attachEndpoint(item, listRow.getAsJsonObject("navigationEndpoint"))
            item.addProperty("kind", if (item.str("videoId") != null) KIND_SONG else KIND_CARD)
            return item.takeIfValid()
        }

        val mood = wrapper.getAsJsonObject("musicNavigationButtonRenderer")
        if (mood != null) {
            item.addProperty("kind", KIND_MOOD)
            readText(mood.get("buttonText"))?.let { item.addProperty("title", it) }
            mood.getAsJsonObject("solid")?.get("leftStripeColor")?.takeIf { it.isJsonPrimitive }
                ?.let { item.addProperty("color", it.asLong) }
            attachEndpoint(item, mood.getAsJsonObject("clickCommand"))
            return item.takeIfValid()
        }

        val multi = wrapper.getAsJsonObject("musicMultiRowListItemRenderer")
        if (multi != null) {
            readText(multi.get("title"))?.let { item.addProperty("title", it) }
            readText(multi.get("subtitle"))?.let { item.addProperty("subtitle", it) }
            bestThumb(multi.objAt("thumbnail", "musicThumbnailRenderer"))
                ?.let { item.addProperty("art", it) }
            attachEndpoint(item, multi.getAsJsonObject("onTap"))
            item.addProperty("kind", if (item.str("videoId") != null) KIND_SONG else KIND_CARD)
            return item.takeIfValid()
        }

        return null
    }

    private fun JsonObject.takeIfValid(): JsonObject? =
        if (!str("title").isNullOrBlank() && (str("videoId") != null || str("browseId") != null)) {
            this
        } else {
            null
        }

    private fun extractHeader(response: JsonObject): JsonObject? {
        val found = findHeader(response, 0) ?: return null
        val title = readText(found.get("title")) ?: return null
        val sub1 = readText(found.get("straplineTextOne"))
        val sub2 = readText(found.get("subtitle"))
        val sub3 = readText(found.get("secondSubtitle"))
        val monthlyListeners = readText(found.get("monthlyListenerCount"))
        val descText = readText(found.get("description"))
        val isImmersive = response.objAt("header", "musicImmersiveHeaderRenderer") != null ||
            found.has("monthlyListenerCount") ||
            found.has("subscriptionButton")

        val subscribeBtn = findFirst(
            found.get("subscriptionButton"),
            "subscribeButtonRenderer",
        ) ?: findFirst(found, "subscribeButtonRenderer")
        val subscribers = subscribeBtn?.let {
            readText(it.get("longSubscriberCountText"))
                ?: readText(it.get("shortSubscriberCountText"))
        }

        val subtitleParts = listOfNotNull(sub1, sub2).takeIf { it.isNotEmpty() }
            ?: listOfNotNull(monthlyListeners, subscribers).takeIf { it.isNotEmpty() }
        val subtitle = subtitleParts?.joinToString(" • ")?.takeIf { it.isNotBlank() }
        val meta = listOfNotNull(sub2, sub3).joinToString(" • ").takeIf { it.isNotBlank() }
            ?: listOfNotNull(monthlyListeners, subscribers).joinToString(" • ").takeIf { it.isNotBlank() }

        val item = JsonObject().apply {
            addProperty("kind", KIND_CARD)
            addProperty("title", title)
            subtitle?.let { addProperty("subtitle", it) }
            sub1?.let { addProperty("artist", it) }
            meta?.let { addProperty("meta", it) }
            monthlyListeners?.let { addProperty("monthlyListeners", it) }
            subscribers?.let { addProperty("subscribers", it) }
            descText?.let { addProperty("description", it) }
            val thumbRenderer = found.objAt("thumbnail", "musicThumbnailRenderer")
                ?: found.objAt("thumbnail", "croppedSquareThumbnailRenderer")
            (if (isImmersive) bestBannerThumb(thumbRenderer) else bestThumb(thumbRenderer))
                ?.let { addProperty("art", it) }
            val radioPid = found.objAt(
                "startRadioButton",
                "buttonRenderer",
                "navigationEndpoint",
                "watchPlaylistEndpoint",
            )?.str("playlistId")
            radioPid?.let { addProperty("radioPlaylistId", it) }
            val likeBtn = findFirst(response, "likeButtonRenderer")
            likeBtn?.let {
                it.objAt("target")?.str("playlistId")?.let { pid -> addProperty("saveId", pid) }
                addProperty("saved", it.str("likeStatus") == "LIKE")
            }
            // Artist pages ship the channel subscription button in the header:
            // its state and channel id drive the account-linked favorite heart.
            subscribeBtn?.let { btn ->
                addProperty("subscribed", btn.bool("subscribed"))
                val endpointIds = btn.objAt("subscribeEndpoint", "subscribeEndpoint")
                    ?.getAsJsonArray("channelIds")
                val channelId = endpointIds?.firstOrNull()
                    ?.takeIf { it.isJsonPrimitive }?.asString
                    ?: btn.str("channelId")
                channelId?.let { addProperty("artistId", it) }
            }
        }
        return JsonObject().apply {
            addProperty("header", true)
            add("items", JsonArray().apply { add(item) })
        }
    }

    private fun enrichAlbumSongs(head: JsonObject, browseId: String, shelves: JsonArray) {
        val headArt = head.str("art")
        val headTitle = head.str("title")
        val headArtist = head.str("artist")
        var trackNum = 0
        for (el in shelves) {
            val shelf = el.asObj() ?: continue
            if (shelf.bool("header")) continue
            val items = shelf.getAsJsonArray("items") ?: continue
            for (itemEl in items) {
                val song = itemEl.asObj() ?: continue
                if (song.int("kind") != KIND_SONG) continue
                trackNum++
                song.addProperty("number", trackNum)
                if (song.str("art").isNullOrBlank() && !headArt.isNullOrBlank()) {
                    song.addProperty("art", headArt)
                }
                if (song.str("album").isNullOrBlank() && !headTitle.isNullOrBlank()) {
                    song.addProperty("album", headTitle)
                }
                if (song.str("albumId").isNullOrBlank()) {
                    song.addProperty("albumId", browseId)
                }
                if (song.str("artist").isNullOrBlank() && !headArtist.isNullOrBlank()) {
                    song.addProperty("artist", headArtist)
                }
            }
        }
    }

    private fun collectQueuePanels(node: JsonElement?, out: MutableList<JsonObject>, depth: Int) {
        if (node == null || depth > 40) return
        if (node.isJsonArray) {
            for (el in node.asJsonArray) collectQueuePanels(el, out, depth + 1)
            return
        }
        if (!node.isJsonObject) return
        val o = node.asJsonObject
        o.getAsJsonObject("playlistPanelVideoRenderer")?.let {
            out.add(it)
            return
        }
        o.getAsJsonObject("playlistPanelVideoWrapperRenderer")?.let { wrap ->
            wrap.objAt("primaryRenderer", "playlistPanelVideoRenderer")?.let { out.add(it) }
            return
        }
        for ((_, v) in o.entrySet()) collectQueuePanels(v, out, depth + 1)
    }

    private fun findHeader(node: JsonElement?, depth: Int): JsonObject? {
        if (node == null || depth > 12) return null
        if (node.isJsonArray) {
            for (el in node.asJsonArray) findHeader(el, depth + 1)?.let { return it }
            return null
        }
        if (!node.isJsonObject) return null
        val o = node.asJsonObject
        for ((k, v) in o.entrySet()) {
            if (k.endsWith("HeaderRenderer") && k.startsWith("music") && v.isJsonObject && v.asJsonObject.has("title")) {
                return v.asJsonObject
            }
            if (!k.endsWith("ShelfRenderer")) {
                findHeader(v, depth + 1)?.let { return it }
            }
        }
        return null
    }

    private fun findFirst(node: JsonElement?, vararg keys: String, depth: Int = 0): JsonObject? {
        if (node == null || depth > 35) return null
        if (node.isJsonArray) {
            for (el in node.asJsonArray) findFirst(el, *keys, depth = depth + 1)?.let { return it }
            return null
        }
        if (!node.isJsonObject) return null
        val o = node.asJsonObject
        for (k in keys) {
            o.getAsJsonObject(k)?.let { return it }
        }
        for ((_, v) in o.entrySet()) findFirst(v, *keys, depth = depth + 1)?.let { return it }
        return null
    }

    private fun attachEndpoint(item: JsonObject, endpoint: JsonObject?) {
        if (endpoint == null) return
        val watch = endpoint.getAsJsonObject("watchEndpoint")
        if (watch != null && item.str("videoId") == null && item.str("browseId") == null) {
            watch.str("videoId")?.let { item.addProperty("videoId", it) }
            watch.str("playlistId")?.let { item.addProperty("playlistId", it) }
            return
        }
        val browse = endpoint.getAsJsonObject("browseEndpoint")
        if (browse != null && item.str("browseId") == null && item.str("videoId") == null) {
            browse.str("browseId")?.let { item.addProperty("browseId", it) }
            browse.str("params")?.let { item.addProperty("params", it) }
            val pageType = browse.objAt(
                "browseEndpointContextSupportedConfigs",
                "browseEndpointContextMusicConfig",
            )?.str("pageType").orEmpty()
            if (pageType.isNotEmpty()) item.addProperty("pageType", pageType)
            item.addProperty("round", pageType.contains("ARTIST") || pageType.contains("USER_CHANNEL"))
        }
    }

    private fun attachLinks(item: JsonObject, textEl: JsonElement?) {
        val runs = textEl.asObj()?.getAsJsonArray("runs") ?: return
        for (el in runs) {
            val run = el.asObj() ?: continue
            val browse = run.objAt("navigationEndpoint", "browseEndpoint") ?: continue
            val page = browse.objAt(
                "browseEndpointContextSupportedConfigs",
                "browseEndpointContextMusicConfig",
            )?.str("pageType").orEmpty()
            val id = browse.str("browseId") ?: continue
            if (page.contains("ALBUM") && item.str("albumId") == null) {
                item.addProperty("albumId", id)
                run.str("text")?.let { item.addProperty("album", it) }
            } else if ((page.contains("ARTIST") || page.contains("USER_CHANNEL")) && item.str("artistId") == null) {
                item.addProperty("artistId", id)
            }
        }
    }

    private fun extractArtists(textEl: JsonElement?): String? {
        val runs = textEl.asObj()?.getAsJsonArray("runs") ?: return null
        val sb = StringBuilder()
        var started = false
        for (el in runs) {
            val run = el.asObj() ?: continue
            val page = run.objAt(
                "navigationEndpoint",
                "browseEndpoint",
                "browseEndpointContextSupportedConfigs",
                "browseEndpointContextMusicConfig",
            )?.str("pageType").orEmpty()
            if (page.contains("ARTIST") || page.contains("USER_CHANNEL")) started = true
            if (!started) continue
            val txt = run.str("text").orEmpty()
            if (txt.contains("•")) break
            sb.append(txt)
        }
        return sb.toString().trim().takeIf { it.isNotEmpty() }
    }

    private fun extractVideoType(node: JsonElement?): String? =
        findFirst(node, "watchEndpointMusicConfig")?.str("musicVideoType")

    private fun isExplicit(badges: JsonArray?): Boolean {
        if (badges == null) return false
        for (el in badges) {
            val icon = el.asObj()?.objAt("musicInlineBadgeRenderer", "icon")?.str("iconType")
            if (icon == "MUSIC_EXPLICIT_BADGE") return true
        }
        return false
    }

    private fun firstRunEndpoint(textEl: JsonElement?): JsonObject? =
        textEl.asObj()?.getAsJsonArray("runs")?.firstOrNull()?.asObj()?.getAsJsonObject("navigationEndpoint")

    private fun bestThumb(renderer: JsonObject?, keepAspect: Boolean = false): String? {
        val thumbs = renderer?.objAt("thumbnail")?.getAsJsonArray("thumbnails")
            ?: renderer?.getAsJsonArray("thumbnails")
            ?: return null
        if (thumbs.size() == 0) return null
        val url = thumbs[thumbs.size() - 1].asObj()?.str("url") ?: return null
        return if (keepAspect) url else url.replace(Regex("=w\\d+-h\\d+"), "=w544-h544")
    }

    /** Picks a crisp wide banner image for artist headers without square-cropping it. */
    private fun bestBannerThumb(renderer: JsonObject?): String? {
        val thumbs = renderer?.objAt("thumbnail")?.getAsJsonArray("thumbnails")
            ?: renderer?.getAsJsonArray("thumbnails")
            ?: return null
        if (thumbs.size() == 0) return null
        // Prefer ~1440px wide to stay sharp on phones without downloading 2880px.
        var picked: String? = null
        var bestDiff = Int.MAX_VALUE
        for (el in thumbs) {
            val obj = el.asObj() ?: continue
            val u = obj.str("url")?.takeIf { it.isNotBlank() } ?: continue
            val w = obj.int("width")
            if (w <= 0) {
                picked = u
                continue
            }
            val diff = kotlin.math.abs(w - 1440)
            if (picked == null || (w >= 800 && diff < bestDiff)) {
                picked = u
                bestDiff = diff
            }
        }
        return picked ?: thumbs[thumbs.size() - 1].asObj()?.str("url")
    }

    private fun readText(el: JsonElement?): String? {
        val obj = el.asObj() ?: return null
        obj.str("simpleText")?.let { return it }
        val runs = obj.getAsJsonArray("runs") ?: return null
        val sb = StringBuilder()
        for (r in runs) {
            r.asObj()?.str("text")?.let { sb.append(it) }
        }
        return sb.toString().takeIf { it.isNotBlank() }
    }

    private fun firstChild(o: JsonObject?, vararg keys: String): JsonObject? {
        if (o == null) return null
        for (k in keys) o.getAsJsonObject(k)?.let { return it }
        return null
    }

    private fun isNonArtistUserChannel(item: JsonObject): Boolean {
        val pageType = item.str("pageType")?.uppercase(Locale.ROOT).orEmpty()
        if (pageType.contains("USER_CHANNEL") || pageType.contains("PROFILE")) {
            return true
        }
        val subtitle = item.str("subtitle")?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (subtitle.isEmpty()) return false
        return subtitle.startsWith("perfil •") ||
            subtitle.startsWith("profile •") ||
            subtitle == "perfil" ||
            subtitle == "profile" ||
            subtitle.contains("• @") ||
            subtitle.startsWith("@")
    }

    private fun isHiddenVideoPlaylist(browseId: String?, title: String?): Boolean {
        val cleanId = browseId?.removePrefix("VL")?.trim().orEmpty().uppercase(Locale.ROOT)
        if (cleanId == "WL" || cleanId == "LL") return true
        val normTitle = title?.trim()?.lowercase(Locale.ROOT).orEmpty()
        return normTitle == "watch later" ||
            normTitle == "assistir mais tarde" ||
            normTitle == "liked videos" ||
            normTitle == "vídeos com gostei" ||
            normTitle == "videos com gostei" ||
            normTitle == "vídeos marcados com gostei" ||
            normTitle == "liked music"
    }

    private fun shouldCache(browseId: String): Boolean =
        !browseId.startsWith("FEmusic_library") &&
            !browseId.startsWith("FEmusic_liked") &&
            !browseId.startsWith("FEmusic_history") &&
            browseId != "VLLM" &&
            browseId != "FEmusic_home"

    private fun extractVideoId(url: String): String? {
        val vMatch = Regex("[?&]v=([A-Za-z0-9_-]{11})").find(url)
        if (vMatch != null) return vMatch.groupValues[1]
        val shortMatch = Regex("youtu\\.be/([A-Za-z0-9_-]{11})").find(url)
        return shortMatch?.groupValues?.get(1)
    }

    private fun JsonElement?.asObj(): JsonObject? =
        if (this != null && this.isJsonObject) this.asJsonObject else null

    private fun JsonObject.str(key: String): String? =
        get(key)?.takeIf { it.isJsonPrimitive }?.asString

    private fun JsonObject.int(key: String): Int =
        get(key)?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asInt ?: 0

    private fun JsonObject.bool(key: String): Boolean =
        get(key)?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isBoolean }?.asBoolean ?: false

    private fun JsonObject.objAt(vararg keys: String): JsonObject? {
        var cur: JsonElement? = this
        for (k in keys) {
            cur = cur.asObj()?.get(k) ?: return null
        }
        return cur.asObj()
    }

    companion object {
        private const val TAG = "KevTuneMusicClient"
        private const val PREFS_NAME = "kevtune_music"
        private const val KEY_VISITOR = "visitor_data"
        private const val ORIGIN = "https://music.youtube.com"
        private const val WEB_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        private const val PAGE_TTL_MS = 10 * 60_000L

        const val KIND_SONG = 0
        const val KIND_CARD = 1
        const val KIND_MOOD = 2

        private val FILTER_PARAMS = mapOf(
            "all" to null,
            "songs" to "EgWKAQIIAWoMEA4QChADEAQQCRAF",
            "videos" to "EgWKAQIQAWoMEA4QChADEAQQCRAF",
            "albums" to "EgWKAQIYAWoMEA4QChADEAQQCRAF",
            "artists" to "EgWKAQIgAWoMEA4QChADEAQQCRAF",
            "playlists" to "EgWKAQIoAWoMEA4QChADEAQQCRAF",
        )
    }
}
