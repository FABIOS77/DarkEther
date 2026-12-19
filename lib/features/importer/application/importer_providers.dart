import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/features/importer/data/file_picker_adapter.dart';
import 'package:darkether/features/importer/data/kotlin_extractor_gateway.dart';
import 'package:darkether/features/importer/data/local_audio_importer.dart';
import 'package:darkether/features/importer/domain/import_models.dart';

/// Concrete [KotlinExtractorGateway] provider for Wave 1A/Wave 2 DI wiring.
final kotlinExtractorGatewayProvider = Provider<KotlinExtractorGateway>((ref) {
  return KotlinExtractorGateway();
});

/// Convenience override binding Wave 0's [extractorGatewayProvider] slot to
/// [kotlinExtractorGatewayProvider] in `ProviderScope.overrides`.
final kotlinExtractorGatewayOverride = extractorGatewayProvider.overrideWith(
  (ref) => ref.watch(kotlinExtractorGatewayProvider),
);

/// Provides the local file picker abstraction for audio & gallery `.mp4` imports.
final localFilePickerProvider = Provider<LocalFilePicker>((ref) {
  return const FilePickerAdapter();
});

/// Provides [LocalAudioImporter] wired to the shared DB, path resolver, and extractor.
final localAudioImporterProvider = Provider<LocalAudioImporter>((ref) {
  return LocalAudioImporter(
    extractorGateway: ref.watch(extractorGatewayProvider),
    database: ref.watch(darkEtherDatabaseProvider),
    pathResolver: ref.watch(mediaPathResolverProvider),
    filePicker: ref.watch(localFilePickerProvider),
  );
});

/// Exposes live extraction progress events emitted over the native EventChannel.
final extractionProgressStreamProvider =
    StreamProvider<ExtractionProgress>((ref) {
  return ref.watch(extractorGatewayProvider).progressStream;
});

/// Manages the download/extraction queue and native engine lifecycle.
final importerQueueProvider =
    NotifierProvider<ImporterQueueNotifier, ImporterQueueState>(
  ImporterQueueNotifier.new,
);

/// Manages on-device `yt-dlp` binary updates without rebuilding the APK.
final ytDlpUpdateProvider =
    NotifierProvider<YtDlpUpdateNotifier, YtDlpUpdateState>(
  YtDlpUpdateNotifier.new,
);

class ImporterQueueNotifier extends Notifier<ImporterQueueState> {
  static const Uuid _uuid = Uuid();

  StreamSubscription<ExtractionProgress>? _progressSubscription;
  Future<void> _queueTail = Future<void>.value();

  @override
  ImporterQueueState build() {
    final gateway = ref.watch(extractorGatewayProvider);
    _progressSubscription?.cancel();
    _progressSubscription = gateway.progressStream.listen(_handleProgressEvent);
    _queueTail = Future<void>.value();

    ref.onDispose(() {
      _progressSubscription?.cancel();
      _progressSubscription = null;
    });

    return const ImporterQueueState();
  }

  /// Runs [action] strictly in queue order and guarantees the turn is always
  /// released in `finally` even when an extraction throws or is cancelled.
  Future<T> _runSerialized<T>(Future<T> Function() action) {
    final previousTurn = _queueTail;
    final turnDone = Completer<void>();
    _queueTail = turnDone.future;

    return () async {
      try {
        await previousTurn;
      } catch (_) {
        // Prior failures must never stall subsequent queued items.
      }
      try {
        return await action();
      } finally {
        if (!turnDone.isCompleted) {
          turnDone.complete();
        }
      }
    }();
  }

  /// Initializes the native `youtubedl-android` + FFmpeg runtime idempotently.
  ///
  /// Resets `engineInitialized` to `false` on error so subsequent retries can
  /// recover cleanly without getting stuck.
  Future<bool> ensureEngineInitialized() async {
    if (state.engineInitialized) return true;
    try {
      final initialized = await ref.read(extractorGatewayProvider).initEngine();
      state = state.copyWith(engineInitialized: initialized);
      return initialized;
    } catch (_) {
      state = state.copyWith(engineInitialized: false);
      rethrow;
    }
  }

