import 'package:flutter/foundation.dart';

/// Shared platform channel identifiers for the native Kotlin extractor bridge.
abstract final class ExtractorChannels {
  /// MethodChannel for extractor commands (`initEngine`, `extractFromUrl`, etc.).
  static const String methods = 'com.darkether.app/extractor/methods';

  /// EventChannel emitting live [ExtractionProgress] maps.
  static const String progress = 'com.darkether.app/extractor/progress';
}

/// Result status returned by `updateYtDlp()` on the native channel.
abstract final class YtDlpUpdateResult {
  static const String updated = 'UPDATED';
  static const String alreadyUpToDate = 'ALREADY_UP_TO_DATE';
  static const String error = 'ERROR';
}

/// Lifecycle stage reported by the native extraction EventChannel.
enum ExtractionStage {
  fetching('fetching'),
  downloading('downloading'),
  converting('converting'),
  done('done'),
  error('error');

  const ExtractionStage(this.wireValue);

  final String wireValue;

  static ExtractionStage fromWireValue(String? value) {
    return switch (value) {
      'fetching' => ExtractionStage.fetching,
      'downloading' => ExtractionStage.downloading,
      'converting' => ExtractionStage.converting,
      'done' => ExtractionStage.done,
      'error' => ExtractionStage.error,
      _ => ExtractionStage.fetching,
    };
  }
}

/// Progress event emitted over `com.darkether.app/extractor/progress`.
@immutable
class ExtractionProgress {
  const ExtractionProgress({
    required this.taskId,
    required this.progress,
    required this.stage,
    this.etaSeconds,
    this.message,
  });

  final String taskId;

  /// Normalized progress in the range `0.0` to `1.0`.
  final double progress;

  final ExtractionStage stage;
  final int? etaSeconds;
  final String? message;

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'taskId': taskId,
      'progress': progress,
      'stage': stage.wireValue,
      'etaSeconds': etaSeconds,
      'message': message,
    };
  }

  factory ExtractionProgress.fromMap(Map<Object?, Object?> map) {
    final rawProgress = map['progress'];
    final parsedProgress = switch (rawProgress) {
      num value => value.toDouble().clamp(0.0, 1.0),
      _ => 0.0,
    };

    return ExtractionProgress(
      taskId: (map['taskId'] as String?) ?? '',
      progress: parsedProgress,
      stage: ExtractionStage.fromWireValue(map['stage'] as String?),
      etaSeconds: (map['etaSeconds'] as num?)?.toInt(),
      message: map['message'] as String?,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ExtractionProgress &&
        other.taskId == taskId &&
        other.progress == progress &&
        other.stage == stage &&
        other.etaSeconds == etaSeconds &&
        other.message == message;
  }

  @override
  int get hashCode => Object.hash(taskId, progress, stage, etaSeconds, message);
}

/// Payload returned by native Kotlin extraction when an audio file is produced.
@immutable
class ExtractedTrackDto {
  const ExtractedTrackDto({
    required this.filePath,
    required this.title,
    required this.artist,
    required this.durationMs,
    this.artworkPath,
    required this.sourcePlatform,
    this.sourceUrl,
  });

  /// Temporary or destination file path produced by the native extractor.
  ///
  /// Callers MUST move/import into `MediaPathResolver` and persist only
  /// relative paths in SQLite.
  final String filePath;

  final String title;
  final String artist;
  final int durationMs;
  final String? artworkPath;

  /// One of `"youtube"`, `"tiktok"`, `"local_video"`, or `"local_audio"`.
  final String sourcePlatform;

  final String? sourceUrl;

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'filePath': filePath,
      'title': title,
      'artist': artist,
      'durationMs': durationMs,
      'artworkPath': artworkPath,
      'sourcePlatform': sourcePlatform,
      'sourceUrl': sourceUrl,
    };
  }

  factory ExtractedTrackDto.fromMap(Map<Object?, Object?> map) {
    return ExtractedTrackDto(
      filePath: (map['filePath'] as String?) ?? '',
      title: (map['title'] as String?) ?? 'Untitled',
      artist: (map['artist'] as String?) ?? '',
      durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
      artworkPath: map['artworkPath'] as String?,
      sourcePlatform: (map['sourcePlatform'] as String?) ?? 'local_audio',
      sourceUrl: map['sourceUrl'] as String?,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ExtractedTrackDto &&
        other.filePath == filePath &&
        other.title == title &&
        other.artist == artist &&
        other.durationMs == durationMs &&
        other.artworkPath == artworkPath &&
        other.sourcePlatform == sourcePlatform &&
        other.sourceUrl == sourceUrl;
  }

  @override
  int get hashCode => Object.hash(
        filePath,
        title,
        artist,
        durationMs,
        artworkPath,
        sourcePlatform,
        sourceUrl,
      );
}

/// Contract implemented in Wave 1A (AGENT-2) to bridge Flutter to Kotlin extraction.
abstract interface class ExtractorGateway {
  /// Broadcast stream of extraction progress updates across active tasks.
  Stream<ExtractionProgress> get progressStream;

  /// Initializes the native `youtubedl-android` + FFmpeg runtime.
  Future<bool> initEngine();

  /// Updates the embedded yt-dlp binary and returns one of [YtDlpUpdateResult].
  Future<String> updateYtDlp();

  /// Extracts audio from a YouTube or TikTok URL into [outputDir].
  Future<ExtractedTrackDto> extractFromUrl({
    required String url,
    required String outputDir,
    String format = 'm4a',
  });

  /// Extracts audio from a local gallery video at [inputPath] into [outputDir].
  Future<ExtractedTrackDto> extractFromLocalVideo({
    required String inputPath,
    required String outputDir,
    String format = 'm4a',
  });

  /// Requests cancellation of an in-flight extraction task.
  Future<bool> cancelTask({required String taskId});
}
