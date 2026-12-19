package com.fazilvk.fluxtube.smarttube

import android.content.Context
import android.util.Log
import com.google.gson.Gson
import com.google.gson.JsonParser
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerChallenge
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerChallengeRequest
import com.liskovsoft.youtubeapi.videoinfo.V2.PlayerSolver
import java.io.IOException
import java.net.URI
import java.security.MessageDigest

/**
 * MediaServiceCore V2 [PlayerSolver] backed by EJS (yt.solver) running in a
 * hidden WebView, mirroring LiTube's AndroidChallengeSolver flow without
 * the AndroidX JS sandbox: the player script (already fetched by the
 * engine's script provider) is fed in chunks, EJS prepares/compiles it
 * once per player version, and `_solver.sig` / `_solver.n` answer the
 * core's signature/throttle challenges. Results are cached per player
 * script hash.
 */
class SmartTubeCipherSolver(
    private val app: Context,
    private val contextProvider: () -> SmartTubeContext,
) : PlayerSolver {
    private val gson = Gson()
    private val lock = Any()
    private var runtime: HiddenWebRuntime? = null
    private var activeKey = ""
    private var librariesText: String? = null
    private val values = LinkedHashMap<String, String>(256, .75f, true)
    private val keyByUrl = HashMap<String, String>()

    override fun solve(request: PlayerChallengeRequest): PlayerChallenge = synchronized(lock) {
        val context = contextProvider()
        val playerUrl = request.script.url
        val source = request.script.source
        val key = key(playerUrl, source)
        val missingS = request.signatures.filter { !values.containsKey("$key:s:$it") }
        val missingN = request.throttles.filter { !values.containsKey("$key:n:$it") }
        try {
            if (missingS.isNotEmpty() || missingN.isNotEmpty()) {
                if (runtime == null || activeKey != key) {
                    compile(key, playerUrl, source, context.withTimeLimit(30_000))
                }
                val execution = context.withTimeLimit(10_000)
                val code = "JSON.stringify({" +
                    "s:Object.fromEntries(${gson.toJson(missingS.toList())}.map(x=>[x,_solver.sig(x)]))," +
                    "n:Object.fromEntries(${gson.toJson(missingN.toList())}.map(x=>[x,_solver.n(x)]))})"
                val json = runtime!!.evaluate(code, 10_000, execution)
                val result = JsonParser.parseString(json).asJsonObject
                for ((kind, entries) in listOf("s" to missingS, "n" to missingN)) {
                    val obj = result.getAsJsonObject(kind)
                    for (input in entries) {
                        val output = obj?.get(input)?.takeIf { it.isJsonPrimitive }?.asString
                            ?: throw IOException("JS_EMPTY_RESULT")
                        if (output.isEmpty() || output.startsWith("enhanced_except_") ||
                            output.startsWith("_w8_")
                        ) {
                            throw IOException("JS_INVALID_RESULT")
                        }
                        values["$key:$kind:$input"] = output
                    }
                }
                while (values.size > 1024) values.remove(values.keys.first())
            }
            context.check()
            PlayerChallenge(
                request.signatures.associateWith { values.getValue("$key:s:$it") },
                request.throttles.associateWith { values.getValue("$key:n:$it") },
            )
        } catch (failure: Throwable) {
            release()
            throw if (failure is IOException) failure else IOException("EJS_FAILURE", failure)
        }
    }

    private fun compile(key: String, playerUrl: String, source: String, context: SmartTubeContext) {
        val uri = URI(playerUrl)
        if (uri.scheme != "https" || uri.host != "www.youtube.com" ||
            !uri.path.startsWith("/s/player/")
        ) {
            throw IOException("PLAYER_ORIGIN")
        }
        val rt = runtime ?: HiddenWebRuntime(app, context.userAgent).also { runtime = it }
        val libraries = librariesText ?: readAsset("smarttube/yt.solver.lib.min.js") +
            "\nObject.assign(globalThis,lib);\n" +
            readAsset("smarttube/yt.solver.core.js")
        librariesText = libraries
        rt.evaluate(libraries + "\n'loaded'", 20_000, context)
        rt.loadPlayerInput(source, 30_000, context)
        rt.evaluate(
            "globalThis._prepared=jsc.prepare(_input);_input=null;" +
                "globalThis._solver=jsc.compile(_prepared);String(_prepared.length)",
            20_000,
            context,
        )
        activeKey = key
        Log.d(TAG, "compiled player solver for $playerUrl")
    }

    fun releaseRuntime() = synchronized(lock) { release() }

    private fun release() {
        runtime?.close()
        runtime = null
        activeKey = ""
    }

    private fun key(playerUrl: String, source: String): String {
        keyByUrl[playerUrl]?.let { return it }
        val hash = MessageDigest.getInstance("SHA-256")
            .digest(source.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it.toInt() and 0xFF) }
        val computed = sha256Hex("$playerUrl:$hash:ejs-0.8.0-export1")
        keyByUrl[playerUrl] = computed
        return computed
    }

    private fun sha256Hex(text: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(text.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it.toInt() and 0xFF) }

    private fun readAsset(path: String): String =
        app.assets.open(path).bufferedReader().use { it.readText() }

    private companion object {
        const val TAG = "SmartTubeSolver"
    }
}
