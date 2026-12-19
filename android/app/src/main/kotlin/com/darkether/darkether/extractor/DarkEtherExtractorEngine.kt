package com.darkether.darkether.extractor

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.net.Uri
import android.os.Handler
import android.os.Looper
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
import java.io.File
import java.io.FileOutputStream
import java.io.InputStreamReader
import java.nio.ByteBuffer
import java.util.ArrayDeque
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Native Android audio extractor bridge for DarkEther.
 *
 * Bridges Flutter's [MethodChannel] (`com.darkether.app/extractor/methods`) and
 * [EventChannel] (`com.darkether.app/extractor/progress`) to:
 * - `youtubedl-android` (`yt-dlp`) + bundled FFmpeg for YouTube & TikTok URLs.
 * - Fast native Android [MediaExtractor] + [MediaMuxer] for local MP4/MOV AAC -> M4A.
 * - Embedded FFmpeg fallback (with explicit `LD_LIBRARY_PATH`) for transcoding
 *   non-AAC local videos or MP3/Opus/WAV/FLAC target formats.
 *
 * Concurrency & recovery guarantees:
 * - Initialization failures NEVER leave locks or flags stuck; every retry starts clean.
 * - All error replies include full readable class/message/cause diagnostics.
 * - All heavy I/O runs strictly on [Dispatchers.IO]; channel replies run on [Dispatchers.Main].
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
            "extractFromUrl" -> handleExtractFromUrl(call, result)
            "extractFromLocalVideo" -> handleExtractFromLocalVideo(call, result)
            "cancelTask" -> handleCancelTask(call, result)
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

    /**
     * Initializes both `youtubedl-android` and bundled `FFmpeg`.
     *
     * Any failure resets the failed component's flag cleanly inside [initMutex]
     * so subsequent retries never stall or inherit corrupted state.
     */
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

    /**
     * Initializes only the bundled FFmpeg runtime for local transcoding fallback
     * without requiring Python/`YoutubeDL` to initialize first.
     */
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

    private suspend fun updateYtDlpInternal(): String = withContext(Dispatchers.IO) {
        try {
            initEngineInternal()
        } catch (e: Throwable) {
            Log.e(TAG, "yt-dlp update aborted because engine init failed: ${formatThrowable(e)}", e)
            return@withContext STATUS_ERROR
        }

        try {
            val stableStatus = YoutubeDL.getInstance().updateYoutubeDL(
                appContext,
                YoutubeDL.UpdateChannel.STABLE,
            )
            when (stableStatus) {
                YoutubeDL.UpdateStatus.DONE -> return@withContext STATUS_UPDATED
                YoutubeDL.UpdateStatus.ALREADY_UP_TO_DATE -> return@withContext STATUS_ALREADY_UP_TO_DATE
                else -> Log.w(TAG, "yt-dlp STABLE channel returned unexpected status: $stableStatus")
            }
        } catch (stableError: Throwable) {
            Log.e(TAG, "yt-dlp STABLE update failed: ${formatThrowable(stableError)}", stableError)
        }

        // Fallback to NIGHTLY channel if STABLE failed (e.g., GitHub asset mismatch).
        try {
            val nightlyStatus = YoutubeDL.getInstance().updateYoutubeDL(
                appContext,
                YoutubeDL.UpdateChannel.NIGHTLY,
            )
            when (nightlyStatus) {
                YoutubeDL.UpdateStatus.DONE -> STATUS_UPDATED
                YoutubeDL.UpdateStatus.ALREADY_UP_TO_DATE -> STATUS_ALREADY_UP_TO_DATE
                else -> {
                    Log.w(TAG, "yt-dlp NIGHTLY channel returned unexpected status: $nightlyStatus")
                    STATUS_ERROR
                }
            }
        } catch (nightlyError: Throwable) {
            Log.e(TAG, "yt-dlp NIGHTLY update failed: ${formatThrowable(nightlyError)}", nightlyError)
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
        // Emit immediate feedback before blocking on engine init or network metadata fetch.
        emitProgress(
            taskId = taskId,
            progress = 0.05,
            stage = "fetching",
            message = "Preparando motor extractor y obteniendo metadatos...",
        )

        initEngineInternal()
        checkNotCancelled(taskId)

        val outDir = File(outputDir).apply { mkdirs() }
        val safePrefix = "de_${sanitizeFilePrefix(taskId)}"
        val outputTemplate = File(outDir, "$safePrefix.%(ext)s").absolutePath

        emitProgress(
            taskId = taskId,
            progress = 0.07,
            stage = "fetching",
            message = "Consultando enlace ${if (platform == "tiktok") "TikTok" else "YouTube"}...",
        )

        // Primary attempt requests thumbnail download without yt-dlp's brittle
        // --convert-thumbnails step; we normalize WebP/PNG -> JPG natively via BitmapFactory.
        val primaryRequest = buildYtDlpRequest(
            url = url,
            format = format,
            outputTemplate = outputTemplate,
            includeThumbnail = true,
        )

        var primaryError: Throwable? = null
        try {
            executeYtDlpRequest(taskId, primaryRequest)
        } catch (e: Throwable) {
            primaryError = e
            if (cancelledTasks.contains(taskId) || isCancellationMessage(e.message)) {
                cleanupPrefixedFiles(outDir, safePrefix)
                throw TaskCancelledException()
            }
            Log.w(
                TAG,
                "Primary yt-dlp extraction threw (${formatThrowable(e)}); checking partial outputs/fallback",
            )
        }

        if (cancelledTasks.contains(taskId)) {
            cleanupPrefixedFiles(outDir, safePrefix)
            throw TaskCancelledException()
        }

        // Fault-tolerant thumbnail handling: if audio was already generated despite a
        // thumbnail error, keep it. Otherwise retry once cleanly without thumbnail flags.
        var audioFile = findExtractedAudioFile(outDir, safePrefix, format)
        if (audioFile == null && primaryError != null) {
            cleanupPrefixedFiles(outDir, safePrefix)
            emitProgress(
                taskId = taskId,
                progress = 0.08,
                stage = "fetching",
                message = "Reintentando extracción de audio (sin miniatura)...",
            )
            val fallbackRequest = buildYtDlpRequest(
                url = url,
                format = format,
                outputTemplate = outputTemplate,
                includeThumbnail = false,
            )
            try {
                executeYtDlpRequest(taskId, fallbackRequest)
            } catch (fallbackError: Throwable) {
                cleanupPrefixedFiles(outDir, safePrefix)
                throw IllegalStateException(
                    "No se pudo extraer audio desde URL: ${formatThrowable(fallbackError)}",
                    fallbackError,
                )
            }
            audioFile = findExtractedAudioFile(outDir, safePrefix, format)
        }

        if (cancelledTasks.contains(taskId)) {
            cleanupPrefixedFiles(outDir, safePrefix)
            throw TaskCancelledException()
        }

        val finalAudioFile = audioFile
            ?: throw IllegalStateException(
                "yt-dlp finalizó sin generar archivo de audio válido." +
                    (primaryError?.let { " Detalle: ${formatThrowable(it)}" } ?: ""),
            )

        val infoJsonFile = File(outDir, "$safePrefix.info.json")
        val metadata = parseInfoJson(infoJsonFile)
        if (infoJsonFile.exists()) {
            infoJsonFile.delete()
        }

        val rawArtworkFile = findExtractedArtworkFile(outDir, safePrefix)
        val artworkFile = rawArtworkFile?.let { normalizeArtworkToJpg(it, File(outDir, "$safePrefix.jpg")) }
        val probeMetadata = readMediaMetadata(finalAudioFile)

        val resolvedTitle = metadata.title
            .ifBlank { probeMetadata.title }
            .ifBlank { cleanFilenameTitle(finalAudioFile.nameWithoutExtension) }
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

        mapOf(
            "filePath" to finalAudioFile.absolutePath,
            "title" to resolvedTitle,
            "artist" to resolvedArtist,
            "durationMs" to resolvedDurationMs,
            "artworkPath" to artworkFile?.absolutePath,
            "sourcePlatform" to platform,
            "sourceUrl" to url,
        )
    }

    private fun buildYtDlpRequest(
        url: String,
        format: String,
        outputTemplate: String,
        includeThumbnail: Boolean,
    ): YoutubeDLRequest {
        return YoutubeDLRequest(url).apply {
            addOption("-x")
            addOption("--audio-format", format)
            addOption("--audio-quality", "0")
            addOption("-f", "bestaudio/best")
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

    private fun executeYtDlpRequest(taskId: String, request: YoutubeDLRequest) {
        var lastProgressEmitMs = 0L
        var lastStage = "fetching"

        YoutubeDL.getInstance().execute(request, taskId) { progress, etaInSeconds, line ->
            if (cancelledTasks.contains(taskId)) return@execute

            val now = System.currentTimeMillis()
            val stage = inferYtDlpStage(line, progress, lastStage)
            val normalizedProgress = when {
                stage == "converting" -> 0.90
                progress >= 0f -> ((progress.toDouble() / 100.0).coerceIn(0.0, 1.0) * 0.85) + 0.05
                else -> 0.08
            }

            val stageChanged = stage != lastStage
            if (stageChanged || now - lastProgressEmitMs >= 150L) {
                lastStage = stage
                lastProgressEmitMs = now
                emitProgress(
                    taskId = taskId,
                    progress = normalizedProgress.coerceIn(0.05, 0.99),
                    stage = stage,
                    etaSeconds = if (etaInSeconds >= 0L) etaInSeconds.toInt() else null,
                    message = line.takeIf { it.isNotBlank() }?.take(160),
                )
            }
        }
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
     * Remuxes an AAC audio track directly from a local MP4/MOV container into an
     * M4A file using Android's native [MediaExtractor] and [MediaMuxer].
     */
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
            // Primary W^X-compliant executable in youtubedl-android 0.18.1 (Android 10+).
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

    /**
     * Converts downloaded WebP/PNG thumbnails into a standard JPEG natively via
     * [BitmapFactory], avoiding fragile FFmpeg thumbnail post-processing failures.
     */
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
            MediaProbeMetadata(
                title = title,
                artist = artist,
                durationMs = durationMs,
            )
        } catch (e: Throwable) {
            Log.w(TAG, "Unable to parse yt-dlp info.json: ${formatThrowable(e)}")
            MediaProbeMetadata()
        }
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

    private fun inferYtDlpStage(line: String, progress: Float, previousStage: String): String {
        val lower = line.lowercase(Locale.ROOT)
        return when {
            lower.contains("[extractaudio]") ||
                lower.contains("[ffmpeg") ||
                lower.contains("[thumbnailsconvertor]") ||
                lower.contains("post-process") -> "converting"
            progress >= 0f || lower.contains("[download]") -> "downloading"
            else -> previousStage
        }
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
    )

    private class TaskCancelledException : Exception("Extraction task cancelled")

    private class FileNotFoundExtractorException(message: String) : Exception(message)
}
