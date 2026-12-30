package com.fazilvk.fluxtube

import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Rect
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Rational
import android.view.WindowManager
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import java.io.File
import androidx.lifecycle.Lifecycle
import androidx.media3.common.util.UnstableApi
import com.ryanheise.audioservice.AudioServiceFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.fazilvk.fluxtube.grayjay.GrayJayMethodHandler
import com.fazilvk.fluxtube.kevtune.KevTuneMethodHandler
import com.fazilvk.fluxtube.smarttube.SmartTubeMethodHandler
import com.fazilvk.fluxtube.newpipe.NewPipeMethodHandler
import com.fazilvk.fluxtube.player.NewPipeExoPlayerViewFactory
import com.fazilvk.fluxtube.player.NewPipeSharedExoPlayer
import com.fazilvk.fluxtube.player.ShortExoPlayerViewFactory

@UnstableApi
class MainActivity: AudioServiceFragmentActivity() {
    companion object {
        private const val NEWPIPE_CHANNEL = "com.fazilvk.fluxtube/newpipe"
        private const val GRAYJAY_CHANNEL = "com.fazilvk.fluxtube/grayjay"
        private const val SMARTUBE_CHANNEL = "com.fazilvk.fluxtube/smarttube"
        private const val KEVTUNE_CHANNEL = "com.fazilvk.fluxtube/kevtune"
        private const val PIP_CHANNEL = "com.fazilvk.fluxtube/pip"
        private const val MUXER_CHANNEL = "com.fazilvk.fluxtube/muxer"
        private const val LIFECYCLE_CHANNEL = "com.fazilvk.fluxtube/lifecycle"
        private const val UPDATE_CHANNEL = "com.fazilvk.fluxtube/updater"
        private const val ACTION_PIP_AUDIO = "com.fazilvk.fluxtube.action.PIP_AUDIO"
        private const val ACTION_PIP_TOGGLE = "com.fazilvk.fluxtube.action.PIP_TOGGLE"
        private const val PIP_REQUEST_AUDIO = 701
        private const val PIP_REQUEST_TOGGLE = 700
    }

    private var newPipeHandler: NewPipeMethodHandler? = null
    private var grayJayHandler: GrayJayMethodHandler? = null
    private var smartTubeHandler: SmartTubeMethodHandler? = null
    private var kevTuneHandler: KevTuneMethodHandler? = null
    private var pipChannel: MethodChannel? = null
    private var muxerHandler: MediaMuxerHandler? = null

