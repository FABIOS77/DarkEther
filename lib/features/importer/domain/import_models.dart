import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'package:darkether/core/models/track.dart';

/// Supported media formats and remote URL validation for DarkEther's importer.
abstract final class SupportedMediaFormats {
  static const Set<String> audioExtensions = <String>{
    'mp3',
    'm4a',
    'wav',
    'flac',
  };

  static const Set<String> videoExtensions = <String>{'mp4', 'mov'};

  static const Set<String> allExtensions = <String>{
    ...audioExtensions,
    ...videoExtensions,
  };

  static const Set<String> outputAudioFormats = <String>{
    'm4a',
    'mp3',
    'opus',
    'wav',
    'flac',
  };

  static const Set<String> _youtubeHosts = <String>{
    'youtube.com',
    'www.youtube.com',
    'm.youtube.com',
    'music.youtube.com',
    'youtu.be',
  };

  static const Set<String> _tiktokHosts = <String>{
    'tiktok.com',
    'www.tiktok.com',
    'm.tiktok.com',
    'vm.tiktok.com',
    'vt.tiktok.com',
  };

  /// Returns the normalized lowercase extension without leading dot, or empty string.
  static String extensionOf(String filePath) {
    final ext = p.extension(filePath).trim().toLowerCase();
    return ext.startsWith('.') ? ext.substring(1) : ext;
  }

  static bool isSupportedAudio(String filePath) {
    return audioExtensions.contains(extensionOf(filePath));
  }

  static bool isSupportedVideo(String filePath) {
    return videoExtensions.contains(extensionOf(filePath));
  }

  static bool isSupportedFile(String filePath) {
    return allExtensions.contains(extensionOf(filePath));
  }

  /// Normalizes a requested output audio format, defaulting to `m4a`.
  static String sanitizeOutputFormat(String? format) {
    final cleaned = (format ?? '').trim().toLowerCase().replaceFirst(
          RegExp(r'^\.+'),
          '',
        );
    return outputAudioFormats.contains(cleaned) ? cleaned : 'm4a';
  }

  /// Detects whether [rawUrl] is a supported YouTube or TikTok http(s) URL.
  static TrackSourceType? detectSupportedRemotePlatform(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;

    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;

    final host = uri.host.toLowerCase();
    if (_youtubeHosts.contains(host) || host.endsWith('.youtube.com')) {
      return TrackSourceType.youtube;
    }
    if (_tiktokHosts.contains(host) || host.endsWith('.tiktok.com')) {
      return TrackSourceType.tiktok;
    }
    return null;
  }

  static bool isValidRemoteUrl(String rawUrl) {
    return detectSupportedRemotePlatform(rawUrl) != null;
  }
}

/// Stable error codes emitted by the Kotlin extractor bridge and Dart importer.
abstract final class ImporterErrorCode {
  static const String invalidArguments = 'INVALID_ARGUMENTS';
  static const String invalidUrl = 'INVALID_URL';
  static const String unsupportedFormat = 'UNSUPPORTED_FORMAT';
  static const String fileNotFound = 'FILE_NOT_FOUND';
  static const String initFailed = 'INIT_FAILED';
  static const String extractionFailed = 'EXTRACTION_FAILED';
  static const String cancelled = 'CANCELLED';
  static const String unknown = 'UNKNOWN';
}

/// Typed exception thrown by the importer data and application layers.
@immutable
class ImporterException implements Exception {
  const ImporterException({
    required this.code,
    required this.message,
    this.details,
  });

  final String code;
  final String message;
  final Object? details;

  bool get isCancelled => code == ImporterErrorCode.cancelled;

  @override
  String toString() => 'ImporterException($code): $message';
}

/// Lifecycle state of an item in the importer download/extraction queue.
enum ImportTaskStatus {
  queued,
  fetching,
  downloading,
  converting,
  saving,
  completed,
  cancelled,
  failed;

