import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/features/backup/domain/backup_models.dart';

/// Canonical archive entry paths inside every `.darkether` ZIP container.
abstract final class BackupArchiveLayout {
  static const String manifestEntry = 'manifest.json';
  static const String databaseEntry = 'db/darkether.db';
  static const String preferencesEntry = 'prefs/settings.json';
  static const String playlistDir = 'playlist';
  static const String playlistBundleEntry = 'playlist/bundle.json';
  static const String mediaPrefix = 'media/';
  static const String audioPrefix = 'media/audio/';
  static const String artworkPrefix = 'media/artwork/';

  static const int standardDeflateLevel = 6;
  static const int storeLevel = ZipFileEncoder.store;

  static const Set<String> storeMediaExtensions = <String>{
    '.mp3',
    '.m4a',
    '.flac',
    '.aac',
    '.ogg',
    '.opus',
    '.mp4',
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
  };

  /// Standard 16-byte SQLite 3 database header (`"SQLite format 3\x00"`).
  static const List<int> sqliteHeaderMagic = <int>[
    0x53, 0x51, 0x4C, 0x69, 0x74, 0x65, 0x20, 0x66,
    0x6F, 0x72, 0x6D, 0x61, 0x74, 0x20, 0x33, 0x00,
  ];
}

/// Serializable descriptor for a single file to be written into a `.darkether` archive.
class PackEntrySpec {
  const PackEntrySpec({
    required this.sourcePath,
    required this.archivePath,
    required this.compressionLevel,
    required this.sizeBytes,
  });

  final String sourcePath;
  final String archivePath;
  final int compressionLevel;
  final int sizeBytes;
}

/// Request payload passed to [Isolate.run] for packaging a `.darkether` archive.
class BackupPackRequest {
  const BackupPackRequest({
    required this.tempOutputPath,
    required this.snapshotDbPath,
    required this.prefsFilePath,
    required this.manifestFilePath,
    required this.mediaRootPath,
    required this.appVersion,
    required this.exportedAtIso,
    required this.trackCount,
    required this.playlistCount,
    required this.progressPort,
  });

  final String tempOutputPath;
  final String snapshotDbPath;
  final String prefsFilePath;
  final String manifestFilePath;
  final String mediaRootPath;
  final String appVersion;
  final String exportedAtIso;
  final int trackCount;
  final int playlistCount;
  final SendPort? progressPort;
}

/// Result returned from [packBackupInIsolate].
class BackupPackResponse {
  const BackupPackResponse({
    required this.sha256Db,
    required this.totalSourceBytes,
    required this.archiveSizeBytes,
    required this.audioFileCount,
    required this.artworkFileCount,
  });

  final String sha256Db;
  final int totalSourceBytes;
  final int archiveSizeBytes;
  final int audioFileCount;
  final int artworkFileCount;
}

