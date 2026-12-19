package com.darkether.darkether.extractor

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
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
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Native Android audio extractor bridge for DarkEther (Wave 1A / AGENT-2).
 *
 * Bridges Flutter's [MethodChannel] (`com.darkether.app/extractor/methods`) and
 * [EventChannel] (`com.darkether.app/extractor/progress`) to `youtubedl-android`
 * (`yt-dlp`) and its bundled FFmpeg runtime.
 *
 * Concurrency rules:
 * - All initialization, network extraction, FFmpeg execution, and file I/O run
 *   strictly on [Dispatchers.IO].
 * - All [MethodChannel.Result] replies and [EventChannel.EventSink] emissions
 *   run strictly on [Dispatchers.Main].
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
    private var isInitialized: Boolean = false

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
                Log.e(TAG, "Failed to initialize extractor engine", e)
                replyError(result, "INIT_FAILED", e.message ?: "Failed to initialize extractor engine")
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
                    Log.e(TAG, "URL extraction failed for task $taskId", e)
                    val msg = e.message ?: "Failed to extract audio from URL."
                    emitProgress(taskId, 0.0, "error", message = msg)
                    replyError(result, "EXTRACTION_FAILED", msg, taskId)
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
                emitProgress(taskId, 0.0, "error", message = e.message)
                replyError(result, "FILE_NOT_FOUND", e.message ?: "Input video not found", taskId)
            } catch (e: Throwable) {
                if (cancelledTasks.contains(taskId)) {
                    emitProgress(taskId, 0.0, "error", message = "Extraction cancelled")
                    replyError(result, "CANCELLED", "Extraction cancelled", taskId)
                } else {
                    Log.e(TAG, "Local video extraction failed for task $taskId", e)
                    val msg = e.message ?: "Failed to extract audio from local video."
                    emitProgress(taskId, 0.0, "error", message = msg)
                    replyError(result, "EXTRACTION_FAILED", msg, taskId)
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
        if (isInitialized) return@withContext true
        initMutex.withLock {
            if (isInitialized) return@withLock true
            YoutubeDL.getInstance().init(appContext)
            FFmpeg.getInstance().init(appContext)
            isInitialized = true
            true
        }
    }

    private suspend fun updateYtDlpInternal(): String = withContext(Dispatchers.IO) {
        try {
            initEngineInternal()
            val status = YoutubeDL.getInstance().updateYoutubeDL(
                appContext,
                YoutubeDL.UpdateChannel.STABLE,
            )
            when (status) {
                YoutubeDL.UpdateStatus.DONE -> STATUS_UPDATED
                YoutubeDL.UpdateStatus.ALREADY_UP_TO_DATE -> STATUS_ALREADY_UP_TO_DATE
                else -> STATUS_ERROR
            }
        } catch (e: Throwable) {
            Log.e(TAG, "yt-dlp update failed", e)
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
        initEngineInternal()
        checkNotCancelled(taskId)

        val outDir = File(outputDir).apply { mkdirs() }
        val safePrefix = "de_${sanitizeFilePrefix(taskId)}"
        val outputTemplate = File(outDir, "$safePrefix.%(ext)s").absolutePath

        emitProgress(
            taskId = taskId,
            progress = 0.05,
            stage = "fetching",
            message = "Fetching stream metadata",
        )

        val request = YoutubeDLRequest(url).apply {
            addOption("-x")
            addOption("--audio-format", format)
            addOption("--audio-quality", "0")
            addOption("-f", "bestaudio/best")
            addOption("--write-thumbnail")
            addOption("--convert-thumbnails", "jpg")
            addOption("--write-info-json")
            addOption("--no-playlist")
            addOption("--no-mtime")
            addOption("-o", outputTemplate)
        }

        var lastProgressEmitMs = 0L
        var lastStage = "fetching"

        try {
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
                        progress = normalizedProgress.coerceIn(0.0, 0.99),
                        stage = stage,
                        etaSeconds = if (etaInSeconds >= 0L) etaInSeconds.toInt() else null,
                        message = line.takeIf { it.isNotBlank() }?.take(160),
                    )
                }
            }
        } catch (e: Throwable) {
            cleanupPrefixedFiles(outDir, safePrefix)
            throw e
        }

        if (cancelledTasks.contains(taskId)) {
            cleanupPrefixedFiles(outDir, safePrefix)
            throw TaskCancelledException()
        }

        val infoJsonFile = File(outDir, "$safePrefix.info.json")
        val metadata = parseInfoJson(infoJsonFile)
        if (infoJsonFile.exists()) {
            infoJsonFile.delete()
        }

        val audioFile = findExtractedAudioFile(outDir, safePrefix, format)
            ?: throw IllegalStateException("Audio file was not generated by yt-dlp.")

        val artworkFile = findExtractedArtworkFile(outDir, safePrefix)
        val probeMetadata = readMediaMetadata(audioFile)

        val resolvedTitle = metadata.title
            .ifBlank { probeMetadata.title }
            .ifBlank { audioFile.nameWithoutExtension }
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
            message = "Extraction complete",
        )

        mapOf(
            "filePath" to audioFile.absolutePath,
            "title" to resolvedTitle,
            "artist" to resolvedArtist,
            "durationMs" to resolvedDurationMs,
            "artworkPath" to artworkFile?.absolutePath,
            "sourcePlatform" to platform,
            "sourceUrl" to url,
        )
    }

    private suspend fun extractFromLocalVideoInternal(
        taskId: String,
        inputPath: String,
        outputDir: String,
        format: String,
    ): Map<String, Any?> = withContext(Dispatchers.IO) {
        initEngineInternal()
        checkNotCancelled(taskId)

        val inputFile = File(inputPath)
        if (!inputFile.exists() || !inputFile.isFile) {
            throw FileNotFoundExtractorException("Input video file does not exist: $inputPath")
        }

        val outDir = File(outputDir).apply { mkdirs() }
        val safePrefix = "de_${sanitizeFilePrefix(taskId)}"
        val outputAudioFile = File(outDir, "$safePrefix.$format")
        val outputArtworkFile = File(outDir, "$safePrefix.jpg")

        emitProgress(
            taskId = taskId,
            progress = 0.05,
            stage = "fetching",
            message = "Analyzing local video",
        )

        val sourceMetadata = readMediaMetadata(inputFile)
        val detectedAudioMime = detectFirstAudioMimeType(inputFile)
        val ffmpegRuntime = resolveFfmpegRuntime()
            ?: throw IllegalStateException("Embedded FFmpeg binary not found after initialization.")

        val canStreamCopy = (format == "m4a" && detectedAudioMime == "audio/mp4a-latm") ||
            (format == "opus" && detectedAudioMime == "audio/opus")

        emitProgress(
            taskId = taskId,
            progress = 0.12,
            stage = "converting",
            message = if (canStreamCopy) "Extracting audio stream" else "Converting audio via FFmpeg",
        )

        var exitCode = runFfmpegExtraction(
            taskId = taskId,
            ffmpegRuntime = ffmpegRuntime,
            inputFile = inputFile,
            outputFile = outputAudioFile,
            format = format,
            streamCopy = canStreamCopy,
            totalDurationMs = sourceMetadata.durationMs,
        )

        if (exitCode != 0 && canStreamCopy && !cancelledTasks.contains(taskId)) {
            if (outputAudioFile.exists()) outputAudioFile.delete()
            exitCode = runFfmpegExtraction(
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

        if (exitCode != 0 || !outputAudioFile.exists() || outputAudioFile.length() == 0L) {
            cleanupPrefixedFiles(outDir, safePrefix)
            throw IllegalStateException("FFmpeg exited with code $exitCode while extracting audio.")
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
            message = "Audio extracted",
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

    private fun runFfmpegExtraction(
        taskId: String,
        ffmpegRuntime: FfmpegRuntime,
        inputFile: File,
        outputFile: File,
        format: String,
        streamCopy: Boolean,
        totalDurationMs: Long,
    ): Int {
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

        try {
            BufferedReader(InputStreamReader(process.inputStream)).use { reader ->
                var line: String? = reader.readLine()
                while (line != null) {
                    if (cancelledTasks.contains(taskId)) {
                        process.destroyForcibly()
                        break
                    }
                    if (totalDurationMs > 0L) {
                        val currentMs = parseFfmpegTimeMs(line)
                        if (currentMs != null) {
                            val now = System.currentTimeMillis()
                            if (now - lastEmitMs >= 150L) {
                                lastEmitMs = now
                                val ratio = (currentMs.toDouble() / totalDurationMs.toDouble()).coerceIn(0.0, 0.99)
                                val mappedProgress = 0.12 + (ratio * 0.85)
                                val elapsedSec = ((now - startWallTimeMs) / 1000.0).coerceAtLeast(0.1)
                                val etaSeconds = if (ratio > 0.02) {
                                    ((elapsedSec / ratio) - elapsedSec).toInt().coerceAtLeast(0)
                                } else {
                                    null
                                }
                                emitProgress(
                                    taskId = taskId,
                                    progress = mappedProgress.coerceIn(0.12, 0.98),
                                    stage = "converting",
                                    etaSeconds = etaSeconds,
                                    message = "Extracting audio track",
                                )
                            }
                        }
                    }
                    line = reader.readLine()
                }
            }
            return process.waitFor()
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

        if (isInitialized) {
            try {
                if (YoutubeDL.getInstance().destroyProcessById(taskId)) {
                    cancelled = true
                }
            } catch (e: Throwable) {
                Log.w(TAG, "destroyProcessById failed for $taskId", e)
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
            // Primary executable in youtubedl-android 0.18.1 (Android 10+ W^X compliant).
            File(nativeLibDir, "libffmpeg.so"),
            File(noBackupBase, "packages/ffmpeg/usr/bin/ffmpeg"),
            File(filesBase, "packages/ffmpeg/usr/bin/ffmpeg"),
        )

        val binary = candidates.firstOrNull { it.exists() && it.isFile } ?: return null
        if (!binary.canExecute()) {
            binary.setExecutable(true)
        }

        val libDirs = buildList {
            val noBackupFfmpegLib = File(noBackupBase, "packages/ffmpeg/usr/lib")
            if (noBackupFfmpegLib.exists()) add(noBackupFfmpegLib.absolutePath)
            val noBackupPythonLib = File(noBackupBase, "packages/python/usr/lib")
            if (noBackupPythonLib.exists()) add(noBackupPythonLib.absolutePath)
            val filesFfmpegLib = File(filesBase, "packages/ffmpeg/usr/lib")
            if (filesFfmpegLib.exists()) add(filesFfmpegLib.absolutePath)
            if (!nativeLibDir.isNullOrBlank()) add(nativeLibDir)
            System.getenv("LD_LIBRARY_PATH")?.takeIf { it.isNotBlank() }?.let { add(it) }
        }.distinct()

        return FfmpegRuntime(
            binary = binary,
            ldLibraryPath = libDirs.joinToString(File.pathSeparator),
        )
    }

    private fun detectFirstAudioMimeType(file: File): String? {
        val extractor = MediaExtractor()
        return try {
            extractor.setDataSource(file.absolutePath)
            for (index in 0 until extractor.trackCount) {
                val trackFormat = extractor.getTrackFormat(index)
                val mime = trackFormat.getString(MediaFormat.KEY_MIME)
                if (mime != null && mime.startsWith("audio/")) {
                    return mime.lowercase(Locale.ROOT)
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
            Log.w(TAG, "Unable to parse yt-dlp info.json", e)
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

    private data class MediaProbeMetadata(
        val title: String = "",
        val artist: String = "",
        val durationMs: Long = 0L,
    )

    private class TaskCancelledException : Exception("Extraction task cancelled")

    private class FileNotFoundExtractorException(message: String) : Exception(message)
}
