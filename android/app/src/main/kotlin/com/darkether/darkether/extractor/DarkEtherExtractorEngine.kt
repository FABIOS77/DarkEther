package com.darkether.darkether.extractor

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import com.yausername.ffmpeg.FFmpeg
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.ArrayDeque
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.PI
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Native Android audio extractor & envelope analysis bridge for DarkEther.
 *
 * Bridges Flutter's [MethodChannel] (`com.darkether.app/extractor/methods`) and
 * [EventChannel] (`com.darkether.app/extractor/progress`) to:
 * - `youtubedl-android` (`yt-dlp`) + bundled FFmpeg for YouTube (with anti-403 /
 *   anti-SABR multi-client fallback & granular line progress) and TikTok URLs.
 * - Fast native Android [MediaExtractor] + [MediaMuxer] for local MP4/MOV AAC -> M4A.
 * - Embedded FFmpeg fallback (with explicit `LD_LIBRARY_PATH`) for transcoding
 *   non-AAC local videos or MP3/Opus/WAV/FLAC target formats.
 * - Zero-permission [MediaExtractor] audio packet energy envelope analysis for
 *   reactive artwork borders (`analyzeAudioEnvelope`).
 */
class DarkEtherExtractorEngine(
    context: Context,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val METHOD_CHANNEL_NAME = "com.darkether.app/extractor/methods"
        const val PROGRESS_CHANNEL_NAME = "com.darkether.app/extractor/progress"

        private const val TAG = "DarkEtherExtractor"

        private const val STATUS_UPDATED = "UPDATED"
        private const val STATUS_ALREADY_UP_TO_DATE = "ALREADY_UP_TO_DATE"
        private const val STATUS_ERROR = "ERROR"

        private const val SOCKET_TIMEOUT_SECONDS = "20"
        private const val NETWORK_RETRIES = "3"
        private const val MIN_MUXER_BUFFER_BYTES = 256 * 1024
        private const val DOWNLOAD_EMIT_THROTTLE_MS = 120L

        private const val ENVELOPE_MIN_BUCKETS = 96
        private const val ENVELOPE_MAX_BUCKETS = 140
        private const val ENVELOPE_SAMPLES_PER_SECOND = 0.75
        private const val ENVELOPE_TIMEOUT_MS = 2200L
        private const val ENVELOPE_SOFT_BUDGET_MS = 400L
        private const val ENVELOPE_LOWPASS_CUTOFF_HZ = 200.0
        private const val ENVELOPE_WINDOW_SECONDS = 0.032
        private const val ENVELOPE_BASS_WEIGHT = 0.72
        private const val ENVELOPE_FULL_WEIGHT = 0.28
        private const val ENVELOPE_CONTRAST_EXPONENT = 0.85
        private const val THUMBNAIL_HTTP_TIMEOUT_MS = 8000
        private const val THUMBNAIL_MAX_BYTES = 5 * 1024 * 1024

        private val ALLOWED_FORMATS = setOf("m4a", "mp3", "opus", "wav", "flac")
        private val AUDIO_EXTENSIONS = setOf("m4a", "mp3", "opus", "wav", "flac", "ogg", "aac", "webm")
        private val ARTWORK_EXTENSIONS = setOf("jpg", "jpeg", "png", "webp")

        private val YOUTUBE_HOSTS = setOf(
            "youtube.com",
            "www.youtube.com",
            "m.youtube.com",
            "music.youtube.com",
            "youtu.be",
        )

        private val TIKTOK_HOSTS = setOf(
            "tiktok.com",
            "www.tiktok.com",
            "m.tiktok.com",
            "vm.tiktok.com",
            "vt.tiktok.com",
        )

        private val DOWNLOAD_PERCENT_REGEX = Regex("""(\d+(?:\.\d+)?)%""")
        private val FFMPEG_TIME_REGEX = Regex("""time=(\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?""")
    }

    private val appContext: Context = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val initMutex = Mutex()
    @Volatile
    private var isYoutubeDlInitialized: Boolean = false
    @Volatile
    private var isFfmpegInitialized: Boolean = false
    @Volatile
    private var hasAutoUpdatedYtDlpInSession: Boolean = false

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    private val activeJobs = ConcurrentHashMap<String, Job>()
    private val activeLocalProcesses = ConcurrentHashMap<String, Process>()
    private val cancelledTasks = ConcurrentHashMap.newKeySet<String>()

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "initEngine" -> handleInitEngine(result)
            "updateYtDlp" -> handleUpdateYtDlp(result)
            "getYtDlpVersion" -> handleGetYtDlpVersion(result)
            "extractFromUrl" -> handleExtractFromUrl(call, result)
            "extractFromLocalVideo" -> handleExtractFromLocalVideo(call, result)
            "cancelTask" -> handleCancelTask(call, result)
            "analyzeAudioEnvelope" -> handleAnalyzeAudioEnvelope(call, result)
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        for (taskId in activeLocalProcesses.keys.toList()) {
            activeLocalProcesses.remove(taskId)?.destroyForcibly()
        }
        for (taskId in activeJobs.keys.toList()) {
            try {
                YoutubeDL.getInstance().destroyProcessById(taskId)
            } catch (_: Throwable) {
                // Ignore shutdown errors if engine was never initialized.
            }
            activeJobs.remove(taskId)?.cancel()
        }
        cancelledTasks.clear()
        eventSink = null
        scope.cancel()
    }

    private fun handleInitEngine(result: MethodChannel.Result) {
        scope.launch {
            try {
                val initialized = initEngineInternal()
                replySuccess(result, initialized)
            } catch (e: Throwable) {
                val details = formatThrowable(e)
                Log.e(TAG, "Failed to initialize extractor engine: $details", e)
                replyError(
                    result,
                    "INIT_FAILED",
                    "Failed to initialize extractor engine: $details",
                )
            }
        }
    }

    private fun handleUpdateYtDlp(result: MethodChannel.Result) {
        scope.launch {
            val status = updateYtDlpInternal()
            replySuccess(result, status)
        }
    }

    private fun handleGetYtDlpVersion(result: MethodChannel.Result) {
        scope.launch {
            val version = try {
                if (!isYoutubeDlInitialized) {
                    initYoutubeDlOnlyInternal()
                }
                YoutubeDL.getInstance().version(appContext)?.trim()?.takeIf { it.isNotEmpty() }
            } catch (e: Throwable) {
                Log.w(TAG, "Unable to read yt-dlp version: ${formatThrowable(e)}")
                null
            }
            replySuccess(result, version)
        }
    }

    private fun handleAnalyzeAudioEnvelope(call: MethodCall, result: MethodChannel.Result) {
        val filePath = call.argument<String>("filePath")?.trim().orEmpty()
        val requestedBuckets = call.argument<Number>("buckets")?.toInt()
        if (filePath.isEmpty()) {
            result.success(emptyList<Double>())
            return
        }

        scope.launch {
            val envelope = analyzeAudioEnvelopeInternal(filePath, requestedBuckets)
            replySuccess(result, envelope)
        }
    }

    private fun handleExtractFromUrl(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url")?.trim().orEmpty()
        val outputDir = call.argument<String>("outputDir")?.trim().orEmpty()
        val format = sanitizeFormat(call.argument<String>("format"))
        val taskId = call.argument<String>("taskId")?.trim().takeUnless { it.isNullOrEmpty() }
            ?: UUID.randomUUID().toString()

        if (url.isEmpty() || outputDir.isEmpty()) {
            result.error("INVALID_ARGUMENTS", "Both url and outputDir are required.", null)
            return
        }

        val platform = detectSourcePlatform(url)
        if (platform == null) {
            emitProgress(
                taskId = taskId,
                progress = 0.0,
                stage = "error",
                message = "Unsupported or invalid URL. Expected YouTube or TikTok URL.",
            )
            result.error(
                "INVALID_URL",
                "Only valid YouTube and TikTok http(s) URLs are supported.",
                null,
            )
            return
        }

        val job = scope.launch {
            try {
                val dto = extractFromUrlInternal(
                    taskId = taskId,
                    url = url,
                    outputDir = outputDir,
                    format = format,
                    platform = platform,
                )
                replySuccess(result, dto)
            } catch (e: CancellationException) {
                emitProgress(taskId, 0.0, "error", message = "Extraction cancelled")
                replyError(result, "CANCELLED", "Extraction cancelled", taskId)
            } catch (e: TaskCancelledException) {
                emitProgress(taskId, 0.0, "error", message = "Extraction cancelled")
                replyError(result, "CANCELLED", "Extraction cancelled", taskId)
            } catch (e: Throwable) {
                if (cancelledTasks.contains(taskId) || isCancellationMessage(e.message)) {
                    emitProgress(taskId, 0.0, "error", message = "Extraction cancelled")
                    replyError(result, "CANCELLED", "Extraction cancelled", taskId)
                } else {
                    val details = formatThrowable(e)
                    Log.e(TAG, "URL extraction failed for task $taskId: $details", e)
                    emitProgress(taskId, 0.0, "error", message = details)
                    replyError(result, "EXTRACTION_FAILED", details, taskId)
                }
            } finally {
                activeJobs.remove(taskId)
                cancelledTasks.remove(taskId)
            }
        }
        activeJobs[taskId] = job
    }

    private fun handleExtractFromLocalVideo(call: MethodCall, result: MethodChannel.Result) {
        val inputPath = call.argument<String>("inputPath")?.trim().orEmpty()
        val outputDir = call.argument<String>("outputDir")?.trim().orEmpty()
        val format = sanitizeFormat(call.argument<String>("format"))
        val taskId = call.argument<String>("taskId")?.trim().takeUnless { it.isNullOrEmpty() }
            ?: UUID.randomUUID().toString()

        if (inputPath.isEmpty() || outputDir.isEmpty()) {
            result.error("INVALID_ARGUMENTS", "Both inputPath and outputDir are required.", null)
            return
        }

        val job = scope.launch {
            try {
                val dto = extractFromLocalVideoInternal(
                    taskId = taskId,
                    inputPath = inputPath,
                    outputDir = outputDir,
                    format = format,
                )
                replySuccess(result, dto)
            } catch (e: CancellationException) {
                emitProgress(taskId, 0.0, "error", message = "Extraction cancelled")
                replyError(result, "CANCELLED", "Extraction cancelled", taskId)
            } catch (e: TaskCancelledException) {
                emitProgress(taskId, 0.0, "error", message = "Extraction cancelled")
                replyError(result, "CANCELLED", "Extraction cancelled", taskId)
            } catch (e: FileNotFoundExtractorException) {
                val details = formatThrowable(e)
                emitProgress(taskId, 0.0, "error", message = details)
                replyError(result, "FILE_NOT_FOUND", details, taskId)
            } catch (e: Throwable) {
                if (cancelledTasks.contains(taskId)) {
                    emitProgress(taskId, 0.0, "error", message = "Extraction cancelled")
                    replyError(result, "CANCELLED", "Extraction cancelled", taskId)
                } else {
                    val details = formatThrowable(e)
                    Log.e(TAG, "Local video extraction failed for task $taskId: $details", e)
                    emitProgress(taskId, 0.0, "error", message = details)
                    replyError(result, "EXTRACTION_FAILED", details, taskId)
                }
            } finally {
                activeLocalProcesses.remove(taskId)
                activeJobs.remove(taskId)
                cancelledTasks.remove(taskId)
            }
        }
        activeJobs[taskId] = job
    }

    private fun handleCancelTask(call: MethodCall, result: MethodChannel.Result) {
        val taskId = call.argument<String>("taskId")?.trim().orEmpty()
        if (taskId.isEmpty()) {
            result.success(false)
            return
        }

        scope.launch {
            val cancelled = cancelTaskInternal(taskId)
            replySuccess(result, cancelled)
        }
    }

    private suspend fun initEngineInternal(): Boolean = withContext(Dispatchers.IO) {
        if (isYoutubeDlInitialized && isFfmpegInitialized) return@withContext true
        initMutex.withLock {
            if (!isYoutubeDlInitialized) {
                try {
                    YoutubeDL.getInstance().init(appContext)
                    isYoutubeDlInitialized = true
                } catch (e: Throwable) {
                    isYoutubeDlInitialized = false
                    throw IllegalStateException(
                        "YoutubeDL init failed (${formatThrowable(e)})",
                        e,
                    )
                }
            }
            if (!isFfmpegInitialized) {
                try {
                    FFmpeg.getInstance().init(appContext)
                    isFfmpegInitialized = true
                } catch (e: Throwable) {
                    isFfmpegInitialized = false
                    throw IllegalStateException(
                        "FFmpeg init failed (${formatThrowable(e)})",
                        e,
                    )
                }
            }
            true
        }
    }

    private suspend fun initYoutubeDlOnlyInternal(): Boolean = withContext(Dispatchers.IO) {
        if (isYoutubeDlInitialized) return@withContext true
        initMutex.withLock {
            if (isYoutubeDlInitialized) return@withLock true
            try {
                YoutubeDL.getInstance().init(appContext)
                isYoutubeDlInitialized = true
                true
            } catch (e: Throwable) {
                isYoutubeDlInitialized = false
                throw IllegalStateException(
                    "YoutubeDL init failed (${formatThrowable(e)})",
                    e,
                )
            }
        }
    }

    private suspend fun initFfmpegInternal(): Boolean = withContext(Dispatchers.IO) {
        if (isFfmpegInitialized) return@withContext true
        initMutex.withLock {
            if (isFfmpegInitialized) return@withLock true
            try {
                FFmpeg.getInstance().init(appContext)
                isFfmpegInitialized = true
                true
            } catch (e: Throwable) {
                isFfmpegInitialized = false
                throw IllegalStateException(
                    "FFmpeg init failed (${formatThrowable(e)})",
                    e,
                )
            }
        }
    }

    /**
     * Updates the embedded `yt-dlp` binary prioritizing [YoutubeDL.UpdateChannel.NIGHTLY]
     * (critical for keeping up with YouTube 403/SABR changes), falling back to STABLE.
     */
    private suspend fun updateYtDlpInternal(): String = withContext(Dispatchers.IO) {
        try {
            initEngineInternal()
        } catch (e: Throwable) {
            Log.e(TAG, "yt-dlp update aborted because engine init failed: ${formatThrowable(e)}", e)
            return@withContext STATUS_ERROR
        }

        try {
            val nightlyStatus = YoutubeDL.getInstance().updateYoutubeDL(
                appContext,
                YoutubeDL.UpdateChannel.NIGHTLY,
            )
            when (nightlyStatus) {
                YoutubeDL.UpdateStatus.DONE -> return@withContext STATUS_UPDATED
                YoutubeDL.UpdateStatus.ALREADY_UP_TO_DATE -> return@withContext STATUS_ALREADY_UP_TO_DATE
                else -> Log.w(TAG, "yt-dlp NIGHTLY channel returned unexpected status: $nightlyStatus")
            }
        } catch (nightlyError: Throwable) {
            Log.e(TAG, "yt-dlp NIGHTLY update failed: ${formatThrowable(nightlyError)}", nightlyError)
        }

        try {
            val stableStatus = YoutubeDL.getInstance().updateYoutubeDL(
                appContext,
                YoutubeDL.UpdateChannel.STABLE,
            )
            when (stableStatus) {
                YoutubeDL.UpdateStatus.DONE -> STATUS_UPDATED
                YoutubeDL.UpdateStatus.ALREADY_UP_TO_DATE -> STATUS_ALREADY_UP_TO_DATE
                else -> {
                    Log.w(TAG, "yt-dlp STABLE channel returned unexpected status: $stableStatus")
                    STATUS_ERROR
                }
            }
        } catch (stableError: Throwable) {
            Log.e(TAG, "yt-dlp STABLE update failed: ${formatThrowable(stableError)}", stableError)
            STATUS_ERROR
        }
    }

    private suspend fun extractFromUrlInternal(
        taskId: String,
        url: String,
        outputDir: String,
        format: String,
        platform: String,
    ): Map<String, Any?> = withContext(Dispatchers.IO) {
        emitProgress(
            taskId = taskId,
            progress = 0.05,
            stage = "fetching",
            message = "Preparando motor extractor...",
        )

        initEngineInternal()
        checkNotCancelled(taskId)

        val outDir = File(outputDir).apply { mkdirs() }
        val safePrefix = "de_${sanitizeFilePrefix(taskId)}"
        val outputTemplate = File(outDir, "$safePrefix.%(ext)s").absolutePath

        if (platform == "youtube") {
            return@withContext extractFromYouTubeWithAnti403(
                taskId = taskId,
                url = url,
                outDir = outDir,
                safePrefix = safePrefix,
                outputTemplate = outputTemplate,
                format = format,
            )
        }

        // Preserve existing TikTok flow cleanly with real-time granular progress.
        extractFromTikTokInternal(
            taskId = taskId,
            url = url,
            outDir = outDir,
            safePrefix = safePrefix,
            outputTemplate = outputTemplate,
            format = format,
        )
    }

    private suspend fun extractFromYouTubeWithAnti403(
        taskId: String,
        url: String,
        outDir: File,
        safePrefix: String,
        outputTemplate: String,
        format: String,
    ): Map<String, Any?> {
        emitProgress(
            taskId = taskId,
            progress = 0.08,
            stage = "fetching",
            message = "Obteniendo metadatos de YouTube...",
        )

        // Attempt 1: android_vr + tv + default clients with bestaudio/best.
        val attempt1Request = buildYouTubeRequest(
            url = url,
            format = format,
            outputTemplate = outputTemplate,
            playerClients = "android_vr,tv,default",
            formatSelector = "bestaudio/best",
            includeThumbnail = true,
            rmCacheDir = false,
        )

        var lastError: Throwable? = null
        var audioFile = runAttemptAndFindAudio(
            taskId = taskId,
            request = attempt1Request,
            outDir = outDir,
            safePrefix = safePrefix,
            format = format,
            platform = "youtube",
            onError = { lastError = it },
        )

        val err1Text = lastError?.let { formatThrowable(it) }.orEmpty()
        val needsYouTubeFallback = audioFile == null && lastError != null

        // Attempt 2: --rm-cache-dir + ios/android_sdkless/tv_embedded + bestaudio[ext=m4a]/bestaudio/best
        if (needsYouTubeFallback && !cancelledTasks.contains(taskId)) {
            cleanupPrefixedFiles(outDir, safePrefix)
            val reasonLabel = if (isYouTube403OrSabrError(err1Text)) {
                "YouTube 403/SABR detectado · cambiando cliente..."
            } else {
                "Reintentando YouTube con cliente alternativo..."
            }
            emitProgress(
                taskId = taskId,
                progress = 0.12,
                stage = "fetching",
                message = reasonLabel,
            )

            val attempt2Request = buildYouTubeRequest(
                url = url,
                format = format,
                outputTemplate = outputTemplate,
                playerClients = "ios,android_sdkless,tv_embedded",
                formatSelector = "bestaudio[ext=m4a]/bestaudio/best",
                includeThumbnail = !isThumbnailRelatedError(err1Text),
                rmCacheDir = true,
            )

            audioFile = runAttemptAndFindAudio(
                taskId = taskId,
                request = attempt2Request,
                outDir = outDir,
                safePrefix = safePrefix,
                format = format,
                platform = "youtube",
                onError = { lastError = it },
            )
        }

        val err2Text = lastError?.let { formatThrowable(it) }.orEmpty()
        val isOutdatedBinary = err1Text.contains("older than 90 days", ignoreCase = true) ||
            err2Text.contains("older than 90 days", ignoreCase = true)

        // Emergency auto-update (at most once per session) if outdated or attempt 2 failed.
        if (audioFile == null &&
            !cancelledTasks.contains(taskId) &&
            !hasAutoUpdatedYtDlpInSession &&
            (isOutdatedBinary || lastError != null)
        ) {
            hasAutoUpdatedYtDlpInSession = true
            cleanupPrefixedFiles(outDir, safePrefix)
            emitProgress(
                taskId = taskId,
                progress = 0.10,
                stage = "fetching",
                message = "Actualizando motor yt-dlp para YouTube...",
            )

            val updateStatus = updateYtDlpInternal()
            Log.i(TAG, "Emergency YouTube yt-dlp auto-update status: $updateStatus")
            checkNotCancelled(taskId)

            emitProgress(
                taskId = taskId,
                progress = 0.14,
                stage = "fetching",
                message = "Reintentando extracción tras actualizar yt-dlp...",
            )

            val attempt3Request = buildYouTubeRequest(
                url = url,
                format = format,
                outputTemplate = outputTemplate,
                playerClients = "android_vr,ios,tv,default",
                formatSelector = "bestaudio[ext=m4a]/bestaudio/best",
                includeThumbnail = false,
                rmCacheDir = true,
            )

            audioFile = runAttemptAndFindAudio(
                taskId = taskId,
                request = attempt3Request,
                outDir = outDir,
                safePrefix = safePrefix,
                format = format,
                platform = "youtube",
                onError = { lastError = it },
            )
        }

        if (cancelledTasks.contains(taskId)) {
            cleanupPrefixedFiles(outDir, safePrefix)
            throw TaskCancelledException()
        }

        val finalAudioFile = audioFile
            ?: throw IllegalStateException(
                "No se pudo extraer audio de YouTube: " +
                    (lastError?.let { formatThrowable(it) } ?: "sin archivo generado"),
                lastError,
            )

        return finalizeExtractedUrlTrack(
            taskId = taskId,
            url = url,
            platform = "youtube",
            outDir = outDir,
            safePrefix = safePrefix,
            audioFile = finalAudioFile,
        )
    }

    private suspend fun extractFromTikTokInternal(
        taskId: String,
        url: String,
        outDir: File,
        safePrefix: String,
        outputTemplate: String,
        format: String,
    ): Map<String, Any?> {
        emitProgress(
            taskId = taskId,
            progress = 0.08,
            stage = "fetching",
            message = "Obteniendo metadatos de TikTok...",
        )

        val primaryRequest = buildTikTokRequest(
            url = url,
            format = format,
            outputTemplate = outputTemplate,
            includeThumbnail = true,
        )

        var lastError: Throwable? = null
        var audioFile = runAttemptAndFindAudio(
            taskId = taskId,
            request = primaryRequest,
            outDir = outDir,
            safePrefix = safePrefix,
            format = format,
            platform = "tiktok",
            onError = { lastError = it },
        )

        if (audioFile == null && lastError != null && !cancelledTasks.contains(taskId)) {
            cleanupPrefixedFiles(outDir, safePrefix)
            emitProgress(
                taskId = taskId,
                progress = 0.10,
                stage = "fetching",
                message = "Reintentando extracción de audio (sin miniatura)...",
            )
            val fallbackRequest = buildTikTokRequest(
                url = url,
                format = format,
                outputTemplate = outputTemplate,
                includeThumbnail = false,
            )
            audioFile = runAttemptAndFindAudio(
                taskId = taskId,
                request = fallbackRequest,
                outDir = outDir,
                safePrefix = safePrefix,
                format = format,
                platform = "tiktok",
                onError = { lastError = it },
            )
        }

        if (cancelledTasks.contains(taskId)) {
            cleanupPrefixedFiles(outDir, safePrefix)
            throw TaskCancelledException()
        }

        val finalAudioFile = audioFile
            ?: throw IllegalStateException(
                "No se pudo extraer audio de TikTok: " +
                    (lastError?.let { formatThrowable(it) } ?: "sin archivo generado"),
                lastError,
            )

        return finalizeExtractedUrlTrack(
            taskId = taskId,
            url = url,
            platform = "tiktok",
            outDir = outDir,
            safePrefix = safePrefix,
            audioFile = finalAudioFile,
        )
    }

    private fun runAttemptAndFindAudio(
        taskId: String,
        request: YoutubeDLRequest,
        outDir: File,
        safePrefix: String,
        format: String,
        platform: String,
        onError: (Throwable) -> Unit,
    ): File? {
        try {
            executeYtDlpRequest(taskId, request, platform)
        } catch (e: Throwable) {
            if (cancelledTasks.contains(taskId) || isCancellationMessage(e.message)) {
                cleanupPrefixedFiles(outDir, safePrefix)
                throw TaskCancelledException()
            }
            Log.w(TAG, "yt-dlp attempt failed ($platform): ${formatThrowable(e)}")
            onError(e)
        }

        if (cancelledTasks.contains(taskId)) {
            cleanupPrefixedFiles(outDir, safePrefix)
            throw TaskCancelledException()
        }

        return findExtractedAudioFile(outDir, safePrefix, format)
    }

    private fun finalizeExtractedUrlTrack(
        taskId: String,
        url: String,
        platform: String,
        outDir: File,
        safePrefix: String,
        audioFile: File,
    ): Map<String, Any?> {
        val infoJsonFile = File(outDir, "$safePrefix.info.json")
        val metadata = parseInfoJson(infoJsonFile)
        if (infoJsonFile.exists()) {
            infoJsonFile.delete()
        }

        val rawArtworkFile = findExtractedArtworkFile(outDir, safePrefix)
        val targetJpg = File(outDir, "$safePrefix.jpg")
        val artworkFile = if (rawArtworkFile != null) {
            emitProgress(
                taskId = taskId,
                progress = 0.96,
                stage = "converting",
                message = "Procesando carátula...",
            )
            normalizeArtworkToJpg(rawArtworkFile, targetJpg)
        } else {
            // Fallback: download thumbnail directly from info.json / VideoInfo URL (8s timeout).
            val candidateUrls = resolveFallbackThumbnailUrls(url, metadata.thumbnailUrls)
            if (candidateUrls.isNotEmpty()) {
                emitProgress(
                    taskId = taskId,
                    progress = 0.95,
                    stage = "converting",
                    message = "Descargando carátula...",
                )
                downloadThumbnailFallback(candidateUrls, targetJpg)
            } else {
                null
            }
        }
        val probeMetadata = readMediaMetadata(audioFile)

        val resolvedTitle = metadata.title
            .ifBlank { probeMetadata.title }
            .ifBlank { cleanFilenameTitle(audioFile.nameWithoutExtension) }
        val resolvedArtist = metadata.artist.ifBlank { probeMetadata.artist }
        val resolvedDurationMs = if (metadata.durationMs > 0L) {
            metadata.durationMs
        } else {
            probeMetadata.durationMs
        }

        emitProgress(
            taskId = taskId,
            progress = 1.0,
            stage = "done",
            etaSeconds = 0,
            message = "Extracción completada",
        )

        return mapOf(
            "filePath" to audioFile.absolutePath,
            "title" to resolvedTitle,
            "artist" to resolvedArtist,
            "durationMs" to resolvedDurationMs,
            "artworkPath" to artworkFile?.absolutePath,
            "sourcePlatform" to platform,
            "sourceUrl" to url,
        )
    }

    private fun buildYouTubeRequest(
        url: String,
        format: String,
        outputTemplate: String,
        playerClients: String,
        formatSelector: String,
        includeThumbnail: Boolean,
        rmCacheDir: Boolean,
    ): YoutubeDLRequest {
        return YoutubeDLRequest(url).apply {
            addOption("--newline")
            addOption("--progress")
            addOption("--no-update")
            addOption("--force-ipv4")
            if (rmCacheDir) {
                addOption("--rm-cache-dir")
            }
            addOption("--extractor-args", "youtube:player_client=$playerClients")
            addOption("-x")
            addOption("--audio-format", format)
            addOption("--audio-quality", "0")
            addOption("-f", formatSelector)
            addOption("--socket-timeout", SOCKET_TIMEOUT_SECONDS)
            addOption("--retries", NETWORK_RETRIES)
            addOption("--fragment-retries", NETWORK_RETRIES)
            addOption("--no-playlist")
            addOption("--no-mtime")
            addOption("--write-info-json")
            if (includeThumbnail) {
                addOption("--write-thumbnail")
            }
            addOption("-o", outputTemplate)
        }
    }

    private fun buildTikTokRequest(
        url: String,
        format: String,
        outputTemplate: String,
        includeThumbnail: Boolean,
    ): YoutubeDLRequest {
        return YoutubeDLRequest(url).apply {
            addOption("--newline")
            addOption("--progress")
            addOption("-x")
            addOption("--audio-format", format)
            addOption("--audio-quality", "0")
            // Prefer the full muxed video stream so TikTok videos longer than 60s
            // don't fall back to the truncated 60s background sound track, while
            // keeping `bestaudio` fallback for photo-mode posts.
            addOption("-f", "best[vcodec!=none][acodec!=none]/best/bestaudio")
            addOption("--socket-timeout", SOCKET_TIMEOUT_SECONDS)
            addOption("--retries", NETWORK_RETRIES)
            addOption("--fragment-retries", NETWORK_RETRIES)
            addOption("--no-playlist")
            addOption("--no-mtime")
            addOption("--write-info-json")
            if (includeThumbnail) {
                addOption("--write-thumbnail")
            }
            addOption("-o", outputTemplate)
        }
    }

    private fun executeYtDlpRequest(
        taskId: String,
        request: YoutubeDLRequest,
        platform: String,
    ) {
        var lastEmitMs = 0L
        var lastStage = "fetching"
        var maxProgress = 0.08
        var fetchSteps = 0

        val platformName = if (platform == "youtube") "YouTube" else "TikTok"

        YoutubeDL.getInstance().execute(request, taskId) { progress, etaInSeconds, line ->
            if (cancelledTasks.contains(taskId)) return@execute

            val now = System.currentTimeMillis()
            val trimmed = line.trim()
            val lower = trimmed.lowercase(Locale.ROOT)

            val parsedUpdate: Triple<String, Double, String>? = when {
                lower.contains("[thumbnailsconvertor]") ||
                    lower.contains("writing video thumbnail") ||
                    lower.contains("downloading video thumbnail") -> {
                    Triple("converting", 0.95, "Procesando carátula...")
                }
                lower.contains("[extractaudio]") ||
                    lower.contains("[fixupm4a]") ||
                    lower.contains("[ffmpegextractaudio]") ||
                    lower.contains("[ffmpeg") ||
                    lower.contains("post-process") -> {
                    val convProgress = if (lower.contains("[fixupm4a]")) 0.94 else 0.88
                    Triple("converting", convProgress, "Convirtiendo audio...")
                }
                progress >= 0f || lower.contains("[download]") -> {
                    val pct = extractDownloadPercent(progress, trimmed)
                    if (pct != null) {
                        val mapped = (0.20 + (pct / 100.0) * 0.62).coerceIn(0.20, 0.82)
                        val roundedPct = pct.toInt().coerceIn(0, 100)
                        Triple("downloading", mapped, "Descargando audio ($roundedPct%)...")
                    } else if (lower.contains("destination:")) {
                        Triple("downloading", 0.21, "Descargando audio...")
                    } else {
                        null
                    }
                }
                lower.contains("[youtube]") ||
                    lower.contains("[tiktok]") ||
                    lower.contains("extracting url") ||
                    lower.contains("downloading webpage") ||
                    lower.contains("downloading tv") ||
                    lower.contains("downloading android") ||
                    lower.contains("downloading ios") ||
                    lower.contains("downloading initial") -> {
                    fetchSteps += 1
                    val stepped = (0.08 + (fetchSteps * 0.025)).coerceAtMost(0.20)
                    Triple("fetching", stepped, "Obteniendo metadatos de $platformName...")
                }
                else -> null
            }

            if (parsedUpdate == null) return@execute

            val (stage, rawProgress, message) = parsedUpdate
            val effectiveProgress = rawProgress.coerceAtLeast(maxProgress).coerceIn(0.05, 0.99)
            val stageChanged = stage != lastStage
            val progressMoved = (effectiveProgress - maxProgress) >= 0.01

            if (stageChanged || (progressMoved && now - lastEmitMs >= DOWNLOAD_EMIT_THROTTLE_MS)) {
                lastStage = stage
                maxProgress = effectiveProgress
                lastEmitMs = now
                emitProgress(
                    taskId = taskId,
                    progress = effectiveProgress,
                    stage = stage,
                    etaSeconds = if (etaInSeconds >= 0L && stage == "downloading") {
                        etaInSeconds.toInt()
                    } else {
                        null
                    },
                    message = message,
                )
            }
        }
    }

    private fun extractDownloadPercent(callbackProgress: Float, line: String): Double? {
        if (callbackProgress >= 0f) {
            return callbackProgress.toDouble().coerceIn(0.0, 100.0)
        }
        val match = DOWNLOAD_PERCENT_REGEX.find(line) ?: return null
        return match.groupValues[1].toDoubleOrNull()?.coerceIn(0.0, 100.0)
    }

    private fun isYouTube403OrSabrError(errorText: String): Boolean {
        val lower = errorText.lowercase(Locale.ROOT)
        return lower.contains("403") ||
            lower.contains("sabr") ||
            lower.contains("missing a url") ||
            lower.contains("unable to download video data") ||
            lower.contains("requested format is not available")
    }

    private fun isThumbnailRelatedError(errorText: String): Boolean {
        val lower = errorText.lowercase(Locale.ROOT)
        return lower.contains("thumbnail") || lower.contains("webp")
    }

    private suspend fun extractFromLocalVideoInternal(
        taskId: String,
        inputPath: String,
        outputDir: String,
        format: String,
    ): Map<String, Any?> = withContext(Dispatchers.IO) {
        emitProgress(
            taskId = taskId,
            progress = 0.05,
            stage = "fetching",
            message = "Analizando video local...",
        )
        checkNotCancelled(taskId)

        val inputFile = File(inputPath)
        if (!inputFile.exists() || !inputFile.isFile) {
            throw FileNotFoundExtractorException("Input video file does not exist: $inputPath")
        }

        val outDir = File(outputDir).apply { mkdirs() }
        val safePrefix = "de_${sanitizeFilePrefix(taskId)}"
        val outputAudioFile = File(outDir, "$safePrefix.$format")
        val outputArtworkFile = File(outDir, "$safePrefix.jpg")

        val sourceMetadata = readMediaMetadata(inputFile)
        val audioTrackInfo = detectAudioTrackInfo(inputFile)
        val detectedAudioMime = audioTrackInfo?.mimeType

        var extractedSuccessfully = false

        // Fast infallible native path: MP4/MOV containing AAC audio -> M4A via Android
        // MediaExtractor + MediaMuxer (< 1s, zero external binary dependency).
        if (format == "m4a" &&
            audioTrackInfo != null &&
            detectedAudioMime == "audio/mp4a-latm"
        ) {
            emitProgress(
                taskId = taskId,
                progress = 0.15,
                stage = "converting",
                message = "Extrayendo pista AAC (modo rápido nativo)...",
            )
            try {
                extractAacWithMediaMuxer(
                    taskId = taskId,
                    inputFile = inputFile,
                    outputFile = outputAudioFile,
                    trackInfo = audioTrackInfo,
                    fallbackDurationMs = sourceMetadata.durationMs,
                )
                extractedSuccessfully = outputAudioFile.exists() && outputAudioFile.length() > 0L
            } catch (e: TaskCancelledException) {
                cleanupPrefixedFiles(outDir, safePrefix)
                throw e
            } catch (e: Throwable) {
                Log.w(
                    TAG,
                    "Native MediaMuxer AAC extraction fell back to FFmpeg: ${formatThrowable(e)}",
                )
                if (outputAudioFile.exists()) {
                    outputAudioFile.delete()
                }
            }
        }

        if (cancelledTasks.contains(taskId)) {
            cleanupPrefixedFiles(outDir, safePrefix)
            throw TaskCancelledException()
        }

        // FFmpeg path for non-AAC audio codecs, MP3/Opus/WAV/FLAC formats, or MediaMuxer fallback.
        if (!extractedSuccessfully) {
            initFfmpegInternal()
            val ffmpegRuntime = resolveFfmpegRuntime()
                ?: throw IllegalStateException(
                    "Embedded FFmpeg binary not found or not executable after initialization " +
                        "(nativeLibraryDir=${appContext.applicationInfo.nativeLibraryDir}).",
                )

            val canStreamCopy = (format == "m4a" && detectedAudioMime == "audio/mp4a-latm") ||
                (format == "opus" && detectedAudioMime == "audio/opus")

            emitProgress(
                taskId = taskId,
                progress = 0.15,
                stage = "converting",
                message = if (canStreamCopy) {
                    "Copiando pista de audio con FFmpeg..."
                } else {
                    "Convirtiendo audio a ${format.uppercase(Locale.ROOT)} con FFmpeg..."
                },
            )

            var ffmpegResult = runFfmpegExtraction(
                taskId = taskId,
                ffmpegRuntime = ffmpegRuntime,
                inputFile = inputFile,
                outputFile = outputAudioFile,
                format = format,
                streamCopy = canStreamCopy,
                totalDurationMs = sourceMetadata.durationMs,
            )

            if (ffmpegResult.exitCode != 0 && canStreamCopy && !cancelledTasks.contains(taskId)) {
                if (outputAudioFile.exists()) outputAudioFile.delete()
                ffmpegResult = runFfmpegExtraction(
                    taskId = taskId,
                    ffmpegRuntime = ffmpegRuntime,
                    inputFile = inputFile,
                    outputFile = outputAudioFile,
                    format = format,
                    streamCopy = false,
                    totalDurationMs = sourceMetadata.durationMs,
                )
            }

            if (cancelledTasks.contains(taskId)) {
                cleanupPrefixedFiles(outDir, safePrefix)
                throw TaskCancelledException()
            }

            if (ffmpegResult.exitCode != 0 || !outputAudioFile.exists() || outputAudioFile.length() == 0L) {
                cleanupPrefixedFiles(outDir, safePrefix)
                val tail = ffmpegResult.errorTail.ifBlank { "no stderr captured" }
                throw IllegalStateException(
                    "FFmpeg exited with code ${ffmpegResult.exitCode} while extracting audio: $tail",
                )
            }
        }

        val savedArtwork = extractVideoThumbnail(inputFile, outputArtworkFile)
        val extractedAudioMetadata = readMediaMetadata(outputAudioFile)

        val title = sourceMetadata.title
            .ifBlank { extractedAudioMetadata.title }
            .ifBlank { cleanFilenameTitle(inputFile.nameWithoutExtension) }
        val artist = sourceMetadata.artist.ifBlank { extractedAudioMetadata.artist }
        val durationMs = if (extractedAudioMetadata.durationMs > 0L) {
            extractedAudioMetadata.durationMs
        } else {
            sourceMetadata.durationMs
        }

        emitProgress(
            taskId = taskId,
            progress = 1.0,
            stage = "done",
            etaSeconds = 0,
            message = "Audio extraído correctamente",
        )

        mapOf(
            "filePath" to outputAudioFile.absolutePath,
            "title" to title,
            "artist" to artist,
            "durationMs" to durationMs,
            "artworkPath" to savedArtwork?.absolutePath,
            "sourcePlatform" to "local_video",
            "sourceUrl" to null,
        )
    }

    /**
     * Decodes lightweight distributed PCM blocks (`96..140` windows, 1–2 frames
     * per window, `< 400ms` typical) via Android [MediaExtractor] + [MediaCodec]
     * in `Dispatchers.IO` (zero `RECORD_AUDIO` permission) to build a bass-weighted
     * rhythmic RMS energy curve.
     *
     * Applies a 1-pole low-pass filter (~200 Hz) to emphasize kick/bass pulses,
     * normalizes across P10..P95 with contrast shaping (`pow(v, 0.85)`), and
     * smooths with `[0.2, 0.6, 0.2]`. If `MediaCodec` fails or exceeds the time
     * budget on an exotic format, falls back immediately to a fast `MediaExtractor`
     * frame-size envelope before ever returning `emptyList()`.
     */
    private suspend fun analyzeAudioEnvelopeInternal(
        filePath: String,
        requestedBuckets: Int?,
    ): List<Double> = withContext(Dispatchers.IO) {
        val file = File(filePath)
        if (!file.exists() || !file.isFile || file.length() == 0L) {
            return@withContext emptyList()
        }

        val startMs = SystemClock.elapsedRealtime()
        val hardDeadlineMs = startMs + ENVELOPE_TIMEOUT_MS
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        var codecStarted = false
        var fallbackBuckets = requestedBuckets?.coerceIn(64, ENVELOPE_MAX_BUCKETS) ?: 112

        try {
            extractor.setDataSource(file.absolutePath)
            var audioTrackIndex = -1
            var trackFormat: MediaFormat? = null
            var mime = ""

            for (index in 0 until extractor.trackCount) {
                val candidate = extractor.getTrackFormat(index)
                val candidateMime = candidate.getString(MediaFormat.KEY_MIME)
                if (candidateMime != null && candidateMime.startsWith("audio/")) {
                    audioTrackIndex = index
                    trackFormat = candidate
                    mime = candidateMime.lowercase(Locale.ROOT)
                    break
                }
            }

            if (audioTrackIndex < 0 || trackFormat == null) {
                return@withContext emptyList()
            }

            var durationUs = if (trackFormat.containsKey(MediaFormat.KEY_DURATION)) {
                trackFormat.getLong(MediaFormat.KEY_DURATION).coerceAtLeast(0L)
            } else {
                0L
            }
            if (durationUs <= 0L) {
                val probedMs = readMediaMetadata(file).durationMs
                if (probedMs > 0L) {
                    durationUs = probedMs * 1000L
                }
            }
            if (durationUs <= 0L) {
                return@withContext analyzePacketSizeEnvelopeFallback(file, fallbackBuckets)
            }

            val durationSec = durationUs.toDouble() / 1_000_000.0
            val adaptiveBuckets = (durationSec * ENVELOPE_SAMPLES_PER_SECOND)
                .roundToInt()
                .coerceIn(ENVELOPE_MIN_BUCKETS, ENVELOPE_MAX_BUCKETS)
            val bucketCount = if (requestedBuckets != null && requestedBuckets > 0) {
                requestedBuckets.coerceIn(64, ENVELOPE_MAX_BUCKETS)
            } else {
                adaptiveBuckets
            }
            fallbackBuckets = bucketCount

            extractor.selectTrack(audioTrackIndex)

            var sampleRate = if (trackFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                trackFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE).coerceIn(8000, 192000)
            } else {
                44100
            }
            var channelCount = if (trackFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                trackFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceIn(1, 8)
            } else {
                2
            }
            var pcmEncoding = if (trackFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                trackFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
            } else {
                AudioFormat.ENCODING_PCM_16BIT
            }

            val rawBuckets = DoubleArray(bucketCount)
            val populatedMask = BooleanArray(bucketCount)
            var populatedCount = 0
            var timedOut = false
            val accumulator = PcmWindowAccumulator()

            if (mime == "audio/raw") {
                val rawBufferSize = if (trackFormat.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                    trackFormat.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE).coerceIn(8192, 262144)
                } else {
                    32768
                }
                val rawBuffer = ByteBuffer.allocate(rawBufferSize)
                val alpha = computeLowPassAlpha(sampleRate)
                val targetWindowFrames = (sampleRate * ENVELOPE_WINDOW_SECONDS).toInt().coerceAtLeast(384)

                var bucketStep = 1
                var probesDone = 0
                var bucketIdx = 0
                while (bucketIdx < bucketCount) {
                    val nowMs = SystemClock.elapsedRealtime()
                    if (nowMs >= hardDeadlineMs) {
                        timedOut = true
                        break
                    }
                    if (probesDone >= 16 && probesDone % 16 == 0) {
                        val elapsedMs = (nowMs - startMs).coerceAtLeast(1L)
                        val remainingProbes = ((bucketCount - bucketIdx).toDouble() / bucketStep.toDouble())
                        val projectedMs = elapsedMs + ((elapsedMs.toDouble() / probesDone.toDouble()) * remainingProbes)
                        if (projectedMs > ENVELOPE_SOFT_BUDGET_MS * 2.5 && bucketStep < 3) {
                            bucketStep = (bucketStep + 1).coerceAtMost(3)
                        }
                    }

                    val targetUs = (((bucketIdx.toDouble() + 0.5) / bucketCount.toDouble()) * durationUs.toDouble())
                        .toLong()
                        .coerceIn(0L, durationUs)
                    extractor.seekTo(targetUs, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                    accumulator.reset()

                    var chunks = 0
                    while (chunks < 2 && accumulator.frameCount < targetWindowFrames) {
                        rawBuffer.clear()
                        val readBytes = extractor.readSampleData(rawBuffer, 0)
                        if (readBytes <= 0) break
                        accumulatePcmWindow(
                            buffer = rawBuffer,
                            offset = 0,
                            size = readBytes,
                            channelCount = channelCount,
                            pcmEncoding = pcmEncoding,
                            alpha = alpha,
                            state = accumulator,
                        )
                        chunks += 1
                        if (!extractor.advance()) break
                    }

                    if (accumulator.frameCount >= 48) {
                        rawBuckets[bucketIdx] = accumulator.weightedRms()
                        populatedMask[bucketIdx] = true
                        populatedCount += 1
                    }
                    probesDone += 1
                    bucketIdx += bucketStep
                }
            } else {
                codec = MediaCodec.createDecoderByType(mime)
                codec.configure(trackFormat, null, null, 0)
                codec.start()
                codecStarted = true

                val bufferInfo = MediaCodec.BufferInfo()
                var alpha = computeLowPassAlpha(sampleRate)
                var targetWindowFrames = (sampleRate * ENVELOPE_WINDOW_SECONDS).toInt().coerceAtLeast(384)

                var bucketStep = 1
                var probesDone = 0
                var bucketIdx = 0
                while (bucketIdx < bucketCount) {
                    val nowMs = SystemClock.elapsedRealtime()
                    if (nowMs >= hardDeadlineMs) {
                        timedOut = true
                        break
                    }
                    if (probesDone >= 16 && probesDone % 16 == 0) {
                        val elapsedMs = (nowMs - startMs).coerceAtLeast(1L)
                        val remainingProbes = ((bucketCount - bucketIdx).toDouble() / bucketStep.toDouble())
                        val projectedMs = elapsedMs + ((elapsedMs.toDouble() / probesDone.toDouble()) * remainingProbes)
                        if (projectedMs > ENVELOPE_SOFT_BUDGET_MS * 2.5 && bucketStep < 3) {
                            bucketStep = (bucketStep + 1).coerceAtMost(3)
                        }
                    }

                    val targetUs = (((bucketIdx.toDouble() + 0.5) / bucketCount.toDouble()) * durationUs.toDouble())
                        .toLong()
                        .coerceIn(0L, durationUs)
                    extractor.seekTo(targetUs, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                    codec.flush()
                    accumulator.reset()

                    var inputEos = false
                    var inputsQueued = 0
                    var decodedBuffers = 0
                    var iterations = 0
                    var reachedOutputEos = false

                    while (iterations < 10 &&
                        decodedBuffers < 2 &&
                        accumulator.frameCount < targetWindowFrames &&
                        !reachedOutputEos &&
                        SystemClock.elapsedRealtime() < hardDeadlineMs
                    ) {
                        if (!inputEos && inputsQueued < 4) {
                            val inIdx = codec.dequeueInputBuffer(1_500L)
                            if (inIdx >= 0) {
                                val inputBuffer = codec.getInputBuffer(inIdx)
                                if (inputBuffer != null) {
                                    inputBuffer.clear()
                                    val sampleSize = extractor.readSampleData(inputBuffer, 0)
                                    if (sampleSize < 0) {
                                        codec.queueInputBuffer(
                                            inIdx,
                                            0,
                                            0,
                                            0L,
                                            MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                                        )
                                        inputEos = true
                                    } else {
                                        val samplePts = extractor.sampleTime.coerceAtLeast(0L)
                                        codec.queueInputBuffer(inIdx, 0, sampleSize, samplePts, 0)
                                        extractor.advance()
                                        inputsQueued += 1
                                    }
                                }
                            }
                        }

                        var drainSteps = 0
                        while (drainSteps < 4 &&
                            decodedBuffers < 2 &&
                            accumulator.frameCount < targetWindowFrames &&
                            SystemClock.elapsedRealtime() < hardDeadlineMs
                        ) {
                            val outIdx = codec.dequeueOutputBuffer(bufferInfo, 2_500L)
                            when {
                                outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> break
                                outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                                    val outFmt = codec.outputFormat
                                    if (outFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                                        sampleRate = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                                            .coerceIn(8000, 192000)
                                        alpha = computeLowPassAlpha(sampleRate)
                                        targetWindowFrames = (sampleRate * ENVELOPE_WINDOW_SECONDS)
                                            .toInt()
                                            .coerceAtLeast(384)
                                    }
                                    if (outFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                                        channelCount = outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                                            .coerceIn(1, 8)
                                    }
                                    if (outFmt.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                                        pcmEncoding = outFmt.getInteger(MediaFormat.KEY_PCM_ENCODING)
                                    }
                                }
                                outIdx >= 0 -> {
                                    try {
                                        val outBuffer = codec.getOutputBuffer(outIdx)
                                        if (outBuffer != null && bufferInfo.size > 0) {
                                            accumulatePcmWindow(
                                                buffer = outBuffer,
                                                offset = bufferInfo.offset,
                                                size = bufferInfo.size,
                                                channelCount = channelCount,
                                                pcmEncoding = pcmEncoding,
                                                alpha = alpha,
                                                state = accumulator,
                                            )
                                            decodedBuffers += 1
                                        }
                                    } finally {
                                        codec.releaseOutputBuffer(outIdx, false)
                                    }
                                    if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                                        reachedOutputEos = true
                                        break
                                    }
                                }
                                else -> break
                            }
                            drainSteps += 1
                        }
                        iterations += 1
                    }

                    if (accumulator.frameCount >= 48) {
                        rawBuckets[bucketIdx] = accumulator.weightedRms()
                        populatedMask[bucketIdx] = true
                        populatedCount += 1
                    }

                    probesDone += 1
                    bucketIdx += bucketStep
                }
            }

            if ((timedOut && populatedCount < (bucketCount / 3)) || populatedCount < 8) {
                return@withContext analyzePacketSizeEnvelopeFallback(file, bucketCount)
            }

            // Linearly interpolate any skipped or unpopulated buckets between nearest neighbors.
            interpolateUnpopulatedBuckets(rawBuckets, populatedMask)

            val shaped = normalizeAndShapeEnvelope(rawBuckets)
            if (shaped.isNotEmpty()) {
                shaped
            } else {
                analyzePacketSizeEnvelopeFallback(file, bucketCount)
            }
        } catch (e: Throwable) {
            Log.w(TAG, "PCM audio envelope fell back to packet scan: ${formatThrowable(e)}")
            analyzePacketSizeEnvelopeFallback(file, fallbackBuckets)
        } finally {
            try {
                if (codecStarted) {
                    codec?.stop()
                }
            } catch (_: Throwable) {
                // Ignore stop errors on cleanup.
            }
            try {
                codec?.release()
            } catch (_: Throwable) {
                // Ignore codec release errors.
            }
            try {
                extractor.release()
            } catch (_: Throwable) {
                // Ignore extractor release errors.
            }
        }
    }

    /**
     * Normalizes raw bucket energy across P10..P95, applies contrast shaping
     * (`pow(v, 0.85)`), and runs a `[0.2, 0.6, 0.2]` smoothing pass so beats
     * stand out cleanly above calm passages.
     */
    private fun normalizeAndShapeEnvelope(rawBuckets: DoubleArray): List<Double> {
        val bucketCount = rawBuckets.size
        if (bucketCount < 8) return emptyList()

        val sorted = rawBuckets.sortedArray()
        val p10 = sorted[((bucketCount - 1) * 0.10).roundToInt().coerceIn(0, bucketCount - 1)]
        val p95 = sorted[((bucketCount - 1) * 0.95).roundToInt().coerceIn(0, bucketCount - 1)]
        val span = p95 - p10
        if (p95 <= 1e-5 || span <= 1e-6) {
            return emptyList()
        }

        val normalized = DoubleArray(bucketCount) { i ->
            val linear = ((rawBuckets[i] - p10) / span).coerceIn(0.0, 1.0)
            linear.pow(ENVELOPE_CONTRAST_EXPONENT).coerceIn(0.0, 1.0)
        }

        return List(bucketCount) { i ->
            val prev = normalized[(i - 1).coerceAtLeast(0)]
            val curr = normalized[i]
            val next = normalized[(i + 1).coerceAtMost(bucketCount - 1)]
            ((prev * 0.2) + (curr * 0.6) + (next * 0.2)).coerceIn(0.0, 1.0)
        }
    }

    /**
     * Ultra-fast (< 20ms) compressed packet-size envelope fallback used if
     * `MediaCodec` fails or times out on an unusual local audio format.
     */
    private fun analyzePacketSizeEnvelopeFallback(
        file: File,
        bucketCount: Int,
    ): List<Double> {
        val extractor = MediaExtractor()
        return try {
            extractor.setDataSource(file.absolutePath)
            var audioTrackIndex = -1
            var durationUs = 0L

            for (index in 0 until extractor.trackCount) {
                val trackFormat = extractor.getTrackFormat(index)
                val mime = trackFormat.getString(MediaFormat.KEY_MIME)
                if (mime != null && mime.startsWith("audio/")) {
                    audioTrackIndex = index
                    if (trackFormat.containsKey(MediaFormat.KEY_DURATION)) {
                        durationUs = trackFormat.getLong(MediaFormat.KEY_DURATION).coerceAtLeast(0L)
                    }
                    break
                }
            }

            if (audioTrackIndex < 0) return emptyList()
            extractor.selectTrack(audioTrackIndex)

            val bucketSums = DoubleArray(bucketCount)
            val bucketCounts = IntArray(bucketCount)
            var totalSamples = 0
            val fallbackSizes = if (durationUs <= 0L) ArrayList<Long>(2048) else null

            while (totalSamples < 120_000) {
                val sampleSize = extractor.sampleSize
                if (sampleSize < 0) break

                val sampleTimeUs = extractor.sampleTime
                if (durationUs > 0L && sampleTimeUs >= 0L) {
                    val idx = ((sampleTimeUs.toDouble() / durationUs.toDouble()) * bucketCount)
                        .toInt()
                        .coerceIn(0, bucketCount - 1)
                    bucketSums[idx] += sampleSize.toDouble()
                    bucketCounts[idx] += 1
                } else {
                    fallbackSizes?.add(sampleSize)
                }

                totalSamples += 1
                if (!extractor.advance()) break
            }

            if (fallbackSizes != null && fallbackSizes.isNotEmpty()) {
                val total = fallbackSizes.size
                for (i in 0 until total) {
                    val idx = ((i.toDouble() / total.toDouble()) * bucketCount)
                        .toInt()
                        .coerceIn(0, bucketCount - 1)
                    bucketSums[idx] += fallbackSizes[i].toDouble()
                    bucketCounts[idx] += 1
                }
            }

            if (totalSamples < 8) return emptyList()

            val raw = DoubleArray(bucketCount)
            val populated = BooleanArray(bucketCount)
            var populatedCount = 0
            for (i in 0 until bucketCount) {
                if (bucketCounts[i] > 0) {
                    raw[i] = bucketSums[i] / bucketCounts[i].toDouble()
                    populated[i] = true
                    populatedCount += 1
                }
            }
            if (populatedCount < 4) return emptyList()

            interpolateUnpopulatedBuckets(raw, populated)

            val mean = raw.average()
            if (mean <= 0.0) return emptyList()
            var varianceSum = 0.0
            for (v in raw) {
                val diff = v - mean
                varianceSum += diff * diff
            }
            val coeffVariation = sqrt(varianceSum / bucketCount.toDouble()) / mean
            if (coeffVariation < 0.015) {
                return emptyList()
            }

            normalizeAndShapeEnvelope(raw)
        } catch (_: Throwable) {
            emptyList()
        } finally {
            try {
                extractor.release()
            } catch (_: Throwable) {
                // Ignore release errors.
            }
        }
    }

    private fun computeLowPassAlpha(sampleRate: Int): Double {
        val omega = 2.0 * PI * ENVELOPE_LOWPASS_CUTOFF_HZ
        return (omega / (omega + sampleRate.coerceAtLeast(8000).toDouble())).coerceIn(0.005, 0.5)
    }

    private fun accumulatePcmWindow(
        buffer: ByteBuffer,
        offset: Int,
        size: Int,
        channelCount: Int,
        pcmEncoding: Int,
        alpha: Double,
        state: PcmWindowAccumulator,
    ) {
        if (size <= 0 || channelCount <= 0) return
        val safeOffset = offset.coerceAtLeast(0)
        val end = (safeOffset + size).coerceAtMost(buffer.capacity())
        if (end <= safeOffset) return

        val dup = buffer.duplicate().order(ByteOrder.LITTLE_ENDIAN)
        dup.position(safeOffset)
        dup.limit(end)

        val ch = channelCount.coerceAtLeast(1)
        val invChannels = 1.0 / ch.toDouble()

        when (pcmEncoding) {
            AudioFormat.ENCODING_PCM_FLOAT -> {
                val bytesPerFrame = ch * 4
                val frameCount = (end - safeOffset) / bytesPerFrame
                for (f in 0 until frameCount) {
                    var sum = 0.0
                    for (c in 0 until ch) {
                        sum += dup.float.toDouble()
                    }
                    state.pushSample((sum * invChannels).coerceIn(-1.0, 1.0), alpha)
                }
            }
            AudioFormat.ENCODING_PCM_8BIT -> {
                val frameCount = (end - safeOffset) / ch
                for (f in 0 until frameCount) {
                    var sum = 0.0
                    for (c in 0 until ch) {
                        val unsigned = dup.get().toInt() and 0xFF
                        sum += (unsigned - 128) / 128.0
                    }
                    state.pushSample((sum * invChannels).coerceIn(-1.0, 1.0), alpha)
                }
            }
            else -> {
                val bytesPerFrame = ch * 2
                val frameCount = (end - safeOffset) / bytesPerFrame
                for (f in 0 until frameCount) {
                    var sum = 0.0
                    for (c in 0 until ch) {
                        sum += dup.short.toDouble() / 32768.0
                    }
                    state.pushSample((sum * invChannels).coerceIn(-1.0, 1.0), alpha)
                }
            }
        }
    }

    private fun interpolateUnpopulatedBuckets(values: DoubleArray, populated: BooleanArray) {
        val n = values.size
        var firstPopulated = -1
        for (i in 0 until n) {
            if (populated[i]) {
                firstPopulated = i
                break
            }
        }
        if (firstPopulated < 0) return

        for (i in 0 until firstPopulated) {
            values[i] = values[firstPopulated]
        }

        var prevIdx = firstPopulated
        var idx = firstPopulated + 1
        while (idx < n) {
            if (populated[idx]) {
                val gap = idx - prevIdx
                if (gap > 1) {
                    val startVal = values[prevIdx]
                    val endVal = values[idx]
                    for (step in 1 until gap) {
                        val frac = step.toDouble() / gap.toDouble()
                        values[prevIdx + step] = startVal + ((endVal - startVal) * frac)
                    }
                }
                prevIdx = idx
            }
            idx += 1
        }

        for (i in (prevIdx + 1) until n) {
            values[i] = values[prevIdx]
        }
    }

    private fun extractAacWithMediaMuxer(
        taskId: String,
        inputFile: File,
        outputFile: File,
        trackInfo: AudioTrackInfo,
        fallbackDurationMs: Long,
    ) {
        if (outputFile.exists()) {
            outputFile.delete()
        }

        val extractor = MediaExtractor()
        var muxer: MediaMuxer? = null
        var muxerStarted = false

        try {
            extractor.setDataSource(inputFile.absolutePath)
            extractor.selectTrack(trackInfo.trackIndex)
            val audioFormat = extractor.getTrackFormat(trackInfo.trackIndex)

            val maxInputSize = if (audioFormat.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                audioFormat.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE)
            } else {
                MIN_MUXER_BUFFER_BYTES
            }.coerceAtLeast(MIN_MUXER_BUFFER_BYTES)

            val buffer = ByteBuffer.allocate(maxInputSize)
            val bufferInfo = MediaCodec.BufferInfo()

            muxer = MediaMuxer(
                outputFile.absolutePath,
                MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4,
            )
            val dstTrackIndex = muxer.addTrack(audioFormat)
            muxer.start()
            muxerStarted = true

            val totalDurationUs = when {
                trackInfo.durationUs > 0L -> trackInfo.durationUs
                fallbackDurationMs > 0L -> fallbackDurationMs * 1000L
                else -> 0L
            }

            var lastPtsUs = 0L
            var lastEmitMs = 0L

            while (true) {
                checkNotCancelled(taskId)

                buffer.clear()
                val sampleSize = extractor.readSampleData(buffer, 0)
                if (sampleSize < 0) {
                    break
                }

                val rawSampleTimeUs = extractor.sampleTime
                val presentationTimeUs = if (rawSampleTimeUs >= 0L) {
                    rawSampleTimeUs.coerceAtLeast(lastPtsUs)
                } else {
                    lastPtsUs
                }
                lastPtsUs = presentationTimeUs

                var muxFlags = 0
                val sampleFlags = extractor.sampleFlags
                if ((sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC) != 0) {
                    muxFlags = muxFlags or MediaCodec.BUFFER_FLAG_KEY_FRAME
                }

                bufferInfo.offset = 0
                bufferInfo.size = sampleSize
                bufferInfo.presentationTimeUs = presentationTimeUs
                bufferInfo.flags = muxFlags

                muxer.writeSampleData(dstTrackIndex, buffer, bufferInfo)

                if (totalDurationUs > 0L) {
                    val now = System.currentTimeMillis()
                    if (now - lastEmitMs >= 100L) {
                        lastEmitMs = now
                        val ratio = (presentationTimeUs.toDouble() / totalDurationUs.toDouble())
                            .coerceIn(0.0, 0.99)
                        emitProgress(
                            taskId = taskId,
                            progress = (0.15 + ratio * 0.80).coerceIn(0.15, 0.95),
                            stage = "converting",
                            message = "Extrayendo pista AAC...",
                        )
                    }
                }

                if (!extractor.advance()) {
                    break
                }
            }
        } finally {
            try {
                if (muxerStarted) {
                    muxer?.stop()
                }
            } catch (e: Throwable) {
                Log.w(TAG, "MediaMuxer stop warning: ${formatThrowable(e)}")
            }
            try {
                muxer?.release()
            } catch (_: Throwable) {
                // Ignore release error.
            }
            try {
                extractor.release()
            } catch (_: Throwable) {
                // Ignore release error.
            }
        }
    }

    private fun runFfmpegExtraction(
        taskId: String,
        ffmpegRuntime: FfmpegRuntime,
        inputFile: File,
        outputFile: File,
        format: String,
        streamCopy: Boolean,
        totalDurationMs: Long,
    ): FfmpegExecutionResult {
        val command = mutableListOf(
            ffmpegRuntime.binary.absolutePath,
            "-y",
            "-i",
            inputFile.absolutePath,
            "-vn",
        )

        if (streamCopy) {
            command.addAll(listOf("-c:a", "copy"))
            if (format == "m4a") {
                command.addAll(listOf("-movflags", "+faststart"))
            }
        } else {
            when (format) {
                "m4a" -> command.addAll(listOf("-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"))
                "mp3" -> command.addAll(listOf("-c:a", "libmp3lame", "-q:a", "2"))
                "flac" -> command.addAll(listOf("-c:a", "flac"))
                "wav" -> command.addAll(listOf("-c:a", "pcm_s16le"))
                "opus" -> command.addAll(listOf("-c:a", "libopus", "-b:a", "160k"))
                else -> command.addAll(listOf("-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"))
            }
        }

        command.add(outputFile.absolutePath)

        val processBuilder = ProcessBuilder(command).apply {
            redirectErrorStream(true)
            val env = environment()
            if (ffmpegRuntime.ldLibraryPath.isNotEmpty()) {
                env["LD_LIBRARY_PATH"] = ffmpegRuntime.ldLibraryPath
            }
        }

        val process = processBuilder.start()
        activeLocalProcesses[taskId] = process

        val startWallTimeMs = System.currentTimeMillis()
        var lastEmitMs = 0L
        val tailLines = ArrayDeque<String>(12)

        try {
            BufferedReader(InputStreamReader(process.inputStream)).use { reader ->
                var line: String? = reader.readLine()
                while (line != null) {
                    if (cancelledTasks.contains(taskId)) {
                        process.destroyForcibly()
                        break
                    }
                    val trimmedLine = line.trim()
                    if (trimmedLine.isNotEmpty()) {
                        if (tailLines.size >= 10) {
                            tailLines.removeFirst()
                        }
                        tailLines.addLast(trimmedLine)
                    }
                    if (totalDurationMs > 0L) {
                        val currentMs = parseFfmpegTimeMs(line)
                        if (currentMs != null) {
                            val now = System.currentTimeMillis()
                            if (now - lastEmitMs >= 150L) {
                                lastEmitMs = now
                                val ratio = (currentMs.toDouble() / totalDurationMs.toDouble()).coerceIn(0.0, 0.99)
                                val mappedProgress = 0.15 + (ratio * 0.82)
                                val elapsedSec = ((now - startWallTimeMs) / 1000.0).coerceAtLeast(0.1)
                                val etaSeconds = if (ratio > 0.02) {
                                    ((elapsedSec / ratio) - elapsedSec).toInt().coerceAtLeast(0)
                                } else {
                                    null
                                }
                                emitProgress(
                                    taskId = taskId,
                                    progress = mappedProgress.coerceIn(0.15, 0.98),
                                    stage = "converting",
                                    etaSeconds = etaSeconds,
                                    message = "Extrayendo pista de audio...",
                                )
                            }
                        }
                    }
                    line = reader.readLine()
                }
            }
            val code = process.waitFor()
            return FfmpegExecutionResult(
                exitCode = code,
                errorTail = tailLines.joinToString(" | ").take(320),
            )
        } finally {
            activeLocalProcesses.remove(taskId)
        }
    }

    private suspend fun cancelTaskInternal(taskId: String): Boolean = withContext(Dispatchers.IO) {
        cancelledTasks.add(taskId)
        var cancelled = false

        activeLocalProcesses.remove(taskId)?.let { process ->
            process.destroyForcibly()
            cancelled = true
        }

        if (isYoutubeDlInitialized) {
            try {
                if (YoutubeDL.getInstance().destroyProcessById(taskId)) {
                    cancelled = true
                }
            } catch (e: Throwable) {
                Log.w(TAG, "destroyProcessById failed for $taskId: ${formatThrowable(e)}")
            }
        }

        activeJobs.remove(taskId)?.let { job ->
            job.cancel(CancellationException("Task cancelled by client"))
            cancelled = true
        }

        cancelled
    }

    private fun resolveFfmpegRuntime(): FfmpegRuntime? {
        val nativeLibDir = appContext.applicationInfo.nativeLibraryDir
        val noBackupBase = File(appContext.noBackupFilesDir, "youtubedl-android")
        val filesBase = File(appContext.filesDir, "youtubedl-android")

        val candidates = listOf(
            File(nativeLibDir, "libffmpeg.so"),
            File(noBackupBase, "packages/ffmpeg/usr/bin/ffmpeg"),
            File(filesBase, "packages/ffmpeg/usr/bin/ffmpeg"),
        )

        val binary = candidates.firstOrNull { candidate ->
            if (!candidate.exists() || !candidate.isFile) return@firstOrNull false
            if (!candidate.canExecute()) {
                candidate.setExecutable(true, false)
            }
            candidate.canExecute()
        } ?: return null

        val libDirs = buildList {
            val noBackupFfmpegLib = File(noBackupBase, "packages/ffmpeg/usr/lib")
            if (noBackupFfmpegLib.exists()) add(noBackupFfmpegLib.absolutePath)
            val noBackupPythonLib = File(noBackupBase, "packages/python/usr/lib")
            if (noBackupPythonLib.exists()) add(noBackupPythonLib.absolutePath)
            val filesFfmpegLib = File(filesBase, "packages/ffmpeg/usr/lib")
            if (filesFfmpegLib.exists()) add(filesFfmpegLib.absolutePath)
            val filesPythonLib = File(filesBase, "packages/python/usr/lib")
            if (filesPythonLib.exists()) add(filesPythonLib.absolutePath)
            if (!nativeLibDir.isNullOrBlank()) add(nativeLibDir)
            System.getenv("LD_LIBRARY_PATH")?.takeIf { it.isNotBlank() }?.let { add(it) }
        }.distinct()

        return FfmpegRuntime(
            binary = binary,
            ldLibraryPath = libDirs.joinToString(File.pathSeparator),
        )
    }

    private fun detectAudioTrackInfo(file: File): AudioTrackInfo? {
        val extractor = MediaExtractor()
        return try {
            extractor.setDataSource(file.absolutePath)
            for (index in 0 until extractor.trackCount) {
                val trackFormat = extractor.getTrackFormat(index)
                val mime = trackFormat.getString(MediaFormat.KEY_MIME)
                if (mime != null && mime.startsWith("audio/")) {
                    val durationUs = if (trackFormat.containsKey(MediaFormat.KEY_DURATION)) {
                        trackFormat.getLong(MediaFormat.KEY_DURATION)
                    } else {
                        0L
                    }
                    return AudioTrackInfo(
                        trackIndex = index,
                        mimeType = mime.lowercase(Locale.ROOT),
                        durationUs = durationUs.coerceAtLeast(0L),
                    )
                }
            }
            null
        } catch (_: Throwable) {
            null
        } finally {
            try {
                extractor.release()
            } catch (_: Throwable) {
                // Ignore release errors.
            }
        }
    }

    private fun normalizeArtworkToJpg(sourceFile: File, targetJpgFile: File): File? {
        if (!sourceFile.exists() || sourceFile.length() == 0L) return null
        val ext = sourceFile.extension.lowercase(Locale.ROOT)
        if (ext == "jpg" || ext == "jpeg") {
            return sourceFile
        }
        return try {
            val bitmap = BitmapFactory.decodeFile(sourceFile.absolutePath) ?: return sourceFile
            try {
                FileOutputStream(targetJpgFile).use { stream ->
                    bitmap.compress(Bitmap.CompressFormat.JPEG, 88, stream)
                }
                if (targetJpgFile.exists() && targetJpgFile.length() > 0L) {
                    if (sourceFile.absolutePath != targetJpgFile.absolutePath) {
                        sourceFile.delete()
                    }
                    targetJpgFile
                } else {
                    sourceFile
                }
            } finally {
                bitmap.recycle()
            }
        } catch (e: Throwable) {
            Log.w(TAG, "Thumbnail conversion skipped: ${formatThrowable(e)}")
            sourceFile
        }
    }

    private fun readMediaMetadata(file: File): MediaProbeMetadata {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(file.absolutePath)
            val title = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)
                ?.trim().orEmpty()
            val artist = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST)
                ?.trim()
                ?.ifBlank {
                    retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUMARTIST)
                        ?.trim().orEmpty()
                }.orEmpty()
            val durationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull()
                ?.coerceAtLeast(0L) ?: 0L

            MediaProbeMetadata(
                title = title,
                artist = artist,
                durationMs = durationMs,
            )
        } catch (_: Throwable) {
            MediaProbeMetadata()
        } finally {
            try {
                retriever.release()
            } catch (_: Throwable) {
                // Ignore release errors.
            }
        }
    }

    private fun extractVideoThumbnail(videoFile: File, destinationFile: File): File? {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(videoFile.absolutePath)
            val bitmap = retriever.getFrameAtTime(1_000_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: retriever.frameAtTime
                ?: return null
            try {
                FileOutputStream(destinationFile).use { stream ->
                    bitmap.compress(Bitmap.CompressFormat.JPEG, 88, stream)
                }
                if (destinationFile.exists() && destinationFile.length() > 0L) {
                    destinationFile
                } else {
                    null
                }
            } finally {
                bitmap.recycle()
            }
        } catch (_: Throwable) {
            null
        } finally {
            try {
                retriever.release()
            } catch (_: Throwable) {
                // Ignore release errors.
            }
        }
    }

    private fun parseInfoJson(infoJsonFile: File): MediaProbeMetadata {
        if (!infoJsonFile.exists()) return MediaProbeMetadata()
        return try {
            val json = JSONObject(infoJsonFile.readText())
            val title = json.optString("track")
                .ifBlank { json.optString("title") }
                .trim()
            val artist = json.optString("artist")
                .ifBlank { json.optString("uploader") }
                .ifBlank { json.optString("creator") }
                .ifBlank { json.optString("channel") }
                .trim()
            val durationSec = json.optDouble("duration", 0.0)
            val durationMs = if (durationSec.isFinite() && durationSec > 0.0) {
                (durationSec * 1000.0).toLong()
            } else {
                0L
            }

            val thumbnailUrls = LinkedHashSet<String>()
            val primaryThumb = json.optString("thumbnail").trim()
            if (primaryThumb.startsWith("http://") || primaryThumb.startsWith("https://")) {
                thumbnailUrls.add(primaryThumb)
            }
            val thumbsArray = json.optJSONArray("thumbnails")
            if (thumbsArray != null) {
                // Reverse order so the last/highest-resolution valid entry is tried first.
                for (i in (thumbsArray.length() - 1) downTo 0) {
                    val item = thumbsArray.optJSONObject(i) ?: continue
                    val candidateUrl = item.optString("url").trim()
                    if (candidateUrl.startsWith("http://") || candidateUrl.startsWith("https://")) {
                        thumbnailUrls.add(candidateUrl)
                        if (thumbnailUrls.size >= 4) break
                    }
                }
            }

            MediaProbeMetadata(
                title = title,
                artist = artist,
                durationMs = durationMs,
                thumbnailUrls = thumbnailUrls.toList(),
            )
        } catch (e: Throwable) {
            Log.w(TAG, "Unable to parse yt-dlp info.json: ${formatThrowable(e)}")
            MediaProbeMetadata()
        }
    }

    private fun resolveFallbackThumbnailUrls(
        sourceUrl: String,
        fromInfoJson: List<String>,
    ): List<String> {
        if (fromInfoJson.isNotEmpty()) return fromInfoJson
        return try {
            val info = YoutubeDL.getInstance().getInfo(sourceUrl)
            val urls = LinkedHashSet<String>()
            val direct = info.thumbnail?.trim().orEmpty()
            if (direct.startsWith("http://") || direct.startsWith("https://")) {
                urls.add(direct)
            }
            urls.toList()
        } catch (e: Throwable) {
            Log.w(TAG, "VideoInfo thumbnail URL fallback skipped: ${formatThrowable(e)}")
            emptyList()
        }
    }

    private fun downloadThumbnailFallback(
        candidateUrls: List<String>,
        targetJpgFile: File,
    ): File? {
        for (rawUrl in candidateUrls) {
            var connection: HttpURLConnection? = null
            try {
                connection = (URL(rawUrl).openConnection() as? HttpURLConnection) ?: continue
                connection.connectTimeout = THUMBNAIL_HTTP_TIMEOUT_MS
                connection.readTimeout = THUMBNAIL_HTTP_TIMEOUT_MS
                connection.instanceFollowRedirects = true
                connection.setRequestProperty(
                    "User-Agent",
                    "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 DarkEther/1.0",
                )
                val code = connection.responseCode
                if (code !in 200..299) continue

                val bytes = connection.inputStream.use { input ->
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(16 * 1024)
                    var total = 0
                    while (true) {
                        val read = input.read(buf)
                        if (read <= 0) break
                        total += read
                        if (total > THUMBNAIL_MAX_BYTES) break
                        out.write(buf, 0, read)
                    }
                    out.toByteArray()
                }
                if (bytes.isEmpty()) continue

                val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                if (bitmap != null) {
                    try {
                        FileOutputStream(targetJpgFile).use { stream ->
                            bitmap.compress(Bitmap.CompressFormat.JPEG, 88, stream)
                        }
                        if (targetJpgFile.exists() && targetJpgFile.length() > 0L) {
                            return targetJpgFile
                        }
                    } finally {
                        bitmap.recycle()
                    }
                }
            } catch (e: Throwable) {
                Log.w(TAG, "Thumbnail HTTP fallback failed for $rawUrl: ${formatThrowable(e)}")
            } finally {
                try {
                    connection?.disconnect()
                } catch (_: Throwable) {
                    // Ignore disconnect errors.
                }
            }
        }
        return null
    }

    private fun findExtractedAudioFile(outDir: File, prefix: String, expectedFormat: String): File? {
        val exact = File(outDir, "$prefix.$expectedFormat")
        if (exact.exists() && exact.length() > 0L) return exact

        return outDir.listFiles()
            ?.firstOrNull { file ->
                file.isFile &&
                    file.name.startsWith("$prefix.") &&
                    file.extension.lowercase(Locale.ROOT) in AUDIO_EXTENSIONS &&
                    file.length() > 0L
            }
    }

    private fun findExtractedArtworkFile(outDir: File, prefix: String): File? {
        val exactJpg = File(outDir, "$prefix.jpg")
        if (exactJpg.exists() && exactJpg.length() > 0L) return exactJpg

        return outDir.listFiles()
            ?.firstOrNull { file ->
                file.isFile &&
                    file.name.startsWith("$prefix.") &&
                    file.extension.lowercase(Locale.ROOT) in ARTWORK_EXTENSIONS &&
                    file.length() > 0L
            }
    }

    private fun cleanupPrefixedFiles(dir: File, prefix: String) {
        dir.listFiles()
            ?.filter { it.isFile && it.name.startsWith("$prefix.") }
            ?.forEach { file ->
                try {
                    file.delete()
                } catch (_: Throwable) {
                    // Best-effort cleanup.
                }
            }
    }

    private fun detectSourcePlatform(rawUrl: String): String? {
        val uri = try {
            Uri.parse(rawUrl)
        } catch (_: Throwable) {
            return null
        }
        val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return null
        if (scheme != "http" && scheme != "https") return null
        val host = uri.host?.lowercase(Locale.ROOT) ?: return null

        return when {
            host in YOUTUBE_HOSTS || host.endsWith(".youtube.com") -> "youtube"
            host in TIKTOK_HOSTS || host.endsWith(".tiktok.com") -> "tiktok"
            else -> null
        }
    }

    private fun sanitizeFormat(rawFormat: String?): String {
        val normalized = rawFormat?.trim()?.lowercase(Locale.ROOT)?.removePrefix(".").orEmpty()
        return if (normalized in ALLOWED_FORMATS) normalized else "m4a"
    }

    private fun sanitizeFilePrefix(value: String): String {
        val cleaned = value.replace(Regex("[^A-Za-z0-9_-]"), "")
        return cleaned.ifBlank { UUID.randomUUID().toString().replace("-", "") }.take(40)
    }

    private fun cleanFilenameTitle(nameWithoutExtension: String): String {
        return nameWithoutExtension
            .replace('_', ' ')
            .replace(Regex("\\s+"), " ")
            .trim()
            .ifBlank { "Untitled" }
    }

    private fun parseFfmpegTimeMs(line: String): Long? {
        val match = FFMPEG_TIME_REGEX.find(line) ?: return null
        val hours = match.groupValues[1].toLongOrNull() ?: return null
        val minutes = match.groupValues[2].toLongOrNull() ?: return null
        val seconds = match.groupValues[3].toLongOrNull() ?: return null
        val fractionStr = match.groupValues[4]
        val millis = when {
            fractionStr.isEmpty() -> 0L
            fractionStr.length >= 3 -> fractionStr.substring(0, 3).toLongOrNull() ?: 0L
            else -> (fractionStr.padEnd(3, '0')).toLongOrNull() ?: 0L
        }
        return ((hours * 3600L + minutes * 60L + seconds) * 1000L) + millis
    }

    private fun formatThrowable(e: Throwable): String = buildString {
        val typeName = e::class.java.simpleName.ifBlank { e::class.java.name }
        append(typeName)
        val message = e.message?.trim()
        if (!message.isNullOrEmpty()) {
            append(": ")
            append(message)
        }
        var cause = e.cause
        var depth = 0
        while (cause != null && depth < 3) {
            val causeType = cause::class.java.simpleName.ifBlank { cause::class.java.name }
            val causeMsg = cause.message?.trim()
            append(" | cause=")
            append(causeType)
            if (!causeMsg.isNullOrEmpty()) {
                append(": ")
                append(causeMsg)
            }
            cause = cause.cause
            depth++
        }
    }

    private fun isCancellationMessage(message: String?): Boolean {
        val lower = message?.lowercase(Locale.ROOT) ?: return false
        return lower.contains("cancel") ||
            lower.contains("interrupted") ||
            lower.contains("process destroyed")
    }

    private fun checkNotCancelled(taskId: String) {
        if (cancelledTasks.contains(taskId)) {
            throw TaskCancelledException()
        }
    }

    private fun emitProgress(
        taskId: String,
        progress: Double,
        stage: String,
        etaSeconds: Int? = null,
        message: String? = null,
    ) {
        val payload = hashMapOf<String, Any?>(
            "taskId" to taskId,
            "progress" to progress.coerceIn(0.0, 1.0),
            "stage" to stage,
            "etaSeconds" to etaSeconds,
            "message" to message,
        )
        mainHandler.post {
            eventSink?.success(payload)
        }
    }

    private suspend fun replySuccess(result: MethodChannel.Result, value: Any?) {
        withContext(Dispatchers.Main) {
            result.success(value)
        }
    }

    private suspend fun replyError(
        result: MethodChannel.Result,
        code: String,
        message: String,
        details: Any? = null,
    ) {
        withContext(Dispatchers.Main) {
            result.error(code, message, details)
        }
    }

    private data class FfmpegRuntime(
        val binary: File,
        val ldLibraryPath: String,
    )

    private data class FfmpegExecutionResult(
        val exitCode: Int,
        val errorTail: String,
    )

    private data class AudioTrackInfo(
        val trackIndex: Int,
        val mimeType: String,
        val durationUs: Long,
    )

    private data class MediaProbeMetadata(
        val title: String = "",
        val artist: String = "",
        val durationMs: Long = 0L,
        val thumbnailUrls: List<String> = emptyList(),
    )

    private class PcmWindowAccumulator {
        var lpState: Double = 0.0
        var lpPrimed: Boolean = false
        var bassSqSum: Double = 0.0
        var fullSqSum: Double = 0.0
        var frameCount: Int = 0

        fun reset() {
            lpState = 0.0
            lpPrimed = false
            bassSqSum = 0.0
            fullSqSum = 0.0
            frameCount = 0
        }

        fun pushSample(mono: Double, alpha: Double) {
            if (!lpPrimed) {
                lpState = mono
                lpPrimed = true
            } else {
                lpState += alpha * (mono - lpState)
            }
            bassSqSum += lpState * lpState
            fullSqSum += mono * mono
            frameCount += 1
        }

        fun weightedRms(): Double {
            if (frameCount <= 0) return 0.0
            val n = frameCount.toDouble()
            val bassRms = sqrt(bassSqSum / n)
            val fullRms = sqrt(fullSqSum / n)
            return (bassRms * ENVELOPE_BASS_WEIGHT) + (fullRms * ENVELOPE_FULL_WEIGHT)
        }
    }

    private class TaskCancelledException : Exception("Extraction task cancelled")

    private class FileNotFoundExtractorException(message: String) : Exception(message)
}