    // PiP state
    private var isPipModeEnabled = false
    private var isVideoPlaying = false
    private var pipToBackgroundAudio = false
    private var pipReceiver: BroadcastReceiver? = null
    private var videoAspectRatio: Rational = Rational(16, 9)
    private var sourceRectHint: Rect? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingPipDismissal: Runnable? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
            window.isStatusBarContrastEnforced = false
        }

        // Initialize and register NewPipe method handler
        newPipeHandler = NewPipeMethodHandler(applicationContext)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NEWPIPE_CHANNEL)
            .setMethodCallHandler(newPipeHandler)

        // Initialize and register GrayJay QuickJS method handler
        grayJayHandler = GrayJayMethodHandler(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, GRAYJAY_CHANNEL)
            .setMethodCallHandler(grayJayHandler)

        // Initialize and register SmartTube (MediaServiceCore) playback handler
        smartTubeHandler = SmartTubeMethodHandler(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SMARTUBE_CHANNEL)
            .setMethodCallHandler(smartTubeHandler)

        // Initialize and register KevTune (YouTube Music hybrid) handler
        val kevTuneChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, KEVTUNE_CHANNEL)
        kevTuneHandler = KevTuneMethodHandler(
            appContext = applicationContext,
            engine = smartTubeHandler!!.engine,
            accountClient = smartTubeHandler!!.accountClient,
            channel = kevTuneChannel,
        )
        kevTuneChannel.setMethodCallHandler(kevTuneHandler)

        flutterEngine
            .platformViewsController
            .registry
            .registerViewFactory(
                "fluxtube/newpipe_exoplayer",
                NewPipeExoPlayerViewFactory(flutterEngine.dartExecutor.binaryMessenger)
            )
        flutterEngine
            .platformViewsController
            .registry
            .registerViewFactory(
                "fluxtube/short_exoplayer",
                ShortExoPlayerViewFactory(flutterEngine.dartExecutor.binaryMessenger)
            )
        // Opening the media cache scans its directory and opens SQLite; do it
        // off the UI thread so the first video open doesn't jank.
        Thread { NewPipeSharedExoPlayer.cache(applicationContext) }.start()

        // Initialize and register MediaMuxer handler
        muxerHandler = MediaMuxerHandler()
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MUXER_CHANNEL)
            .setMethodCallHandler(muxerHandler)

        // Register the lifecycle channel: moveTaskToBack keeps the activity
        // (and its whole Flutter state) alive while sending the task to the
        // background - the Spotify-style "minimize with playback running".
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LIFECYCLE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "minimizeApp" -> result.success(moveTaskToBack(true))
                    else -> result.notImplemented()
                }
            }

        // In-app APK updater channel (mirrors MeeTube's AppUpdates): picks
        // ABI, checks install permission, and opens the system package installer.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDeviceAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
                    "getUpdatesDir" -> {
                        val dir = File(cacheDir, "updates").apply { mkdirs() }
                        result.success(dir.absolutePath)
                    }
                    "canInstallPackages" -> {
                        val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            packageManager.canRequestPackageInstalls()
                        } else {
                            true
                        }
                        result.success(allowed)
                    }
                    "openInstallSettings" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            try {
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName"),
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(intent)
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        } else {
                            result.success(true)
                        }
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.error("MISSING_PATH", "APK path is required", null)
                        } else {
                            result.success(installDownloadedApk(path))
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // Register PiP method channel
        pipChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PIP_CHANNEL)
        pipChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "enterPip" -> {
                    val aspectRatioWidth = call.argument<Int>("aspectRatioWidth") ?: 16
                    val aspectRatioHeight = call.argument<Int>("aspectRatioHeight") ?: 9
                    videoAspectRatio = Rational(aspectRatioWidth, aspectRatioHeight)
                    isVideoPlaying = true

                    val success = enterPipMode()
                    result.success(success)
                }
                "exitPip" -> {
                    // PiP exit is handled by the system, but we can update our state
                    isVideoPlaying = false
                    updateKeepScreenOn()
                    result.success(true)
                }
                "setVideoPlaying" -> {
                    isVideoPlaying = call.argument<Boolean>("isPlaying") ?: false
                    updateKeepScreenOn()
                    updatePipParams()
                    result.success(true)
                }
                "isPipSupported" -> {
                    result.success(isPipSupported())
                }
                "isInPipMode" -> {
                    result.success(isInPictureInPictureMode)
                }
                "setAspectRatio" -> {
                    val width = call.argument<Int>("width") ?: 16
                    val height = call.argument<Int>("height") ?: 9
                    videoAspectRatio = Rational(width, height)
                    updatePipParams()
                    result.success(true)
                }
                "setSourceRect" -> {
                    val left = call.argument<Int>("left")
                    val top = call.argument<Int>("top")
                    val right = call.argument<Int>("right")
                    val bottom = call.argument<Int>("bottom")
                    sourceRectHint = if (
                        left != null &&
                        top != null &&
                        right != null &&
                        bottom != null &&
                        right > left &&
                        bottom > top
                    ) {
                        Rect(left, top, right, bottom)
                    } else {
                        null
                    }
                    updatePipParams()
                    result.success(true)
                }
                "enableAutoPip" -> {
                    isPipModeEnabled = call.argument<Boolean>("enabled") ?: false
                    updatePipParams()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        registerPipReceiver()
    }

    private fun registerPipReceiver() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || pipReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                when (intent?.action) {
                    ACTION_PIP_AUDIO -> {
                        if (isInPictureInPictureMode) {
                            // Hide the PiP window without stopping playback:
                            // the exit callback sees pipToBackgroundAudio and
                            // skips onPipDismissed so audio keeps playing.
                            pipToBackgroundAudio = true
                            cancelPendingPipDismissal()
                            moveTaskToBack(true)
                        }
                    }
                    ACTION_PIP_TOGGLE -> {
                        if (isVideoPlaying) {
                            NewPipeSharedExoPlayer.pause()
                            isVideoPlaying = false
                        } else {
                            NewPipeSharedExoPlayer.play()
                            isVideoPlaying = true
                        }
                        updateKeepScreenOn()
                        updatePipParams()
                    }
                }
            }
        }
        val filter = IntentFilter().apply {
            addAction(ACTION_PIP_AUDIO)
            addAction(ACTION_PIP_TOGGLE)
        }
        ContextCompat.registerReceiver(this, receiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        pipReceiver = receiver
    }

    private fun isPipSupported(): Boolean {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
    }

    private fun enterPipMode(): Boolean {
        if (!isPipSupported()) return false

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                enterPictureInPictureMode(buildPipParams())
                return true
            } catch (e: Exception) {
                e.printStackTrace()
                return false
            }
        }
        return false
    }

    private fun updatePipParams() {
        if (!isPipSupported()) return

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                setPictureInPictureParams(buildPipParams())
            } catch (e: Exception) {
                e.printStackTrace()
            }
        }
    }

    private fun updateKeepScreenOn() {
        if (isVideoPlaying) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun buildPipParams(): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(videoAspectRatio)
            .setActions(listOf(buildAudioOnlyAction(), buildPlayPauseAction()))

        sourceRectHint?.let { builder.setSourceRectHint(it) }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(isPipModeEnabled && isVideoPlaying)
        }

        return builder.build()
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun buildAudioOnlyAction(): RemoteAction {
        val intent = PendingIntent.getBroadcast(
            this,
            PIP_REQUEST_AUDIO,
            Intent(ACTION_PIP_AUDIO).setPackage(packageName),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val label = "Segundo plano"
        return RemoteAction(
            Icon.createWithResource(this, R.drawable.ic_pip_headphones),
            label,
            label,
            intent,
        )
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun buildPlayPauseAction(): RemoteAction {
        val intent = PendingIntent.getBroadcast(
            this,
            PIP_REQUEST_TOGGLE,
            Intent(ACTION_PIP_TOGGLE).setPackage(packageName),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val iconRes = if (isVideoPlaying) R.drawable.ic_pip_pause else R.drawable.ic_pip_play
        val label = if (isVideoPlaying) "Pausar" else "Reproduzir"
        return RemoteAction(
            Icon.createWithResource(this, iconRes),
            label,
            label,
            intent,
        )
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()

        // Auto-enter PiP when user leaves the app (presses home button)
        // Only if video is playing and auto-PiP is enabled
        if (isPipModeEnabled && isVideoPlaying && isPipSupported()) {
            enterPipMode()
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)

        // Notify Flutter about PiP mode change
        // Only invoke if the engine is still attached (activity not destroyed)
        try {
            if (!isDestroyed && !isFinishing) {
                pipChannel?.invokeMethod("onPipModeChanged", mapOf(
                    "isInPipMode" to isInPictureInPictureMode
                ))
            }
        } catch (e: Exception) {
            // Ignore - Flutter engine may have been detached
            e.printStackTrace()
        }

        if (isInPictureInPictureMode) {
            pipToBackgroundAudio = false
            cancelPendingPipDismissal()
            updatePipParams()
        } else if (pipToBackgroundAudio) {
            // The headphones button sent the task behind Home: keep playback
            // alive instead of firing onPipDismissed.
            pipToBackgroundAudio = false
            cancelPendingPipDismissal()
        } else if (!lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) {
            // Leaving PiP without the activity resuming means the user closed
            // the window (X / swipe-away / back). Expanding the window instead
            // resumes first, so debounce briefly and only report a dismissal
            // when the activity is still not resumed.
            schedulePipDismissalCheck()
        }
    }

    private fun schedulePipDismissalCheck() {
        cancelPendingPipDismissal()
        pendingPipDismissal = Runnable {
            pendingPipDismissal = null
            try {
                if (isDestroyed || isFinishing || isInPictureInPictureMode) return@Runnable
                if (lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) return@Runnable
                pipChannel?.invokeMethod("onPipDismissed", null)
            } catch (e: Exception) {
                // Ignore - Flutter engine may have been detached
                e.printStackTrace()
            }
        }
        // Expanding PiP back to portrait rebuilds the watch screen and can keep
        // the activity in STARTED slightly past 500ms on some Android skins;
        // a longer window avoids falsely dismissing playback mid-expand.
        mainHandler.postDelayed(pendingPipDismissal!!, 1500)
    }

    private fun cancelPendingPipDismissal() {
        pendingPipDismissal?.let { mainHandler.removeCallbacks(it) }
        pendingPipDismissal = null
    }

    override fun onResume() {
        super.onResume()
        pipToBackgroundAudio = false
        // Expanding PiP resumes the activity before the dismissal debounce
        // fires; cancel it so tapping the window doesn't end playback.
        cancelPendingPipDismissal()
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (grayJayHandler?.onActivityResult(requestCode, resultCode) == true) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun installDownloadedApk(path: String): Boolean {
        return try {
            val file = File(path)
            if (!file.exists()) return false
            val uri = FileProvider.getUriForFile(this, "$packageName.update_provider", file)
            val viewIntent = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            val installer = findSystemInstaller(packageManager, viewIntent)
            if (installer != null) {
                viewIntent.setPackage(installer)
            }
            startActivity(viewIntent)
            true
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Resolves the system package installer (matching MeeTube's AppUpdates.systemInstaller)
     * so file managers or Termux don't hijack the APK with an "Open with" chooser.
     */
    @Suppress("DEPRECATION")
    private fun findSystemInstaller(pm: PackageManager, view: Intent): String? {
        val install = Intent(Intent.ACTION_INSTALL_PACKAGE)
            .setDataAndType(view.data, view.type)
        val installers = systemPackageHandlers(pm, install)
        if (installers.isNotEmpty()) return installers.first()
        val viewers = systemPackageHandlers(pm, view)
        return if (viewers.size == 1) viewers.first() else null
    }

    private fun systemPackageHandlers(pm: PackageManager, intent: Intent): List<String> {
        val out = mutableListOf<String>()
        for (info in pm.queryIntentActivities(intent, 0)) {
            val act = info.activityInfo ?: continue
            val app = act.applicationInfo ?: continue
            if ((app.flags and ApplicationInfo.FLAG_SYSTEM) != 0 && act.packageName !in out) {
                out.add(act.packageName)
            }
        }
        return out
    }

    override fun onDestroy() {
        // Clear PiP channel to prevent callbacks after destruction
        cancelPendingPipDismissal()
        pipReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: IllegalArgumentException) {
            }
            pipReceiver = null
        }
        pipChannel?.setMethodCallHandler(null)
        pipChannel = null
        newPipeHandler?.dispose()
        grayJayHandler?.dispose()
        kevTuneHandler?.dispose()
        smartTubeHandler?.dispose()
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.onDestroy()
    }
}
