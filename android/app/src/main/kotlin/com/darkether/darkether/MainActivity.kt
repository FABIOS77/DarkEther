package com.darkether.darkether

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.darkether.darkether.extractor.DarkEtherExtractorEngine
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * DarkEther main Android Activity.
 *
 * Extends [AudioServiceActivity] for full compatibility with `audio_service`
 * background playback & HyperIsland media session (AGENT-3), requests
 * `POST_NOTIFICATIONS` on Android 13+ (API 33+) on first launch, and hosts the
 * native `yt-dlp` + FFmpeg extraction platform channels (AGENT-2).
 */
class MainActivity : AudioServiceActivity() {

    companion object {
        private const val REQUEST_CODE_POST_NOTIFICATIONS = 4101
    }

    private var extractorEngine: DarkEtherExtractorEngine? = null
    private var methodChannel: MethodChannel? = null
    private var progressChannel: EventChannel? = null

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
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        methodChannel?.setMethodCallHandler(null)
        progressChannel?.setStreamHandler(null)
        extractorEngine?.dispose()
        methodChannel = null
        progressChannel = null
        extractorEngine = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        methodChannel?.setMethodCallHandler(null)
        progressChannel?.setStreamHandler(null)
        extractorEngine?.dispose()
        methodChannel = null
        progressChannel = null
        extractorEngine = null
        super.onDestroy()
    }
}
