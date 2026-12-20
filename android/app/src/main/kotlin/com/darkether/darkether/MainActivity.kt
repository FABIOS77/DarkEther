package com.darkether.darkether

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.darkether.darkether.extractor.DarkEtherExtractorEngine
import com.darkether.darkether.hyperisland.DarkEtherHyperIslandBridge
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream

/**
 * DarkEther main Android Activity.
 *
 * Extends [AudioServiceActivity] for full compatibility with `audio_service`
 * background playback & MediaStyle media session, requests `POST_NOTIFICATIONS`
 * on Android 13+ (API 33+) on first launch, hosts the native `yt-dlp` + FFmpeg
 * extraction / PCM envelope channels, the Xiaomi HyperIsland Focus API bridge,
 * and incoming `.darkether` file handling (`ACTION_VIEW` & `ACTION_SEND`).
 */
class MainActivity : AudioServiceActivity() {

    companion object {
        private const val REQUEST_CODE_POST_NOTIFICATIONS = 4101
        private const val INCOMING_FILES_METHOD_CHANNEL = "com.darkether.app/incoming_files"
        private const val INCOMING_FILES_EVENT_CHANNEL = "com.darkether.app/incoming_files/events"
        private const val INCOMING_CACHE_DIR = "incoming_darkether"
        private val ZIP_MAGIC = byteArrayOf(0x50, 0x4B, 0x03, 0x04) // PK\x03\x04
    }

    private var extractorEngine: DarkEtherExtractorEngine? = null
    private var methodChannel: MethodChannel? = null
    private var progressChannel: EventChannel? = null
    private var hyperIslandBridge: DarkEtherHyperIslandBridge? = null
    private var hyperIslandChannel: MethodChannel? = null

    private var incomingFilesMethodChannel: MethodChannel? = null
    private var incomingFilesEventChannel: EventChannel? = null
    private var incomingFilesEventSink: EventChannel.EventSink? = null
    private var incomingScope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    private var pendingIncomingFilePath: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestNotificationPermissionIfNeeded()
        handleIncomingIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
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

        incomingFilesMethodChannel = MethodChannel(
            messenger,
            INCOMING_FILES_METHOD_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitialIncomingFile" -> {
                        val path = pendingIncomingFilePath
                        pendingIncomingFilePath = null
                        result.success(path)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        incomingFilesEventChannel = EventChannel(
            messenger,
            INCOMING_FILES_EVENT_CHANNEL,
        ).also { channel ->
            channel.setStreamHandler(
                object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        incomingFilesEventSink = events
                    }

                    override fun onCancel(arguments: Any?) {
                        incomingFilesEventSink = null
                    }
                },
            )
        }
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        val uri: Uri = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> extractSendStreamUri(intent)
            else -> null
        } ?: return

        incomingScope.launch {
            val cachedPath = runCatching { stageIncomingArchiveUri(uri) }.getOrNull()
                ?: return@launch

            withContext(Dispatchers.Main) {
                val sink = incomingFilesEventSink
                if (sink != null) {
                    sink.success(cachedPath)
                } else {
                    pendingIncomingFilePath = cachedPath
                }
            }
        }
    }

    private fun extractSendStreamUri(intent: Intent): Uri? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_STREAM)
        }
    }

    private fun stageIncomingArchiveUri(uri: Uri): String? {
        val displayName = resolveDisplayName(uri)
        val hasDarkEtherSuffix =
            displayName?.lowercase()?.endsWith(".darkether") == true ||
                uri.lastPathSegment?.lowercase()?.endsWith(".darkether") == true

        val inputStream = openUriInputStream(uri) ?: return null
        inputStream.use { stream ->
            val header = ByteArray(4)
            var headerRead = 0
            while (headerRead < 4) {
                val count = stream.read(header, headerRead, 4 - headerRead)
                if (count == -1) break
                headerRead += count
            }

            val isZipMagic = headerRead == 4 &&
                header[0] == ZIP_MAGIC[0] &&
                header[1] == ZIP_MAGIC[1] &&
                header[2] == ZIP_MAGIC[2] &&
                header[3] == ZIP_MAGIC[3]

            // Silently ignore accidentally shared non-ZIP / non-.darkether files.
            if (!isZipMagic && !hasDarkEtherSuffix) {
                return null
            }

            val incomingDir = File(cacheDir, INCOMING_CACHE_DIR)
            if (!incomingDir.exists()) {
                incomingDir.mkdirs()
            }

            val targetFile = File(
                incomingDir,
                "incoming_${System.currentTimeMillis()}.darkether",
            )
            FileOutputStream(targetFile).use { output ->
                if (headerRead > 0) {
                    output.write(header, 0, headerRead)
                }
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = stream.read(buffer)
                    if (read == -1) break
                    output.write(buffer, 0, read)
                }
                output.flush()
            }

            return if (targetFile.exists() && targetFile.length() > 0L) {
                targetFile.absolutePath
            } else {
                targetFile.delete()
                null
            }
        }
    }

    private fun openUriInputStream(uri: Uri): InputStream? {
        return runCatching { contentResolver.openInputStream(uri) }.getOrNull()
            ?: if (uri.scheme == "file" && !uri.path.isNullOrEmpty()) {
                runCatching { FileInputStream(File(uri.path!!)) }.getOrNull()
            } else {
                null
            }
    }

    private fun resolveDisplayName(uri: Uri): String? {
        if (uri.scheme == "file") {
            return uri.lastPathSegment
        }
        return runCatching {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) cursor.getString(idx) else null
                } else {
                    null
                }
            }
        }.getOrNull()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        releaseBridges()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        releaseBridges()
        incomingScope.cancel()
        super.onDestroy()
    }

    private fun releaseBridges() {
        methodChannel?.setMethodCallHandler(null)
        progressChannel?.setStreamHandler(null)
        hyperIslandChannel?.setMethodCallHandler(null)
        incomingFilesMethodChannel?.setMethodCallHandler(null)
        incomingFilesEventChannel?.setStreamHandler(null)
        incomingFilesEventSink = null
        extractorEngine?.dispose()
        methodChannel = null
        progressChannel = null
        hyperIslandChannel = null
        incomingFilesMethodChannel = null
        incomingFilesEventChannel = null
        extractorEngine = null
        hyperIslandBridge = null
    }
}