  /// Enqueues and executes a YouTube or TikTok URL audio extraction.
  Future<Track?> enqueueUrl({
    required String url,
    String format = 'm4a',
    String? playlistId,
    String category = '',
    String genre = '',
  }) async {
    final trimmedUrl = url.trim();
    final sourceType =
        SupportedMediaFormats.detectSupportedRemotePlatform(trimmedUrl) ??
            TrackSourceType.youtube;
    final taskId = _uuid.v4();

    _upsertTask(
      ImportTaskItem(
        taskId: taskId,
        label: trimmedUrl,
        sourceType: sourceType,
        status: ImportTaskStatus.queued,
        progress: 0.0,
        message: 'En cola de extracción...',
        sourceUrl: trimmedUrl,
        targetPlaylistId: playlistId,
        createdAt: DateTime.now().toUtc(),
      ),
    );

    return _runSerialized<Track?>(() async {
      final current = state.findById(taskId);
      if (current == null || current.status == ImportTaskStatus.cancelled) {
        return null;
      }

      _upsertTask(
        current.copyWith(
          status: ImportTaskStatus.fetching,
          progress: 0.05,
          message: 'Preparando extracción...',
        ),
      );

      try {
        final initialized = await ensureEngineInitialized();
        if (!initialized) {
          _markFailed(
            taskId,
            'El motor extractor no pudo inicializarse. Intenta nuevamente.',
          );
          return null;
        }
        final track = await ref.read(localAudioImporterProvider).importFromUrl(
              url: trimmedUrl,
              format: format,
              playlistId: playlistId,
              category: category,
              genre: genre,
              taskId: taskId,
            );
        _markCompleted(taskId, track);
        return track;
      } on ImporterException catch (error) {
        if (error.isCancelled) {
          _markCancelled(taskId, error.message);
        } else {
          _markFailed(taskId, error.message);
        }
        return null;
      } catch (error) {
        _markFailed(taskId, error.toString());
        return null;
      }
    });
  }

  /// Enqueues and imports a local audio file (`.mp3`/`.m4a`/`.wav`/`.flac`)
  /// or local `.mp4`/`.mov` gallery video.
  ///
  /// Local `.mp4` videos with AAC audio run via Android's native `MediaExtractor`
  /// + `MediaMuxer` fast path without requiring `YoutubeDL` initialization.
  Future<Track?> enqueueLocalFile({
    required String filePath,
    String format = 'm4a',
    String? playlistId,
    String category = '',
    String genre = '',
  }) async {
    final isVideo = SupportedMediaFormats.isSupportedVideo(filePath);
    final taskId = _uuid.v4();

    _upsertTask(
      ImportTaskItem(
        taskId: taskId,
        label: p.basename(filePath),
        sourceType:
            isVideo ? TrackSourceType.localVideo : TrackSourceType.localAudio,
        status: ImportTaskStatus.queued,
        progress: 0.0,
        message: 'En cola de importación...',
        targetPlaylistId: playlistId,
        createdAt: DateTime.now().toUtc(),
      ),
    );

    return _runSerialized<Track?>(() async {
      final current = state.findById(taskId);
      if (current == null || current.status == ImportTaskStatus.cancelled) {
        return null;
      }

      _upsertTask(
        current.copyWith(
          status:
              isVideo ? ImportTaskStatus.converting : ImportTaskStatus.saving,
          progress: isVideo ? 0.05 : 0.25,
          message: isVideo
              ? 'Extrayendo audio del video local...'
              : 'Copiando archivo de audio...',
        ),
      );

      try {
        final track = await ref.read(localAudioImporterProvider).importLocalFile(
              sourcePath: filePath,
              format: format,
              playlistId: playlistId,
              category: category,
              genre: genre,
              taskId: taskId,
            );
        _markCompleted(taskId, track);
        return track;
      } on ImporterException catch (error) {
        if (error.isCancelled) {
          _markCancelled(taskId, error.message);
        } else {
          _markFailed(taskId, error.message);
        }
        return null;
      } catch (error) {
        _markFailed(taskId, error.toString());
        return null;
      }
    });
  }

  /// Opens the file picker and enqueues every selected supported audio/video file.
  Future<List<Track>> pickAndEnqueueFiles({
    String format = 'm4a',
    String? playlistId,
    String category = '',
    String genre = '',
    bool allowMultiple = true,
  }) async {
    final selectedPaths = await ref
        .read(localFilePickerProvider)
        .pickSupportedMediaFiles(allowMultiple: allowMultiple);

    if (selectedPaths.isEmpty) {
      return const <Track>[];
    }

    // Enqueue all selected files immediately so they appear in the queue right away,
    // while executing sequentially with guaranteed recovery if any file fails.
    final futures = <Future<Track?>>[
      for (final path in selectedPaths)
        enqueueLocalFile(
          filePath: path,
          format: format,
          playlistId: playlistId,
          category: category,
          genre: genre,
        ),
    ];

    final results = await Future.wait(futures);
    return results.whereType<Track>().toList(growable: false);
  }

  /// Cancels an active or queued extraction job by [taskId].
  Future<bool> cancelTask(String taskId) async {
    final existing = state.findById(taskId);
    if (existing != null && existing.status == ImportTaskStatus.queued) {
      _markCancelled(taskId, 'Extracción cancelada');
      return true;
    }

    final cancelled =
        await ref.read(extractorGatewayProvider).cancelTask(taskId: taskId);
    if (cancelled) {
      _markCancelled(taskId, 'Extracción cancelada');
    }
    return cancelled;
  }

