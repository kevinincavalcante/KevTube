package com.fazilvk.fluxtube.newpipe

import android.content.Context
import android.util.Log
import com.fazilvk.fluxtube.smarttube.PoBinding
import com.fazilvk.fluxtube.smarttube.SmartTubeContext
import com.fazilvk.fluxtube.smarttube.SmartTubePoTokenMinter
import com.liskovsoft.youtubeapi.videoinfo.V2.TokenPurpose
import okhttp3.OkHttpClient
import org.schabi.newpipe.extractor.NewPipe
import org.schabi.newpipe.extractor.services.youtube.InnertubeClientRequestInfo
import org.schabi.newpipe.extractor.services.youtube.PoTokenProvider
import org.schabi.newpipe.extractor.services.youtube.PoTokenResult
import org.schabi.newpipe.extractor.services.youtube.YoutubeParsingHelper
import java.util.concurrent.TimeUnit

/**
 * PoToken provider for the NewPipeExtractor route, mirroring the official
 * NewPipe app (PoTokenProviderImpl + PoTokenWebView), which registers one
 * at startup via `YoutubeStreamExtractor.setPoTokenProvider`.
 *
 * Important: in extractor v0.27.x that setter is currently a no-op - the
 * extractor does not yet use any client supporting PoTokens until SABR
 * support lands - so this provider is dormant today (the official app is
 * in the same state) and activates automatically once a future extractor
 * version consumes it. It does not by itself fix the LOGIN_REQUIRED
 * anonymous-IP block; the working mitigation remains the Dart-layer
 * fallback to SmartTube playback.
 *
 * Tokens are minted by the same BgUtils/WebView minter the SmartTube
 * engine already uses on-device: one streaming token bound to the
 * visitor, one player token per video. Any failure returns null, which
 * makes the extractor proceed without a token exactly as it did before
 * this provider existed. Failures are negatively cached so a broken
 * minter does not add its initialization cost to every extraction.
 */
class NewPipePoTokenProvider(context: Context) : PoTokenProvider {

    private val appContext = context.applicationContext
    private val client = OkHttpClient.Builder()
        .connectTimeout(30, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .writeTimeout(30, TimeUnit.SECONDS)
        .build()

    @Volatile
    private var visitorData: String? = null

    @Volatile
    private var mintUnavailableUntilMs = 0L

    private val minter = SmartTubePoTokenMinter(appContext) {
        SmartTubeContext(client, visitorData.orEmpty(), DESKTOP_UA)
    }

    override fun getWebClientPoToken(videoId: String): PoTokenResult? {
        if (System.currentTimeMillis() < mintUnavailableUntilMs) {
            return null
        }
        return try {
            val visitor = visitorData ?: fetchVisitorData().also { visitorData = it }
            val streaming = minter.token(TokenPurpose.MEDIA, PoBinding.VISITOR, visitor)
            val player = minter.token(TokenPurpose.PLAYER, PoBinding.VIDEO, videoId)
            if (streaming == null || player == null) {
                Log.w(TAG, "minting failed for $videoId; continuing without PoToken")
                markUnavailable()
                null
            } else {
                PoTokenResult(visitor, player.value, streaming.value)
            }
        } catch (failure: Throwable) {
            Log.w(TAG, "getWebClientPoToken($videoId) failed: ${failure.message}")
            markUnavailable()
            null
        }
    }

    private fun markUnavailable() {
        mintUnavailableUntilMs = System.currentTimeMillis() + UNAVAILABLE_TTL_MS
    }

    private fun fetchVisitorData(): String {
        val info = InnertubeClientRequestInfo.ofWebClient()
        info.clientInfo.clientVersion = YoutubeParsingHelper.getClientVersion()
        return YoutubeParsingHelper.getVisitorDataFromInnertube(
            info,
            NewPipe.getPreferredLocalization(),
            NewPipe.getPreferredContentCountry(),
            YoutubeParsingHelper.getYouTubeHeaders(),
            YoutubeParsingHelper.YOUTUBEI_V1_URL,
            null,
            false,
        )
    }

    private companion object {
        const val TAG = "NewPipePoToken"
        const val UNAVAILABLE_TTL_MS = 5 * 60 * 1000L
        const val DESKTOP_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
    }
}
