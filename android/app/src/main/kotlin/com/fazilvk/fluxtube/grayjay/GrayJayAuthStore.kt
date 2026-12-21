package com.fazilvk.fluxtube.grayjay

import android.content.Context
import android.content.SharedPreferences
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
    private var loggedIn: Boolean = prefs.getBoolean(KEY_LOGGED_IN, false)

    @Volatile
    private var authHeader: String? = prefs.getString(KEY_AUTH_HEADER, null)

    // domain -> (name -> value)
    private val authCookies = ConcurrentHashMap<String, ConcurrentHashMap<String, String>>()

    init {
        loadPersistedCookies()
    }

    fun isLoggedIn(): Boolean = loggedIn && (authCookies.isNotEmpty() || !authHeader.isNullOrBlank())

    /**
     * All persisted login cookies flattened into one `Cookie` header value
     * (youtube.com entries win over google.com ones for duplicate names).
     * Consumed by the SmartTube engine's WebSession so playback resolves
     * signed-in with the same FUTO login. Values are credentials: callers
     * must never log the result.
     */
    fun flattenedAuthCookies(): String? {
        if (!isLoggedIn()) return null
        val merged = LinkedHashMap<String, String>()
        // google.com first so youtube.com-specific values override below.
        for ((domain, kvs) in authCookies) {
            if (domainMatches("google.com", domain)) merged.putAll(kvs)
        }
        for ((domain, kvs) in authCookies) {
            if (domainMatches("youtube.com", domain)) merged.putAll(kvs)
        }
        val flat = merged.entries
            .filter { (name, value) ->
                name.isNotBlank() && value.isNotBlank() &&
                    !name.contains(';') && !value.contains(';') &&
                    !name.contains('\n') && !value.contains('\n')
            }
            .joinToString("; ") { "${it.key}=${it.value}" }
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
                authCookies[normalizeDomain(domain)] = ConcurrentHashMap(kvs)
            }
        }
        loggedIn = authCookies.isNotEmpty() || !authHeader.isNullOrBlank()

        prefs.edit()
            .putBoolean(KEY_LOGGED_IN, loggedIn)
            .putString(KEY_AUTH_HEADER, authHeader)
            .putString(KEY_COOKIES_JSON, gson.toJson(cookiesByDomain))
            .apply()
    }

    @Synchronized
    fun clearLoginSession() {
        loggedIn = false
        authHeader = null
        authCookies.clear()
        ephemeralJars.clear()
        prefs.edit().clear().apply()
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
        // 1. Ephemeral session cookies
        val jar = ephemeralJars[clientId]
        if (jar != null) {
            for ((dom, kvs) in jar) {
                if (domainMatches(domain, dom)) {
                    merged.putAll(kvs)
                }
            }
        }
        // 2. Authenticated account cookies when requested
        if (useAuth && isLoggedIn()) {
            for ((dom, kvs) in authCookies) {
                if (domainMatches(domain, dom)) {
                    merged.putAll(kvs)
                }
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
            } else {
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
        private const val PREFS_NAME = "kevtube_grayjay_auth"
        private const val KEY_LOGGED_IN = "is_logged_in"
        private const val KEY_AUTH_HEADER = "auth_header"
        private const val KEY_COOKIES_JSON = "cookies_json"
    }
}