/// Serializable track input passed into [packPlaylistBundleInIsolate].
class PlaylistBundlePackTrackInput {
  const PlaylistBundlePackTrackInput({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.genre,
    required this.category,
    required this.durationMs,
    required this.sourceTypeWire,
    required this.isFavorite,
    required this.playCount,
    required this.createdAtIso,
    required this.position,
    required this.sourceAudioPath,
    this.sourceArtworkPath,
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final String genre;
  final String category;
  final int durationMs;
  final String sourceTypeWire;
  final bool isFavorite;
  final int playCount;
  final String createdAtIso;
  final int position;
  final String sourceAudioPath;
  final String? sourceArtworkPath;
}

/// Request payload passed to [Isolate.run] for packaging a single playlist bundle.
class PlaylistBundlePackRequest {
  const PlaylistBundlePackRequest({
    required this.tempOutputPath,
    required this.workspaceDirPath,
    required this.appVersion,
    required this.exportedAtIso,
    required this.playlistId,
    required this.playlistName,
    required this.playlistDescription,
    required this.playlistCategory,
    required this.playlistStyle,
    required this.playlistCreatedAtIso,
    required this.playlistUpdatedAtIso,
    required this.tracks,
    required this.progressPort,
    this.sourcePlaylistCoverPath,
  });

  final String tempOutputPath;
  final String workspaceDirPath;
  final String appVersion;
  final String exportedAtIso;
  final String playlistId;
  final String playlistName;
  final String playlistDescription;
  final String playlistCategory;
  final String playlistStyle;
  final String playlistCreatedAtIso;
  final String playlistUpdatedAtIso;
  final String? sourcePlaylistCoverPath;
  final List<PlaylistBundlePackTrackInput> tracks;
  final SendPort? progressPort;
}

/// Result returned from [packPlaylistBundleInIsolate].
class PlaylistBundlePackResponse {
  const PlaylistBundlePackResponse({
    required this.sha256Payload,
    required this.packedTrackCount,
    required this.audioFileCount,
    required this.artworkFileCount,
    required this.archiveSizeBytes,
  });

  final String sha256Payload;
  final int packedTrackCount;
  final int audioFileCount;
  final int artworkFileCount;
  final int archiveSizeBytes;
}

/// Request payload passed to [Isolate.run] for extracting and verifying a `.darkether` archive.
class BackupExtractRequest {
  const BackupExtractRequest({
    required this.archivePath,
    required this.stagingDirPath,
    required this.progressPort,
  });

  final String archivePath;
  final String stagingDirPath;
  final SendPort? progressPort;
}

/// Result returned from [extractAndValidateBackupInIsolate].
class BackupExtractResponse {
  const BackupExtractResponse({
    required this.manifestJson,
    required this.computedSha256Db,
    required this.totalArchiveBytes,
    required this.extractedAudioFiles,
    required this.extractedArtworkFiles,
    required this.hasPreferencesFile,
  });

  final Map<String, Object?> manifestJson;
  final String computedSha256Db;
  final int totalArchiveBytes;
  final int extractedAudioFiles;
  final int extractedArtworkFiles;
  final bool hasPreferencesFile;
}

/// Request payload passed to [Isolate.run] for inspecting a `.darkether` archive
/// without writing media files or mutating app state.
class BackupInspectRequest {
  const BackupInspectRequest({
    required this.archivePath,
  });

  final String archivePath;
}

/// Result returned from [computeMediaDiskUsageInIsolate].
class MediaDiskUsageSnapshot {
  const MediaDiskUsageSnapshot({
    required this.audioBytes,
    required this.artworkBytes,
    required this.databaseBytes,
    required this.audioFileCount,
    required this.artworkFileCount,
  });

  final int audioBytes;
  final int artworkBytes;
  final int databaseBytes;
  final int audioFileCount;
  final int artworkFileCount;
}

/// Request payload passed to [computeMediaDiskUsageInIsolate].
class MediaDiskUsageRequest {
  const MediaDiskUsageRequest({
    required this.mediaRootPath,
    required this.databasePath,
  });

  final String mediaRootPath;
  final String? databasePath;
}

/// Computes lowercase hex SHA-256 of [file] in streaming chunks.
Future<String> computeFileSha256(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString().toLowerCase();
}

/// Validates a ZIP entry name against Zip Slip / path traversal attacks and
/// ensures it belongs to the canonical `.darkether` archive layout.
///
/// Returns the normalized POSIX relative entry path.
String validateArchiveEntryPath(String rawName, {required bool isDirectory}) {
  if (rawName.isEmpty || rawName.contains('\u0000')) {
    throw BackupException(
      BackupErrorCode.unsafePath,
      'Entrada ZIP inválida o vacía: "$rawName".',
    );
  }

  final normalized = rawName.replaceAll(r'\', '/');
  if (normalized.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(normalized) ||
      RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*://').hasMatch(normalized)) {
    throw BackupException(
      BackupErrorCode.unsafePath,
      'Ruta absoluta prohibida dentro del archivo .darkether: "$rawName".',
    );
  }

  final trimmed = normalized.endsWith('/')
      ? normalized.substring(0, normalized.length - 1)
      : normalized;

  if (trimmed.isEmpty) {
    if (isDirectory) return '';
    throw BackupException(
      BackupErrorCode.unsafePath,
      'Nombre de archivo vacío dentro del respaldo.',
    );
  }

  final segments = trimmed.split('/');
  for (final segment in segments) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw BackupException(
        BackupErrorCode.unsafePath,
        'Segmento de ruta peligroso detectado (Zip Slip): "$rawName".',
      );
    }
  }

  final canonicalPosix = segments.join('/');

  if (isDirectory) {
    final allowedDir = canonicalPosix == 'db' ||
        canonicalPosix == 'prefs' ||
        canonicalPosix == BackupArchiveLayout.playlistDir ||
        canonicalPosix == 'media' ||
        canonicalPosix == 'media/audio' ||
        canonicalPosix == 'media/artwork' ||
        canonicalPosix.startsWith(BackupArchiveLayout.audioPrefix) ||
        canonicalPosix.startsWith(BackupArchiveLayout.artworkPrefix);
    if (!allowedDir) {
      throw BackupException(
        BackupErrorCode.unsafePath,
        'Directorio no permitido dentro del archivo .darkether: "$canonicalPosix".',
      );
    }
    return canonicalPosix;
  }

  final allowedFile = canonicalPosix == BackupArchiveLayout.manifestEntry ||
      canonicalPosix == BackupArchiveLayout.databaseEntry ||
      canonicalPosix == BackupArchiveLayout.preferencesEntry ||
      canonicalPosix == BackupArchiveLayout.playlistBundleEntry ||
      canonicalPosix.startsWith(BackupArchiveLayout.audioPrefix) ||
      canonicalPosix.startsWith(BackupArchiveLayout.artworkPrefix);

  if (!allowedFile) {
    throw BackupException(
      BackupErrorCode.unsafePath,
      'Entrada fuera de la estructura permitida de .darkether: "$canonicalPosix".',
    );
  }

  return canonicalPosix;
}

/// Top-level worker executed inside [Isolate.run] to hash the SQLite snapshot,
/// write `manifest.json`, and stream-pack the `.darkether` ZIP archive.
Future<BackupPackResponse> packBackupInIsolate(
  BackupPackRequest request,
) async {
  void emit(
    BackupStage stage,
    double progress,
    String message, {
    int processedFiles = 0,
    int totalFiles = 0,
    int processedBytes = 0,
    int totalBytes = 0,
  }) {
    request.progressPort?.send(<String, Object?>{
      'operation': BackupOperationKind.export.index,
      'stage': stage.index,
      'progress': progress,
      'message': message,
      'processedFiles': processedFiles,
      'totalFiles': totalFiles,
      'processedBytes': processedBytes,
      'totalBytes': totalBytes,
    });
  }

  final snapshotDbFile = File(request.snapshotDbPath);
  if (!snapshotDbFile.existsSync()) {
    throw const BackupException(
      BackupErrorCode.missingDatabase,
      'No se encontró el snapshot SQLite para empaquetar.',
    );
  }

  final prefsFile = File(request.prefsFilePath);
  if (!prefsFile.existsSync()) {
    throw const BackupException(
      BackupErrorCode.invalidPreferences,
      'No se encontró el archivo temporal de preferencias.',
    );
  }

  emit(
    BackupStage.hashingDatabase,
    0.20,
    'Calculando checksum SHA-256 de la base de datos...',
  );
  final sha256Db = await computeFileSha256(snapshotDbFile);

  final entries = <PackEntrySpec>[];
  var audioCount = 0;
  var artworkCount = 0;

  final dbSize = await snapshotDbFile.length();
  final prefsSize = await prefsFile.length();

  entries.add(
    PackEntrySpec(
      sourcePath: snapshotDbFile.path,
      archivePath: BackupArchiveLayout.databaseEntry,
      compressionLevel: BackupArchiveLayout.standardDeflateLevel,
      sizeBytes: dbSize,
    ),
  );
  entries.add(
    PackEntrySpec(
      sourcePath: prefsFile.path,
      archivePath: BackupArchiveLayout.preferencesEntry,
      compressionLevel: BackupArchiveLayout.standardDeflateLevel,
      sizeBytes: prefsSize,
    ),
  );

  // Collect media/audio/* (STORE compression - no recompression) and media/artwork/*
  final mediaRoot = Directory(request.mediaRootPath);
  final audioDir = Directory(p.join(mediaRoot.path, 'audio'));
  if (audioDir.existsSync()) {
    final audioFiles = await _listSortedFiles(audioDir);
    for (final file in audioFiles) {
      final rel = _toPosixRelative(file.path, from: audioDir.path);
      final archivePath = '${BackupArchiveLayout.audioPrefix}$rel';
      validateArchiveEntryPath(archivePath, isDirectory: false);
      final size = await file.length();
      entries.add(
        PackEntrySpec(
          sourcePath: file.path,
          archivePath: archivePath,
          compressionLevel: BackupArchiveLayout.storeLevel,
          sizeBytes: size,
        ),
      );
      audioCount++;
    }
  }

  final artworkDir = Directory(p.join(mediaRoot.path, 'artwork'));
  if (artworkDir.existsSync()) {
    final artworkFiles = await _listSortedFiles(artworkDir);
    for (final file in artworkFiles) {
      final rel = _toPosixRelative(file.path, from: artworkDir.path);
      final archivePath = '${BackupArchiveLayout.artworkPrefix}$rel';
      validateArchiveEntryPath(archivePath, isDirectory: false);
      final ext = p.extension(file.path).toLowerCase();
      final level = BackupArchiveLayout.storeMediaExtensions.contains(ext)
          ? BackupArchiveLayout.storeLevel
          : BackupArchiveLayout.standardDeflateLevel;
      final size = await file.length();
      entries.add(
        PackEntrySpec(
          sourcePath: file.path,
          archivePath: archivePath,
          compressionLevel: level,
          sizeBytes: size,
        ),
      );
      artworkCount++;
    }
  }

  final payloadBytes = entries.fold<int>(0, (sum, e) => sum + e.sizeBytes);

  final manifestMap = <String, Object?>{
    'schemaVersion': BackupManifest.currentSchemaVersion,
    'kind': DarkEtherArchiveKind.fullBackup.wireValue,
    'appVersion': request.appVersion,
    'exportedAt': request.exportedAtIso,
    'sha256Db': sha256Db,
    'trackCount': request.trackCount,
    'playlistCount': request.playlistCount,
    'totalBytes': payloadBytes,
  };
  final manifestJsonBytes = utf8.encode(
    const JsonEncoder.withIndent('  ').convert(manifestMap),
  );
  final manifestFile = File(request.manifestFilePath);
  await manifestFile.writeAsBytes(manifestJsonBytes, flush: true);

  final allEntries = <PackEntrySpec>[
    PackEntrySpec(
      sourcePath: manifestFile.path,
      archivePath: BackupArchiveLayout.manifestEntry,
      compressionLevel: BackupArchiveLayout.standardDeflateLevel,
      sizeBytes: manifestJsonBytes.length,
    ),
    ...entries,
  ];

  final totalBytes = payloadBytes + manifestJsonBytes.length;
  final totalFiles = allEntries.length;

  emit(
    BackupStage.packagingArchive,
    0.25,
    'Empaquetando $totalFiles archivos en .darkether...',
    processedFiles: 0,
    totalFiles: totalFiles,
    processedBytes: 0,
    totalBytes: totalBytes,
  );

  final tempOutFile = File(request.tempOutputPath);
  if (!tempOutFile.parent.existsSync()) {
    await tempOutFile.parent.create(recursive: true);
  }
  if (tempOutFile.existsSync()) {
    await tempOutFile.delete();
  }

  final encoder = ZipFileEncoder();
  encoder.create(
    tempOutFile.path,
    level: BackupArchiveLayout.standardDeflateLevel,
  );

  var processedFiles = 0;
  var processedBytes = 0;
  var encoderClosed = false;

  try {
    for (final spec in allEntries) {
      await encoder.addFile(
        File(spec.sourcePath),
        spec.archivePath,
        spec.compressionLevel,
      );
      processedFiles++;
      processedBytes += spec.sizeBytes;

      final fraction = totalBytes > 0
          ? processedBytes / totalBytes
          : processedFiles / totalFiles;
      final scaledProgress = 0.25 + (fraction * 0.70);
      emit(
        BackupStage.packagingArchive,
        scaledProgress,
        'Empaquetando ($processedFiles/$totalFiles): ${spec.archivePath}',
        processedFiles: processedFiles,
        totalFiles: totalFiles,
        processedBytes: processedBytes,
        totalBytes: totalBytes,
      );
    }
    await encoder.close();
    encoderClosed = true;
  } catch (error) {
    if (!encoderClosed) {
      try {
        await encoder.close();
      } catch (_) {}
    }
    if (tempOutFile.existsSync()) {
      try {
        await tempOutFile.delete();
      } catch (_) {}
    }
    rethrow;
  }

  final archiveSizeBytes = await tempOutFile.length();
  return BackupPackResponse(
    sha256Db: sha256Db,
    totalSourceBytes: totalBytes,
    archiveSizeBytes: archiveSizeBytes,
    audioFileCount: audioCount,
    artworkFileCount: artworkCount,
  );
}

/// Top-level worker executed inside [Isolate.run] to pack a single playlist
/// (`.darkether` with `kind: "playlist_bundle"`), computing per-track audio
/// SHA-256 digests and packaging audio/artwork with ZIP `STORE`.
Future<PlaylistBundlePackResponse> packPlaylistBundleInIsolate(
  PlaylistBundlePackRequest request,
) async {
  void emit(
    BackupStage stage,
    double progress,
    String message, {
    int processedFiles = 0,
    int totalFiles = 0,
    int processedBytes = 0,
    int totalBytes = 0,
  }) {
    request.progressPort?.send(<String, Object?>{
      'operation': BackupOperationKind.export.index,
      'stage': stage.index,
      'progress': progress,
      'message': message,
      'processedFiles': processedFiles,
      'totalFiles': totalFiles,
      'processedBytes': processedBytes,
      'totalBytes': totalBytes,
    });
  }

  emit(
    BackupStage.hashingDatabase,
    0.08,
    'Preparando pistas y huellas SHA-256 de la playlist...',
  );

  final entries = <PackEntrySpec>[];
  final seenArchivePaths = <String>{};
  final serializedTracks = <Map<String, Object?>>[];
  var audioCount = 0;
  var artworkCount = 0;

  // Optional playlist cover.
  String? bundleCoverRelativePath;
  final coverSourcePath = request.sourcePlaylistCoverPath?.trim();
  if (coverSourcePath != null && coverSourcePath.isNotEmpty) {
    final coverFile = File(coverSourcePath);
    if (coverFile.existsSync()) {
      final ext = _safeExt(coverFile.path, fallback: '.jpg');
      final safePlaylistId = _sanitizeEntrySegment(request.playlistId, 'pl');
      final relPath = 'artwork/playlist_$safePlaylistId$ext';
      final archivePath = '${BackupArchiveLayout.mediaPrefix}$relPath';
      validateArchiveEntryPath(archivePath, isDirectory: false);
      if (seenArchivePaths.add(archivePath)) {
        final size = await coverFile.length();
        entries.add(
          PackEntrySpec(
            sourcePath: coverFile.path,
            archivePath: archivePath,
            compressionLevel: BackupArchiveLayout.storeMediaExtensions.contains(ext)
                ? BackupArchiveLayout.storeLevel
                : BackupArchiveLayout.standardDeflateLevel,
            sizeBytes: size,
          ),
        );
        artworkCount++;
      }
      bundleCoverRelativePath = relPath;
    }
  }

  // Collect ordered tracks + compute per-track audio SHA-256 for deduplication.
  final totalTracks = request.tracks.length;
  for (var i = 0; i < totalTracks; i++) {
    final track = request.tracks[i];
    final audioFile = File(track.sourceAudioPath);
    if (!audioFile.existsSync()) {
      continue;
    }

    final audioExt = _safeExt(audioFile.path, fallback: '.m4a');
    final safeTrackId = _sanitizeEntrySegment(track.id, 'trk_$i');
    final relAudioPath = 'audio/$safeTrackId$audioExt';
    final archiveAudioPath = '${BackupArchiveLayout.mediaPrefix}$relAudioPath';
    validateArchiveEntryPath(archiveAudioPath, isDirectory: false);

    final audioSha = await computeFileSha256(audioFile);
    if (seenArchivePaths.add(archiveAudioPath)) {
      final size = await audioFile.length();
      entries.add(
        PackEntrySpec(
          sourcePath: audioFile.path,
          archivePath: archiveAudioPath,
          compressionLevel: BackupArchiveLayout.storeLevel,
          sizeBytes: size,
        ),
      );
      audioCount++;
    }

    String? relArtworkPath;
    final artSourcePath = track.sourceArtworkPath?.trim();
    if (artSourcePath != null && artSourcePath.isNotEmpty) {
      final artFile = File(artSourcePath);
      if (artFile.existsSync()) {
        final artExt = _safeExt(artFile.path, fallback: '.jpg');
        final relArt = 'artwork/track_$safeTrackId$artExt';
        final archiveArtPath = '${BackupArchiveLayout.mediaPrefix}$relArt';
        validateArchiveEntryPath(archiveArtPath, isDirectory: false);
        if (seenArchivePaths.add(archiveArtPath)) {
          final size = await artFile.length();
          entries.add(
            PackEntrySpec(
              sourcePath: artFile.path,
              archivePath: archiveArtPath,
              compressionLevel:
                  BackupArchiveLayout.storeMediaExtensions.contains(artExt)
                      ? BackupArchiveLayout.storeLevel
                      : BackupArchiveLayout.standardDeflateLevel,
              sizeBytes: size,
            ),
          );
          artworkCount++;
        }
        relArtworkPath = relArt;
      }
    }

    serializedTracks.add(<String, Object?>{
      'id': track.id,
      'title': track.title,
      'artist': track.artist,
      'album': track.album,
      'genre': track.genre,
      'category': track.category,
      'durationMs': track.durationMs,
      'sourceType': track.sourceTypeWire,
      'isFavorite': track.isFavorite,
      'playCount': track.playCount,
      'createdAt': track.createdAtIso,
      'position': serializedTracks.length,
      'relativeAudioPath': relAudioPath,
      'relativeArtworkPath': relArtworkPath,
      'audioSha256': audioSha,
    });

    final hashFraction = totalTracks > 0 ? (i + 1) / totalTracks : 1.0;
    emit(
      BackupStage.hashingDatabase,
      0.08 + (hashFraction * 0.16),
      'Verificando pistas (${i + 1}/$totalTracks)...',
      processedFiles: i + 1,
      totalFiles: totalTracks,
    );
  }

  final bundlePayload = <String, Object?>{
    'formatVersion': 1,
    'playlist': <String, Object?>{
      'id': request.playlistId,
      'name': request.playlistName,
      'description': request.playlistDescription,
      'category': request.playlistCategory,
      'styleTag': request.playlistStyle,
      'relativeCoverPath': bundleCoverRelativePath,
      'createdAt': request.playlistCreatedAtIso,
      'updatedAt': request.playlistUpdatedAtIso,
    },
    'tracks': serializedTracks,
  };

  final bundleFile = File(p.join(request.workspaceDirPath, 'bundle.json'));
  final bundleBytes = utf8.encode(
    const JsonEncoder.withIndent('  ').convert(bundlePayload),
  );
  await bundleFile.writeAsBytes(bundleBytes, flush: true);
  final sha256Payload = await computeFileSha256(bundleFile);

  final bundleSpec = PackEntrySpec(
    sourcePath: bundleFile.path,
    archivePath: BackupArchiveLayout.playlistBundleEntry,
    compressionLevel: BackupArchiveLayout.standardDeflateLevel,
    sizeBytes: bundleBytes.length,
  );

  final payloadBytes = bundleBytes.length +
      entries.fold<int>(0, (sum, entry) => sum + entry.sizeBytes);

  final manifestMap = <String, Object?>{
    'schemaVersion': BackupManifest.currentSchemaVersion,
    'kind': DarkEtherArchiveKind.playlistBundle.wireValue,
    'appVersion': request.appVersion,
    'exportedAt': request.exportedAtIso,
    'sha256Db': sha256Payload,
    'sha256Payload': sha256Payload,
    'trackCount': serializedTracks.length,
    'playlistCount': 1,
    'playlistName': request.playlistName,
    if (request.playlistCategory.trim().isNotEmpty)
      'playlistCategory': request.playlistCategory.trim(),
    if (request.playlistStyle.trim().isNotEmpty)
      'playlistStyle': request.playlistStyle.trim(),
    'totalBytes': payloadBytes,
  };
  final manifestFile = File(p.join(request.workspaceDirPath, 'manifest.json'));
  final manifestBytes = utf8.encode(
    const JsonEncoder.withIndent('  ').convert(manifestMap),
  );
  await manifestFile.writeAsBytes(manifestBytes, flush: true);

  final allEntries = <PackEntrySpec>[
    PackEntrySpec(
      sourcePath: manifestFile.path,
      archivePath: BackupArchiveLayout.manifestEntry,
      compressionLevel: BackupArchiveLayout.standardDeflateLevel,
      sizeBytes: manifestBytes.length,
    ),
    bundleSpec,
    ...entries,
  ];

  final totalBytes = payloadBytes + manifestBytes.length;
  final totalFiles = allEntries.length;

  emit(
    BackupStage.packagingArchive,
    0.26,
    'Empaquetando playlist (${serializedTracks.length} pistas)...',
    processedFiles: 0,
    totalFiles: totalFiles,
    processedBytes: 0,
    totalBytes: totalBytes,
  );

  final tempOutFile = File(request.tempOutputPath);
  if (!tempOutFile.parent.existsSync()) {
    await tempOutFile.parent.create(recursive: true);
  }
  if (tempOutFile.existsSync()) {
    await tempOutFile.delete();
  }

  final encoder = ZipFileEncoder();
  encoder.create(
    tempOutFile.path,
    level: BackupArchiveLayout.standardDeflateLevel,
  );

  var processedFiles = 0;
  var processedBytes = 0;
  var encoderClosed = false;

  try {
    for (final spec in allEntries) {
      await encoder.addFile(
        File(spec.sourcePath),
        spec.archivePath,
        spec.compressionLevel,
      );
      processedFiles++;
      processedBytes += spec.sizeBytes;

      final fraction = totalBytes > 0
          ? processedBytes / totalBytes
          : processedFiles / totalFiles;
      emit(
        BackupStage.packagingArchive,
        0.26 + (fraction * 0.69),
        'Empaquetando ($processedFiles/$totalFiles): ${spec.archivePath}',
        processedFiles: processedFiles,
        totalFiles: totalFiles,
        processedBytes: processedBytes,
        totalBytes: totalBytes,
      );
    }
    await encoder.close();
    encoderClosed = true;
  } catch (_) {
    if (!encoderClosed) {
      try {
        await encoder.close();
      } catch (_) {}
    }
    if (tempOutFile.existsSync()) {
      try {
        await tempOutFile.delete();
      } catch (_) {}
    }
    rethrow;
  }

  final archiveSizeBytes = await tempOutFile.length();
  return PlaylistBundlePackResponse(
    sha256Payload: sha256Payload,
    packedTrackCount: serializedTracks.length,
    audioFileCount: audioCount,
    artworkFileCount: artworkCount,
    archiveSizeBytes: archiveSizeBytes,
  );
}

/// Computes SHA-256 digests for a map of `id -> absoluteFilePath` off the UI
/// thread, omitting missing or unreadable files cleanly.
Future<Map<String, String>> computeFileSha256MapInIsolate(
  Map<String, String> idToAbsolutePath,
) async {
  final result = <String, String>{};
  for (final entry in idToAbsolutePath.entries) {
    final file = File(entry.value);
    if (!file.existsSync()) continue;
    try {
      result[entry.key] = await computeFileSha256(file);
    } catch (_) {
      // Skip unreadable file without aborting deduplication.
    }
  }
  return result;
}

/// Top-level worker executed inside [Isolate.run] to strictly validate a
/// `.darkether` archive and extract its contents into `staging/`.
Future<BackupExtractResponse> extractAndValidateBackupInIsolate(
  BackupExtractRequest request,
) async {
  void emit(
    BackupStage stage,
    double progress,
    String message, {
    int processedFiles = 0,
    int totalFiles = 0,
    int processedBytes = 0,
    int totalBytes = 0,
  }) {
    request.progressPort?.send(<String, Object?>{
      'operation': BackupOperationKind.import.index,
      'stage': stage.index,
      'progress': progress,
      'message': message,
      'processedFiles': processedFiles,
      'totalFiles': totalFiles,
      'processedBytes': processedBytes,
      'totalBytes': totalBytes,
    });
  }

  final archiveFile = File(request.archivePath);
  if (!archiveFile.existsSync()) {
    throw BackupException(
      BackupErrorCode.archiveNotFound,
      'El archivo de respaldo no existe: ${request.archivePath}',
    );
  }

  final totalArchiveBytes = await archiveFile.length();
  if (totalArchiveBytes == 0) {
    throw const BackupException(
      BackupErrorCode.invalidArchive,
      'El archivo .darkether está vacío.',
    );
  }

  final stagingDir = Directory(request.stagingDirPath);
  if (stagingDir.existsSync()) {
    await stagingDir.delete(recursive: true);
  }
  await stagingDir.create(recursive: true);
  final canonicalStaging = p.canonicalize(stagingDir.path);

  emit(
    BackupStage.extractingToStaging,
    0.08,
    'Abriendo archivo .darkether en área temporal segura...',
    totalBytes: totalArchiveBytes,
  );

  final inputStream = InputFileStream(archiveFile.path);
  try {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeStream(
        inputStream,
        verify: true,
        throwOnError: true,
      );
    } on ArchiveException catch (error) {
      throw BackupException(
        BackupErrorCode.invalidArchive,
        'Archivo .darkether corrupto o formato ZIP inválido.',
        cause: error,
      );
    } catch (error) {
      throw BackupException(
        BackupErrorCode.invalidArchive,
        'No se pudo leer el archivo .darkether.',
        cause: error,
      );
    }

    if (archive.isEmpty) {
      throw const BackupException(
        BackupErrorCode.invalidArchive,
        'El archivo .darkether no contiene entradas.',
      );
    }

    // Pass 1: Strict Zip Slip & layout audit before writing any bytes to disk.
    final fileEntries = <(ArchiveFile, String)>[];
    var totalUncompressedBytes = 0;

    for (final entry in archive) {
      if (entry.isSymbolicLink) {
        throw BackupException(
          BackupErrorCode.unsafePath,
          'Enlaces simbólicos prohibidos en .darkether: "${entry.name}".',
        );
      }

      final isDir = !entry.isFile || entry.name.endsWith('/');
      final normalized = validateArchiveEntryPath(
        entry.name,
        isDirectory: isDir,
      );

      if (isDir || normalized.isEmpty) {
        continue;
      }

      final targetPath = p.joinAll(<String>[
        canonicalStaging,
        ...normalized.split('/'),
      ]);
      final canonicalTarget = p.normalize(p.absolute(targetPath));
      if (!p.isWithin(canonicalStaging, canonicalTarget)) {
        throw BackupException(
          BackupErrorCode.unsafePath,
          'Ruta de salida escapa el directorio staging: "${entry.name}".',
        );
      }

      fileEntries.add((entry, normalized));
      totalUncompressedBytes += entry.size;
    }

    // Pass 2: Stream-extract validated entries into staging/.
    final totalFiles = fileEntries.length;
    var processedFiles = 0;
    var processedBytes = 0;
    var extractedAudioFiles = 0;
    var extractedArtworkFiles = 0;

    for (final (entry, normalized) in fileEntries) {
      final destinationPath = p.joinAll(<String>[
        canonicalStaging,
        ...normalized.split('/'),
      ]);
      final destinationFile = File(destinationPath);
      if (!destinationFile.parent.existsSync()) {
        await destinationFile.parent.create(recursive: true);
      }

      final outputStream = OutputFileStream(destinationFile.path);
      try {
        entry.writeContent(outputStream);
      } catch (error) {
        throw BackupException(
          BackupErrorCode.invalidArchive,
          'Error al extraer la entrada "$normalized".',
          cause: error,
        );
      } finally {
        await outputStream.close();
      }

      if (normalized.startsWith(BackupArchiveLayout.audioPrefix)) {
        extractedAudioFiles++;
      } else if (normalized.startsWith(BackupArchiveLayout.artworkPrefix)) {
        extractedArtworkFiles++;
      }

      processedFiles++;
      processedBytes += entry.size;

      final fraction = totalUncompressedBytes > 0
          ? processedBytes / totalUncompressedBytes
          : (totalFiles > 0 ? processedFiles / totalFiles : 1.0);
      emit(
        BackupStage.extractingToStaging,
        0.10 + (fraction * 0.45),
        'Extrayendo ($processedFiles/$totalFiles): $normalized',
        processedFiles: processedFiles,
        totalFiles: totalFiles,
        processedBytes: processedBytes,
        totalBytes: totalUncompressedBytes,
      );
    }

    // Pass 3: Validate manifest.json, schemaVersion, SQLite magic header, and SHA-256.
    emit(
      BackupStage.validatingArchive,
      0.60,
      'Validando manifest.json y checksum SHA-256...',
      processedFiles: processedFiles,
      totalFiles: totalFiles,
    );

    final manifestFile = File(
      p.join(canonicalStaging, BackupArchiveLayout.manifestEntry),
    );
    if (!manifestFile.existsSync()) {
      throw const BackupException(
        BackupErrorCode.missingManifest,
        'El archivo .darkether no contiene manifest.json.',
      );
    }

    final Map<String, Object?> manifestMap = _parseAndValidateManifestFile(
      manifestFile,
    );
    final manifest = BackupManifest.fromJson(manifestMap);

    final String computedSha256;
    var hasPrefs = false;

    if (manifest.isPlaylistBundle) {
      final bundleFile = File(
        p.joinAll(<String>[
          canonicalStaging,
          ...BackupArchiveLayout.playlistBundleEntry.split('/'),
        ]),
      );
      if (!bundleFile.existsSync() || await bundleFile.length() == 0) {
        throw const BackupException(
          BackupErrorCode.missingBundlePayload,
          'El paquete de playlist no contiene playlist/bundle.json.',
        );
      }

      computedSha256 = await computeFileSha256(bundleFile);
      if (computedSha256 != manifest.sha256Db.trim().toLowerCase()) {
        throw BackupException(
          BackupErrorCode.checksumMismatch,
          'Checksum SHA-256 de playlist/bundle.json no coincide '
          '(esperado ${manifest.sha256Db}, obtenido $computedSha256).',
        );
      }

      try {
        final decoded = jsonDecode(await bundleFile.readAsString());
        if (decoded is! Map<String, dynamic> ||
            decoded['playlist'] is! Map<String, dynamic> ||
            decoded['tracks'] is! List) {
          throw const FormatException(
            'playlist/bundle.json no tiene la estructura esperada.',
          );
        }
      } catch (error) {
        throw BackupException(
          BackupErrorCode.missingBundlePayload,
          'El archivo playlist/bundle.json está corrupto.',
          cause: error,
        );
      }
    } else {
      final dbFile = File(
        p.joinAll(<String>[
          canonicalStaging,
          ...BackupArchiveLayout.databaseEntry.split('/'),
        ]),
      );
      if (!dbFile.existsSync() || await dbFile.length() < 16) {
        throw const BackupException(
          BackupErrorCode.missingDatabase,
          'El archivo .darkether no contiene una base de datos SQLite válida.',
        );
      }

      await _assertSqliteHeaderMagic(dbFile);

      computedSha256 = await computeFileSha256(dbFile);
      if (computedSha256 != manifest.sha256Db.trim().toLowerCase()) {
        throw BackupException(
          BackupErrorCode.checksumMismatch,
          'Checksum SHA-256 de darkether.db no coincide '
          '(esperado ${manifest.sha256Db}, obtenido $computedSha256).',
        );
      }

      final prefsFile = File(
        p.joinAll(<String>[
          canonicalStaging,
          ...BackupArchiveLayout.preferencesEntry.split('/'),
        ]),
      );
      hasPrefs = prefsFile.existsSync();
      if (hasPrefs) {
        try {
          final decoded = jsonDecode(await prefsFile.readAsString());
          if (decoded is! Map<String, dynamic>) {
            throw const FormatException(
              'prefs/settings.json debe ser un objeto JSON.',
            );
          }
        } catch (error) {
          throw BackupException(
            BackupErrorCode.invalidPreferences,
            'El archivo prefs/settings.json está corrupto.',
            cause: error,
          );
        }
      }
    }

    emit(
      BackupStage.validatingArchive,
      0.72,
      'Integridad criptográfica SHA-256 verificada.',
      processedFiles: totalFiles,
      totalFiles: totalFiles,
    );

    return BackupExtractResponse(
      manifestJson: manifestMap,
      computedSha256Db: computedSha256,
      totalArchiveBytes: totalArchiveBytes,
      extractedAudioFiles: extractedAudioFiles,
      extractedArtworkFiles: extractedArtworkFiles,
      hasPreferencesFile: hasPrefs,
    );
  } finally {
    await inputStream.close();
  }
}

