package com.fazilvk.fluxtube.grayjay

import android.annotation.SuppressLint
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.View
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import com.fazilvk.fluxtube.smarttube.SmartTubeTvAuth
import com.google.gson.JsonParser
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Unified MeeTube-style single sign-in WebView:
 *
 * 1. Uses Google's clean mobile sign-in URL (`app=m&next=/`, never the broken
 *    desktop `channel_switcher` page).
 * 2. Captures `.youtube.com` / `.google.com` cookies (`SAPISID`) directly into
 *    [GrayJayAuthStore] so **KEVTUNE** (`music.youtube.com` / `WEB_REMIX`),
 *    comments, live chat, and playlists are authenticated.
 * 3. If [SmartTubeTvAuth] is not yet signed in, automatically chains the TV
 *    OAuth2 device-code approval page inside the **same already-signed-in
 *    WebView**, shows the device code clearly at the top with a one-tap Copy
 *    button, polls in the background, and closes automatically as soon as
 *    both sessions are active — one single fluid login.
 */
class GrayJayLoginActivity : Activity() {

    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val mainHandler = Handler(Looper.getMainLooper())
    private val webDone = AtomicBoolean(false)
    private val finishedAll = AtomicBoolean(false)
    private var tvPollJob: Job? = null

    private lateinit var webView: WebView
    private lateinit var statusView: TextView
    private lateinit var codeRow: LinearLayout
    private lateinit var codeView: TextView
    private lateinit var copyBtn: Button
    private lateinit var tvAuth: SmartTubeTvAuth

    @Volatile
    private var capturedAuthorization: String? = null

