import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';

/// Summary returned after purging unreferenced media files from `darkether_media/`.
@immutable
class OrphanCleanupResult {
  const OrphanCleanupResult({
    required this.deletedFilesCount,
    required this.freedBytes,
  });

  static const OrphanCleanupResult empty = OrphanCleanupResult(
    deletedFilesCount: 0,
    freedBytes: 0,
  );

  final int deletedFilesCount;
  final int freedBytes;

  bool get hasDeletedFiles => deletedFilesCount > 0;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is OrphanCleanupResult &&
        other.deletedFilesCount == deletedFilesCount &&
        other.freedBytes == freedBytes;
  }

  @override
  int get hashCode => Object.hash(deletedFilesCount, freedBytes);

  @override
  String toString() =>
      'OrphanCleanupResult(deletedFilesCount: $deletedFilesCount, freedBytes: $freedBytes)';
}

/// Shared media reference verifier and physical file cleaner for DarkEther.
///
/// Guarantees that:
/// - Files still referenced by any `tracks` or `playlists` row are NEVER deleted.
/// - Deleted or replaced audio/artwork/cover files are safely removed from disk.
/// - Orphaned files under `darkether_media/audio/` and `darkether_media/artwork/`
///   can be purged on demand or automatically before `.darkether` backup export.
class MediaFileGarbageCollector {
  const MediaFileGarbageCollector({
    required DarkEtherDatabase database,
    required MediaPathResolver pathResolver,
  })  : _database = database,
        _pathResolver = pathResolver;

  final DarkEtherDatabase _database;
  final MediaPathResolver _pathResolver;

  /// Deletes the physical file at [relativePath] ONLY if no row in `tracks`
  /// or `playlists` references it anymore.
  Future<bool> deleteIfUnreferenced(String? relativePath) async {
    final trimmed = relativePath?.trim();
    if (trimmed == null || trimmed.isEmpty) return false;
    if (!MediaPathResolver.isValidRelativePath(trimmed)) return false;

    final stillReferenced =
        await _database.isRelativeMediaPathReferenced(trimmed);
    if (stillReferenced) return false;

    try {
      final file = _pathResolver.resolveFile(trimmed);
      if (file.existsSync()) {
        await file.delete();
        return true;
      }
    } catch (_) {
      // Best-effort physical cleanup; never crash callers on OS file lock.
    }
    return false;
  }

  /// Scans `darkether_media/audio/` and `darkether_media/artwork/` and deletes
  /// every file not referenced in SQLite (`tracks` or `playlists`).
  Future<OrphanCleanupResult> purgeOrphanedMediaFiles() async {
    await _pathResolver.ensureDirectories();
    final referenced = await _database.getAllReferencedRelativeMediaPaths();

    var deletedCount = 0;
    var freedBytes = 0;

    final scanTargets = <({Directory dir, String folder})>[
      (dir: _pathResolver.audioDir, folder: MediaPathResolver.audioSubdir),
      (dir: _pathResolver.artworkDir, folder: MediaPathResolver.artworkSubdir),
    ];

    for (final target in scanTargets) {
      if (!target.dir.existsSync()) continue;

      final entities = target.dir.listSync(recursive: true, followLinks: false);
      for (final entity in entities) {
        if (entity is! File) continue;

        final relSubPath = p.relative(entity.path, from: target.dir.path);
        final posixSubPath = p.posix.joinAll(p.split(relSubPath));
        final canonicalRelative = '${target.folder}/$posixSubPath';

        if (referenced.contains(canonicalRelative)) {
          continue;
        }

        try {
          final size = await entity.length();
          await entity.delete();
          deletedCount += 1;
          freedBytes += size;
        } catch (_) {
          // Ignore individual locked files and continue cleaning remaining orphans.
        }
      }
    }

    return OrphanCleanupResult(
      deletedFilesCount: deletedCount,
      freedBytes: freedBytes,
    );
  }
}
