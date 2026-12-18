package com.fazilvk.fluxtube.grayjay

import android.annotation.SuppressLint
import android.app.Activity
import android.graphics.Color
import android.os.Bundle
import android.view.Gravity
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Optional YouTube account login WebView matching YoutubeConfig.json's
 * authentication spec (loginUrl, completionUrl, authorization header, cookies).
 */
class GrayJayLoginActivity : Activity() {

    private lateinit var webView: WebView
    private lateinit var statusView: TextView
    private val completed = AtomicBoolean(false)

    @Volatile
    private var capturedAuthorization: String? = null

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#111111"))
        }

        val topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(24, 24, 24, 16)
            setBackgroundColor(Color.parseColor("#1B1B1B"))
        }

        statusView = TextView(this).apply {
            text = "Sign in to YouTube & select your profile"
            setTextColor(Color.WHITE)
            textSize = 14f
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }

        val cancelBtn = Button(this).apply {
            text = "Cancel"
            setOnClickListener {
                setResult(RESULT_CANCELED)
                finish()
            }
        }

        topBar.addView(statusView)
        topBar.addView(cancelBtn)

        webView = WebView(this).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                0,
                1f,
            )
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.databaseEnabled = true
            settings.userAgentString = AUTH_USER_AGENT
        }

        val cookieManager = CookieManager.getInstance()
        cookieManager.setAcceptCookie(true)
        cookieManager.setAcceptThirdPartyCookies(webView, true)

        webView.webChromeClient = WebChromeClient()
        webView.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?,
            ): WebResourceResponse? {
                val url = request?.url?.toString().orEmpty()
                val headers = request?.requestHeaders
                if (headers != null && (url.contains("youtube.com/youtubei/v1/") || url.contains("m.youtube.com/youtubei/v1/"))) {
                    val auth = headers.entries.firstOrNull { it.key.equals("authorization", ignoreCase = true) }?.value
                    if (!auth.isNullOrBlank()) {
                        capturedAuthorization = auth
                        if (url.contains("/youtubei/v1/guide")) {
                            runOnUiThread { tryFinishLogin() }
                        }
                    }
                }
                return super.shouldInterceptRequest(view, request)
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
                val currentUrl = url.orEmpty()
                if (currentUrl.contains("youtube.com/channel_switcher")) {
                    statusView.text = "Select the YouTube channel/profile to use"
                } else if (currentUrl.startsWith("https://www.youtube.com") || currentUrl.startsWith("https://m.youtube.com")) {
                    tryFinishLogin()
                }
            }
        }

        root.addView(topBar)
        root.addView(webView)
        setContentView(root)

        webView.loadUrl(LOGIN_URL)
    }

    private fun tryFinishLogin() {
        if (completed.get()) return
        val cm = CookieManager.getInstance()
        cm.flush()

        val cookiesByDomain = LinkedHashMap<String, Map<String, String>>()
        for (domainUrl in listOf("https://youtube.com", "https://m.youtube.com", "https://google.com", "https://accounts.google.com")) {
            val raw = cm.getCookie(domainUrl) ?: continue
            val parsed = parseCookieString(raw)
            if (parsed.isNotEmpty()) {
                val key = when {
                    domainUrl.contains("accounts.google.com") -> "accounts.google.com"
                    domainUrl.contains("google.com") -> "google.com"
                    else -> "youtube.com"
                }
                val existing = cookiesByDomain[key]?.toMutableMap() ?: LinkedHashMap()
                existing.putAll(parsed)
                cookiesByDomain[key] = existing
            }
        }

        val ytCookies = cookiesByDomain["youtube.com"].orEmpty()
        val hasIdentityCookie = ytCookies.containsKey("SID") ||
            ytCookies.containsKey("SAPISID") ||
            ytCookies.containsKey("__Secure-1PSID") ||
            ytCookies.containsKey("__Secure-3PSID")

        if (!hasIdentityCookie) return
        // Ensure we don't prematurely close before channel_switcher finishes if authorization isn't captured yet
        val currentUrl = webView.url.orEmpty()
        if (currentUrl.contains("channel_switcher") && capturedAuthorization == null) return
        if (capturedAuthorization == null && !ytCookies.containsKey("SIDCC")) return

        if (completed.compareAndSet(false, true)) {
            GrayJayAuthStore(applicationContext).saveLoginSession(
                authorizationHeader = capturedAuthorization,
                cookiesByDomain = cookiesByDomain,
            )
            setResult(RESULT_OK)
            finish()
        }
    }

    private fun parseCookieString(raw: String): Map<String, String> {
        val map = LinkedHashMap<String, String>()
        for (part in raw.split(";")) {
            val eq = part.indexOf('=')
            if (eq <= 0) continue
            val k = part.substring(0, eq).trim()
            val v = part.substring(eq + 1).trim()
            if (k.isNotEmpty()) map[k] = v
        }
        return map
    }

    override fun onDestroy() {
        webView.destroy()
        super.onDestroy()
    }

    companion object {
        private const val AUTH_USER_AGENT =
            "Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.6099.230 Mobile Safari/537.36"
        private const val LOGIN_URL =
            "https://accounts.google.com/ServiceLogin?service=youtube&uilel=3&passive=true&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Ddesktop%26hl%3Den%26next%3Dhttps%253A%252F%252Fwww.youtube.com%252Fchannel_switcher&hl=en&ec=65620"
    }
}