  bool get isTerminal =>
      this == ImportTaskStatus.completed ||
      this == ImportTaskStatus.cancelled ||
      this == ImportTaskStatus.failed;
}

/// Immutable state representation of an import/extraction job in the queue.
@immutable
class ImportTaskItem {
  const ImportTaskItem({
    required this.taskId,
    required this.label,
    required this.sourceType,
    this.status = ImportTaskStatus.queued,
    this.progress = 0.0,
    this.etaSeconds,
    this.message,
    this.sourceUrl,
    this.targetPlaylistId,
    this.importedTrack,
    this.errorMessage,
    required this.createdAt,
  });

  final String taskId;
  final String label;
  final TrackSourceType sourceType;
  final ImportTaskStatus status;

  /// Normalized progress in `0.0..1.0`.
  final double progress;

  final int? etaSeconds;
  final String? message;
  final String? sourceUrl;
  final String? targetPlaylistId;
  final Track? importedTrack;
  final String? errorMessage;
  final DateTime createdAt;

  ImportTaskItem copyWith({
    String? label,
    TrackSourceType? sourceType,
    ImportTaskStatus? status,
    double? progress,
    int? etaSeconds,
    bool clearEta = false,
    String? message,
    bool clearMessage = false,
    Track? importedTrack,
    String? errorMessage,
    bool clearError = false,
  }) {
    return ImportTaskItem(
      taskId: taskId,
      label: label ?? this.label,
      sourceType: sourceType ?? this.sourceType,
      status: status ?? this.status,
      progress: (progress ?? this.progress).clamp(0.0, 1.0),
      etaSeconds: clearEta ? null : (etaSeconds ?? this.etaSeconds),
      message: clearMessage ? null : (message ?? this.message),
      sourceUrl: sourceUrl,
      targetPlaylistId: targetPlaylistId,
      importedTrack: importedTrack ?? this.importedTrack,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      createdAt: createdAt,
    );
  }
}

/// Aggregated queue state exposed via Riverpod to Wave 1B UI (AGENT-4).
@immutable
class ImporterQueueState {
  const ImporterQueueState({
    this.engineInitialized = false,
    this.tasks = const <ImportTaskItem>[],
  });

  final bool engineInitialized;
  final List<ImportTaskItem> tasks;

  List<ImportTaskItem> get activeTasks =>
      tasks.where((task) => !task.status.isTerminal).toList(growable: false);

  bool get hasActiveTasks => tasks.any((task) => !task.status.isTerminal);

  ImportTaskItem? findById(String taskId) {
    for (final task in tasks) {
      if (task.taskId == taskId) return task;
    }
    return null;
  }

  ImporterQueueState copyWith({
    bool? engineInitialized,
    List<ImportTaskItem>? tasks,
  }) {
    return ImporterQueueState(
      engineInitialized: engineInitialized ?? this.engineInitialized,
      tasks: tasks ?? this.tasks,
    );
  }
}

/// Status for on-device `yt-dlp` binary updates.
enum YtDlpUpdateStatus {
  idle,
  updating,
  updated,
  alreadyUpToDate,
  error,
}

/// State exposed by the `yt-dlp` updater Riverpod notifier.
@immutable
class YtDlpUpdateState {
  const YtDlpUpdateState({
    this.status = YtDlpUpdateStatus.idle,
    this.message,
    this.installedVersion,
    this.lastCheckedAt,
  });

  final YtDlpUpdateStatus status;
  final String? message;
  final String? installedVersion;
  final DateTime? lastCheckedAt;

  bool get isUpdating => status == YtDlpUpdateStatus.updating;

  YtDlpUpdateState copyWith({
    YtDlpUpdateStatus? status,
    String? message,
    bool clearMessage = false,
    String? installedVersion,
    DateTime? lastCheckedAt,
  }) {
    return YtDlpUpdateState(
      status: status ?? this.status,
      message: clearMessage ? null : (message ?? this.message),
      installedVersion: installedVersion ?? this.installedVersion,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
    );
  }
}
