import 'package:flutter/foundation.dart';

import 'package:darkether/core/contracts/backup_service.dart';

export 'package:darkether/core/storage/media_file_garbage_collector.dart'
    show OrphanCleanupResult;

/// Error categories raised during `.darkether` backup export, inspection, or restore.
enum BackupErrorCode {
  archiveNotFound,
  invalidArchive,
  unsafePath,
  missingManifest,
  unsupportedSchemaVersion,
  missingDatabase,
  missingBundlePayload,
  playlistNotFound,
  checksumMismatch,
  corruptDatabase,
  invalidPreferences,
  swapFailedRolledBack,
  swapAndRollbackFailed,
  ioError,
}

/// Structured exception thrown by [DarkEtherBackupService] when backup or restore fails.
class BackupException implements Exception {
  const BackupException(
    this.code,
    this.message, {
    this.cause,
  });

  final BackupErrorCode code;
  final String message;
  final Object? cause;

  @override
  String toString() {
    final base = 'BackupException(${code.name}): $message';
    if (cause == null) return base;
    return '$base [cause: $cause]';
  }
}

/// Lifecycle stage of an in-flight backup export or restore operation.
enum BackupStage {
  idle,
  preparing,
  snapshottingDatabase,
  exportingPreferences,
  hashingDatabase,
  packagingArchive,
  extractingToStaging,
  validatingArchive,
  verifyingDatabase,
  mergingData,
  swappingFiles,
  restoringPreferences,
  rollingBack,
  completed,
  failed,
}

/// Strategy when importing a `playlist_bundle` whose name already exists locally.
enum PlaylistMergeStrategy {
  /// Creates a new playlist named `<Name> (Importada)` (or `(2)`, etc.).
  createIfNameExists,

  /// Appends only missing tracks to the end of the existing playlist.
  appendToExisting,
}

/// Mode chosen by the user when importing a `full_backup` archive.
enum BackupImportMode {
  /// Non-destructive merge: preserves all existing playlists, tracks, and media.
  merge,

  /// Atomic 1:1 replacement with automatic rollback on failure.
  replaceAll,
}

/// Direction of a backup operation.
enum BackupOperationKind {
  export,
  import,
  inspect,
}

/// Granular progress snapshot emitted while exporting or importing a `.darkether` archive.
@immutable
class BackupProgress {
  const BackupProgress({
    required this.operation,
    required this.stage,
    required this.progress,
    required this.message,
    this.processedFiles = 0,
    this.totalFiles = 0,
    this.processedBytes = 0,
    this.totalBytes = 0,
  });

  final BackupOperationKind operation;
  final BackupStage stage;

  /// Normalized progress in the closed interval `[0.0, 1.0]`.
  final double progress;

  final String message;
  final int processedFiles;
  final int totalFiles;
  final int processedBytes;
  final int totalBytes;

  double get clampedProgress => progress.clamp(0.0, 1.0).toDouble();

  int get percentage => (clampedProgress * 100).round();

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupProgress &&
        other.operation == operation &&
        other.stage == stage &&
        other.progress == progress &&
        other.message == message &&
        other.processedFiles == processedFiles &&
        other.totalFiles == totalFiles &&
        other.processedBytes == processedBytes &&
        other.totalBytes == totalBytes;
  }

  @override
  int get hashCode => Object.hash(
        operation,
        stage,
        progress,
        message,
        processedFiles,
        totalFiles,
        processedBytes,
        totalBytes,
      );
}

/// Callback invoked with real-time [BackupProgress] updates.
typedef BackupProgressCallback = void Function(BackupProgress progress);

/// Storage usage and last-backup metadata displayed in [BackupSection].
@immutable
class BackupStorageMetrics {
  const BackupStorageMetrics({
    required this.audioBytes,
    required this.artworkBytes,
    required this.databaseBytes,
    required this.audioFileCount,
    required this.artworkFileCount,
    required this.trackCount,
    required this.playlistCount,
    this.lastBackupAt,
    this.lastBackupSizeBytes,
    this.lastBackupFileName,
  });

