import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' as sqflite;

import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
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
    String appVersion = '1.0.0',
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

  /// Static Isolate.run launchers guarantee zero implicit capture of `this`
  /// (which holds non-sendable stream controllers and SQLite handles).
  static Future<BackupPackResponse> _runPackIsolate(
    BackupPackRequest request,
  ) {
    return Isolate.run(() => packBackupInIsolate(request));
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
