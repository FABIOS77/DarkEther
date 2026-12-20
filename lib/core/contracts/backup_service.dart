import 'package:flutter/foundation.dart';

/// Archive payload kind stored inside a `.darkether` container.
enum DarkEtherArchiveKind {
  fullBackup('full_backup'),
  playlistBundle('playlist_bundle');

  const DarkEtherArchiveKind(this.wireValue);

  /// Stable serialized identifier persisted in `manifest.json`.
  final String wireValue;

  /// Parses [value], defaulting to [DarkEtherArchiveKind.fullBackup] for full
  /// backward compatibility with v1 manifests that omit `kind`.
  static DarkEtherArchiveKind fromWireValue(String? value) {
    return switch (value?.trim().toLowerCase()) {
      'playlist_bundle' => DarkEtherArchiveKind.playlistBundle,
      'full_backup' || null || '' => DarkEtherArchiveKind.fullBackup,
      _ => DarkEtherArchiveKind.fullBackup,
    };
  }
}

/// Metadata stored at `manifest.json` inside every `.darkether` backup archive.
@immutable
class BackupManifest {
  const BackupManifest({
    this.schemaVersion = currentSchemaVersion,
    this.kind = DarkEtherArchiveKind.fullBackup,
    required this.appVersion,
    required this.exportedAt,
    required this.sha256Db,
    required this.trackCount,
    required this.playlistCount,
    this.playlistName,
    this.playlistCategory,
    this.playlistStyle,
  });

  /// Current supported backup archive schema version.
  static const int currentSchemaVersion = 1;

  final int schemaVersion;

  /// Distinguishes a full 1:1 backup from an individual shared playlist bundle.
  final DarkEtherArchiveKind kind;

  final String appVersion;
  final DateTime exportedAt;

  /// Lowercase hex SHA-256 checksum of `db/darkether.db` (for [fullBackup]) or
  /// `playlist/bundle.json` (for [playlistBundle]).
  final String sha256Db;

  final int trackCount;
  final int playlistCount;

  /// Optional metadata populated when [kind] is [DarkEtherArchiveKind.playlistBundle].
  final String? playlistName;
  final String? playlistCategory;
  final String? playlistStyle;

  bool get isPlaylistBundle => kind == DarkEtherArchiveKind.playlistBundle;

  bool get isFullBackup => kind == DarkEtherArchiveKind.fullBackup;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'schemaVersion': schemaVersion,
      'kind': kind.wireValue,
      'appVersion': appVersion,
      'exportedAt': exportedAt.toUtc().toIso8601String(),
      'sha256Db': sha256Db,
      if (isPlaylistBundle) 'sha256Payload': sha256Db,
      'trackCount': trackCount,
      'playlistCount': playlistCount,
      if (playlistName != null) 'playlistName': playlistName,
      if (playlistCategory != null) 'playlistCategory': playlistCategory,
      if (playlistStyle != null) 'playlistStyle': playlistStyle,
    };
  }

  factory BackupManifest.fromJson(Map<String, Object?> json) {
    final exportedRaw = json['exportedAt'] as String?;
    final rawSha = (json['sha256Db'] as String?) ??
        (json['sha256Payload'] as String?) ??
        '';
    final rawName = json['playlistName'] as String?;
    final rawCategory = json['playlistCategory'] as String?;
    final rawStyle = json['playlistStyle'] as String?;

    return BackupManifest(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ??
          currentSchemaVersion,
      kind: DarkEtherArchiveKind.fromWireValue(json['kind'] as String?),
      appVersion: (json['appVersion'] as String?) ?? '0.0.0',
      exportedAt: exportedRaw != null
          ? DateTime.parse(exportedRaw).toUtc()
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      sha256Db: rawSha,
      trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
      playlistCount: (json['playlistCount'] as num?)?.toInt() ?? 0,
      playlistName:
          rawName != null && rawName.trim().isNotEmpty ? rawName.trim() : null,
      playlistCategory: rawCategory != null && rawCategory.trim().isNotEmpty
          ? rawCategory.trim()
          : null,
      playlistStyle: rawStyle != null && rawStyle.trim().isNotEmpty
          ? rawStyle.trim()
          : null,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupManifest &&
        other.schemaVersion == schemaVersion &&
        other.kind == kind &&
        other.appVersion == appVersion &&
        other.exportedAt.toUtc().millisecondsSinceEpoch ==
            exportedAt.toUtc().millisecondsSinceEpoch &&
        other.sha256Db == sha256Db &&
        other.trackCount == trackCount &&
        other.playlistCount == playlistCount &&
        other.playlistName == playlistName &&
        other.playlistCategory == playlistCategory &&
        other.playlistStyle == playlistStyle;
  }

  @override
  int get hashCode => Object.hash(
        schemaVersion,
        kind,
        appVersion,
        exportedAt.toUtc().millisecondsSinceEpoch,
        sha256Db,
        trackCount,
        playlistCount,
        playlistName,
        playlistCategory,
        playlistStyle,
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
