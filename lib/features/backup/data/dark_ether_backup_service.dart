import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:uuid/uuid.dart';

import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_file_garbage_collector.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/features/backup/data/backup_isolate_worker.dart';
import 'package:darkether/features/backup/domain/backup_models.dart';

/// Loader abstraction for obtaining a [SharedPreferences] instance.
typedef SharedPreferencesLoader = Future<SharedPreferences> Function();

/// Optional predicate deciding which `SharedPreferences` keys are included in
/// `.darkether` backups and cleared/restored on import.
typedef PreferenceKeyFilter = bool Function(String key);

/// Concrete 1:1 portable `.darkether` backup and restore service implementing
/// [BackupService].
///
/// Key guarantees:
/// - Atomic SQLite snapshot via `DarkEtherDatabase.exportSnapshotTo` (`VACUUM INTO`).
/// - Heavy hashing, ZIP packaging, extraction, and validation run inside [Isolate.run].
/// - Audio files under `media/audio/*` use ZIP `STORE` (no recompression) for speed.
/// - Strict Zip Slip / path traversal prevention and SHA-256 + `PRAGMA integrity_check`
///   validation inside `staging/` before touching live data.
/// - Atomic swap with automatic rollback (DB, media, and preferences) on any error.
class DarkEtherBackupService implements BackupService {
  DarkEtherBackupService({
    required DarkEtherDatabase database,
    required MediaPathResolver mediaPathResolver,
    SharedPreferencesLoader? preferencesLoader,
    sqflite.DatabaseFactory? databaseFactory,
    Directory? workingDirectory,
    String appVersion = '1.0.1',
    Future<void> Function()? defaultBeforeSwap,
    PreferenceKeyFilter? preferenceFilter,
    DateTime Function()? clock,
    @visibleForTesting Future<void> Function()? onDuringSwapForTest,
  })  : _database = database,
        _mediaPathResolver = mediaPathResolver,
        _preferencesLoader =
            preferencesLoader ?? SharedPreferences.getInstance,
        _databaseFactory = databaseFactory ?? sqflite.databaseFactory,
        _workingDirectory = workingDirectory,
        _appVersion = appVersion,
        _defaultBeforeSwap = defaultBeforeSwap,
        _preferenceFilter = preferenceFilter ?? defaultPreferenceFilter,
        _clock = clock ?? DateTime.now,
        _onDuringSwapForTest = onDuringSwapForTest;

  final DarkEtherDatabase _database;
  final MediaPathResolver _mediaPathResolver;
  final SharedPreferencesLoader _preferencesLoader;
  final sqflite.DatabaseFactory _databaseFactory;
  final Directory? _workingDirectory;
  final String _appVersion;
  final Future<void> Function()? _defaultBeforeSwap;
  final PreferenceKeyFilter _preferenceFilter;
  final DateTime Function() _clock;
  final Future<void> Function()? _onDuringSwapForTest;

  static const Uuid _uuid = Uuid();

  final StreamController<BackupProgress> _progressController =
      StreamController<BackupProgress>.broadcast();

  bool _isDisposed = false;

  /// Broadcast stream of real-time export/import progress snapshots.
  Stream<BackupProgress> get progressStream => _progressController.stream;

  /// Default preference filter: backs up all app/user configuration keys while
  /// skipping transient backup-meta keys that belong to the local device UI.
  static bool defaultPreferenceFilter(String key) {
    if (key.trim().isEmpty) return false;
    return key != BackupPreferenceKeys.lastExportedAt &&
        key != BackupPreferenceKeys.lastExportSizeBytes &&
        key != BackupPreferenceKeys.lastExportFileName;
  }

  /// Generates a canonical portable backup file name:
  /// `DarkEther_Backup_YYYYMMDD_HHMM.darkether`.
  static String buildBackupFileName([DateTime? timestamp]) {
    final dt = (timestamp ?? DateTime.now()).toLocal();
    String pad2(int value) => value.toString().padLeft(2, '0');
    final y = dt.year.toString().padLeft(4, '0');
    final m = pad2(dt.month);
    final d = pad2(dt.day);
    final hh = pad2(dt.hour);
    final mm = pad2(dt.minute);
    return 'DarkEther_Backup_$y$m${d}_$hh$mm.darkether';
  }

  /// Generates a clean portable single-playlist bundle file name:
  /// `DarkEther_Playlist_<sanitized_name>_YYYYMMDD.darkether`.
  static String buildPlaylistBundleFileName(
    String playlistName, [
    DateTime? timestamp,
  ]) {
    final dt = (timestamp ?? DateTime.now()).toLocal();
    String pad2(int value) => value.toString().padLeft(2, '0');
    final y = dt.year.toString().padLeft(4, '0');
    final m = pad2(dt.month);
    final d = pad2(dt.day);
    final sanitized = _sanitizePlaylistFileSegment(playlistName);
    return 'DarkEther_Playlist_${sanitized}_$y$m$d.darkether';
  }

  static String _sanitizePlaylistFileSegment(String rawName) {
    const replacements = <String, String>{
      'á': 'a', 'à': 'a', 'ä': 'a', 'â': 'a', 'ã': 'a',
      'é': 'e', 'è': 'e', 'ë': 'e', 'ê': 'e',
      'í': 'i', 'ì': 'i', 'ï': 'i', 'î': 'i',
      'ó': 'o', 'ò': 'o', 'ö': 'o', 'ô': 'o', 'õ': 'o',
      'ú': 'u', 'ù': 'u', 'ü': 'u', 'û': 'u',
      'ñ': 'n', 'ç': 'c',
      'Á': 'A', 'À': 'A', 'Ä': 'A', 'Â': 'A', 'Ã': 'A',
      'É': 'E', 'È': 'E', 'Ë': 'E', 'Ê': 'E',
      'Í': 'I', 'Ì': 'I', 'Ï': 'I', 'Î': 'I',
      'Ó': 'O', 'Ò': 'O', 'Ö': 'O', 'Ô': 'O', 'Õ': 'O',
      'Ú': 'U', 'Ù': 'U', 'Ü': 'U', 'Û': 'U',
      'Ñ': 'N', 'Ç': 'C',
    };
    final buffer = StringBuffer();
    for (var i = 0; i < rawName.length; i++) {
      final ch = rawName[i];
      buffer.write(replacements[ch] ?? ch);
    }
    var cleaned = buffer
        .toString()
        .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    if (cleaned.length > 40) {
      cleaned = cleaned.substring(0, 40).replaceAll(RegExp(r'_+$'), '');
    }
    return cleaned.isEmpty ? 'Playlist' : cleaned;
  }

