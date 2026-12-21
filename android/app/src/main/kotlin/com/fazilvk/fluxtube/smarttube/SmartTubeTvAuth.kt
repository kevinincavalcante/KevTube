package com.fazilvk.fluxtube.smarttube

import android.content.Context
import android.util.Log
import com.google.gson.Gson
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.util.UUID
import java.util.concurrent.TimeUnit

/**
 * YouTube TV OAuth2 device-code login matching yuliskov/SmartTube (`auth/V2`):
 *
 * 1. Extracts `clientId` and `clientSecret` dynamically from YouTube TV's own
 *    `m=base` script (cached in SharedPreferences; never hardcoded in source).
 * 2. Requests a device/user code from `https://www.youtube.com/o/oauth2/device/code`
 *    so the user signs in at `https://youtube.com/activate`.
 * 3. Polls `https://www.youtube.com/o/oauth2/token` until a refresh token is
 *    issued, then refreshes `Authorization: Bearer <access_token>` on demand.
 */
class SmartTubeTvAuth(
    appContext: Context,
    private val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .build(),
) {
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val gson = Gson()
    private val jsonMedia = "application/json; charset=utf-8".toMediaType()
    private val tokenLock = Any()

    @Volatile
    private var cachedAccessToken: String? = prefs.getString(KEY_ACCESS_TOKEN, null)

    @Volatile
    private var cachedExpiresAtMs: Long = prefs.getLong(KEY_EXPIRES_AT_MS, 0L)

    fun isLoggedIn(): Boolean = !prefs.getString(KEY_REFRESH_TOKEN, null).isNullOrBlank()

    fun logout() {
        synchronized(tokenLock) {
            cachedAccessToken = null
            cachedExpiresAtMs = 0L
            val deviceId = getOrCreateDeviceId()
            prefs.edit()
                .remove(KEY_REFRESH_TOKEN)
                .remove(KEY_ACCESS_TOKEN)
                .remove(KEY_EXPIRES_AT_MS)
                .putString(KEY_DEVICE_ID, deviceId)
                .apply()
        }
    }

    /** Returns JSON `{userCode, deviceCode, verificationUrl, intervalSec, expiresInSec}`. */
    fun startDeviceAuth(): String {
        val creds = resolveClientCredentials(forceRefresh = false)
        val deviceId = getOrCreateDeviceId()
        val bodyObj = JsonObject().apply {
            addProperty("client_id", creds.first)
            addProperty("device_id", deviceId)
            addProperty("model_name", MODEL_NAME)
            addProperty("scope", APP_SCOPE)
        }
        val resp = postJson(DEVICE_CODE_URL, bodyObj)
        val root = try {
            JsonParser.parseString(resp.second).asJsonObject
        } catch (e: Exception) {
            throw IOException("TV_OAUTH_DEVICE_CODE_PARSE_HTTP_${resp.first}")
        }
        val userCode = root.str("user_code")
        val deviceCode = root.str("device_code")
        if (resp.first !in 200..299 || userCode.isNullOrBlank() || deviceCode.isNullOrBlank()) {
            val err = root.str("error") ?: "HTTP_${resp.first}"
            // If cached client_id went stale, retry once with a fresh script fetch.
            if (err == "invalid_client" || err == "unauthorized_client") {
                val fresh = resolveClientCredentials(forceRefresh = true)
                bodyObj.addProperty("client_id", fresh.first)
                val retry = postJson(DEVICE_CODE_URL, bodyObj)
                val retryRoot = JsonParser.parseString(retry.second).asJsonObject
                val retryUser = retryRoot.str("user_code")
                val retryDevice = retryRoot.str("device_code")
                if (retry.first in 200..299 && !retryUser.isNullOrBlank() && !retryDevice.isNullOrBlank()) {
                    return deviceCodeJson(retryRoot, retryUser, retryDevice)
                }
                throw IOException("TV_OAUTH_DEVICE_CODE_${retryRoot.str("error") ?: "HTTP_${retry.first}"}")
            }
            throw IOException("TV_OAUTH_DEVICE_CODE_$err")
        }
        return deviceCodeJson(root, userCode, deviceCode)
    }

    private fun deviceCodeJson(root: JsonObject, userCode: String, deviceCode: String): String {
        val out = JsonObject().apply {
            addProperty("userCode", userCode)
            addProperty("deviceCode", deviceCode)
            addProperty("verificationUrl", root.str("verification_url") ?: "https://www.google.com/device")
            addProperty("intervalSec", root.num("interval")?.toInt()?.coerceIn(2, 15) ?: 5)
            addProperty("expiresInSec", root.num("expires_in")?.toInt()?.coerceAtLeast(60) ?: 1800)
        }
        return gson.toJson(out)
    }

    /**
     * Single non-blocking poll against `https://www.youtube.com/o/oauth2/token`.
     * Returns JSON `{status: "authorized"|"pending"|"slow_down"|"expired"|"denied"|"error", error?}`.
     */
    fun pollDeviceAuth(deviceCode: String): String {
        val creds = resolveClientCredentials(forceRefresh = false)
        val bodyObj = JsonObject().apply {
            addProperty("code", deviceCode)
            addProperty("client_id", creds.first)
            addProperty("client_secret", creds.second)
            addProperty("grant_type", GRANT_TYPE_DEVICE)
        }
        val resp = postJson(TOKEN_URL, bodyObj)
        val root = runCatching { JsonParser.parseString(resp.second).asJsonObject }.getOrNull()
        val refreshToken = root?.str("refresh_token")
        val accessToken = root?.str("access_token")
        if (resp.first in 200..299 && !refreshToken.isNullOrBlank()) {
            val expiresIn = root?.num("expires_in")?.toLong()?.coerceAtLeast(60L) ?: 3600L
            synchronized(tokenLock) {
                val expiresAt = System.currentTimeMillis() + (expiresIn - 120L).coerceAtLeast(30L) * 1000L
                cachedAccessToken = accessToken
                cachedExpiresAtMs = if (!accessToken.isNullOrBlank()) expiresAt else 0L
                prefs.edit()
                    .putString(KEY_REFRESH_TOKEN, refreshToken)
                    .putString(KEY_ACCESS_TOKEN, accessToken)
                    .putLong(KEY_EXPIRES_AT_MS, cachedExpiresAtMs)
                    .apply()
            }
            Log.d(TAG, "TV OAuth2 authorized and refresh token stored")
            return gson.toJson(JsonObject().apply { addProperty("status", "authorized") })
        }
        val err = root?.str("error").orEmpty()
        val status = when (err) {
            "authorization_pending" -> "pending"
            "slow_down" -> "slow_down"
            "expired_token" -> "expired"
            "access_denied" -> "denied"
            else -> "error"
        }
        return gson.toJson(
            JsonObject().apply {
                addProperty("status", status)
                if (err.isNotBlank()) addProperty("error", err)
                else if (resp.first !in 200..299) addProperty("error", "HTTP_${resp.first}")
            },
        )
    }

    /** Returns a valid OAuth2 access token, refreshing when close to expiry. */
    fun getAccessToken(forceRefresh: Boolean = false): String? {
        val refreshToken = prefs.getString(KEY_REFRESH_TOKEN, null)?.takeIf { it.isNotBlank() }
            ?: return null
        val now = System.currentTimeMillis()
        if (!forceRefresh && !cachedAccessToken.isNullOrBlank() && now < cachedExpiresAtMs) {
            return cachedAccessToken
        }
        return synchronized(tokenLock) {
            val nowLocked = System.currentTimeMillis()
            if (!forceRefresh && !cachedAccessToken.isNullOrBlank() && nowLocked < cachedExpiresAtMs) {
                return@synchronized cachedAccessToken
            }
            val creds = resolveClientCredentials(forceRefresh = false)
            val bodyObj = JsonObject().apply {
                addProperty("refresh_token", refreshToken)
                addProperty("client_id", creds.first)
                addProperty("client_secret", creds.second)
                addProperty("grant_type", GRANT_TYPE_REFRESH)
            }
            val resp = postJson(TOKEN_URL, bodyObj)
            val root = runCatching { JsonParser.parseString(resp.second).asJsonObject }.getOrNull()
            val token = root?.str("access_token")
            if (resp.first in 200..299 && !token.isNullOrBlank()) {
                val expiresIn = root?.num("expires_in")?.toLong()?.coerceAtLeast(60L) ?: 3600L
                val expiresAt = System.currentTimeMillis() + (expiresIn - 120L).coerceAtLeast(30L) * 1000L
                cachedAccessToken = token
                cachedExpiresAtMs = expiresAt
                prefs.edit()
                    .putString(KEY_ACCESS_TOKEN, token)
                    .putLong(KEY_EXPIRES_AT_MS, expiresAt)
                    .apply()
                token
            } else {
                val err = root?.str("error") ?: "HTTP_${resp.first}"
                Log.w(TAG, "TV OAuth2 token refresh failed: $err")
                if (err == "invalid_grant") {
                    logout()
                }
                null
            }
        }
    }

    private fun resolveClientCredentials(forceRefresh: Boolean): Pair<String, String> {
        if (!forceRefresh) {
            val id = prefs.getString(KEY_CLIENT_ID, null)?.takeIf { it.isNotBlank() }
            val secret = prefs.getString(KEY_CLIENT_SECRET, null)?.takeIf { it.isNotBlank() }
            if (id != null && secret != null) return id to secret
        }
        val fetched = fetchClientCredentialsFromTv()
        prefs.edit()
            .putString(KEY_CLIENT_ID, fetched.first)
            .putString(KEY_CLIENT_SECRET, fetched.second)
            .apply()
        return fetched
    }

    private fun fetchClientCredentialsFromTv(): Pair<String, String> {
        val tvReq = Request.Builder()
            .url("https://www.youtube.com/tv")
            .header("User-Agent", TV_UA)
            .get()
            .build()
        val tvHtml = http.newCall(tvReq).execute().use { resp ->
            if (!resp.isSuccessful) throw IOException("TV_PAGE_HTTP_${resp.code}")
            resp.body?.string().orEmpty()
        }
        val baseJsRaw = BASE_JS_REGEXES.firstNotNullOfOrNull { it.find(tvHtml)?.groupValues?.get(1) }
            ?.replace("\\/", "/")
            ?.replace("\\u0026", "&")
            ?: throw IOException("TV_BASE_JS_NOT_FOUND")
        val baseJsUrl = normalizeTvAssetUrl(baseJsRaw)
            ?: throw IOException("TV_BASE_JS_INVALID_URL")
        val script = http.newCall(
            Request.Builder()
                .url(baseJsUrl)
                .header("User-Agent", TV_UA)
                .get()
                .build(),
        ).execute().use { resp ->
            if (!resp.isSuccessful) throw IOException("TV_BASE_JS_HTTP_${resp.code}")
            resp.body?.string().orEmpty()
        }
        val idMatch = CLIENT_ID_REGEX.find(script)?.groupValues?.get(1)
        val secretMatch = CLIENT_SECRET_REGEX.find(script)?.groupValues?.get(1)
        if (!idMatch.isNullOrBlank() && !secretMatch.isNullOrBlank()) {
            return idMatch to secretMatch
        }
        // Secondary fallback pattern matching SmartTube's constants.json contract.
        val constantsReq = Request.Builder()
            .url("https://github.com/yuliskov/SmartTube/releases/download/latest/constants.json")
            .header("User-Agent", TV_UA)
            .get()
            .build()
        http.newCall(constantsReq).execute().use { resp ->
            if (resp.isSuccessful) {
                val root = runCatching { JsonParser.parseString(resp.body?.string().orEmpty()).asJsonObject }.getOrNull()
                val cid = root?.str("clientId")
                val csec = root?.str("clientSecret")
                if (!cid.isNullOrBlank() && !csec.isNullOrBlank()) return cid to csec
            }
        }
        throw IOException("TV_CLIENT_CREDS_NOT_FOUND")
    }

    private fun normalizeTvAssetUrl(raw: String): String? {
        val candidate = raw.trim()
        return when {
            candidate.startsWith("https://") -> candidate
            candidate.startsWith("//") -> "https:$candidate"
            candidate.startsWith("/") -> "https://www.youtube.com$candidate"
            else -> null
        }
    }

    private fun getOrCreateDeviceId(): String {
        prefs.getString(KEY_DEVICE_ID, null)?.takeIf { it.isNotBlank() }?.let { return it }
        return UUID.randomUUID().toString().also {
            prefs.edit().putString(KEY_DEVICE_ID, it).apply()
        }
    }

    private fun postJson(url: String, body: JsonObject): Pair<Int, String> {
        val req = Request.Builder()
            .url(url)
            .header("Content-Type", "application/json")
            .header("User-Agent", TV_UA)
            .post(gson.toJson(body).toRequestBody(jsonMedia))
            .build()
        http.newCall(req).execute().use { resp ->
            return resp.code to (resp.body?.string().orEmpty())
        }
    }

    private fun JsonObject.str(key: String): String? =
        get(key)?.takeIf { it.isJsonPrimitive }?.asString

    private fun JsonObject.num(key: String): Number? =
        get(key)?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asNumber

    companion object {
        private const val TAG = "SmartTubeTvAuth"
        private const val PREFS_NAME = "smarttube_tv_auth"
        private const val KEY_REFRESH_TOKEN = "refresh_token"
        private const val KEY_ACCESS_TOKEN = "access_token"
        private const val KEY_EXPIRES_AT_MS = "expires_at_ms"
        private const val KEY_DEVICE_ID = "device_id"
        private const val KEY_CLIENT_ID = "client_id"
        private const val KEY_CLIENT_SECRET = "client_secret"

        private const val DEVICE_CODE_URL = "https://www.youtube.com/o/oauth2/device/code"
        private const val TOKEN_URL = "https://www.youtube.com/o/oauth2/token"
        private const val APP_SCOPE = "http://gdata.youtube.com https://www.googleapis.com/auth/youtube-paid-content"
        private const val GRANT_TYPE_DEVICE = "http://oauth.net/grant_type/device/1.0"
        private const val GRANT_TYPE_REFRESH = "refresh_token"
        private const val MODEL_NAME = "ytlr::"

        const val TV_UA =
            "Mozilla/5.0 (Linux armeabi-v7a; Android 7.1.2; Fire OS 6.0) Cobalt/22.lts.3.306369-gold " +
                "(unlike Gecko) v8/8.8.278.8-jit gles Starboard/13, Amazon_ATV_mediatek8695_2019/NS6294 " +
                "(Amazon, AFTMM, Wireless) com.amazon.firetv.youtube/22.3.r2.v66.0"

        private val BASE_JS_REGEXES = listOf(
            Regex("""id="base-js"\s+src="([^"]+)""""),
            Regex("""\.src\s*=\s*'([^']*m=base)'"""),
            Regex("""\.src\s*=\s*'([^']+)';\s*\w\.id\s*=\s*'base-js'"""),
        )
        // Exact patterns from yuliskov/MediaServiceCore ClientData.java (first occurrence).
        private val CLIENT_ID_REGEX =
            Regex("""clientId:"([-\w]+\.apps\.googleusercontent\.com)",\n?[$\w]+:"\w+"""")
        private val CLIENT_SECRET_REGEX =
            Regex("""clientId:"[-\w]+\.apps\.googleusercontent\.com",\n?[$\w]+:"(\w+)"""")
    }
}
