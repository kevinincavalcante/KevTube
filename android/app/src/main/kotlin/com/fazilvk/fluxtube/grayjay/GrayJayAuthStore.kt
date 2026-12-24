package com.fazilvk.fluxtube.grayjay

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import com.google.gson.Gson
import com.google.gson.reflect.TypeToken
import okhttp3.Headers
import java.net.URI
import java.util.concurrent.ConcurrentHashMap

/**
 * Persists optional YouTube login credentials (cookies + authorization header)
 * captured via [GrayJayLoginActivity], and manages per-client ephemeral cookie jars
 * for anonymous GrayJay HTTP sessions.
 */
class GrayJayAuthStore(context: Context) {

    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val gson = Gson()

    // Ephemeral cookie jars keyed by clientId -> (domain -> (name -> value))
    private val ephemeralJars = ConcurrentHashMap<String, ConcurrentHashMap<String, ConcurrentHashMap<String, String>>>()

    @Volatile
    private var loadedVersion: Long = 0L

    @Volatile
    private var loggedIn: Boolean = prefs.getBoolean(KEY_LOGGED_IN, false)

    @Volatile
    private var authHeader: String? = prefs.getString(KEY_AUTH_HEADER, null)

    // domain -> (name -> value)
    private val authCookies = ConcurrentHashMap<String, ConcurrentHashMap<String, String>>()

    init {
        loadPersistedCookies()
        loadedVersion = prefs.getLong(KEY_UPDATED_AT, 0L)
    }

    /**
     * Reloads session state when another [GrayJayAuthStore] instance (for
     * example [GrayJayLoginActivity]) has saved or cleared cookies since our
     * last read — so KEVTUNE recognizes a fresh login immediately without an
     * app restart.
     */
    @Synchronized
    private fun reloadIfChanged() {
        val currentVersion = prefs.getLong(KEY_UPDATED_AT, 0L)
        if (currentVersion == loadedVersion) return
        loggedIn = prefs.getBoolean(KEY_LOGGED_IN, false)
        authHeader = prefs.getString(KEY_AUTH_HEADER, null)
        authCookies.clear()
        if (loggedIn) loadPersistedCookies()
        loadedVersion = currentVersion
    }

    fun isLoggedIn(): Boolean {
        reloadIfChanged()
        return loggedIn && (authCookies.isNotEmpty() || !authHeader.isNullOrBlank())
    }

    /**
     * All persisted login cookies flattened into one `Cookie` header value
     * (youtube.com entries win over google.com ones for duplicate names).
     * Consumed by the SmartTube engine's WebSession so playback resolves
     * signed-in with the same FUTO login. Values are credentials: callers
     * must never log the result.
     */
    fun flattenedAuthCookies(): String? {
        reloadIfChanged()
        if (!loggedIn || (authCookies.isEmpty() && authHeader.isNullOrBlank())) return null
        val merged = LinkedHashMap<String, String>()
        // google.com first so youtube.com-specific values override below.
        for ((domain, kvs) in authCookies) {
            if (domainMatches("google.com", domain)) merged.putAll(kvs)
        }
        for ((domain, kvs) in authCookies) {
            if (domainMatches("youtube.com", domain)) merged.putAll(kvs)
        }
        var dropped = 0
        val flat = merged.entries
            .filter { (name, value) ->
                name.isNotBlank() && value.isNotBlank() &&
                    !name.contains(';') && !value.contains(';') &&
                    !name.contains('\n') && !value.contains('\n') &&
                    isHeaderLegalCookiePair(name, value).also { if (!it) dropped++ }
            }
            .joinToString("; ") { "${it.key}=${it.value}" }
        if (dropped > 0 && dropped != lastLoggedIllegalCookieDrops) {
            // OkHttp refuses header-illegal names/values with an
            // IllegalArgumentException, which the SmartTube engine maps to
            // transport_failed on every signed-in client; one dropped pair
            // poisons the whole Cookie header. Log the count only - values
            // are credentials.
            Log.w(TAG, "dropped $dropped cookie(s) with header-illegal name/value")
            lastLoggedIllegalCookieDrops = dropped
        }
        return flat.takeIf { it.isNotBlank() }
    }