/// Top-level worker executed inside [Isolate.run] to validate an archive and
/// read `manifest.json` without modifying local storage.
Future<Map<String, Object?>> inspectBackupInIsolate(
  BackupInspectRequest request,
) async {
  final archiveFile = File(request.archivePath);
  if (!archiveFile.existsSync()) {
    throw BackupException(
      BackupErrorCode.archiveNotFound,
      'El archivo de respaldo no existe: ${request.archivePath}',
    );
  }
  if (await archiveFile.length() == 0) {
    throw const BackupException(
      BackupErrorCode.invalidArchive,
      'El archivo .darkether está vacío.',
    );
  }

  final inputStream = InputFileStream(archiveFile.path);
  try {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeStream(
        inputStream,
        verify: true,
        throwOnError: true,
      );
    } catch (error) {
      throw BackupException(
        BackupErrorCode.invalidArchive,
        'Archivo .darkether inválido o dañado.',
        cause: error,
      );
    }

    ArchiveFile? manifestEntry;
    ArchiveFile? dbEntry;
    ArchiveFile? bundleEntry;

    for (final entry in archive) {
      if (entry.isSymbolicLink) {
        throw BackupException(
          BackupErrorCode.unsafePath,
          'Enlaces simbólicos prohibidos en .darkether: "${entry.name}".',
        );
      }
      final isDir = !entry.isFile || entry.name.endsWith('/');
      final normalized = validateArchiveEntryPath(
        entry.name,
        isDirectory: isDir,
      );
      if (isDir) continue;
      if (normalized == BackupArchiveLayout.manifestEntry) {
        manifestEntry = entry;
      } else if (normalized == BackupArchiveLayout.databaseEntry) {
        dbEntry = entry;
      } else if (normalized == BackupArchiveLayout.playlistBundleEntry) {
        bundleEntry = entry;
      }
    }

    if (manifestEntry == null) {
      throw const BackupException(
        BackupErrorCode.missingManifest,
        'El archivo .darkether no contiene manifest.json.',
      );
    }

    final rawBytes = manifestEntry.readBytes();
    if (rawBytes == null || rawBytes.isEmpty) {
      throw const BackupException(
        BackupErrorCode.missingManifest,
        'manifest.json está vacío.',
      );
    }
    final manifestMap = _parseAndValidateManifestBytes(rawBytes);
    final parsedManifest = BackupManifest.fromJson(manifestMap);

    if (parsedManifest.isPlaylistBundle) {
      if (bundleEntry == null) {
        throw const BackupException(
          BackupErrorCode.missingBundlePayload,
          'El archivo .darkether no contiene playlist/bundle.json.',
        );
      }
    } else if (dbEntry == null) {
      throw const BackupException(
        BackupErrorCode.missingDatabase,
        'El archivo .darkether no contiene db/darkether.db.',
      );
    }

    return manifestMap;
  } finally {
    await inputStream.close();
  }
}