  /// Releases the internal progress stream controller.
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _progressController.close();
  }

  @override
  Future<BackupExportResult> exportBackup({required String destinationPath}) {
    return exportFullBackup(destinationPath: destinationPath);
  }

  /// Exports a complete 1:1 portable `.darkether` archive to [destinationPath],
  /// emitting progress both to [progressStream] and [onProgress].
  Future<BackupExportResult> exportFullBackup({
    required String destinationPath,
    BackupProgressCallback? onProgress,
  }) async {
    if (destinationPath.trim().isEmpty) {
      throw ArgumentError.value(
        destinationPath,
        'destinationPath',
        'Destination path cannot be empty.',
      );
    }

    final startedAt = _clock().toUtc();
    final workspaceDir = await _createTempWorkspace('export');

    try {
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.export,
          stage: BackupStage.preparing,
          progress: 0.04,
          message: 'Preparando respaldo portable DarkEther...',
        ),
        onProgress,
      );

      await _mediaPathResolver.ensureDirectories();
      await _database.open();

      // Purge any unreferenced residual audio/artwork files before packaging so
      // exported `.darkether` archives never carry previously deleted media.
      await purgeOrphanedMediaFiles();

      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.export,
          stage: BackupStage.snapshottingDatabase,
          progress: 0.10,
          message: 'Generando snapshot atómico SQLite (VACUUM INTO)...',
        ),
        onProgress,
      );

      final snapshotPath = p.join(workspaceDir.path, 'darkether_snapshot.db');
      await _database.exportSnapshotTo(snapshotPath);
      final trackCount = await _database.countTracks();
      final playlistCount = await _database.countPlaylists();

      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.export,
          stage: BackupStage.exportingPreferences,
          progress: 0.16,
          message: 'Serializando preferencias de la aplicación...',
        ),
        onProgress,
      );

      final prefs = await _preferencesLoader();
      final prefsFilePath = p.join(workspaceDir.path, 'settings.json');
      await _writePreferencesSnapshot(prefs, File(prefsFilePath));

      final manifestFilePath = p.join(workspaceDir.path, 'manifest.json');
      final tempArchivePath = p.join(workspaceDir.path, 'archive.darkether.tmp');

      final receivePort = ReceivePort();
      final sub = receivePort.listen((Object? payload) {
        final progress = _decodeIsolateProgress(payload);
        if (progress != null) {
          _emitProgress(progress, onProgress);
        }
      });

      final BackupPackResponse packResult;
      try {
        final request = BackupPackRequest(
          tempOutputPath: tempArchivePath,
          snapshotDbPath: snapshotPath,
          prefsFilePath: prefsFilePath,
          manifestFilePath: manifestFilePath,
          mediaRootPath: _mediaPathResolver.mediaRootDir.path,
          appVersion: _appVersion,
          exportedAtIso: startedAt.toIso8601String(),
          trackCount: trackCount,
          playlistCount: playlistCount,
          progressPort: receivePort.sendPort,
        );
        packResult = await _runPackIsolate(request);
      } finally {
        await sub.cancel();
        receivePort.close();
      }

      // Move completed temporary archive into final destination atomically when possible.
      final finalArchiveFile = await _moveOrCopyFile(
        File(tempArchivePath),
        File(destinationPath),
      );
      final archiveSize = await finalArchiveFile.length();

      // Persist lightweight local backup metadata (basename only — never absolute paths).
      await prefs.setString(
        BackupPreferenceKeys.lastExportedAt,
        startedAt.toIso8601String(),
      );
      await prefs.setInt(
        BackupPreferenceKeys.lastExportSizeBytes,
        archiveSize,
      );
      await prefs.setString(
        BackupPreferenceKeys.lastExportFileName,
        p.basename(finalArchiveFile.path),
      );

      final manifest = BackupManifest(
        schemaVersion: BackupManifest.currentSchemaVersion,
        kind: DarkEtherArchiveKind.fullBackup,
        appVersion: _appVersion,
        exportedAt: startedAt,
        sha256Db: packResult.sha256Db,
        trackCount: trackCount,
        playlistCount: playlistCount,
      );

      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.export,
          stage: BackupStage.completed,
          progress: 1.0,
          message: 'Respaldo completado (${formatBackupBytes(archiveSize)}).',
          processedBytes: archiveSize,
          totalBytes: archiveSize,
        ),
        onProgress,
      );

      return BackupExportResult(
        archivePath: finalArchiveFile.path,
        manifest: manifest,
        sizeBytes: archiveSize,
      );
    } on BackupException catch (error) {
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.export,
          stage: BackupStage.failed,
          progress: 0.0,
          message: error.message,
        ),
        onProgress,
      );
      rethrow;
    } catch (error) {
      final wrapped = BackupException(
        BackupErrorCode.ioError,
        'Error al exportar el respaldo .darkether: $error',
        cause: error,
      );
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.export,
          stage: BackupStage.failed,
          progress: 0.0,
          message: wrapped.message,
        ),
        onProgress,
      );
      throw wrapped;
    } finally {
      await _safeDeleteDirectory(workspaceDir);
    }
  }

  /// Exports a single playlist (`kind: "playlist_bundle"`) with all its ordered
  /// tracks, metadata, audio files (`STORE`), track artwork, and playlist cover
  /// into a portable `.darkether` archive off the UI thread (`Isolate.run`).
  Future<BackupExportResult> exportPlaylistBundle({
    required String playlistId,
    required String destinationPath,
    BackupProgressCallback? onProgress,
  }) async {
    if (playlistId.trim().isEmpty) {
      throw ArgumentError.value(playlistId, 'playlistId', 'Cannot be empty.');
    }
    if (destinationPath.trim().isEmpty) {
      throw ArgumentError.value(
        destinationPath,
        'destinationPath',
        'Destination path cannot be empty.',
      );
    }

    final startedAt = _clock().toUtc();
    final workspaceDir = await _createTempWorkspace('export_playlist');

    try {
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.export,
          stage: BackupStage.preparing,
          progress: 0.04,
          message: 'Preparando exportación de playlist .darkether...',
        ),
        onProgress,
      );

      await _mediaPathResolver.ensureDirectories();
      await _database.open();

      final playlist = await _database.getPlaylistById(playlistId);
      if (playlist == null) {
        throw BackupException(
          BackupErrorCode.playlistNotFound,
          'No se encontró la playlist solicitada ($playlistId).',
        );
      }

      final tracks = await _database.getTracksForPlaylist(playlistId);
      final packTracks = <PlaylistBundlePackTrackInput>[];
      for (var i = 0; i < tracks.length; i++) {
        final track = tracks[i];
        if (!MediaPathResolver.isValidRelativePath(track.relativeAudioPath)) {
          continue;
        }
        final audioFile = _mediaPathResolver.resolveFile(track.relativeAudioPath);
        if (!audioFile.existsSync()) continue;

        String? artAbsPath;
        final relArt = track.relativeArtworkPath;
        if (relArt != null && MediaPathResolver.isValidRelativePath(relArt)) {
          final artFile = _mediaPathResolver.resolveFile(relArt);
          if (artFile.existsSync()) {
            artAbsPath = artFile.path;
          }
        }

        packTracks.add(
          PlaylistBundlePackTrackInput(
            id: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            genre: track.genre,
            category: track.category,
            durationMs: track.durationMs,
            sourceTypeWire: track.sourceType.wireValue,
            isFavorite: track.isFavorite,
            playCount: track.playCount,
            createdAtIso: track.createdAt.toUtc().toIso8601String(),
            position: i,
            sourceAudioPath: audioFile.path,
            sourceArtworkPath: artAbsPath,
          ),
        );
      }

      String? coverAbsPath;
      final relCover = playlist.relativeCoverPath;
      if (relCover != null && MediaPathResolver.isValidRelativePath(relCover)) {
        final coverFile = _mediaPathResolver.resolveFile(relCover);
        if (coverFile.existsSync()) {
          coverAbsPath = coverFile.path;
        }
      }

      final tempArchivePath = p.join(workspaceDir.path, 'playlist.darkether.tmp');
      final receivePort = ReceivePort();
      final sub = receivePort.listen((Object? payload) {
        final progress = _decodeIsolateProgress(payload);
        if (progress != null) {
          _emitProgress(progress, onProgress);
        }
      });

      final PlaylistBundlePackResponse packResult;
      try {
        final request = PlaylistBundlePackRequest(
          tempOutputPath: tempArchivePath,
          workspaceDirPath: workspaceDir.path,
          appVersion: _appVersion,
          exportedAtIso: startedAt.toIso8601String(),
          playlistId: playlist.id,
          playlistName: playlist.name,
          playlistDescription: playlist.description,
          playlistCategory: playlist.category,
          playlistStyle: playlist.styleTag,
          playlistCreatedAtIso: playlist.createdAt.toUtc().toIso8601String(),
          playlistUpdatedAtIso: playlist.updatedAt.toUtc().toIso8601String(),
          sourcePlaylistCoverPath: coverAbsPath,
          tracks: packTracks,
          progressPort: receivePort.sendPort,
        );
        packResult = await _runPackPlaylistBundleIsolate(request);
      } finally {
        await sub.cancel();
        receivePort.close();
      }

      final finalArchiveFile = await _moveOrCopyFile(
        File(tempArchivePath),
        File(destinationPath),
      );
      final archiveSize = await finalArchiveFile.length();

      final manifest = BackupManifest(
        schemaVersion: BackupManifest.currentSchemaVersion,
        kind: DarkEtherArchiveKind.playlistBundle,
        appVersion: _appVersion,
        exportedAt: startedAt,
        sha256Db: packResult.sha256Payload,
        trackCount: packResult.packedTrackCount,
        playlistCount: 1,
        playlistName: playlist.name,
        playlistCategory:
            playlist.category.trim().isEmpty ? null : playlist.category.trim(),
        playlistStyle:
            playlist.styleTag.trim().isEmpty ? null : playlist.styleTag.trim(),
      );

      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.export,
          stage: BackupStage.completed,
          progress: 1.0,
          message:
              'Playlist "${playlist.name}" exportada (${formatBackupBytes(archiveSize)}).',
          processedBytes: archiveSize,
          totalBytes: archiveSize,
        ),
        onProgress,
      );

      return BackupExportResult(
        archivePath: finalArchiveFile.path,
        manifest: manifest,
        sizeBytes: archiveSize,
      );
    } on BackupException catch (error) {
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.export,
          stage: BackupStage.failed,
          progress: 0.0,
          message: error.message,
        ),
        onProgress,
      );
      rethrow;
    } catch (error) {
      final wrapped = BackupException(
        BackupErrorCode.ioError,
        'Error al exportar la playlist .darkether: $error',
        cause: error,
      );
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.export,
          stage: BackupStage.failed,
          progress: 0.0,
          message: wrapped.message,
        ),
        onProgress,
      );
      throw wrapped;
    } finally {
      await _safeDeleteDirectory(workspaceDir);
    }
  }

  /// Non-destructively imports a shared `playlist_bundle` `.darkether` archive,
  /// deduplicating tracks by ID, audio SHA-256, and `(title, artist, duration)`
  /// so existing playlists, tracks, and media files are never deleted or duplicated.
  Future<BackupMergeSummary> mergePlaylistBundle({
    required String archivePath,
    PlaylistMergeStrategy strategy = PlaylistMergeStrategy.createIfNameExists,
    BackupProgressCallback? onProgress,
  }) async {
    final workspaceDir = await _createTempWorkspace('merge_playlist');
    final stagingDir = Directory(p.join(workspaceDir.path, 'staging'));

    try {
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.preparing,
          progress: 0.03,
          message: 'Preparando importación de playlist .darkether...',
        ),
        onProgress,
      );

      final extracted = await _extractArchiveToStaging(
        archivePath: archivePath,
        stagingDir: stagingDir,
        onProgress: onProgress,
      );
      final manifest = BackupManifest.fromJson(extracted.manifestJson);
      if (!manifest.isPlaylistBundle) {
        throw const BackupException(
          BackupErrorCode.invalidArchive,
          'El archivo seleccionado es un respaldo completo, no un paquete de playlist.',
        );
      }

      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.mergingData,
          progress: 0.76,
          message: 'Combinando pistas y verificando duplicados...',
        ),
        onProgress,
      );

      await _mediaPathResolver.ensureDirectories();
      await _database.open();

      final bundleFile = File(
        p.joinAll(<String>[
          stagingDir.path,
          ...BackupArchiveLayout.playlistBundleEntry.split('/'),
        ]),
      );
      final decoded = jsonDecode(await bundleFile.readAsString());
      if (decoded is! Map<String, dynamic>) {
        throw const BackupException(
          BackupErrorCode.missingBundlePayload,
          'playlist/bundle.json inválido.',
        );
      }

      final playlistMap = decoded['playlist'];
      final rawTracks = decoded['tracks'];
      if (playlistMap is! Map<String, dynamic> || rawTracks is! List) {
        throw const BackupException(
          BackupErrorCode.missingBundlePayload,
          'playlist/bundle.json no contiene playlist o lista de pistas.',
        );
      }

      final existingTracks = await _database.getAllTracks();
      final existingPlaylists = await _database.getAllPlaylists();

      final localIndex = await _buildLocalTrackDedupIndex(existingTracks);

      final resolvedTrackIds = <String>[];
      var addedTracks = 0;
      var reusedTracks = 0;
      var copiedAudioFiles = 0;
      var copiedArtworkFiles = 0;

      final totalIncoming = rawTracks.length;
      for (var i = 0; i < totalIncoming; i++) {
        final rawItem = rawTracks[i];
        if (rawItem is! Map) continue;
        final item = Map<String, Object?>.from(rawItem);

        final incomingId = (item['id'] as String?)?.trim() ?? '';
        final incomingTitle = (item['title'] as String?)?.trim() ?? 'Sin título';
        final incomingArtist = (item['artist'] as String?)?.trim() ?? '';
        final incomingAlbum = (item['album'] as String?)?.trim() ?? '';
        final incomingGenre = (item['genre'] as String?)?.trim() ?? '';
        final incomingCategory = (item['category'] as String?)?.trim() ?? '';
        final incomingDurationMs = (item['durationMs'] as num?)?.toInt() ?? 0;
        final incomingSourceType =
            TrackSourceType.fromWireValue(item['sourceType'] as String?);
        final incomingFavorite = (item['isFavorite'] as bool?) ?? false;
        final incomingRelAudio =
            (item['relativeAudioPath'] as String?)?.trim() ?? '';
        final incomingRelArt =
            (item['relativeArtworkPath'] as String?)?.trim();
        final incomingSha =
            (item['audioSha256'] as String?)?.trim().toLowerCase() ?? '';
        final createdRaw = item['createdAt'] as String?;
        final createdAt = (createdRaw != null
                ? DateTime.tryParse(createdRaw)?.toUtc()
                : null) ??
            _clock().toUtc();

        final stagedAudioFile = _resolveStagedMediaFile(
          stagingDir: stagingDir,
          relativeMediaPath: incomingRelAudio,
        );

        String effectiveSha = incomingSha;
        if (effectiveSha.isEmpty &&
            stagedAudioFile != null &&
            stagedAudioFile.existsSync()) {
          effectiveSha = await computeFileSha256(stagedAudioFile);
        }

        final matchedTrack = localIndex.findMatch(
          id: incomingId,
          audioSha256: effectiveSha,
          title: incomingTitle,
          artist: incomingArtist,
          durationMs: incomingDurationMs,
        );

        if (matchedTrack != null) {
          resolvedTrackIds.add(matchedTrack.id);
          reusedTracks++;
        } else {
          if (stagedAudioFile == null || !stagedAudioFile.existsSync()) {
            continue;
          }
          final newTrackId = incomingId.isNotEmpty &&
                  !localIndex.containsId(incomingId)
              ? incomingId
              : _uuid.v4();
          final audioExt = _safeExtension(stagedAudioFile.path, fallback: '.m4a');
          final targetAudioRel = _mediaPathResolver.relativeAudioPath(
            newTrackId,
            audioExt,
          );
          final targetAudioFile = _mediaPathResolver.resolveFile(targetAudioRel);
          await _copyFileStreaming(stagedAudioFile, targetAudioFile);
          copiedAudioFiles++;

          String? targetArtworkRel;
          final stagedArtFile = _resolveStagedMediaFile(
            stagingDir: stagingDir,
            relativeMediaPath: incomingRelArt,
          );
          if (stagedArtFile != null && stagedArtFile.existsSync()) {
            final artExt = _safeExtension(stagedArtFile.path, fallback: '.jpg');
            targetArtworkRel = _mediaPathResolver.relativeArtworkPath(
              'track_${newTrackId}_imp',
              extension: artExt,
            );
            await _copyFileStreaming(
              stagedArtFile,
              _mediaPathResolver.resolveFile(targetArtworkRel),
            );
            copiedArtworkFiles++;
          }

          final newTrack = Track(
            id: newTrackId,
            title: incomingTitle,
            artist: incomingArtist,
            album: incomingAlbum,
            genre: incomingGenre,
            category: incomingCategory,
            durationMs: incomingDurationMs,
            relativeAudioPath: targetAudioRel,
            relativeArtworkPath: targetArtworkRel,
            sourceType: incomingSourceType,
            isFavorite: incomingFavorite,
            playCount: 0,
            createdAt: createdAt,
          );

          await _database.upsertTrack(newTrack);
          localIndex.register(newTrack, audioSha256: effectiveSha);
          resolvedTrackIds.add(newTrack.id);
          addedTracks++;
        }

        final fraction = totalIncoming > 0 ? (i + 1) / totalIncoming : 1.0;
        _emitProgress(
          BackupProgress(
            operation: BackupOperationKind.import,
            stage: BackupStage.mergingData,
            progress: 0.76 + (fraction * 0.16),
            message: 'Procesando pistas (${i + 1}/$totalIncoming)...',
            processedFiles: i + 1,
            totalFiles: totalIncoming,
          ),
          onProgress,
        );
      }

      // Create or merge the target playlist.
      final incomingPlaylistId =
          (playlistMap['id'] as String?)?.trim() ?? '';
      final incomingName =
          ((playlistMap['name'] as String?) ?? manifest.playlistName ?? '')
              .trim();
      final effectiveBaseName =
          incomingName.isEmpty ? 'Playlist importada' : incomingName;
      final incomingDesc = (playlistMap['description'] as String?)?.trim() ?? '';
      final incomingCat = (playlistMap['category'] as String?)?.trim() ?? '';
      final incomingStyle = (playlistMap['styleTag'] as String?)?.trim() ?? '';
      final incomingCoverRel =
          (playlistMap['relativeCoverPath'] as String?)?.trim();
      final stagedCoverFile = _resolveStagedMediaFile(
        stagingDir: stagingDir,
        relativeMediaPath: incomingCoverRel,
      );

      final existingByLowerName = <String, Playlist>{
        for (final pl in existingPlaylists) pl.name.trim().toLowerCase(): pl,
      };
      final existingPlaylistIds =
          existingPlaylists.map((pl) => pl.id).toSet();
      final existingWithSameName =
          existingByLowerName[effectiveBaseName.toLowerCase()];

      final now = _clock().toUtc();
      String targetPlaylistId;
      String targetPlaylistName;
      var addedPlaylists = 0;
      var updatedPlaylists = 0;

      if (existingWithSameName != null &&
          strategy == PlaylistMergeStrategy.appendToExisting) {
        targetPlaylistId = existingWithSameName.id;
        targetPlaylistName = existingWithSameName.name;

        final currentTracks =
            await _database.getTracksForPlaylist(existingWithSameName.id);
        final existingTrackIds = currentTracks.map((t) => t.id).toSet();
        var nextPos = currentTracks.length;

        for (final trackId in resolvedTrackIds) {
          if (existingTrackIds.add(trackId)) {
            await _database.addTrackToPlaylist(
              playlistId: existingWithSameName.id,
              trackId: trackId,
              position: nextPos++,
              addedAt: now,
            );
          }
        }

        if (existingWithSameName.relativeCoverPath == null &&
            stagedCoverFile != null &&
            stagedCoverFile.existsSync()) {
          final coverExt = _safeExtension(stagedCoverFile.path, fallback: '.jpg');
          final newCoverRel = _mediaPathResolver.relativeArtworkPath(
            'playlist_${existingWithSameName.id}_imp',
            extension: coverExt,
          );
          await _copyFileStreaming(
            stagedCoverFile,
            _mediaPathResolver.resolveFile(newCoverRel),
          );
          copiedArtworkFiles++;
          await _database.upsertPlaylist(
            existingWithSameName.copyWith(
              relativeCoverPath: newCoverRel,
              updatedAt: now,
            ),
          );
        }

        updatedPlaylists = 1;
      } else {
        targetPlaylistName = existingWithSameName == null
            ? effectiveBaseName
            : _resolveUniquePlaylistName(
                baseName: effectiveBaseName,
                existingLowerNames: existingByLowerName.keys.toSet(),
              );
        targetPlaylistId = incomingPlaylistId.isNotEmpty &&
                !existingPlaylistIds.contains(incomingPlaylistId)
            ? incomingPlaylistId
            : _uuid.v4();

        String? targetCoverRel;
        if (stagedCoverFile != null && stagedCoverFile.existsSync()) {
          final coverExt = _safeExtension(stagedCoverFile.path, fallback: '.jpg');
          targetCoverRel = _mediaPathResolver.relativeArtworkPath(
            'playlist_${targetPlaylistId}_imp',
            extension: coverExt,
          );
          await _copyFileStreaming(
            stagedCoverFile,
            _mediaPathResolver.resolveFile(targetCoverRel),
          );
          copiedArtworkFiles++;
        }

        final newPlaylist = Playlist(
          id: targetPlaylistId,
          name: targetPlaylistName,
          description: incomingDesc,
          category: incomingCat,
          styleTag: incomingStyle,
          relativeCoverPath: targetCoverRel,
          sortOrder: existingPlaylists.length,
          createdAt: now,
          updatedAt: now,
        );
        await _database.upsertPlaylist(newPlaylist);

        final linkedIds = <String>{};
        var pos = 0;
        for (final trackId in resolvedTrackIds) {
          if (linkedIds.add(trackId)) {
            await _database.addTrackToPlaylist(
              playlistId: targetPlaylistId,
              trackId: trackId,
              position: pos++,
              addedAt: now,
            );
          }
        }
        addedPlaylists = 1;
      }

      final summary = BackupMergeSummary(
        manifest: manifest,
        addedTracks: addedTracks,
        reusedTracks: reusedTracks,
        addedPlaylists: addedPlaylists,
        updatedPlaylists: updatedPlaylists,
        copiedAudioFiles: copiedAudioFiles,
        copiedArtworkFiles: copiedArtworkFiles,
        totalArchiveBytes: extracted.totalArchiveBytes,
        targetPlaylistId: targetPlaylistId,
        targetPlaylistName: targetPlaylistName,
      );

      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.completed,
          progress: 1.0,
          message:
              'Playlist "$targetPlaylistName" integrada ($addedTracks nuevas, $reusedTracks ya existentes).',
        ),
        onProgress,
      );

      return summary;
    } on BackupException catch (error) {
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.failed,
          progress: 0.0,
          message: error.message,
        ),
        onProgress,
      );
      rethrow;
    } catch (error) {
      final wrapped = BackupException(
        BackupErrorCode.ioError,
        'Error al combinar la playlist .darkether: $error',
        cause: error,
      );
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.failed,
          progress: 0.0,
          message: wrapped.message,
        ),
        onProgress,
      );
      throw wrapped;
    } finally {
      await _safeDeleteDirectory(workspaceDir);
    }
  }

  /// Non-destructively merges a validated `full_backup` `.darkether` archive
  /// into the live database and `darkether_media/` directory without deleting
  /// or replacing any existing local tracks, playlists, or media files.
  Future<BackupMergeSummary> mergeFullBackup({
    required String archivePath,
    BackupProgressCallback? onProgress,
  }) async {
    final workspaceDir = await _createTempWorkspace('merge_full');
    final stagingDir = Directory(p.join(workspaceDir.path, 'staging'));
    sqflite.Database? stagedDb;

    try {
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.preparing,
          progress: 0.03,
          message: 'Preparando combinación de respaldo .darkether...',
        ),
        onProgress,
      );

      final extracted = await _extractArchiveToStaging(
        archivePath: archivePath,
        stagingDir: stagingDir,
        onProgress: onProgress,
      );
      final manifest = BackupManifest.fromJson(extracted.manifestJson);
      if (!manifest.isFullBackup) {
        throw const BackupException(
          BackupErrorCode.invalidArchive,
          'El archivo seleccionado es un paquete de playlist; usa Combinar playlist.',
        );
      }

      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.verifyingDatabase,
          progress: 0.74,
          message: 'Verificando integridad SQLite del respaldo...',
        ),
        onProgress,
      );

      final stagedDbFile = File(
        p.joinAll(<String>[
          stagingDir.path,
          ...BackupArchiveLayout.databaseEntry.split('/'),
        ]),
      );
      await _verifyStagedDatabase(stagedDbFile);

      await _mediaPathResolver.ensureDirectories();
      await _database.open();

      stagedDb = await _databaseFactory.openDatabase(
        stagedDbFile.path,
        options: sqflite.OpenDatabaseOptions(readOnly: true),
      );

      final stagedTrackRows = await stagedDb.query(
        DarkEtherDatabase.tracksTable,
        orderBy: 'created_at ASC',
      );
      final stagedTracks =
          stagedTrackRows.map(Track.fromMap).toList(growable: false);

      final stagedPlaylistRows = await stagedDb.query(
        DarkEtherDatabase.playlistsTable,
        orderBy: 'sort_order ASC, created_at ASC',
      );
      final stagedPlaylists =
          stagedPlaylistRows.map(Playlist.fromMap).toList(growable: false);

      final stagedJoinRows = await stagedDb.query(
        DarkEtherDatabase.playlistTracksTable,
        orderBy: 'playlist_id ASC, position ASC',
      );
      final stagedTracksByPlaylist = <String, List<String>>{};
      for (final row in stagedJoinRows) {
        final plId = row['playlist_id'] as String?;
        final trId = row['track_id'] as String?;
        if (plId != null && trId != null) {
          stagedTracksByPlaylist.putIfAbsent(plId, () => <String>[]).add(trId);
        }
      }

      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.mergingData,
          progress: 0.80,
          message: 'Deduplicando pistas y combinando playlists...',
        ),
        onProgress,
      );

      final existingTracks = await _database.getAllTracks();
      final existingPlaylists = await _database.getAllPlaylists();
      final localIndex = await _buildLocalTrackDedupIndex(existingTracks);

      // Hash staged audio files off UI thread so content-identical tracks
      // deduplicate cleanly even when IDs differ.
      final stagedAudioPaths = <String, String>{};
      for (final stagedTrack in stagedTracks) {
        final file = _resolveStagedMediaFile(
          stagingDir: stagingDir,
          relativeMediaPath: stagedTrack.relativeAudioPath,
        );
        if (file != null && file.existsSync()) {
          stagedAudioPaths[stagedTrack.id] = file.path;
        }
      }
      final stagedShaByTrackId = stagedAudioPaths.isEmpty
          ? const <String, String>{}
          : await _runSha256MapIsolate(stagedAudioPaths);

      final stagedToLiveTrackId = <String, String>{};
      var addedTracks = 0;
      var reusedTracks = 0;
      var copiedAudioFiles = 0;
      var copiedArtworkFiles = 0;

      for (var i = 0; i < stagedTracks.length; i++) {
        final stagedTrack = stagedTracks[i];
        final stagedSha = stagedShaByTrackId[stagedTrack.id] ?? '';

        final match = localIndex.findMatch(
          id: stagedTrack.id,
          audioSha256: stagedSha,
          title: stagedTrack.title,
          artist: stagedTrack.artist,
          durationMs: stagedTrack.durationMs,
        );

        if (match != null) {
          stagedToLiveTrackId[stagedTrack.id] = match.id;
          reusedTracks++;
          continue;
        }

        final stagedAudioFile = _resolveStagedMediaFile(
          stagingDir: stagingDir,
          relativeMediaPath: stagedTrack.relativeAudioPath,
        );
        if (stagedAudioFile == null || !stagedAudioFile.existsSync()) {
          continue;
        }

        final newTrackId = !localIndex.containsId(stagedTrack.id)
            ? stagedTrack.id
            : _uuid.v4();
        final audioExt = _safeExtension(stagedAudioFile.path, fallback: '.m4a');
        final targetAudioRel = _mediaPathResolver.relativeAudioPath(
          newTrackId,
          audioExt,
        );
        await _copyFileStreaming(
          stagedAudioFile,
          _mediaPathResolver.resolveFile(targetAudioRel),
        );
        copiedAudioFiles++;

        String? targetArtworkRel;
        final stagedArtFile = _resolveStagedMediaFile(
          stagingDir: stagingDir,
          relativeMediaPath: stagedTrack.relativeArtworkPath,
        );
        if (stagedArtFile != null && stagedArtFile.existsSync()) {
          final artExt = _safeExtension(stagedArtFile.path, fallback: '.jpg');
          targetArtworkRel = _mediaPathResolver.relativeArtworkPath(
            'track_${newTrackId}_mrg',
            extension: artExt,
          );
          await _copyFileStreaming(
            stagedArtFile,
            _mediaPathResolver.resolveFile(targetArtworkRel),
          );
          copiedArtworkFiles++;
        }

        final insertedTrack = stagedTrack.copyWith(
          id: newTrackId,
          relativeAudioPath: targetAudioRel,
          relativeArtworkPath: targetArtworkRel,
          clearArtworkPath: targetArtworkRel == null,
        );
        await _database.upsertTrack(insertedTrack);
        localIndex.register(insertedTrack, audioSha256: stagedSha);
        stagedToLiveTrackId[stagedTrack.id] = newTrackId;
        addedTracks++;
      }

      final localPlaylistsById = <String, Playlist>{
        for (final pl in existingPlaylists) pl.id: pl,
      };
      final localPlaylistsByLowerName = <String, Playlist>{
        for (final pl in existingPlaylists) pl.name.trim().toLowerCase(): pl,
      };
      var nextSortOrder = existingPlaylists.length;
      var addedPlaylists = 0;
      var updatedPlaylists = 0;
      final now = _clock().toUtc();

      for (final stagedPl in stagedPlaylists) {
        final existingPl = localPlaylistsById[stagedPl.id] ??
            localPlaylistsByLowerName[stagedPl.name.trim().toLowerCase()];
        final mappedTrackIds = (stagedTracksByPlaylist[stagedPl.id] ?? const <String>[])
            .map((id) => stagedToLiveTrackId[id])
            .whereType<String>()
            .toList(growable: false);

        final stagedCoverFile = _resolveStagedMediaFile(
          stagingDir: stagingDir,
          relativeMediaPath: stagedPl.relativeCoverPath,
        );

        if (existingPl == null) {
          final newPlId = !localPlaylistsById.containsKey(stagedPl.id)
              ? stagedPl.id
              : _uuid.v4();
          String? targetCoverRel;
          if (stagedCoverFile != null && stagedCoverFile.existsSync()) {
            final coverExt = _safeExtension(stagedCoverFile.path, fallback: '.jpg');
            targetCoverRel = _mediaPathResolver.relativeArtworkPath(
              'playlist_${newPlId}_mrg',
              extension: coverExt,
            );
            await _copyFileStreaming(
              stagedCoverFile,
              _mediaPathResolver.resolveFile(targetCoverRel),
            );
            copiedArtworkFiles++;
          }

          final createdPl = stagedPl.copyWith(
            id: newPlId,
            relativeCoverPath: targetCoverRel,
            clearCoverPath: targetCoverRel == null,
            sortOrder: nextSortOrder++,
            updatedAt: now,
          );
          await _database.upsertPlaylist(createdPl);
          localPlaylistsById[createdPl.id] = createdPl;
          localPlaylistsByLowerName[createdPl.name.trim().toLowerCase()] = createdPl;

          final linked = <String>{};
          var pos = 0;
          for (final trackId in mappedTrackIds) {
            if (linked.add(trackId)) {
              await _database.addTrackToPlaylist(
                playlistId: createdPl.id,
                trackId: trackId,
                position: pos++,
                addedAt: now,
              );
            }
          }
          addedPlaylists++;
        } else {
          final liveTracks = await _database.getTracksForPlaylist(existingPl.id);
          final existingTrackIds = liveTracks.map((t) => t.id).toSet();
          var nextPos = liveTracks.length;
          var appendedAny = false;

          for (final trackId in mappedTrackIds) {
            if (existingTrackIds.add(trackId)) {
              await _database.addTrackToPlaylist(
                playlistId: existingPl.id,
                trackId: trackId,
                position: nextPos++,
                addedAt: now,
              );
              appendedAny = true;
            }
          }

          if (existingPl.relativeCoverPath == null &&
              stagedCoverFile != null &&
              stagedCoverFile.existsSync()) {
            final coverExt = _safeExtension(stagedCoverFile.path, fallback: '.jpg');
            final newCoverRel = _mediaPathResolver.relativeArtworkPath(
              'playlist_${existingPl.id}_mrg',
              extension: coverExt,
            );
            await _copyFileStreaming(
              stagedCoverFile,
              _mediaPathResolver.resolveFile(newCoverRel),
            );
            copiedArtworkFiles++;
            await _database.upsertPlaylist(
              existingPl.copyWith(
                relativeCoverPath: newCoverRel,
                updatedAt: now,
              ),
            );
            appendedAny = true;
          }

          if (appendedAny) {
            updatedPlaylists++;
          }
        }
      }

      final summary = BackupMergeSummary(
        manifest: manifest,
        addedTracks: addedTracks,
        reusedTracks: reusedTracks,
        addedPlaylists: addedPlaylists,
        updatedPlaylists: updatedPlaylists,
        copiedAudioFiles: copiedAudioFiles,
        copiedArtworkFiles: copiedArtworkFiles,
        totalArchiveBytes: extracted.totalArchiveBytes,
      );

      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.completed,
          progress: 1.0,
          message:
              'Combinación completada: $addedTracks pistas nuevas, '
              '$addedPlaylists playlists añadidas.',
        ),
        onProgress,
      );

      return summary;
    } on BackupException catch (error) {
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.failed,
          progress: 0.0,
          message: error.message,
        ),
        onProgress,
      );
      rethrow;
    } catch (error) {
      final wrapped = BackupException(
        BackupErrorCode.ioError,
        'Error al combinar el respaldo .darkether: $error',
        cause: error,
      );
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.failed,
          progress: 0.0,
          message: wrapped.message,
        ),
        onProgress,
      );
      throw wrapped;
    } finally {
      if (stagedDb != null && stagedDb.isOpen) {
        await stagedDb.close();
      }
      await _safeDeleteDirectory(workspaceDir);
    }
  }

  @override
  Future<BackupManifest> inspectBackup({required String archivePath}) async {
    try {
      final request = BackupInspectRequest(archivePath: archivePath);
      final manifestMap = await _runInspectIsolate(request);
      return BackupManifest.fromJson(manifestMap);
    } on BackupException {
      rethrow;
    } catch (error) {
      throw BackupException(
        BackupErrorCode.invalidArchive,
        'No se pudo inspeccionar el archivo .darkether.',
        cause: error,
      );
    }
  }

  @override
  Future<BackupRestoreResult> importBackup({required String archivePath}) async {
    final summary = await importFullBackup(archivePath: archivePath);
    return summary.result;
  }

  /// Validates and atomically restores a `.darkether` backup archive.
  ///
  /// - Runs extraction, Zip Slip defense, manifest checks, and SHA-256 verification
  ///   in `staging/` off the UI thread (`Isolate.run`).
  /// - Runs SQLite `PRAGMA integrity_check` and relative-path checks on the staged DB
  ///   before invoking [beforeSwap] or mutating any live file.
  /// - Performs an atomic swap with automatic rollback of DB, media, and preferences
  ///   if any failure occurs mid-swap.
  Future<BackupImportSummary> importFullBackup({
    required String archivePath,
    Future<void> Function()? beforeSwap,
    BackupProgressCallback? onProgress,
  }) async {
    final workspaceDir = await _createTempWorkspace('import');
    final stagingDir = Directory(p.join(workspaceDir.path, 'staging'));
    final rollbackDir = Directory(p.join(workspaceDir.path, 'rollback'));

    try {
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.preparing,
          progress: 0.03,
          message: 'Preparando validación del archivo .darkether...',
        ),
        onProgress,
      );

      // Step 1: Extract & cryptographically verify inside staging/ off UI thread.
      final receivePort = ReceivePort();
      final sub = receivePort.listen((Object? payload) {
        final progress = _decodeIsolateProgress(payload);
        if (progress != null) {
          _emitProgress(progress, onProgress);
        }
      });

      final BackupExtractResponse extracted;
      try {
        final request = BackupExtractRequest(
          archivePath: archivePath,
          stagingDirPath: stagingDir.path,
          progressPort: receivePort.sendPort,
        );
        extracted = await _runExtractIsolate(request);
      } finally {
        await sub.cancel();
        receivePort.close();
      }

      final manifest = BackupManifest.fromJson(extracted.manifestJson);
      if (manifest.isPlaylistBundle) {
        throw const BackupException(
          BackupErrorCode.invalidArchive,
          'Este archivo es una playlist compartida (.darkether). Usa "Integrar playlist".',
        );
      }

      // Step 2: Verify staged SQLite integrity & schema BEFORE touching live data.
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.verifyingDatabase,
          progress: 0.76,
          message: 'Verificando integridad estructural de SQLite...',
        ),
        onProgress,
      );

      final stagedDbFile = File(
        p.joinAll(<String>[
          stagingDir.path,
          ...BackupArchiveLayout.databaseEntry.split('/'),
        ]),
      );
      final verifiedCounts = await _verifyStagedDatabase(stagedDbFile);

      // Ensure live DB path is known before closing it for swap.
      await _database.open();
      final liveDbPath = _database.databasePath;
      if (liveDbPath == null || liveDbPath.isEmpty) {
        throw const BackupException(
          BackupErrorCode.ioError,
          'No se pudo determinar la ruta de la base de datos activa.',
        );
      }

      // Parse staged preferences before touching live data so malformed JSON fails early.
      final stagedPrefsFile = File(
        p.joinAll(<String>[
          stagingDir.path,
          ...BackupArchiveLayout.preferencesEntry.split('/'),
        ]),
      );
      final Map<String, Object?>? parsedStagedPrefs = extracted.hasPreferencesFile
          ? _parsePreferencesFile(stagedPrefsFile)
          : null;

      // Step 3: Pause/stop audio and close live DB cleanly.
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.swappingFiles,
          progress: 0.84,
          message: 'Deteniendo reproducción y reemplazando biblioteca...',
        ),
        onProgress,
      );

      final effectiveBeforeSwap = beforeSwap ?? _defaultBeforeSwap;
      if (effectiveBeforeSwap != null) {
        await effectiveBeforeSwap();
      }
      await _database.close();

      // Snapshot current SharedPreferences in memory for full rollback safety.
      final prefs = await _preferencesLoader();
      final previousPrefsSnapshot = _capturePreferencesSnapshot(prefs);

      // Step 4: Atomic swap with guaranteed rollback on any error.
      await rollbackDir.create(recursive: true);
      final rollbackDbDir = Directory(p.join(rollbackDir.path, 'db'));
      final rollbackMediaDir = Directory(p.join(rollbackDir.path, 'media'));
      var movedLiveDb = false;
      var movedLiveMedia = false;

      try {
        movedLiveDb = await _backupLiveDatabaseToRollback(
          liveDbPath: liveDbPath,
          rollbackDbDir: rollbackDbDir,
        );
        movedLiveMedia = await _backupLiveMediaToRollback(
          liveMediaDir: _mediaPathResolver.mediaRootDir,
          rollbackMediaDir: rollbackMediaDir,
        );

        // Place staged SQLite file at live DB location.
        await _moveOrCopyFile(stagedDbFile, File(liveDbPath));

        // Optional fault injection hook for automated rollback testing.
        if (_onDuringSwapForTest != null) {
          await _onDuringSwapForTest();
        }

        // Place staged media tree into live darkether_media/.
        final stagedMediaDir = Directory(p.join(stagingDir.path, 'media'));
        await _installStagedMedia(
          stagedMediaDir: stagedMediaDir,
          liveMediaDir: _mediaPathResolver.mediaRootDir,
        );

        // Step 5: Restore SharedPreferences.
        _emitProgress(
          BackupProgress(
            operation: BackupOperationKind.import,
            stage: BackupStage.restoringPreferences,
            progress: 0.92,
            message: 'Restaurando preferencias de la aplicación...',
          ),
          onProgress,
        );

        var restoredPrefsCount = 0;
        if (parsedStagedPrefs != null) {
          restoredPrefsCount = await _applyPreferencesSnapshot(
            prefs,
            parsedStagedPrefs,
          );
        }

        // Step 6: Re-open live DB and verify restored data is readable.
        await _database.open();
        final finalTrackCount = await _database.countTracks();
        final finalPlaylistCount = await _database.countPlaylists();

        final result = BackupRestoreResult(
          manifest: manifest,
          restoredTracks: finalTrackCount,
          restoredPlaylists: finalPlaylistCount,
        );

        _emitProgress(
          BackupProgress(
            operation: BackupOperationKind.import,
            stage: BackupStage.completed,
            progress: 1.0,
            message: 'Restauración 1:1 completada '
                '($finalTrackCount pistas, $finalPlaylistCount playlists).',
          ),
          onProgress,
        );

        // Consistency note: verifiedCounts matched staged DB before swap.
        assert(
          verifiedCounts.tracks == finalTrackCount &&
              verifiedCounts.playlists == finalPlaylistCount,
        );

        return BackupImportSummary(
          result: result,
          restoredAudioFiles: extracted.extractedAudioFiles,
          restoredArtworkFiles: extracted.extractedArtworkFiles,
          restoredPreferencesCount: restoredPrefsCount,
          totalArchiveBytes: extracted.totalArchiveBytes,
        );
      } catch (swapError) {
        _emitProgress(
          BackupProgress(
            operation: BackupOperationKind.import,
            stage: BackupStage.rollingBack,
            progress: 0.90,
            message: 'Error durante el reemplazo. Ejecutando rollback automático...',
          ),
          onProgress,
        );

        try {
          await _rollbackLiveState(
            liveDbPath: liveDbPath,
            liveMediaDir: _mediaPathResolver.mediaRootDir,
            rollbackDbDir: rollbackDbDir,
            rollbackMediaDir: rollbackMediaDir,
            hadLiveDb: movedLiveDb,
            hadLiveMedia: movedLiveMedia,
            prefs: prefs,
            previousPrefsSnapshot: previousPrefsSnapshot,
          );
        } catch (rollbackError) {
          throw BackupException(
            BackupErrorCode.swapAndRollbackFailed,
            'Falló el reemplazo y también el rollback automático.',
            cause: <Object>[swapError, rollbackError],
          );
        }

        if (swapError is BackupException) {
          throw BackupException(
            BackupErrorCode.swapFailedRolledBack,
            '${swapError.message} Se restauró tu biblioteca anterior sin pérdidas.',
            cause: swapError,
          );
        }
        throw BackupException(
          BackupErrorCode.swapFailedRolledBack,
          'Error al aplicar el respaldo; se restauró tu biblioteca anterior intacta.',
          cause: swapError,
        );
      }
    } on BackupException catch (error) {
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.failed,
          progress: 0.0,
          message: error.message,
        ),
        onProgress,
      );
      rethrow;
    } catch (error) {
      final wrapped = BackupException(
        BackupErrorCode.ioError,
        'Error inesperado durante la importación: $error',
        cause: error,
      );
      _emitProgress(
        BackupProgress(
          operation: BackupOperationKind.import,
          stage: BackupStage.failed,
          progress: 0.0,
          message: wrapped.message,
        ),
        onProgress,
      );
      throw wrapped;
    } finally {
      await _safeDeleteDirectory(workspaceDir);
    }
  }

  /// Scans `darkether_media/audio/` and `darkether_media/artwork/` and deletes
  /// all files not referenced by any `tracks` or `playlists` row in SQLite.
  Future<OrphanCleanupResult> purgeOrphanedMediaFiles() async {
    await _mediaPathResolver.ensureDirectories();
    await _database.open();
    final gc = MediaFileGarbageCollector(
      database: _database,
      pathResolver: _mediaPathResolver,
    );
    return gc.purgeOrphanedMediaFiles();
  }

  /// Calculates occupied disk storage (audio, artwork, SQLite) and reads last
  /// backup metadata without blocking the UI thread.
  Future<BackupStorageMetrics> getStorageMetrics() async {
    await _mediaPathResolver.ensureDirectories();
    await _database.open();

    final trackCount = await _database.countTracks();
    final playlistCount = await _database.countPlaylists();
    final diskUsage = await _runDiskUsageIsolate(
      MediaDiskUsageRequest(
        mediaRootPath: _mediaPathResolver.mediaRootDir.path,
        databasePath: _database.databasePath,
      ),
    );

    final prefs = await _preferencesLoader();
    final lastExportRaw = prefs.getString(BackupPreferenceKeys.lastExportedAt);
    final lastExportAt =
        lastExportRaw != null ? DateTime.tryParse(lastExportRaw)?.toUtc() : null;
    final lastExportSize =
        prefs.getInt(BackupPreferenceKeys.lastExportSizeBytes);
    final lastExportFileName =
        prefs.getString(BackupPreferenceKeys.lastExportFileName);

    return BackupStorageMetrics(
      audioBytes: diskUsage.audioBytes,
      artworkBytes: diskUsage.artworkBytes,
      databaseBytes: diskUsage.databaseBytes,
      audioFileCount: diskUsage.audioFileCount,
      artworkFileCount: diskUsage.artworkFileCount,
      trackCount: trackCount,
      playlistCount: playlistCount,
      lastBackupAt: lastExportAt,
      lastBackupSizeBytes: lastExportSize,
      lastBackupFileName: lastExportFileName,
    );
  }

  Future<({int tracks, int playlists})> _verifyStagedDatabase(
    File stagedDbFile,
  ) async {
    sqflite.Database? db;
    try {
      db = await _databaseFactory.openDatabase(
        stagedDbFile.path,
        options: sqflite.OpenDatabaseOptions(readOnly: true),
      );

      final integrityRows = await db.rawQuery('PRAGMA integrity_check');
      final integrityStatus = integrityRows.isNotEmpty
          ? integrityRows.first.values.first?.toString().toLowerCase()
          : null;
      if (integrityStatus != 'ok') {
        throw BackupException(
          BackupErrorCode.corruptDatabase,
          'PRAGMA integrity_check falló: $integrityStatus',
        );
      }

      final tableRows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final tableNames = tableRows
          .map((row) => row['name']?.toString() ?? '')
          .toSet();
      const requiredTables = <String>{
        DarkEtherDatabase.tracksTable,
        DarkEtherDatabase.playlistsTable,
        DarkEtherDatabase.playlistTracksTable,
      };
      if (!tableNames.containsAll(requiredTables)) {
        throw const BackupException(
          BackupErrorCode.corruptDatabase,
          'La base de datos del respaldo no contiene las tablas requeridas de DarkEther.',
        );
      }

      // Enforce 1:1 relative-path invariant on staged records before swap.
      final trackPaths = await db.rawQuery(
        'SELECT relative_audio_path, relative_artwork_path '
        'FROM ${DarkEtherDatabase.tracksTable}',
      );
      for (final row in trackPaths) {
        final audioPath = row['relative_audio_path'] as String?;
        if (audioPath == null || !MediaPathResolver.isValidRelativePath(audioPath)) {
          throw BackupException(
            BackupErrorCode.unsafePath,
            'Ruta de audio no relativa detectada en el respaldo: "$audioPath".',
          );
        }
        final artPath = row['relative_artwork_path'] as String?;
        if (artPath != null && !MediaPathResolver.isValidRelativePath(artPath)) {
          throw BackupException(
            BackupErrorCode.unsafePath,
            'Ruta de carátula no relativa detectada en el respaldo: "$artPath".',
          );
        }
      }

      final playlistPaths = await db.rawQuery(
        'SELECT relative_cover_path FROM ${DarkEtherDatabase.playlistsTable}',
      );
      for (final row in playlistPaths) {
        final coverPath = row['relative_cover_path'] as String?;
        if (coverPath != null &&
            !MediaPathResolver.isValidRelativePath(coverPath)) {
          throw BackupException(
            BackupErrorCode.unsafePath,
            'Ruta de portada de playlist no relativa detectada: "$coverPath".',
          );
        }
      }

      final trackCountResult = await db.rawQuery(
        'SELECT COUNT(*) FROM ${DarkEtherDatabase.tracksTable}',
      );
      final playlistCountResult = await db.rawQuery(
        'SELECT COUNT(*) FROM ${DarkEtherDatabase.playlistsTable}',
      );

      return (
        tracks: sqflite.Sqflite.firstIntValue(trackCountResult) ?? 0,
        playlists: sqflite.Sqflite.firstIntValue(playlistCountResult) ?? 0,
      );
    } on BackupException {
      rethrow;
    } catch (error) {
      throw BackupException(
        BackupErrorCode.corruptDatabase,
        'No se pudo validar la base de datos SQLite del respaldo.',
        cause: error,
      );
    } finally {
      if (db != null && db.isOpen) {
        await db.close();
      }
    }
  }

  Future<void> _writePreferencesSnapshot(
    SharedPreferences prefs,
    File targetFile,
  ) async {
    final entries = <String, Object?>{};
    final keys = prefs.getKeys().where(_preferenceFilter).toList()..sort();

    for (final key in keys) {
      final value = prefs.get(key);
      final encoded = _encodePreferenceValue(value);
      if (encoded != null) {
        entries[key] = encoded;
      }
    }

    final payload = <String, Object?>{
      'formatVersion': 1,
      'entries': entries,
    };
    await targetFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(payload),
      flush: true,
    );
  }

  Map<String, Object?> _capturePreferencesSnapshot(SharedPreferences prefs) {
    final snapshot = <String, Object?>{};
    for (final key in prefs.getKeys().where(_preferenceFilter)) {
      final value = prefs.get(key);
      if (value is List<String>) {
        snapshot[key] = List<String>.from(value);
      } else if (value is List) {
        snapshot[key] = value.map((e) => e.toString()).toList(growable: false);
      } else {
        snapshot[key] = value;
      }
    }
    return snapshot;
  }

  Map<String, Object?> _parsePreferencesFile(File prefsFile) {
    try {
      final decoded = jsonDecode(prefsFile.readAsStringSync());
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('prefs/settings.json debe ser un objeto JSON.');
      }

      // Format v1 typed envelope: { "formatVersion": 1, "entries": { k: {type, value} } }
      final entriesRaw = decoded['entries'];
      if (entriesRaw is Map<String, dynamic>) {
        final result = <String, Object?>{};
        for (final entry in entriesRaw.entries) {
          if (!_preferenceFilter(entry.key)) continue;
          result[entry.key] = _decodeTypedPreference(entry.value);
        }
        return result;
      }

      // Fallback support for flat JSON key-value maps.
      final flatResult = <String, Object?>{};
      for (final entry in decoded.entries) {
        if (entry.key == 'formatVersion' || !_preferenceFilter(entry.key)) {
          continue;
        }
        final v = entry.value;
        if (v is bool || v is int || v is double || v is String) {
          flatResult[entry.key] = v;
        } else if (v is List) {
          flatResult[entry.key] = v.map((e) => e.toString()).toList();
        }
      }
      return flatResult;
    } catch (error) {
      throw BackupException(
        BackupErrorCode.invalidPreferences,
        'Error al parsear prefs/settings.json.',
        cause: error,
      );
    }
  }

  Future<int> _applyPreferencesSnapshot(
    SharedPreferences prefs,
    Map<String, Object?> restoredValues,
  ) async {
    // Remove existing backupable keys to guarantee exact 1:1 state.
    final existingKeys = prefs.getKeys().where(_preferenceFilter).toList();
    for (final key in existingKeys) {
      await prefs.remove(key);
    }

    var written = 0;
    for (final entry in restoredValues.entries) {
      final key = entry.key;
      final value = entry.value;
      if (!_preferenceFilter(key)) continue;
      if (value is bool) {
        await prefs.setBool(key, value);
        written++;
      } else if (value is int) {
        await prefs.setInt(key, value);
        written++;
      } else if (value is double) {
        await prefs.setDouble(key, value);
        written++;
      } else if (value is String) {
        await prefs.setString(key, value);
        written++;
      } else if (value is List<String>) {
        await prefs.setStringList(key, value);
        written++;
      }
    }
    return written;
  }

  Map<String, Object?>? _encodePreferenceValue(Object? value) {
    if (value is bool) {
      return <String, Object?>{'type': 'bool', 'value': value};
    }
    if (value is int) {
      return <String, Object?>{'type': 'int', 'value': value};
    }
    if (value is double) {
      return <String, Object?>{'type': 'double', 'value': value};
    }
    if (value is String) {
      return <String, Object?>{'type': 'string', 'value': value};
    }
    if (value is List) {
      return <String, Object?>{
        'type': 'stringList',
        'value': value.map((e) => e.toString()).toList(growable: false),
      };
    }
    return null;
  }

  Object? _decodeTypedPreference(Object? raw) {
    if (raw is Map<String, dynamic>) {
      final type = raw['type'] as String?;
      final value = raw['value'];
      return switch (type) {
        'bool' when value is bool => value,
        'int' when value is num => value.toInt(),
        'double' when value is num => value.toDouble(),
        'string' when value is String => value,
        'stringList' when value is List =>
          value.map((e) => e.toString()).toList(growable: false),
        _ => null,
      };
    }
    if (raw is bool || raw is int || raw is double || raw is String) {
      return raw;
    }
    if (raw is List) {
      return raw.map((e) => e.toString()).toList(growable: false);
    }
    return null;
  }

  Future<bool> _backupLiveDatabaseToRollback({
    required String liveDbPath,
    required Directory rollbackDbDir,
  }) async {
    final mainDb = File(liveDbPath);
    if (!mainDb.existsSync()) {
      return false;
    }
    await rollbackDbDir.create(recursive: true);

    final suffixes = <String>['', '-wal', '-shm', '-journal'];
    for (final suffix in suffixes) {
      final source = File('$liveDbPath$suffix');
      if (source.existsSync()) {
        final target = File(
          p.join(rollbackDbDir.path, '${p.basename(liveDbPath)}$suffix'),
        );
        await _moveOrCopyFile(source, target);
      }
    }
    return true;
  }

  Future<bool> _backupLiveMediaToRollback({
    required Directory liveMediaDir,
    required Directory rollbackMediaDir,
  }) async {
    if (!liveMediaDir.existsSync()) {
      return false;
    }
    await _moveOrCopyDirectory(liveMediaDir, rollbackMediaDir);
    return true;
  }

  Future<void> _installStagedMedia({
    required Directory stagedMediaDir,
    required Directory liveMediaDir,
  }) async {
    if (liveMediaDir.existsSync()) {
      await liveMediaDir.delete(recursive: true);
    }
    if (stagedMediaDir.existsSync()) {
      await _moveOrCopyDirectory(stagedMediaDir, liveMediaDir);
    }
    await _mediaPathResolver.ensureDirectories();
  }

  Future<void> _rollbackLiveState({
    required String liveDbPath,
    required Directory liveMediaDir,
    required Directory rollbackDbDir,
    required Directory rollbackMediaDir,
    required bool hadLiveDb,
    required bool hadLiveMedia,
    required SharedPreferences prefs,
    required Map<String, Object?> previousPrefsSnapshot,
  }) async {
    try {
      await _database.close();
    } catch (_) {}

    // Remove any partially swapped DB files.
    for (final suffix in const <String>['', '-wal', '-shm', '-journal']) {
      final partial = File('$liveDbPath$suffix');
      if (partial.existsSync()) {
        await partial.delete();
      }
    }

    if (hadLiveDb && rollbackDbDir.existsSync()) {
      await for (final entity in rollbackDbDir.list(followLinks: false)) {
        if (entity is File) {
          final target = File(
            p.join(p.dirname(liveDbPath), p.basename(entity.path)),
          );
          await _moveOrCopyFile(entity, target);
        }
      }
    }

    if (liveMediaDir.existsSync()) {
      await liveMediaDir.delete(recursive: true);
    }
    if (hadLiveMedia && rollbackMediaDir.existsSync()) {
      await _moveOrCopyDirectory(rollbackMediaDir, liveMediaDir);
    } else {
      await _mediaPathResolver.ensureDirectories();
    }

    await _applyPreferencesSnapshot(prefs, previousPrefsSnapshot);

    // Re-open active DB so the app stays operational after rollback.
    await _database.open();
  }

  Future<Directory> _createTempWorkspace(String prefix) async {
    final baseDir = _workingDirectory ?? _mediaPathResolver.mediaRootDir.parent;
    final workspacesRoot = Directory(
      p.join(baseDir.path, '.darkether_backup_tmp'),
    );
    if (!workspacesRoot.existsSync()) {
      await workspacesRoot.create(recursive: true);
    }
    return workspacesRoot.createTemp('${prefix}_');
  }

  Future<void> _safeDeleteDirectory(Directory dir) async {
    try {
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {
      // Best-effort cleanup of temporary workspace.
    }
  }

  Future<File> _moveOrCopyFile(File source, File destination) async {
    final parent = destination.parent;
    if (!parent.existsSync()) {
      await parent.create(recursive: true);
    }
    if (destination.existsSync()) {
      await destination.delete();
    }
    try {
      return await source.rename(destination.path);
    } on FileSystemException {
      // Cross-device rename fallback: stream copy then delete source.
      final sink = destination.openWrite();
      try {
        await sink.addStream(source.openRead());
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (source.existsSync()) {
        await source.delete();
      }
      return destination;
    }
  }

  Future<void> _moveOrCopyDirectory(Directory source, Directory destination) async {
    if (destination.existsSync()) {
      await destination.delete(recursive: true);
    }
    if (!destination.parent.existsSync()) {
      await destination.parent.create(recursive: true);
    }
    try {
      await source.rename(destination.path);
      return;
    } on FileSystemException {
      await destination.create(recursive: true);
      await for (final entity in source.list(recursive: true, followLinks: false)) {
        final rel = p.relative(entity.path, from: source.path);
        final targetPath = p.join(destination.path, rel);
        if (entity is Directory) {
          await Directory(targetPath).create(recursive: true);
        } else if (entity is File) {
          final targetFile = File(targetPath);
          if (!targetFile.parent.existsSync()) {
            await targetFile.parent.create(recursive: true);
          }
          final sink = targetFile.openWrite();
          try {
            await sink.addStream(entity.openRead());
            await sink.flush();
          } finally {
            await sink.close();
          }
        }
      }
      await source.delete(recursive: true);
    }
  }

  void _emitProgress(
    BackupProgress progress,
    BackupProgressCallback? onProgress,
  ) {
    onProgress?.call(progress);
    if (!_isDisposed && !_progressController.isClosed) {
      _progressController.add(progress);
    }
  }

  Future<BackupExtractResponse> _extractArchiveToStaging({
    required String archivePath,
    required Directory stagingDir,
    BackupProgressCallback? onProgress,
  }) async {
    final receivePort = ReceivePort();
    final sub = receivePort.listen((Object? payload) {
      final progress = _decodeIsolateProgress(payload);
      if (progress != null) {
        _emitProgress(progress, onProgress);
      }
    });

    try {
      final request = BackupExtractRequest(
        archivePath: archivePath,
        stagingDirPath: stagingDir.path,
        progressPort: receivePort.sendPort,
      );
      return await _runExtractIsolate(request);
    } finally {
      await sub.cancel();
      receivePort.close();
    }
  }

  Future<_LocalTrackDedupIndex> _buildLocalTrackDedupIndex(
    List<Track> existingTracks,
  ) async {
    final audioPaths = <String, String>{};
    for (final track in existingTracks) {
      if (!MediaPathResolver.isValidRelativePath(track.relativeAudioPath)) {
        continue;
      }
      final file = _mediaPathResolver.resolveFile(track.relativeAudioPath);
      if (file.existsSync()) {
        audioPaths[track.id] = file.path;
      }
    }
    final shaMap = audioPaths.isEmpty
        ? const <String, String>{}
        : await _runSha256MapIsolate(audioPaths);
    final index = _LocalTrackDedupIndex();
    for (final track in existingTracks) {
      index.register(track, audioSha256: shaMap[track.id] ?? '');
    }
    return index;
  }

  File? _resolveStagedMediaFile({
    required Directory stagingDir,
    required String? relativeMediaPath,
  }) {
    final rel = relativeMediaPath?.trim();
    if (rel == null || rel.isEmpty) return null;
    if (!MediaPathResolver.isValidRelativePath(rel)) return null;
    final canonicalStaging = p.canonicalize(stagingDir.path);
    final targetPath = p.joinAll(<String>[
      canonicalStaging,
      'media',
      ...rel.split('/'),
    ]);
    final normalized = p.normalize(p.absolute(targetPath));
    if (!p.isWithin(canonicalStaging, normalized)) {
      return null;
    }
    return File(normalized);
  }

  Future<void> _copyFileStreaming(File source, File destination) async {
    final parent = destination.parent;
    if (!parent.existsSync()) {
      await parent.create(recursive: true);
    }
    if (destination.existsSync()) {
      await destination.delete();
    }
    final sink = destination.openWrite();
    try {
      await sink.addStream(source.openRead());
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  String _safeExtension(String filePath, {required String fallback}) {
    final ext = p.extension(filePath).toLowerCase().trim();
    if (ext.isEmpty || ext.length > 10 || !RegExp(r'^\.[a-z0-9]+$').hasMatch(ext)) {
      return fallback;
    }
    return ext;
  }

  String _resolveUniquePlaylistName({
    required String baseName,
    required Set<String> existingLowerNames,
  }) {
    final importedCandidate = '$baseName (Importada)';
    if (!existingLowerNames.contains(importedCandidate.toLowerCase())) {
      return importedCandidate;
    }
    var counter = 2;
    while (true) {
      final candidate = '$baseName ($counter)';
      if (!existingLowerNames.contains(candidate.toLowerCase())) {
        return candidate;
      }
      counter++;
    }
  }

  /// Static Isolate.run launchers guarantee zero implicit capture of `this`
  /// (which holds non-sendable stream controllers and SQLite handles).
  static Future<BackupPackResponse> _runPackIsolate(
    BackupPackRequest request,
  ) {
    return Isolate.run(() => packBackupInIsolate(request));
  }

  static Future<PlaylistBundlePackResponse> _runPackPlaylistBundleIsolate(
    PlaylistBundlePackRequest request,
  ) {
    return Isolate.run(() => packPlaylistBundleInIsolate(request));
  }

  static Future<Map<String, String>> _runSha256MapIsolate(
    Map<String, String> idToAbsolutePath,
  ) {
    return Isolate.run(() => computeFileSha256MapInIsolate(idToAbsolutePath));
  }

  static Future<BackupExtractResponse> _runExtractIsolate(
    BackupExtractRequest request,
  ) {
    return Isolate.run(() => extractAndValidateBackupInIsolate(request));
  }

  static Future<Map<String, Object?>> _runInspectIsolate(
    BackupInspectRequest request,
  ) {
    return Isolate.run(() => inspectBackupInIsolate(request));
  }

  static Future<MediaDiskUsageSnapshot> _runDiskUsageIsolate(
    MediaDiskUsageRequest request,
  ) {
    return Isolate.run(() => computeMediaDiskUsageInIsolate(request));
  }

  BackupProgress? _decodeIsolateProgress(Object? payload) {
    if (payload is! Map) return null;
    final opIdx = payload['operation'] as int?;
    final stageIdx = payload['stage'] as int?;
    final progress = (payload['progress'] as num?)?.toDouble();
    final message = payload['message'] as String?;
    if (opIdx == null ||
        stageIdx == null ||
        progress == null ||
        message == null) {
      return null;
    }
    return BackupProgress(
      operation: BackupOperationKind.values[opIdx],
      stage: BackupStage.values[stageIdx],
      progress: progress,
      message: message,
      processedFiles: (payload['processedFiles'] as num?)?.toInt() ?? 0,
      totalFiles: (payload['totalFiles'] as num?)?.toInt() ?? 0,
      processedBytes: (payload['processedBytes'] as num?)?.toInt() ?? 0,
      totalBytes: (payload['totalBytes'] as num?)?.toInt() ?? 0,
    );
  }
}

class _LocalTrackDedupIndex {
  final Map<String, Track> _byId = <String, Track>{};
  final Map<String, Track> _bySha256 = <String, Track>{};
  final Map<String, List<Track>> _byTitleArtist = <String, List<Track>>{};

  bool containsId(String id) => _byId.containsKey(id);

  void register(Track track, {String audioSha256 = ''}) {
    _byId[track.id] = track;
    final cleanSha = audioSha256.trim().toLowerCase();
    if (cleanSha.isNotEmpty) {
      _bySha256.putIfAbsent(cleanSha, () => track);
    }
    final key = _titleArtistKey(track.title, track.artist);
    _byTitleArtist.putIfAbsent(key, () => <Track>[]).add(track);
  }

  Track? findMatch({
    required String id,
    required String audioSha256,
    required String title,
    required String artist,
    required int durationMs,
  }) {
    final cleanId = id.trim();
    if (cleanId.isNotEmpty) {
      final byId = _byId[cleanId];
      if (byId != null) return byId;
    }

    final cleanSha = audioSha256.trim().toLowerCase();
    if (cleanSha.isNotEmpty) {
      final bySha = _bySha256[cleanSha];
      if (bySha != null) return bySha;
    }

    final candidates = _byTitleArtist[_titleArtistKey(title, artist)];
    if (candidates != null) {
      for (final candidate in candidates) {
        if ((candidate.durationMs - durationMs).abs() <= 1500) {
          return candidate;
        }
      }
    }
    return null;
  }

  static String _titleArtistKey(String title, String artist) {
    return '${title.trim().toLowerCase()}||${artist.trim().toLowerCase()}';
  }
}