    fun getAuthHeader(): String? = authHeader

    @Synchronized
    fun saveLoginSession(
        authorizationHeader: String?,
        cookiesByDomain: Map<String, Map<String, String>>,
    ) {
        authHeader = authorizationHeader?.takeIf { it.isNotBlank() }
        authCookies.clear()
        for ((domain, kvs) in cookiesByDomain) {
            if (kvs.isNotEmpty()) {
                authCookies[normalizeDomain(domain)] = ConcurrentHashMap(
                    kvs.filterKeys { name -> isHeaderLegalCookiePair(name, kvs[name].orEmpty()) },
                )
            }
        }
        loggedIn = authCookies.isNotEmpty() || !authHeader.isNullOrBlank()

        val version = System.currentTimeMillis()
        loadedVersion = version
        prefs.edit()
            .putBoolean(KEY_LOGGED_IN, loggedIn)
            .putString(KEY_AUTH_HEADER, authHeader)
            .putString(KEY_COOKIES_JSON, gson.toJson(cookiesByDomain))
            .putLong(KEY_UPDATED_AT, version)
            .apply()
    }

    @Synchronized
    fun clearLoginSession() {
        loggedIn = false
        authHeader = null
        authCookies.clear()
        ephemeralJars.clear()
        val version = System.currentTimeMillis()
        loadedVersion = version
        prefs.edit()
            .clear()
            .putLong(KEY_UPDATED_AT, version)
            .apply()
    }

    fun attachCookiesAndAuth(
        clientId: String,
        url: String,
        useAuth: Boolean,
        headersBuilder: Headers.Builder,
        existingHeaderNames: Set<String>,
    ) {
        val domain = domainOf(url) ?: return

        // The plugin sends its own Cookie header on some requests (e.g.
        // "PREF=hl=en&gl=US" on home/context page fetches). Append the session
        // and auth cookies to any existing value instead of skipping: skipping
        // made every home reload fetch an anonymous, en-US/gl=US page even
        // when the user was logged in.
        val existingCookieValue = headersBuilder["Cookie"]

        val merged = LinkedHashMap<String, String>()
        fun absorb(kvs: Map<String, String>) {
            for ((name, value) in kvs) {
                if (isHeaderLegalCookiePair(name, value)) merged[name] = value
            }
        }
        // 1. Ephemeral session cookies
        val jar = ephemeralJars[clientId]
        if (jar != null) {
            for ((dom, kvs) in jar) {
                if (domainMatches(domain, dom)) absorb(kvs)
            }
        }
        // 2. Authenticated account cookies when requested
        if (useAuth && isLoggedIn()) {
            for ((dom, kvs) in authCookies) {
                if (domainMatches(domain, dom)) absorb(kvs)
            }
        }
        if (merged.isNotEmpty()) {
            val existingPairs = existingCookieValue
                ?.split(";")
                ?.map { it.trim() }
                ?.filter { it.isNotEmpty() }
                ?: emptyList()
            // Cookies already present in the request keep precedence (e.g. PREF)
            val existingNames = existingPairs.map { it.substringBefore('=').trim().lowercase() }.toSet()
            val extra = merged.entries.filter { it.key.lowercase() !in existingNames }
            if (extra.isNotEmpty()) {
                val combined = (existingPairs + extra.map { "${it.key}=${it.value}" }).joinToString("; ")
                if (existingCookieValue != null) headersBuilder.set("Cookie", combined)
                else headersBuilder.add("Cookie", combined)
            }
        }

        if (useAuth && isLoggedIn()) {
            val hasAuth = existingHeaderNames.any { it.equals("authorization", ignoreCase = true) }
            val auth = authHeader
            if (!hasAuth && !auth.isNullOrBlank() && domainMatches(domain, "youtube.com")) {
                headersBuilder.add("Authorization", auth)
            }
        }
    }

