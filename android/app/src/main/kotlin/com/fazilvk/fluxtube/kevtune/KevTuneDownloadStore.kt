package com.fazilvk.fluxtube.kevtune

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.fazilvk.fluxtube.player.StreamClientRegistry
import com.fazilvk.fluxtube.smarttube.SmartTubeEngine
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * Persistent offline music download manager for KEVTUNE (modeled after
 * MeeTube's `MeeTuneDownloads` + `DownloadRegistry`).
 *
 * Stores audio files + optional covers inside `filesDir/kevtune_downloads/`
 * so they are never evicted by the LRU playback cache and play 100% offline.
 */
class KevTuneDownloadStore(
    private val appContext: Context,
    private val engine: SmartTubeEngine,
    private val channel: MethodChannel,
    private val scope: CoroutineScope,
) {
    data class DownloadRecord(
        val videoId: String,
        val title: String,
        val artist: String,
        val album: String? = null,
        val albumId: String? = null,
        val albumArtist: String? = null,
        val albumArtUrl: String? = null,
        val trackNumber: Int = 0,
        val artUrl: String? = null,
        val duration: String? = null,
        val fileName: String,
        val artFileName: String? = null,
        val sizeBytes: Long = 0L,
        val codec: String? = null,
        val bitrateKbps: Int = 0,
        val sampleRate: Int = 0,
        val downloadedAtMs: Long = System.currentTimeMillis(),
    )

    data class PlaylistRecord(
        val id: String,
        val title: String,
        val artUrl: String? = null,
        val artFileName: String? = null,
        val trackIds: List<String> = emptyList(),
        val updatedAtMs: Long = System.currentTimeMillis(),
    )

    private val dir = File(appContext.filesDir, "kevtune_downloads")
    private val indexFile = File(dir, "index.json")
    private val playlistsFile = File(dir, "playlists.json")
    private val gson = Gson()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val http = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    private val records = ConcurrentHashMap<String, DownloadRecord>()
    private val playlists = ConcurrentHashMap<String, PlaylistRecord>()
    private val activeIds = ConcurrentHashMap.newKeySet<String>()
    private val pendingQueue = ArrayDeque<JsonObject>()
    private val queueLock = Any()

    @Volatile
    private var workerJob: Job? = null

    init {
        loadIndex()
    }

    /** Returns the verified local audio file for [videoId], or null. */
    fun localAudioFile(videoId: String): File? {
        val rec = records[videoId] ?: return null
        val file = File(dir, rec.fileName)
        return if (file.exists() && file.length() > 0L) file else null
    }

    fun getRecord(videoId: String): DownloadRecord? = records[videoId]

    fun listDownloadsJson(): String {
        val items = JsonArray()
        val verifiedIds = LinkedHashSet<String>()
        val localArts = HashMap<String, String>()
        val sorted = records.values.sortedByDescending { it.downloadedAtMs }
        for (rec in sorted) {
            val audioFile = File(dir, rec.fileName)
            if (!audioFile.exists() || audioFile.length() <= 0L) {
                records.remove(rec.videoId)
                continue
            }
            val artFile = rec.artFileName?.let { File(dir, it) }
            val artPath = if (artFile != null && artFile.exists() && artFile.length() > 0L) {
                artFile.absolutePath
            } else {
                rec.artUrl
            }
            verifiedIds.add(rec.videoId)
            if (!artPath.isNullOrBlank()) {
                localArts[rec.videoId] = artPath
            }
            items.add(
                JsonObject().apply {
                    addProperty("videoId", rec.videoId)
                    addProperty("title", rec.title)
                    addProperty("artist", rec.artist)
                    rec.album?.let { addProperty("album", it) }
                    rec.albumId?.let { addProperty("albumId", it) }
                    rec.albumArtist?.let { addProperty("albumArtist", it) }
                    rec.albumArtUrl?.let { addProperty("albumArt", it) }
                    if (rec.trackNumber > 0) addProperty("trackNumber", rec.trackNumber)
                    artPath?.let { addProperty("art", it) }
                    rec.duration?.let { addProperty("duration", it) }
                    addProperty("sizeBytes", audioFile.length())
                    rec.codec?.let { addProperty("codec", it) }
                    addProperty("bitrateKbps", rec.bitrateKbps)
                    addProperty("sampleRate", rec.sampleRate)
                    addProperty("downloadedAtMs", rec.downloadedAtMs)
                },
            )
        }
        val activeArr = JsonArray().apply {
            for (id in activeIds) add(id)
        }
        val playlistsArr = JsonArray()
        val sortedPlaylists = playlists.values.sortedByDescending { it.updatedAtMs }
        for (pl in sortedPlaylists) {
            val safeTrackIds = (pl.trackIds as List<String>?) ?: emptyList()
            val presentIds = safeTrackIds.filter { verifiedIds.contains(it) || activeIds.contains(it) }
            if (presentIds.isEmpty()) continue
            val downloadedOnly = presentIds.filter { verifiedIds.contains(it) }
            if (downloadedOnly.isEmpty()) continue
            val coverFile = pl.artFileName?.let { File(dir, it) }
            val plArt = when {
                coverFile != null && coverFile.exists() && coverFile.length() > 0L -> coverFile.absolutePath
                !pl.artUrl.isNullOrBlank() -> pl.artUrl
                else -> downloadedOnly.firstNotNullOfOrNull { localArts[it] }
            }
            playlistsArr.add(
                JsonObject().apply {
                    addProperty("id", pl.id)
                    addProperty("title", pl.title)
                    plArt?.let { addProperty("art", it) }
                    add(
                        "trackIds",
                        JsonArray().apply {
                            for (tid in downloadedOnly) add(tid)
                        },
                    )
                    addProperty("updatedAtMs", pl.updatedAtMs)
                },
            )
        }
        return gson.toJson(
            JsonObject().apply {
                add("items", items)
                add("activeIds", activeArr)
                add("playlists", playlistsArr)
            },
        )
    }

    fun enqueue(tracksJson: String, playlistJson: String? = null): Int {
        val arr = runCatching { JsonParser.parseString(tracksJson).asJsonArray }.getOrNull()
            ?: return 0
        var added = 0
        var metadataUpdated = false
        val incomingTrackIds = LinkedHashSet<String>()
        synchronized(queueLock) {
            for (el in arr) {
                if (!el.isJsonObject) continue
                val obj = el.asJsonObject
                val vid = obj.strOrNull("videoId")?.trim()?.takeIf { it.isNotEmpty() } ?: continue
                incomingTrackIds.add(vid)
                val existing = records[vid]
                if (existing != null && localAudioFile(vid) != null) {
                    val newAlbum = existing.album ?: obj.strOrNull("album")
                    val newAlbumId = existing.albumId ?: obj.strOrNull("albumId")
                    val newAlbumArtist = existing.albumArtist ?: obj.strOrNull("albumArtist")
                    val newAlbumArt = existing.albumArtUrl ?: obj.strOrNull("albumArt")
                    val newTrackNum = if (existing.trackNumber > 0) existing.trackNumber else obj.intOrZero("trackNumber")
                    if (newAlbum != existing.album ||
                        newAlbumId != existing.albumId ||
                        newAlbumArtist != existing.albumArtist ||
                        newAlbumArt != existing.albumArtUrl ||
                        newTrackNum != existing.trackNumber
                    ) {
                        records[vid] = existing.copy(
                            album = newAlbum,
                            albumId = newAlbumId,
                            albumArtist = newAlbumArtist,
                            albumArtUrl = newAlbumArt,
                            trackNumber = newTrackNum,
                        )
                        metadataUpdated = true
                    }
                    continue
                }
                if (!activeIds.add(vid)) continue
                pendingQueue.addLast(obj)
                added++
            }
        }
        var playlistUpdated = false
        if (!playlistJson.isNullOrBlank()) {
            playlistUpdated = upsertPlaylist(playlistJson, incomingTrackIds)
        }
        if (metadataUpdated) {
            saveIndex()
        }
        if (added > 0 || metadataUpdated || playlistUpdated) {
            emitState()
        }
        if (added > 0) {
            ensureWorker()
        }
        return added
    }

    private fun upsertPlaylist(playlistJson: String, fallbackTrackIds: Set<String>): Boolean {
        val obj = runCatching { JsonParser.parseString(playlistJson).asJsonObject }.getOrNull()
            ?: return false
        val id = obj.strOrNull("id")?.trim()?.takeIf { it.isNotEmpty() } ?: return false
        val title = obj.strOrNull("title")?.trim()?.takeIf { it.isNotEmpty() } ?: "Playlist"
        val artUrl = obj.strOrNull("art")?.takeIf { it.isNotBlank() }
        val explicitIds = LinkedHashSet<String>()
        obj.getAsJsonArray("trackIds")?.forEach { el ->
            el.takeIf { it.isJsonPrimitive }?.asString?.trim()?.takeIf { it.isNotEmpty() }?.let {
                explicitIds.add(it)
            }
        }
        val existing = playlists[id]
        val merged = LinkedHashSet<String>()
        if (explicitIds.isNotEmpty()) {
            merged.addAll(explicitIds)
        }
        merged.addAll(fallbackTrackIds)
        if (existing != null) {
            merged.addAll((existing.trackIds as List<String>?) ?: emptyList())
        }
        if (merged.isEmpty()) return false
        val safeArtFile = existing?.artFileName
        val updated = PlaylistRecord(
            id = id,
            title = title,
            artUrl = artUrl ?: existing?.artUrl,
            artFileName = safeArtFile,
            trackIds = merged.toList(),
            updatedAtMs = System.currentTimeMillis(),
        )
        playlists[id] = updated
        savePlaylists()

        if (!artUrl.isNullOrBlank() && (safeArtFile == null || !File(dir, safeArtFile).exists())) {
            val safeName = "playlist_${id.replace(Regex("[^a-zA-Z0-9_-]"), "_")}.jpg"
            scope.launch(Dispatchers.IO) {
                if (downloadCoverImage(artUrl, safeName, DEFAULT_UA)) {
                    playlists[id]?.let { current ->
                        playlists[id] = current.copy(artFileName = safeName)
                        savePlaylists()
                        emitState()
                    }
                }
            }
        }
        return true
    }

    fun remove(videoId: String): Boolean {
        val removed = removeOneInternal(videoId)
        if (removed) {
            saveIndex()
            savePlaylists()
        }
        emitState()
        return removed
    }

    fun removeBatch(videoIdsJson: String): Int {
        val arr = runCatching { JsonParser.parseString(videoIdsJson).asJsonArray }.getOrNull()
            ?: return 0
        var count = 0
        for (el in arr) {
            val vid = el.takeIf { it.isJsonPrimitive }?.asString?.trim()?.takeIf { it.isNotEmpty() }
                ?: continue
            if (removeOneInternal(vid)) count++
        }
        if (count > 0) {
            saveIndex()
            savePlaylists()
        }
        emitState()
        return count
    }

    fun unlinkPlaylist(playlistId: String): Boolean {
        val removed = playlists.remove(playlistId) ?: return false
        removed.artFileName?.let { runCatching { File(dir, it).delete() } }
        savePlaylists()
        emitState()
        return true
    }

    private fun removeOneInternal(videoId: String): Boolean {
        synchronized(queueLock) {
            activeIds.remove(videoId)
            pendingQueue.removeAll {
                it.strOrNull("videoId") == videoId
            }
        }
        val removed = records.remove(videoId)
        if (removed != null) {
            runCatching { File(dir, removed.fileName).delete() }
            removed.artFileName?.let { runCatching { File(dir, it).delete() } }
        }
        // Also delete any leftover .part files for this videoId.
        dir.listFiles { f -> f.name.startsWith("${videoId}.") }?.forEach {
            runCatching { it.delete() }
        }
        prunePlaylistsRemoving(videoId)
        return removed != null
    }

    private fun prunePlaylistsRemoving(videoId: String) {
        val keys = playlists.keys.toList()
        for (pid in keys) {
            val pl = playlists[pid] ?: continue
            val currentIds = (pl.trackIds as List<String>?) ?: emptyList()
            if (!currentIds.contains(videoId)) continue
            val remaining = currentIds.filterNot { it == videoId }
            if (remaining.isEmpty()) {
                playlists.remove(pid)
                pl.artFileName?.let { runCatching { File(dir, it).delete() } }
            } else {
                playlists[pid] = pl.copy(trackIds = remaining)
            }
        }
    }

    private fun ensureWorker() {
        if (workerJob?.isActive == true) return
        workerJob = scope.launch(Dispatchers.IO) {
            while (true) {
                val next = synchronized(queueLock) {
                    if (pendingQueue.isEmpty()) null else pendingQueue.removeFirst()
                } ?: break
                val vid = next.get("videoId")?.takeIf { it.isJsonPrimitive }?.asString
                    ?.trim()?.takeIf { it.isNotEmpty() } ?: continue
                if (!activeIds.contains(vid)) continue
                try {
                    downloadOne(vid, next)
                } catch (e: Exception) {
                    Log.w(TAG, "Download failed for $vid: ${e.message}")
                    activeIds.remove(vid)
                    mainHandler.post {
                        channel.invokeMethod(
                            "onDownloadError",
                            mapOf(
                                "videoId" to vid,
                                "message" to (e.message ?: "Falha ao baixar música"),
                            ),
                        )
                    }
                    emitState()
                }
            }
            workerJob = null
        }
    }

    private fun downloadOne(videoId: String, meta: JsonObject) {
        if (!dir.exists()) dir.mkdirs()
        val raw = engine.getStreamInfo(videoId, fast = true)
        val root = JsonParser.parseString(raw).asJsonObject
        val audioArr = root.getAsJsonArray("audioStreams")

        var bestUrl: String? = null
        var bestScore = -1
        var bestMime = ""
        var bestCodec: String? = null
        var bestBitrateKbps = 0
        var bestSampleRate = 0
        var bestLen = 0L

        if (audioArr != null) {
            for (el in audioArr) {
                if (!el.isJsonObject) continue
                val obj = el.asJsonObject
                val url = obj.get("url")?.takeIf { it.isJsonPrimitive }?.asString
                    ?.takeIf { it.isNotBlank() } ?: continue
                val bitrate = obj.get("bitrate")
                    ?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asInt
                    ?: obj.get("averageBitrate")
                        ?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asInt
                        ?.times(1000)
                    ?: 0
                val mime = obj.get("mimeType")
                    ?.takeIf { it.isJsonPrimitive }?.asString.orEmpty()
                val codecRaw = obj.get("codec")
                    ?.takeIf { it.isJsonPrimitive }?.asString.orEmpty()
                val sampleRate = obj.get("audioSampleRate")
                    ?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asInt
                    ?: obj.get("audioSampleRate")
                        ?.takeIf { it.isJsonPrimitive }?.asString?.toIntOrNull()
                    ?: 0
                val contentLength = obj.get("contentLength")
                    ?.takeIf { it.isJsonPrimitive }?.asString?.toLongOrNull()
                    ?: obj.get("fileSize")
                        ?.takeIf { it.isJsonPrimitive }?.asString?.toLongOrNull()
                    ?: Uri.parse(url).getQueryParameter("clen")?.toLongOrNull()
                    ?: 0L
                val score = bitrate + if (mime.contains("mp4")) 5_000 else 0
                if (score > bestScore) {
                    bestScore = score
                    bestUrl = url
                    bestMime = mime
                    bestCodec = when {
                        codecRaw.contains("opus", true) || mime.contains("webm", true) -> "OPUS"
                        codecRaw.contains("mp4a", true) || mime.contains("mp4", true) -> "AAC"
                        codecRaw.isNotBlank() -> codecRaw.uppercase().substringBefore('.')
                        else -> null
                    }
                    bestBitrateKbps = if (bitrate > 0) (bitrate / 1000) else 0
                    bestSampleRate = sampleRate
                    bestLen = contentLength
                }
            }
        }
        if (bestUrl.isNullOrBlank()) {
            throw IllegalStateException("Nenhum stream de áudio disponível para download")
        }

        val ext = if (bestMime.contains("webm", true) || bestCodec == "OPUS") "webm" else "m4a"
        val finalFile = File(dir, "$videoId.$ext")
        val partFile = File(dir, "$videoId.$ext.part")
        val ua = StreamClientRegistry.get(videoId)?.second ?: DEFAULT_UA

        downloadUrlRanged(bestUrl, ua, bestLen, partFile) { !activeIds.contains(videoId) }
        if (!activeIds.contains(videoId)) {
            runCatching { partFile.delete() }
            return
        }
        if (finalFile.exists()) finalFile.delete()
        if (!partFile.renameTo(finalFile)) {
            partFile.copyTo(finalFile, overwrite = true)
            partFile.delete()
        }

        val artUrl = meta.strOrNull("art")
        var artFileName: String? = null
        if (!artUrl.isNullOrBlank()) {
            val coverName = "$videoId.jpg"
            if (downloadCoverImage(artUrl, coverName, ua)) {
                artFileName = coverName
            }
        }

        val rec = DownloadRecord(
            videoId = videoId,
            title = meta.strOrNull("title") ?: "Faixa",
            artist = meta.strOrNull("artist") ?: "KEVTUNE",
            album = meta.strOrNull("album"),
            albumId = meta.strOrNull("albumId"),
            albumArtist = meta.strOrNull("albumArtist"),
            albumArtUrl = meta.strOrNull("albumArt"),
            trackNumber = meta.intOrZero("trackNumber"),
            artUrl = artUrl,
            duration = meta.strOrNull("duration"),
            fileName = finalFile.name,
            artFileName = artFileName,
            sizeBytes = finalFile.length(),
            codec = bestCodec,
            bitrateKbps = bestBitrateKbps,
            sampleRate = bestSampleRate,
            downloadedAtMs = System.currentTimeMillis(),
        )
        records[videoId] = rec
        activeIds.remove(videoId)
        saveIndex()
        emitState()
    }

    private fun downloadCoverImage(artUrl: String, fileName: String, userAgent: String): Boolean {
        if (!dir.exists()) dir.mkdirs()
        val coverFile = File(dir, fileName)
        return runCatching {
            val req = Request.Builder().url(artUrl).header("User-Agent", userAgent).build()
            http.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return false
                resp.body?.byteStream()?.use { input ->
                    FileOutputStream(coverFile).use { out -> input.copyTo(out) }
                }
                coverFile.exists() && coverFile.length() > 0L
            }
        }.getOrDefault(false)
    }

    private fun JsonObject.strOrNull(key: String): String? =
        get(key)?.takeIf { it.isJsonPrimitive }?.asString?.takeIf { it.isNotBlank() }

    private fun JsonObject.intOrZero(key: String): Int =
        get(key)?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asInt ?: 0

    private fun downloadUrlRanged(
        url: String,
        userAgent: String,
        knownLength: Long,
        outFile: File,
        isCancelled: () -> Boolean,
    ) {
        val chunkBytes = 2L * 1024L * 1024L
        FileOutputStream(outFile, false).use { out ->
            if (knownLength > 0L) {
                var offset = 0L
                while (offset < knownLength) {
                    if (isCancelled()) return
                    val end = minOf(offset + chunkBytes - 1, knownLength - 1)
                    val req = Request.Builder()
                        .url(url)
                        .header("User-Agent", userAgent)
                        .header("Origin", "https://www.youtube.com")
                        .header("Referer", "https://www.youtube.com/")
                        .header("Range", "bytes=$offset-$end")
                        .build()
                    http.newCall(req).execute().use { resp ->
                        if (!resp.isSuccessful) {
                            throw IllegalStateException("HTTP ${resp.code} ao baixar áudio")
                        }
                        val body = resp.body ?: throw IllegalStateException("Resposta vazia")
                        val copied = body.byteStream().use { it.copyTo(out) }
                        if (copied <= 0L) return
                        offset += copied
                    }
                }
            } else {
                val req = Request.Builder()
                    .url(url)
                    .header("User-Agent", userAgent)
                    .header("Origin", "https://www.youtube.com")
                    .header("Referer", "https://www.youtube.com/")
                    .build()
                http.newCall(req).execute().use { resp ->
                    if (!resp.isSuccessful) {
                        throw IllegalStateException("HTTP ${resp.code} ao baixar áudio")
                    }
                    resp.body?.byteStream()?.use { it.copyTo(out) }
                }
            }
        }
    }

    private fun loadIndex() {
        runCatching {
            if (indexFile.exists()) {
                val arr = JsonParser.parseString(indexFile.readText()).asJsonArray
                for (el in arr) {
                    val rec = gson.fromJson(el, DownloadRecord::class.java) ?: continue
                    if (rec.videoId.isNotBlank() && File(dir, rec.fileName).exists()) {
                        records[rec.videoId] = rec
                    }
                }
            }
        }.onFailure { Log.w(TAG, "Failed to load download index: ${it.message}") }

        runCatching {
            if (playlistsFile.exists()) {
                val arr = JsonParser.parseString(playlistsFile.readText()).asJsonArray
                for (el in arr) {
                    val pl = gson.fromJson(el, PlaylistRecord::class.java) ?: continue
                    if (pl.id.isNotBlank()) {
                        playlists[pl.id] = pl
                    }
                }
            }
        }.onFailure { Log.w(TAG, "Failed to load download playlists: ${it.message}") }
    }

    @Synchronized
    private fun saveIndex() {
        runCatching {
            if (!dir.exists()) dir.mkdirs()
            val arr = records.values.sortedByDescending { it.downloadedAtMs }
            val tmp = File(dir, "index.json.tmp")
            tmp.writeText(gson.toJson(arr))
            tmp.renameTo(indexFile)
        }.onFailure { Log.w(TAG, "Failed to save download index: ${it.message}") }
    }

    @Synchronized
    private fun savePlaylists() {
        runCatching {
            if (!dir.exists()) dir.mkdirs()
            val arr = playlists.values.sortedByDescending { it.updatedAtMs }
            val tmp = File(dir, "playlists.json.tmp")
            tmp.writeText(gson.toJson(arr))
            tmp.renameTo(playlistsFile)
        }.onFailure { Log.w(TAG, "Failed to save download playlists: ${it.message}") }
    }

    private fun emitState() {
        val payload = listDownloadsJson()
        mainHandler.post {
            channel.invokeMethod("onDownloadsChanged", payload)
        }
    }

    companion object {
        private const val TAG = "KevTuneDownloadStore"
        private const val DEFAULT_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    }
}
