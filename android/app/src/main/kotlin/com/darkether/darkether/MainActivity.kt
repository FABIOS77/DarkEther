package com.darkether.darkether

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.darkether.darkether.extractor.DarkEtherExtractorEngine
import com.darkether.darkether.hyperisland.DarkEtherHyperIslandBridge
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * DarkEther main Android Activity.
 *
 * Extends [AudioServiceActivity] for full compatibility with `audio_service`
 * background playback & MediaStyle media session, requests `POST_NOTIFICATIONS`
 * on Android 13+ (API 33+) on first launch, and hosts both the native `yt-dlp`
 * + FFmpeg extraction / PCM envelope channels and the Xiaomi HyperIsland Focus API bridge.
 */
class MainActivity : AudioServiceActivity() {

    companion object {
        private const val REQUEST_CODE_POST_NOTIFICATIONS = 4101
    }

    private var extractorEngine: DarkEtherExtractorEngine? = null
    private var methodChannel: MethodChannel? = null
    private var progressChannel: EventChannel? = null
    private var hyperIslandBridge: DarkEtherHyperIslandBridge? = null
    private var hyperIslandChannel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestNotificationPermissionIfNeeded()
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQUEST_CODE_POST_NOTIFICATIONS,
            )
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val engine = DarkEtherExtractorEngine(applicationContext)
        extractorEngine = engine

        val messenger = flutterEngine.dartExecutor.binaryMessenger
        methodChannel = MethodChannel(
            messenger,
            DarkEtherExtractorEngine.METHOD_CHANNEL_NAME,
        ).also { channel ->
            channel.setMethodCallHandler(engine)
        }

        progressChannel = EventChannel(
            messenger,
            DarkEtherExtractorEngine.PROGRESS_CHANNEL_NAME,
        ).also { channel ->
            channel.setStreamHandler(engine)
        }

        val islandBridge = DarkEtherHyperIslandBridge(applicationContext)
        hyperIslandBridge = islandBridge
        hyperIslandChannel = MethodChannel(
            messenger,
            DarkEtherHyperIslandBridge.CHANNEL_NAME,
        ).also { channel ->
            channel.setMethodCallHandler(islandBridge)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        releaseBridges()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        releaseBridges()
        super.onDestroy()
    }

    private fun releaseBridges() {
        methodChannel?.setMethodCallHandler(null)
        progressChannel?.setStreamHandler(null)
        hyperIslandChannel?.setMethodCallHandler(null)
        extractorEngine?.dispose()
        methodChannel = null
        progressChannel = null
        hyperIslandChannel = null
        extractorEngine = null
        hyperIslandBridge = null
    }
}