  /// Clears completed, failed, and cancelled items from the queue.
  void clearFinished() {
    state = state.copyWith(
      tasks: state.tasks
          .where((task) => !task.status.isTerminal)
          .toList(growable: false),
    );
  }

  void _handleProgressEvent(ExtractionProgress event) {
    final existing = state.findById(event.taskId);
    if (existing == null || existing.status.isTerminal) return;

    final mappedStatus = switch (event.stage) {
      ExtractionStage.fetching => ImportTaskStatus.fetching,
      ExtractionStage.downloading => ImportTaskStatus.downloading,
      ExtractionStage.converting => ImportTaskStatus.converting,
      ExtractionStage.done => ImportTaskStatus.saving,
      ExtractionStage.error => ImportTaskStatus.failed,
    };

    _upsertTask(
      existing.copyWith(
        status: mappedStatus,
        progress: event.progress,
        etaSeconds: event.etaSeconds,
        clearEta: event.etaSeconds == null,
        message: event.message,
      ),
    );
  }

  void _markCompleted(String taskId, Track track) {
    final existing = state.findById(taskId);
    if (existing == null) return;
    _upsertTask(
      existing.copyWith(
        label: track.title,
        status: ImportTaskStatus.completed,
        progress: 1.0,
        clearEta: true,
        message: 'Listo para reproducir',
        importedTrack: track,
        clearError: true,
      ),
    );
  }

  void _markCancelled(String taskId, String message) {
    final existing = state.findById(taskId);
    if (existing == null) return;
    _upsertTask(
      existing.copyWith(
        status: ImportTaskStatus.cancelled,
        clearEta: true,
        message: message,
      ),
    );
  }

  void _markFailed(String taskId, String errorMessage) {
    final existing = state.findById(taskId);
    if (existing == null) return;
    _upsertTask(
      existing.copyWith(
        status: ImportTaskStatus.failed,
        clearEta: true,
        errorMessage: errorMessage,
      ),
    );
  }

  void _upsertTask(ImportTaskItem item) {
    final updated = <ImportTaskItem>[...state.tasks];
    final index = updated.indexWhere((task) => task.taskId == item.taskId);
    if (index >= 0) {
      updated[index] = item;
    } else {
      updated.insert(0, item);
    }
    state = state.copyWith(tasks: List<ImportTaskItem>.unmodifiable(updated));
  }
}

class YtDlpUpdateNotifier extends Notifier<YtDlpUpdateState> {
  bool _disposed = false;

  @override
  YtDlpUpdateState build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
    });
    unawaited(_loadInstalledVersion());
    return const YtDlpUpdateState();
  }

  Future<void> _loadInstalledVersion() async {
    final version = await _readInstalledVersion();
    if (_disposed || version == null) return;
    state = state.copyWith(installedVersion: version);
  }

  Future<String?> _readInstalledVersion() async {
    final gateway = ref.read(extractorGatewayProvider);
    if (gateway is KotlinExtractorGateway) {
      return gateway.getYtDlpVersion();
    }
    return null;
  }

  /// Checks and updates the on-device `yt-dlp` binary (NIGHTLY -> STABLE),
  /// refreshing [YtDlpUpdateState.installedVersion] afterwards.
  Future<String> checkAndUpdate() async {
    if (state.isUpdating) return YtDlpUpdateResult.alreadyUpToDate;

    state = state.copyWith(
      status: YtDlpUpdateStatus.updating,
      message: 'Actualizando motor yt-dlp (canal nightly)...',
    );

    final result = await ref.read(extractorGatewayProvider).updateYtDlp();
    final version = await _readInstalledVersion() ?? state.installedVersion;
    final checkedAt = DateTime.now().toUtc();

    if (!_disposed) {
      state = switch (result) {
        YtDlpUpdateResult.updated => YtDlpUpdateState(
            status: YtDlpUpdateStatus.updated,
            message: version != null
                ? 'yt-dlp actualizado correctamente ($version).'
                : 'yt-dlp actualizado correctamente.',
            installedVersion: version,
            lastCheckedAt: checkedAt,
          ),
        YtDlpUpdateResult.alreadyUpToDate => YtDlpUpdateState(
            status: YtDlpUpdateStatus.alreadyUpToDate,
            message: version != null
                ? 'yt-dlp ya está actualizado ($version).'
                : 'yt-dlp ya está en la última versión.',
            installedVersion: version,
            lastCheckedAt: checkedAt,
          ),
        _ => YtDlpUpdateState(
            status: YtDlpUpdateStatus.error,
            message: 'No se pudo actualizar yt-dlp. Verifica tu conexión.',
            installedVersion: version,
            lastCheckedAt: checkedAt,
          ),
      };
    }

    return result;
  }
}