/// Top-level worker executed inside [Isolate.run] to calculate local storage
/// usage for audio, artwork, and SQLite files without blocking UI frames.
Future<MediaDiskUsageSnapshot> computeMediaDiskUsageInIsolate(
  MediaDiskUsageRequest request,
) async {
  var audioBytes = 0;
  var audioCount = 0;
  var artworkBytes = 0;
  var artworkCount = 0;
  var dbBytes = 0;

  final audioDir = Directory(p.join(request.mediaRootPath, 'audio'));
  if (audioDir.existsSync()) {
    await for (final entity in audioDir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        audioCount++;
        audioBytes += await entity.length();
      }
    }
  }

  final artworkDir = Directory(p.join(request.mediaRootPath, 'artwork'));
  if (artworkDir.existsSync()) {
    await for (final entity in artworkDir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        artworkCount++;
        artworkBytes += await entity.length();
      }
    }
  }

  final dbPath = request.databasePath;
  if (dbPath != null && dbPath.isNotEmpty) {
    final dbFile = File(dbPath);
    if (dbFile.existsSync()) {
      dbBytes += await dbFile.length();
    }
    final walFile = File('$dbPath-wal');
    if (walFile.existsSync()) {
      dbBytes += await walFile.length();
    }
  }

  return MediaDiskUsageSnapshot(
    audioBytes: audioBytes,
    artworkBytes: artworkBytes,
    databaseBytes: dbBytes,
    audioFileCount: audioCount,
    artworkFileCount: artworkCount,
  );
}