    fun storeResponseCookies(
        clientId: String,
        url: String,
        useAuth: Boolean,
        setCookieHeaders: List<String>,
    ) {
        if (setCookieHeaders.isEmpty()) return
        val domain = domainOf(url) ?: return

        val targetJar = if (useAuth && isLoggedIn()) {
            authCookies.getOrPut(domain) { ConcurrentHashMap() }
        } else {
            val clientJar = ephemeralJars.getOrPut(clientId) { ConcurrentHashMap() }
            clientJar.getOrPut(domain) { ConcurrentHashMap() }
        }

        var authModified = false
        for (line in setCookieHeaders) {
            val pair = line.substringBefore(';')
            val eq = pair.indexOf('=')
            if (eq <= 0) continue
            val name = pair.substring(0, eq).trim()
            val value = pair.substring(eq + 1).trim()
            if (value.isEmpty() || line.contains("max-age=0", ignoreCase = true)) {
                targetJar.remove(name)
            } else if (isHeaderLegalCookiePair(name, value)) {
                targetJar[name] = value
            }
            if (useAuth && isLoggedIn()) authModified = true
        }

        if (authModified) {
            prefs.edit()
                .putString(KEY_COOKIES_JSON, gson.toJson(authCookies))
                .apply()
        }
    }

    private fun loadPersistedCookies() {
        val json = prefs.getString(KEY_COOKIES_JSON, null) ?: return
        try {
            val type = object : TypeToken<Map<String, Map<String, String>>>() {}.type
            val parsed: Map<String, Map<String, String>> = gson.fromJson(json, type) ?: return
            for ((domain, kvs) in parsed) {
                authCookies[normalizeDomain(domain)] = ConcurrentHashMap(kvs)
            }
        } catch (_: Exception) {
            // Ignore corrupted prefs
        }
    }

    private fun domainOf(url: String): String? {
        return try {
            val host = URI(url).host ?: return null
            normalizeDomain(host)
        } catch (_: Exception) {
            null
        }
    }

    private fun normalizeDomain(host: String): String =
        host.lowercase().removePrefix(".").removePrefix("www.")

    private fun domainMatches(requestHost: String, cookieDomain: String): Boolean {
        return requestHost == cookieDomain || requestHost.endsWith(".$cookieDomain")
    }

    companion object {
        private const val TAG = "GrayJayAuthStore"

        /** Dedup for the illegal-cookie drop warning across store instances. */
        @Volatile
        private var lastLoggedIllegalCookieDrops: Int = -1

        private const val PREFS_NAME = "kevtube_grayjay_auth"
        private const val KEY_LOGGED_IN = "is_logged_in"
        private const val KEY_AUTH_HEADER = "auth_header"
        private const val KEY_COOKIES_JSON = "cookies_json"
        private const val KEY_UPDATED_AT = "updated_at_ms"
    }
}

/**
 * OkHttp (4.12) rejects an HTTP header outright - IllegalArgumentException
 * before any network I/O - when the name is not an RFC 7230 token or the
 * value contains a char below 0x20 or above 0x7E. Cookie capture is loose
 * (WebView cookie strings, Set-Cookie lines), so every cookie that goes
 * into a request header is validated against the same rule OkHttp applies.
 */
internal fun isHeaderLegalCookiePair(name: String, value: String): Boolean {
    if (!HEADER_LEGAL_COOKIE_NAME.matches(name)) return false
    for (char in value) {
        if (char.code <= 0x1F || char.code >= 0x7F) return false
    }
    return true
}

private val HEADER_LEGAL_COOKIE_NAME = Regex("[!#${'$'}%&'*+\\-.^_`|~0-9A-Za-z]+")