    @Volatile
    private var activeUserCode: String? = null

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        tvAuth = SmartTubeTvAuth(applicationContext)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#0E0E12"))
        }

        val header = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(32, 28, 24, 20)
            setBackgroundColor(Color.parseColor("#16161D"))
        }

        val topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        statusView = TextView(this).apply {
            text = "Entre com sua conta Google"
            setTextColor(Color.WHITE)
            textSize = 14.5f
            setTypeface(null, Typeface.BOLD)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }

        val cancelBtn = Button(this).apply {
            text = "Cancelar"
            isAllCaps = false
            setTextColor(Color.WHITE)
            backgroundTintList = android.content.res.ColorStateList.valueOf(Color.parseColor("#2A2A35"))
            setOnClickListener { finishFlow(ok = webDone.get()) }
        }

        topBar.addView(statusView)
        topBar.addView(cancelBtn)

        // Device-code banner shown only during the chained TV OAuth2 step.
        codeRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = View.GONE
            setPadding(24, 16, 16, 16)
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = 16 }
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#252536"))
                cornerRadius = 24f
                setStroke(2, Color.parseColor("#FF3B6B"))
            }
        }

        codeView = TextView(this).apply {
            text = ""
            setTextColor(Color.WHITE)
            textSize = 18f
            setTypeface(Typeface.MONOSPACE, Typeface.BOLD)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }

        copyBtn = Button(this).apply {
            text = "Copiar código"
            isAllCaps = false
            setTextColor(Color.WHITE)
            backgroundTintList = android.content.res.ColorStateList.valueOf(Color.parseColor("#FF3B6B"))
            setOnClickListener {
                val code = activeUserCode ?: return@setOnClickListener
                val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                clipboard.setPrimaryClip(ClipData.newPlainText("YouTube Code", code))
                Toast.makeText(this@GrayJayLoginActivity, "Código copiado: $code", Toast.LENGTH_SHORT).show()
            }
        }

        codeRow.addView(codeView)
        codeRow.addView(copyBtn)

        header.addView(topBar)
        header.addView(codeRow)

        webView = WebView(this).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                0,
                1f,
            )
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.databaseEnabled = true
            settings.allowFileAccess = false
            settings.allowContentAccess = false
            // Match MeeTube: strip `; wv` so Google renders its standard mobile UI cleanly.
            settings.userAgentString =
                WebSettings.getDefaultUserAgent(this@GrayJayLoginActivity).replace("; wv", "")
        }

        val cookieManager = CookieManager.getInstance()
        cookieManager.setAcceptCookie(true)
        cookieManager.setAcceptThirdPartyCookies(webView, true)

        webView.webChromeClient = WebChromeClient()
        webView.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?,
            ): android.webkit.WebResourceResponse? {
                val url = request?.url?.toString().orEmpty()
                val headers = request?.requestHeaders
                if (headers != null && url.contains("youtube.com/youtubei/v1/")) {
                    val auth = headers.entries
                        .firstOrNull { it.key.equals("authorization", ignoreCase = true) }
                        ?.value
                    if (!auth.isNullOrBlank()) {
                        capturedAuthorization = auth
                    }
                }
                return super.shouldInterceptRequest(view, request)
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
                checkWebSignIn(url)
            }

            override fun doUpdateVisitedHistory(view: WebView?, url: String?, isReload: Boolean) {
                super.doUpdateVisitedHistory(view, url, isReload)
                checkWebSignIn(url)
            }

            override fun shouldOverrideUrlLoading(
                view: WebView?,
                request: WebResourceRequest?,
            ): Boolean {
                val scheme = request?.url?.scheme
                return scheme != "https" && scheme != "http"
            }
        }

        root.addView(header)
        root.addView(webView)
        setContentView(root)

        webView.loadUrl(SIGN_IN_URL)
    }

    private fun checkWebSignIn(url: String?) {
        if (webDone.get() || finishedAll.get()) return
        val host = url?.let { runCatching { Uri.parse(it).host }.getOrNull() } ?: return
        if (!(host == "youtube.com" || host.endsWith(".youtube.com"))) return

        val cm = CookieManager.getInstance()
        cm.flush()

        val cookiesByDomain = LinkedHashMap<String, Map<String, String>>()
        for (domainUrl in listOf(
            "https://youtube.com",
            "https://m.youtube.com",
            "https://music.youtube.com",
            "https://google.com",
            "https://accounts.google.com",
        )) {
            val raw = cm.getCookie(domainUrl) ?: continue
            val parsed = parseCookieString(raw)
            if (parsed.isEmpty()) continue
            val key = when {
                domainUrl.contains("accounts.google.com") -> "accounts.google.com"
                domainUrl.contains("google.com") -> "google.com"
                else -> "youtube.com"
            }
            val existing = cookiesByDomain[key]?.toMutableMap() ?: LinkedHashMap()
            existing.putAll(parsed)
            cookiesByDomain[key] = existing
        }

        val ytCookies = cookiesByDomain["youtube.com"].orEmpty()
        val hasSapisid = ytCookies.containsKey("SAPISID") ||
            ytCookies.containsKey("__Secure-3PAPISID") ||
            ytCookies.containsKey("SID")
        if (!hasSapisid) return

        if (!webDone.compareAndSet(false, true)) return

        GrayJayAuthStore(applicationContext).saveLoginSession(
            authorizationHeader = capturedAuthorization,
            cookiesByDomain = cookiesByDomain,
        )
        Log.d(TAG, "Web cookies saved (SAPISID present=${ytCookies.containsKey("SAPISID")})")

        // If TV OAuth2 is already active, we are completely done!
        if (tvAuth.isLoggedIn()) {
            finishFlow(ok = true)
            return
        }

        // Otherwise chain TV OAuth2 approval inside this same already-logged-in WebView.
        startChainedTvApproval()
    }

    private fun startChainedTvApproval() {
        mainHandler.post {
            statusView.text = "Preparando confirmação do código..."
        }
        scope.launch {
            try {
                val raw = tvAuth.startDeviceAuth()
                val obj = JsonParser.parseString(raw).asJsonObject
                val userCode = obj.get("userCode")?.asString.orEmpty()
                val deviceCode = obj.get("deviceCode")?.asString.orEmpty()
                val verifyUrl = obj.get("verificationUrl")?.asString
                    ?.takeIf { it.isNotBlank() } ?: "https://www.google.com/device"
                val intervalSec = obj.get("intervalSec")?.asInt?.coerceIn(2, 10) ?: 4
                if (userCode.isBlank() || deviceCode.isBlank()) {
                    throw IllegalStateException("Missing device code")
                }

                activeUserCode = userCode
                mainHandler.post {
                    // Auto-copy code for convenience too.
                    val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    clipboard.setPrimaryClip(ClipData.newPlainText("YouTube Code", userCode))

                    statusView.text = "Confirme o código abaixo para concluir tudo:"
                    codeView.text = userCode
                    codeRow.visibility = View.VISIBLE
                    webView.loadUrl(verifyUrl)
                }

                startPolling(deviceCode, intervalSec)
            } catch (e: Exception) {
                Log.w(TAG, "Chained TV OAuth2 skipped: ${e.message}")
                // Web cookies are already saved, so finish successfully without trapping the user.
                mainHandler.post { finishFlow(ok = true) }
            }
        }
    }

    private fun startPolling(deviceCode: String, initialIntervalSec: Int) {
        tvPollJob?.cancel()
        tvPollJob = scope.launch {
            var delayMs = initialIntervalSec * 1000L
            while (isActive && !finishedAll.get()) {
                delay(delayMs)
                val poll = runCatching { tvAuth.pollDeviceAuth(deviceCode) }.getOrNull() ?: continue
                val status = runCatching {
                    JsonParser.parseString(poll).asJsonObject.get("status")?.asString
                }.getOrNull()
                when (status) {
                    "authorized" -> {
                        Log.d(TAG, "Unified login complete: Web cookies + TV OAuth2!")
                        mainHandler.post {
                            Toast.makeText(
                                this@GrayJayLoginActivity,
                                "Conta conectada com sucesso!",
                                Toast.LENGTH_SHORT,
                            ).show()
                            finishFlow(ok = true)
                        }
                        return@launch
                    }
                    "slow_down" -> delayMs += 2000L
                    "expired", "denied" -> {
                        mainHandler.post { finishFlow(ok = true) }
                        return@launch
                    }
                }
            }
        }
    }

    private fun finishFlow(ok: Boolean) {
        if (!finishedAll.compareAndSet(false, true)) return
        tvPollJob?.cancel()
        setResult(if (ok) RESULT_OK else RESULT_CANCELED)
        finish()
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
        tvPollJob?.cancel()
        scope.cancel()
        webView.destroy()
        super.onDestroy()
    }

    companion object {
        private const val TAG = "UnifiedLogin"
        // Exact clean mobile YouTube sign-in URL used by MeeTube (no broken desktop channel_switcher).
        private const val SIGN_IN_URL =
            "https://accounts.google.com/ServiceLogin?service=youtube&prompt=select_account" +
                "&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Dm%26next%3D%252F"
    }
}
