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

  @override
  ImporterQueueState build() {
    final gateway = ref.watch(extractorGatewayProvider);
    _progressSubscription?.cancel();
    _progressSubscription = gateway.progressStream.listen(_handleProgressEvent);

    ref.onDispose(() {
      _progressSubscription?.cancel();
      _progressSubscription = null;
    });

    return const ImporterQueueState();
  }

  /// Initializes the native `youtubedl-android` + FFmpeg runtime idempotently.
  Future<bool> ensureEngineInitialized() async {
    if (state.engineInitialized) return true;
    final initialized = await ref.read(extractorGatewayProvider).initEngine();
    state = state.copyWith(engineInitialized: initialized);
    return initialized;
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
        status: ImportTaskStatus.fetching,
        progress: 0.0,
        sourceUrl: trimmedUrl,
        targetPlaylistId: playlistId,
        createdAt: DateTime.now().toUtc(),
      ),
    );

    try {
      await ensureEngineInitialized();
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
  }

  /// Enqueues and imports a local audio file (`.mp3`/`.m4a`/`.wav`/`.flac`)
  /// or local `.mp4` gallery video.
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
        status: isVideo ? ImportTaskStatus.converting : ImportTaskStatus.saving,
        progress: isVideo ? 0.0 : 0.25,
        targetPlaylistId: playlistId,
        createdAt: DateTime.now().toUtc(),
      ),
    );

    try {
      if (isVideo) {
        await ensureEngineInitialized();
      }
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

    final imported = <Track>[];
    for (final path in selectedPaths) {
      final track = await enqueueLocalFile(
        filePath: path,
        format: format,
        playlistId: playlistId,
        category: category,
        genre: genre,
      );
      if (track != null) {
        imported.add(track);
      }
    }
    return imported;
  }

  /// Cancels an active native extraction job by [taskId].
  Future<bool> cancelTask(String taskId) async {
    final cancelled =
        await ref.read(extractorGatewayProvider).cancelTask(taskId: taskId);
    if (cancelled) {
      _markCancelled(taskId, 'Extraction cancelled');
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
  @override
  YtDlpUpdateState build() => const YtDlpUpdateState();

  /// Checks and updates the on-device `yt-dlp` binary, returning the raw status.
  Future<String> checkAndUpdate() async {
    if (state.isUpdating) return YtDlpUpdateResult.alreadyUpToDate;

    state = state.copyWith(
      status: YtDlpUpdateStatus.updating,
      message: 'Checking for yt-dlp updates...',
    );

    final result = await ref.read(extractorGatewayProvider).updateYtDlp();
    final checkedAt = DateTime.now().toUtc();

    state = switch (result) {
      YtDlpUpdateResult.updated => YtDlpUpdateState(
          status: YtDlpUpdateStatus.updated,
          message: 'yt-dlp updated successfully.',
          lastCheckedAt: checkedAt,
        ),
      YtDlpUpdateResult.alreadyUpToDate => YtDlpUpdateState(
          status: YtDlpUpdateStatus.alreadyUpToDate,
          message: 'yt-dlp is already up to date.',
          lastCheckedAt: checkedAt,
        ),
      _ => YtDlpUpdateState(
          status: YtDlpUpdateStatus.error,
          message: 'Unable to update yt-dlp.',
          lastCheckedAt: checkedAt,
        ),
    };

    return result;
  }
}