Future<List<File>> _listSortedFiles(Directory dir) async {
  final files = <File>[];
  await for (final entity in dir.list(recursive: true, followLinks: false)) {
    if (entity is File) {
      files.add(entity);
    }
  }
  files.sort((a, b) => a.path.compareTo(b.path));
  return files;
}

String _toPosixRelative(String filePath, {required String from}) {
  final rel = p.relative(filePath, from: from);
  return p.posix.joinAll(p.split(rel));
}

Map<String, Object?> _parseAndValidateManifestFile(File manifestFile) {
  final bytes = manifestFile.readAsBytesSync();
  return _parseAndValidateManifestBytes(bytes);
}

Map<String, Object?> _parseAndValidateManifestBytes(List<int> bytes) {
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(bytes));
  } catch (error) {
    throw BackupException(
      BackupErrorCode.missingManifest,
      'manifest.json no es un JSON UTF-8 válido.',
      cause: error,
    );
  }

  if (decoded is! Map<String, dynamic>) {
    throw const BackupException(
      BackupErrorCode.missingManifest,
      'manifest.json debe ser un objeto JSON.',
    );
  }

  final map = Map<String, Object?>.from(decoded);
  final rawSchema = map['schemaVersion'];
  if (rawSchema is! num) {
    throw const BackupException(
      BackupErrorCode.unsupportedSchemaVersion,
      'manifest.json no declara un schemaVersion numérico.',
    );
  }
  final schemaVersion = rawSchema.toInt();
  if (schemaVersion != BackupManifest.currentSchemaVersion) {
    throw BackupException(
      BackupErrorCode.unsupportedSchemaVersion,
      'Versión de esquema no soportada: $schemaVersion '
      '(soportada: ${BackupManifest.currentSchemaVersion}).',
    );
  }

  final rawSha = map['sha256Db'] ?? map['sha256Payload'];
  if (rawSha is! String || !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(rawSha.trim())) {
    throw const BackupException(
      BackupErrorCode.checksumMismatch,
      'manifest.json contiene un checksum SHA-256 ausente o malformado.',
    );
  }
  map['sha256Db'] = rawSha.trim().toLowerCase();

  final rawExportedAt = map['exportedAt'];
  if (rawExportedAt is! String || DateTime.tryParse(rawExportedAt) == null) {
    throw const BackupException(
      BackupErrorCode.missingManifest,
      'manifest.json contiene un exportedAt inválido.',
    );
  }

  return map;
}

String _safeExt(String path, {required String fallback}) {
  final ext = p.extension(path).toLowerCase().trim();
  if (ext.isEmpty || ext.length > 10 || !RegExp(r'^\.[a-z0-9]+$').hasMatch(ext)) {
    return fallback;
  }
  return ext;
}

String _sanitizeEntrySegment(String raw, String fallback) {
  final cleaned = raw.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
    return fallback;
  }
  return cleaned;
}

Future<void> _assertSqliteHeaderMagic(File dbFile) async {
  final raf = await dbFile.open(mode: FileMode.read);
  try {
    final header = await raf.read(16);
    if (header.length < 16) {
      throw const BackupException(
        BackupErrorCode.corruptDatabase,
        'El archivo darkether.db está truncado.',
      );
    }
    for (var i = 0; i < 16; i++) {
      if (header[i] != BackupArchiveLayout.sqliteHeaderMagic[i]) {
        throw const BackupException(
          BackupErrorCode.corruptDatabase,
          'El archivo darkether.db no posee una cabecera SQLite 3 válida.',
        );
      }
    }
  } finally {
    await raf.close();
  }
}