  final int audioBytes;
  final int artworkBytes;
  final int databaseBytes;
  final int audioFileCount;
  final int artworkFileCount;
  final int trackCount;
  final int playlistCount;
  final DateTime? lastBackupAt;
  final int? lastBackupSizeBytes;
  final String? lastBackupFileName;

  int get totalBytes => audioBytes + artworkBytes + databaseBytes;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupStorageMetrics &&
        other.audioBytes == audioBytes &&
        other.artworkBytes == artworkBytes &&
        other.databaseBytes == databaseBytes &&
        other.audioFileCount == audioFileCount &&
        other.artworkFileCount == artworkFileCount &&
        other.trackCount == trackCount &&
        other.playlistCount == playlistCount &&
        other.lastBackupAt?.toUtc().millisecondsSinceEpoch ==
            lastBackupAt?.toUtc().millisecondsSinceEpoch &&
        other.lastBackupSizeBytes == lastBackupSizeBytes &&
        other.lastBackupFileName == lastBackupFileName;
  }

  @override
  int get hashCode => Object.hash(
        audioBytes,
        artworkBytes,
        databaseBytes,
        audioFileCount,
        artworkFileCount,
        trackCount,
        playlistCount,
        lastBackupAt?.toUtc().millisecondsSinceEpoch,
        lastBackupSizeBytes,
        lastBackupFileName,
      );
}

/// Detailed restore summary returned alongside [BackupRestoreResult] for UI & hot-reload.
@immutable
class BackupImportSummary {
  const BackupImportSummary({
    required this.result,
    required this.restoredAudioFiles,
    required this.restoredArtworkFiles,
    required this.restoredPreferencesCount,
    required this.totalArchiveBytes,
  });

  final BackupRestoreResult result;
  final int restoredAudioFiles;
  final int restoredArtworkFiles;
  final int restoredPreferencesCount;
  final int totalArchiveBytes;
}

/// Detailed non-destructive merge summary returned by `mergePlaylistBundle`
/// and `mergeFullBackup`.
@immutable
class BackupMergeSummary {
  const BackupMergeSummary({
    required this.manifest,
    required this.addedTracks,
    required this.reusedTracks,
    required this.addedPlaylists,
    required this.updatedPlaylists,
    required this.copiedAudioFiles,
    required this.copiedArtworkFiles,
    required this.totalArchiveBytes,
    this.targetPlaylistId,
    this.targetPlaylistName,
  });

  final BackupManifest manifest;
  final int addedTracks;
  final int reusedTracks;
  final int addedPlaylists;
  final int updatedPlaylists;
  final int copiedAudioFiles;
  final int copiedArtworkFiles;
  final int totalArchiveBytes;
  final String? targetPlaylistId;
  final String? targetPlaylistName;

  int get totalProcessedTracks => addedTracks + reusedTracks;

  int get totalAffectedPlaylists => addedPlaylists + updatedPlaylists;

  /// Converts into [BackupImportSummary] so shared hot-reload callbacks stay uniform.
  BackupImportSummary toImportSummary() {
    return BackupImportSummary(
      result: BackupRestoreResult(
        manifest: manifest,
        restoredTracks: totalProcessedTracks,
        restoredPlaylists: totalAffectedPlaylists,
      ),
      restoredAudioFiles: copiedAudioFiles,
      restoredArtworkFiles: copiedArtworkFiles,
      restoredPreferencesCount: 0,
      totalArchiveBytes: totalArchiveBytes,
    );
  }
}

/// Canonical `SharedPreferences` keys used to persist backup metadata (never absolute paths).
abstract final class BackupPreferenceKeys {
  static const String lastExportedAt = 'darkether_backup_last_exported_at';
  static const String lastExportSizeBytes =
      'darkether_backup_last_export_size_bytes';
  static const String lastExportFileName =
      'darkether_backup_last_export_file_name';
}

/// Utility for formatting byte sizes consistently in backup UI and diagnostics.
String formatBackupBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex++;
  }
  if (unitIndex == 0) {
    return '${value.toInt()} ${units[unitIndex]}';
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unitIndex]}';
}
