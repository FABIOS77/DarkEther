import 'package:flutter/foundation.dart';

/// Metadata stored at `manifest.json` inside every `.darkether` backup archive.
@immutable
class BackupManifest {
  const BackupManifest({
    this.schemaVersion = currentSchemaVersion,
    required this.appVersion,
    required this.exportedAt,
    required this.sha256Db,
    required this.trackCount,
    required this.playlistCount,
  });

  /// Current supported backup archive schema version.
  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final String appVersion;
  final DateTime exportedAt;

  /// Lowercase hex SHA-256 checksum of `db/darkether.db`.
  final String sha256Db;

  final int trackCount;
  final int playlistCount;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'schemaVersion': schemaVersion,
      'appVersion': appVersion,
      'exportedAt': exportedAt.toUtc().toIso8601String(),
      'sha256Db': sha256Db,
      'trackCount': trackCount,
      'playlistCount': playlistCount,
    };
  }

  factory BackupManifest.fromJson(Map<String, Object?> json) {
    final exportedRaw = json['exportedAt'] as String?;
    return BackupManifest(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ??
          currentSchemaVersion,
      appVersion: (json['appVersion'] as String?) ?? '0.0.0',
      exportedAt: exportedRaw != null
          ? DateTime.parse(exportedRaw).toUtc()
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      sha256Db: (json['sha256Db'] as String?) ?? '',
      trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
      playlistCount: (json['playlistCount'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupManifest &&
        other.schemaVersion == schemaVersion &&
        other.appVersion == appVersion &&
        other.exportedAt.toUtc().millisecondsSinceEpoch ==
            exportedAt.toUtc().millisecondsSinceEpoch &&
        other.sha256Db == sha256Db &&
        other.trackCount == trackCount &&
        other.playlistCount == playlistCount;
  }

  @override
  int get hashCode => Object.hash(
        schemaVersion,
        appVersion,
        exportedAt.toUtc().millisecondsSinceEpoch,
        sha256Db,
        trackCount,
        playlistCount,
      );
}

/// Summary returned after exporting a `.darkether` archive.
@immutable
class BackupExportResult {
  const BackupExportResult({
    required this.archivePath,
    required this.manifest,
    required this.sizeBytes,
  });

  final String archivePath;
  final BackupManifest manifest;
  final int sizeBytes;
}

/// Summary returned after restoring a `.darkether` archive.
@immutable
class BackupRestoreResult {
  const BackupRestoreResult({
    required this.manifest,
    required this.restoredTracks,
    required this.restoredPlaylists,
  });

  final BackupManifest manifest;
  final int restoredTracks;
  final int restoredPlaylists;
}

/// Contract implemented in Wave 1B (AGENT-5) for 1:1 `.darkether` backup and restore.
abstract interface class BackupService {
  /// Exports the database snapshot, preferences, and relative media into a `.darkether` archive.
  Future<BackupExportResult> exportBackup({required String destinationPath});

  /// Validates and reads `manifest.json` from a `.darkether` archive without mutating local state.
  Future<BackupManifest> inspectBackup({required String archivePath});

  /// Atomically restores a validated `.darkether` archive, replacing local DB, prefs, and media.
  Future<BackupRestoreResult> importBackup({required String archivePath});
}
