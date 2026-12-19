package com.fazilvk.fluxtube.smarttube

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import com.google.gson.Gson
import java.io.IOException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutionException
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicLong

/**
 * Hidden WebView used as the JavaScript runtime for the cipher solver and
 * the BotGuard PoToken minter (mirrors LiTube's HiddenJavascriptRuntime):
 * a real Chromium page based at the youtube.com origin with network loads
 * blocked — every input is fed in by the host and results return through
 * a JavascriptInterface bridge. Calls are serialized by the owners'
 * locks; any failure closes the runtime so the next use starts clean.
 */
class HiddenWebRuntime(private val app: Context, private val userAgent: String) : AutoCloseable {
    private val gson = Gson()
    private val main = Handler(Looper.getMainLooper())
    private val pending = ConcurrentHashMap<Long, CompletableFuture<String>>()
    private val sequence = AtomicLong()
    private var view: WebView? = null

    val version: String = "webview"

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
            return
        }
        val latch = CountDownLatch(1)
        var failure: Throwable? = null
        main.post {
            try {
                block()
            } catch (t: Throwable) {
                failure = t
            } finally {
                latch.countDown()
            }
        }
        if (!latch.await(10, TimeUnit.SECONDS)) throw IOException("JS_MAIN_TIMEOUT")
        failure?.let { throw it }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun initialize(context: SmartTubeContext) {
        if (view != null) return
        val ready = CompletableFuture<Unit>()
        runOnMain {
            view = WebView(app).apply {
                settings.javaScriptEnabled = true
                settings.blockNetworkLoads = true
                settings.allowFileAccess = false
                settings.allowContentAccess = false
                settings.domStorageEnabled = false
                settings.userAgentString = userAgent
                addJavascriptInterface(Callbacks(), "JsResult")
                webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(v: WebView, request: WebResourceRequest) = true
                    override fun onPageFinished(v: WebView, url: String) {
                        ready.complete(Unit)
                    }

                    override fun onRenderProcessGone(v: WebView, detail: RenderProcessGoneDetail): Boolean {
                        failAll(IOException("JS_RENDERER_GONE"))
                        close()
                        return true
                    }
                }
                loadDataWithBaseURL(
                    "https://www.youtube.com",
                    "<!doctype html><title>JS</title>",
                    "text/html",
                    "UTF-8",
                    null,
                )
            }
        }
        await(ready, 5_000, context)
    }

    private inner class Callbacks {
        @JavascriptInterface
        fun result(id: Long, value: String) {
            pending.remove(id)?.complete(value)
        }

        @JavascriptInterface
        fun error(id: Long, kind: String) {
            val safe = kind.takeIf {
                it in setOf("Error", "TypeError", "ReferenceError", "RangeError", "SyntaxError")
            } ?: "Error"
            pending.remove(id)?.completeExceptionally(IOException("JS_EVALUATION_$safe"))
        }
    }

    fun evaluate(code: String, timeoutMs: Long, context: SmartTubeContext): String {
        val id = sequence.incrementAndGet()
        val future = CompletableFuture<String>()
        pending[id] = future
        try {
            initialize(context)
            runOnMain {
                view?.evaluateJavascript(
                    "Promise.resolve().then(function(){return (0,eval)(${gson.toJson(code)});" +
                        "}).then(function(r){JsResult.result($id,String(r));}," +
                        "function(e){JsResult.error($id,e&&e.name||'Error');});",
                    null,
                )
            }
            return await(future, timeoutMs, context)
        } catch (failure: Throwable) {
            close()
            throw if (failure is IOException) failure else IOException("JS_RUNTIME_FAILURE", failure)
        } finally {
            pending.remove(id)
        }
    }

    /** Feeds a multi-megabyte player script without one giant evaluateJavascript call. */
    fun loadPlayerInput(text: String, timeoutMs: Long, context: SmartTubeContext) {
        evaluate("globalThis._sourceParts=[];'ready'", timeoutMs, context)
        var offset = 0
        while (offset < text.length) {
            context.check()
            var end = minOf(offset + 32 * 1024, text.length)
            // Never split a surrogate pair across chunks.
            if (end < text.length && text[end - 1].isHighSurrogate()) end++
            val chunk = text.substring(offset, end)
            evaluate("_sourceParts.push(${gson.toJson(chunk)});'chunk'", timeoutMs, context)
            offset = end
        }
        evaluate("globalThis._input=_sourceParts.join('');_sourceParts=null;'ready'", timeoutMs, context)
    }

    private fun <T> await(future: Future<T>, timeoutMs: Long, context: SmartTubeContext): T {
        val deadlineNanos = System.nanoTime() +
            TimeUnit.MILLISECONDS.toNanos(minOf(timeoutMs, context.remainingMillis()))
        while (true) {
            context.check()
            val remainingMs = TimeUnit.NANOSECONDS.toMillis(deadlineNanos - System.nanoTime())
            if (remainingMs <= 0) throw IOException("JS_TIMEOUT")
            try {
                return future.get(minOf(100L, remainingMs), TimeUnit.MILLISECONDS)
            } catch (_: TimeoutException) {
                // Loop: re-check the context deadline/cancellation.
            } catch (failure: ExecutionException) {
                val cause = failure.cause
                if (cause is IOException) throw cause
                throw IOException("JS_RUNTIME_FAILURE", cause)
            }
        }
    }

    private fun failAll(error: Throwable) {
        pending.values.forEach { it.completeExceptionally(error) }
        pending.clear()
    }

    override fun close() {
        failAll(IOException("JS_RUNTIME_CLOSED"))
        try {
            runOnMain {
                view?.removeJavascriptInterface("JsResult")
                view?.destroy()
                view = null
            }
        } catch (_: Throwable) {
            // Already gone (e.g. renderer died); nothing to clean up.
            view = null
        }
    }
}
