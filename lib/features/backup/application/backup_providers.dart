import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' as sqflite;

import 'package:darkether/app/di.dart';
import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/features/backup/data/backup_transfer_helper.dart';
import 'package:darkether/features/backup/data/dark_ether_backup_service.dart';
import 'package:darkether/features/backup/domain/backup_models.dart';

/// Application version string embedded inside `manifest.json`.
final backupAppVersionProvider = Provider<String>((ref) => '1.0.1');

/// Loader for `SharedPreferences`, overridable in tests.
final backupSharedPreferencesLoaderProvider = Provider<SharedPreferencesLoader>(
  (ref) => SharedPreferences.getInstance,
);

/// Optional `DatabaseFactory` override used by staged DB integrity verification.
final backupDatabaseFactoryProvider = Provider<sqflite.DatabaseFactory>(
  (ref) => sqflite.databaseFactory,
);

/// Callback invoked right before live files are swapped during restore.
///
/// Wire in `MERGE-GATE` to pause/stop `DarkEtherAudioController` before
/// replacing `darkether.db` and `darkether_media/`.
final backupBeforeSwapCallbackProvider = Provider<Future<void> Function()?>(
  (ref) => null,
);

/// Callback invoked right after a successful 1:1 restore and DB reopen.
///
/// Wire in `MERGE-GATE` to invalidate library, playlist, queue, and settings
/// Riverpod providers so the entire app reloads cleanly in place.
final backupAfterRestoreCallbackProvider =
    Provider<Future<void> Function(BackupImportSummary)?>(
  (ref) => null,
);

/// Resolves the directory where newly exported `.darkether` archives are staged
/// before sharing or saving to a user-selected folder.
final backupExportDirectoryProvider = Provider<Future<Directory> Function()>(
  (ref) => () async {
    final tempDir = await getTemporaryDirectory();
    final exportDir = Directory(p.join(tempDir.path, 'darkether_exports'));
    if (!exportDir.existsSync()) {
      await exportDir.create(recursive: true);
    }
    return exportDir;
  },
);

/// Platform helper for sharing, saving to folder, and picking `.darkether` files.
final backupTransferHelperProvider = Provider<BackupTransferHelper>(
  (ref) => const PlatformBackupTransferHelper(),
);

/// Concrete [DarkEtherBackupService] instance wired to core database & media resolver.
///
/// In `MERGE-GATE`, override [backupServiceProvider] with:
/// `backupServiceProvider.overrideWith((ref) => ref.watch(darkEtherBackupServiceProvider))`
final darkEtherBackupServiceProvider = Provider<DarkEtherBackupService>((ref) {
  final database = ref.watch(darkEtherDatabaseProvider);
  final mediaResolver = ref.watch(mediaPathResolverProvider);
  final prefsLoader = ref.watch(backupSharedPreferencesLoaderProvider);
  final dbFactory = ref.watch(backupDatabaseFactoryProvider);
  final appVersion = ref.watch(backupAppVersionProvider);
  final beforeSwap = ref.watch(backupBeforeSwapCallbackProvider);

  final service = DarkEtherBackupService(
    database: database,
    mediaPathResolver: mediaResolver,
    preferencesLoader: prefsLoader,
    databaseFactory: dbFactory,
    appVersion: appVersion,
    defaultBeforeSwap: beforeSwap,
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Real-time progress stream for backup export and restore operations.
final backupProgressStreamProvider = StreamProvider<BackupProgress>((ref) {
  final service = ref.watch(darkEtherBackupServiceProvider);
  return service.progressStream;
});

/// Disk usage and last-backup metadata for the UI.
final backupStorageMetricsProvider = FutureProvider<BackupStorageMetrics>((ref) {
  final service = ref.watch(darkEtherBackupServiceProvider);
  return service.getStorageMetrics();
});

/// High-level UI state for [BackupController].
enum BackupOperationStatus {
  idle,
  exporting,
  inspecting,
  importing,
  cleaning,
  sharing,
  savingToFolder,
  success,
  error,
}

/// Immutable state snapshot exposed by [backupControllerProvider].
@immutable
class BackupOperationState {
  const BackupOperationState({
    this.status = BackupOperationStatus.idle,
    this.progress,
    this.lastExport,
    this.lastImport,
    this.savedFolderPath,
    this.statusMessage,
    this.errorMessage,
  });

  final BackupOperationStatus status;
  final BackupProgress? progress;
  final BackupExportResult? lastExport;
  final BackupImportSummary? lastImport;
  final String? savedFolderPath;
  final String? statusMessage;
  final String? errorMessage;

  bool get isBusy =>
      status == BackupOperationStatus.exporting ||
      status == BackupOperationStatus.inspecting ||
      status == BackupOperationStatus.importing ||
      status == BackupOperationStatus.cleaning ||
      status == BackupOperationStatus.sharing ||
      status == BackupOperationStatus.savingToFolder;

  BackupOperationState copyWith({
    BackupOperationStatus? status,
    BackupProgress? progress,
    bool clearProgress = false,
    BackupExportResult? lastExport,
    BackupImportSummary? lastImport,
    String? savedFolderPath,
    bool clearSavedFolderPath = false,
    String? statusMessage,
    bool clearStatusMessage = false,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return BackupOperationState(
      status: status ?? this.status,
      progress: clearProgress ? null : (progress ?? this.progress),
      lastExport: lastExport ?? this.lastExport,
      lastImport: lastImport ?? this.lastImport,
      savedFolderPath: clearSavedFolderPath
          ? null
          : (savedFolderPath ?? this.savedFolderPath),
      statusMessage: clearStatusMessage
          ? null
          : (statusMessage ?? this.statusMessage),
      errorMessage: clearErrorMessage
          ? null
          : (errorMessage ?? this.errorMessage),
    );
  }
}

/// Pair returned after the user selects and validates a `.darkether` file
/// prior to confirming destructive replacement.
@immutable
class PickedBackupArchive {
  const PickedBackupArchive({
    required this.archivePath,
    required this.manifest,
  });

  final String archivePath;
  final BackupManifest manifest;
}

/// Manual Riverpod 3 [Notifier] orchestrating `.darkether` export, transfer,
/// inspection, and atomic restore flows.
class BackupController extends Notifier<BackupOperationState> {
  @override
  BackupOperationState build() {
    return const BackupOperationState();
  }

  /// Exports a full `.darkether` backup into a staged export directory (or [customPath]).
  Future<BackupExportResult?> exportFullBackup({String? customPath}) async {
    if (state.isBusy) return null;

    final service = ref.read(darkEtherBackupServiceProvider);
    final exportDirLoader = ref.read(backupExportDirectoryProvider);

    state = state.copyWith(
      status: BackupOperationStatus.exporting,
      clearErrorMessage: true,
      clearStatusMessage: true,
      clearSavedFolderPath: true,
      progress: const BackupProgress(
        operation: BackupOperationKind.export,
        stage: BackupStage.preparing,
        progress: 0.02,
        message: 'Iniciando exportación .darkether...',
      ),
    );

    try {
      final destinationPath = customPath ??
          p.join(
            (await exportDirLoader()).path,
            DarkEtherBackupService.buildBackupFileName(),
          );

      final result = await service.exportFullBackup(
        destinationPath: destinationPath,
        onProgress: (progress) {
          state = state.copyWith(progress: progress);
        },
      );

      ref.invalidate(backupStorageMetricsProvider);
      state = state.copyWith(
        status: BackupOperationStatus.success,
        lastExport: result,
        statusMessage: 'Respaldo creado: ${p.basename(result.archivePath)} '
            '(${formatBackupBytes(result.sizeBytes)})',
        clearErrorMessage: true,
      );
      return result;
    } catch (error) {
      final message = _friendlyError(error);
      state = state.copyWith(
        status: BackupOperationStatus.error,
        errorMessage: message,
        clearStatusMessage: true,
      );
      return null;
    }
  }

  /// Exports a single playlist bundle (`.darkether` with `kind: "playlist_bundle"`).
  Future<BackupExportResult?> exportPlaylistBundle({
    required Playlist playlist,
    String? customPath,
  }) async {
    if (state.isBusy) return null;

    final service = ref.read(darkEtherBackupServiceProvider);
    final exportDirLoader = ref.read(backupExportDirectoryProvider);

    state = state.copyWith(
      status: BackupOperationStatus.exporting,
      clearErrorMessage: true,
      clearStatusMessage: true,
      clearSavedFolderPath: true,
      progress: BackupProgress(
        operation: BackupOperationKind.export,
        stage: BackupStage.preparing,
        progress: 0.02,
        message: 'Preparando exportación de "${playlist.name}"...',
      ),
    );

    try {
      final destinationPath = customPath ??
          p.join(
            (await exportDirLoader()).path,
            DarkEtherBackupService.buildPlaylistBundleFileName(playlist.name),
          );

      final result = await service.exportPlaylistBundle(
        playlistId: playlist.id,
        destinationPath: destinationPath,
        onProgress: (progress) {
          state = state.copyWith(progress: progress);
        },
      );

      state = state.copyWith(
        status: BackupOperationStatus.success,
        lastExport: result,
        statusMessage:
            'Playlist lista: ${p.basename(result.archivePath)} '
            '(${formatBackupBytes(result.sizeBytes)})',
        clearErrorMessage: true,
      );
      return result;
    } catch (error) {
      state = state.copyWith(
        status: BackupOperationStatus.error,
        errorMessage: _friendlyError(error),
        clearStatusMessage: true,
      );
      return null;
    }
  }

  /// Shares the last exported archive (or [archivePath]) via the native share sheet.
  Future<ShareResultStatus?> shareBackup({
    String? archivePath,
    String? subject,
    String? text,
  }) async {
    final targetPath = archivePath ?? state.lastExport?.archivePath;
    if (targetPath == null || targetPath.isEmpty || state.isBusy) {
      return null;
    }

    final helper = ref.read(backupTransferHelperProvider);
    state = state.copyWith(
      status: BackupOperationStatus.sharing,
      clearErrorMessage: true,
    );

    try {
      final status = await helper.shareBackup(
        archivePath: targetPath,
        subject: subject,
        text: text,
      );
      state = state.copyWith(
        status: BackupOperationStatus.success,
        statusMessage: status == ShareResultStatus.dismissed
            ? 'Compartición cancelada.'
            : 'Archivo .darkether compartido.',
      );
      return status;
    } catch (error) {
      state = state.copyWith(
        status: BackupOperationStatus.error,
        errorMessage: _friendlyError(error),
      );
      return null;
    }
  }

  /// Copies the last exported archive (or [archivePath]) to a user-selected directory.
  Future<String?> saveLastBackupToFolder({String? archivePath}) async {
    final targetPath = archivePath ?? state.lastExport?.archivePath;
    if (targetPath == null || targetPath.isEmpty || state.isBusy) {
      return null;
    }

    final helper = ref.read(backupTransferHelperProvider);
    state = state.copyWith(
      status: BackupOperationStatus.savingToFolder,
      clearErrorMessage: true,
    );

    try {
      final savedPath = await helper.saveBackupToFolder(
        sourceArchivePath: targetPath,
        suggestedFileName: p.basename(targetPath),
      );
      if (savedPath == null) {
        state = state.copyWith(
          status: BackupOperationStatus.idle,
          statusMessage: 'Guardado en carpeta cancelado.',
        );
        return null;
      }

      state = state.copyWith(
        status: BackupOperationStatus.success,
        savedFolderPath: savedPath,
        statusMessage: 'Guardado en: ${p.basename(savedPath)}',
      );
      return savedPath;
    } catch (error) {
      state = state.copyWith(
        status: BackupOperationStatus.error,
        errorMessage: _friendlyError(error),
      );
      return null;
    }
  }

  /// Lets the user pick a `.darkether` file and validates its `manifest.json`
  /// before asking for replacement confirmation.
  Future<PickedBackupArchive?> pickAndInspectBackup() async {
    if (state.isBusy) return null;

    final helper = ref.read(backupTransferHelperProvider);
    final service = ref.read(darkEtherBackupServiceProvider);

    state = state.copyWith(
      status: BackupOperationStatus.inspecting,
      clearErrorMessage: true,
      clearStatusMessage: true,
      progress: const BackupProgress(
        operation: BackupOperationKind.inspect,
        stage: BackupStage.validatingArchive,
        progress: 0.25,
        message: 'Validando archivo .darkether seleccionado...',
      ),
    );

    try {
      final pickedPath = await helper.pickBackupFile();
      if (pickedPath == null) {
        state = state.copyWith(
          status: BackupOperationStatus.idle,
          clearProgress: true,
        );
        return null;
      }

      final manifest = await service.inspectBackup(archivePath: pickedPath);
      state = state.copyWith(
        status: BackupOperationStatus.idle,
        clearProgress: true,
      );
      return PickedBackupArchive(archivePath: pickedPath, manifest: manifest);
    } catch (error) {
      state = state.copyWith(
        status: BackupOperationStatus.error,
        clearProgress: true,
        errorMessage: _friendlyError(error),
      );
      return null;
    }
  }

  /// Atomically imports a previously inspected `.darkether` archive and invokes
  /// the registered hot-reload invalidation callback.
  Future<BackupImportSummary?> importFullBackup({
    required String archivePath,
    Future<void> Function()? beforeSwap,
    Future<void> Function(BackupImportSummary)? onAfterRestore,
  }) async {
    if (state.isBusy) return null;

    final service = ref.read(darkEtherBackupServiceProvider);
    final defaultAfterRestore = ref.read(backupAfterRestoreCallbackProvider);

    state = state.copyWith(
      status: BackupOperationStatus.importing,
      clearErrorMessage: true,
      clearStatusMessage: true,
      progress: const BackupProgress(
        operation: BackupOperationKind.import,
        stage: BackupStage.preparing,
        progress: 0.02,
        message: 'Preparando restauración atómica...',
      ),
    );

    try {
      final summary = await service.importFullBackup(
        archivePath: archivePath,
        beforeSwap: beforeSwap,
        onProgress: (progress) {
          state = state.copyWith(progress: progress);
        },
      );

      ref.invalidate(backupStorageMetricsProvider);
      if (defaultAfterRestore != null) {
        await defaultAfterRestore(summary);
      }
      if (onAfterRestore != null) {
        await onAfterRestore(summary);
      }

      state = state.copyWith(
        status: BackupOperationStatus.success,
        lastImport: summary,
        statusMessage: 'Restauración 1:1 completa: '
            '${summary.result.restoredTracks} pistas y '
            '${summary.result.restoredPlaylists} playlists.',
        clearErrorMessage: true,
      );
      return summary;
    } catch (error) {
      state = state.copyWith(
        status: BackupOperationStatus.error,
        errorMessage: _friendlyError(error),
        clearStatusMessage: true,
      );
      return null;
    }
  }

  /// Non-destructively merges a shared `playlist_bundle` `.darkether` archive
  /// and triggers hot-reload callbacks across library, playlists, and metrics.
  Future<BackupMergeSummary?> mergePlaylistBundle({
    required String archivePath,
    PlaylistMergeStrategy strategy = PlaylistMergeStrategy.createIfNameExists,
    Future<void> Function(BackupImportSummary)? onAfterRestore,
  }) async {
    if (state.isBusy) return null;

    final service = ref.read(darkEtherBackupServiceProvider);
    final defaultAfterRestore = ref.read(backupAfterRestoreCallbackProvider);

    state = state.copyWith(
      status: BackupOperationStatus.importing,
      clearErrorMessage: true,
      clearStatusMessage: true,
      progress: const BackupProgress(
        operation: BackupOperationKind.import,
        stage: BackupStage.preparing,
        progress: 0.02,
        message: 'Integrando playlist compartida...',
      ),
    );

    try {
      final mergeSummary = await service.mergePlaylistBundle(
        archivePath: archivePath,
        strategy: strategy,
        onProgress: (progress) {
          state = state.copyWith(progress: progress);
        },
      );

      final importSummary = mergeSummary.toImportSummary();
      ref.invalidate(backupStorageMetricsProvider);
      if (defaultAfterRestore != null) {
        await defaultAfterRestore(importSummary);
      }
      if (onAfterRestore != null) {
        await onAfterRestore(importSummary);
      }

      final name = mergeSummary.targetPlaylistName ?? 'Playlist';
      final reusedNote = mergeSummary.reusedTracks > 0
          ? ', ${mergeSummary.reusedTracks} ya existentes'
          : '';
      state = state.copyWith(
        status: BackupOperationStatus.success,
        lastImport: importSummary,
        statusMessage:
            'Playlist "$name" integrada (${mergeSummary.addedTracks} pistas nuevas$reusedNote).',
        clearErrorMessage: true,
      );
      return mergeSummary;
    } catch (error) {
      state = state.copyWith(
        status: BackupOperationStatus.error,
        errorMessage: _friendlyError(error),
        clearStatusMessage: true,
      );
      return null;
    }
  }

  /// Non-destructively merges a `full_backup` `.darkether` archive into the
  /// current library without replacing existing playlists or tracks.
  Future<BackupMergeSummary?> mergeFullBackup({
    required String archivePath,
    Future<void> Function(BackupImportSummary)? onAfterRestore,
  }) async {
    if (state.isBusy) return null;

    final service = ref.read(darkEtherBackupServiceProvider);
    final defaultAfterRestore = ref.read(backupAfterRestoreCallbackProvider);

    state = state.copyWith(
      status: BackupOperationStatus.importing,
      clearErrorMessage: true,
      clearStatusMessage: true,
      progress: const BackupProgress(
        operation: BackupOperationKind.import,
        stage: BackupStage.preparing,
        progress: 0.02,
        message: 'Combinando respaldo con tu biblioteca actual...',
      ),
    );

    try {
      final mergeSummary = await service.mergeFullBackup(
        archivePath: archivePath,
        onProgress: (progress) {
          state = state.copyWith(progress: progress);
        },
      );

      final importSummary = mergeSummary.toImportSummary();
      ref.invalidate(backupStorageMetricsProvider);
      if (defaultAfterRestore != null) {
        await defaultAfterRestore(importSummary);
      }
      if (onAfterRestore != null) {
        await onAfterRestore(importSummary);
      }

      state = state.copyWith(
        status: BackupOperationStatus.success,
        lastImport: importSummary,
        statusMessage:
            'Combinación lista: ${mergeSummary.addedTracks} pistas nuevas, '
            '${mergeSummary.reusedTracks} deduplicadas y '
            '${mergeSummary.addedPlaylists} playlists añadidas.',
        clearErrorMessage: true,
      );
      return mergeSummary;
    } catch (error) {
      state = state.copyWith(
        status: BackupOperationStatus.error,
        errorMessage: _friendlyError(error),
        clearStatusMessage: true,
      );
      return null;
    }
  }

  /// Removes orphaned audio/artwork files not referenced by SQLite and refreshes
  /// storage usage metrics immediately.
  Future<OrphanCleanupResult?> purgeOrphanedMediaFiles() async {
    if (state.isBusy) return null;

    final service = ref.read(darkEtherBackupServiceProvider);
    state = state.copyWith(
      status: BackupOperationStatus.cleaning,
      clearErrorMessage: true,
      clearStatusMessage: true,
      clearProgress: true,
    );

    try {
      final result = await service.purgeOrphanedMediaFiles();
      ref.invalidate(backupStorageMetricsProvider);

      final message = result.hasDeletedFiles
          ? 'Limpieza completada: ${result.deletedFilesCount} '
              'archivo(s) residuales eliminados '
              '(${formatBackupBytes(result.freedBytes)} liberados).'
          : 'No se encontraron archivos residuales; el almacenamiento está limpio.';

      state = state.copyWith(
        status: BackupOperationStatus.success,
        statusMessage: message,
        clearErrorMessage: true,
      );
      return result;
    } catch (error) {
      state = state.copyWith(
        status: BackupOperationStatus.error,
        errorMessage: _friendlyError(error),
        clearStatusMessage: true,
      );
      return null;
    }
  }

  /// Clears transient error and status banners.
  void clearFeedback() {
    if (state.isBusy) return;
    state = state.copyWith(
      status: BackupOperationStatus.idle,
      clearProgress: true,
      clearErrorMessage: true,
      clearStatusMessage: true,
    );
  }

  static String _friendlyError(Object error) {
    if (error is BackupException) {
      return error.message;
    }
    return 'Ocurrió un error en el respaldo: $error';
  }
}

/// Primary Riverpod 3 manual provider for controlling backup/restore UI state.
final backupControllerProvider =
    NotifierProvider<BackupController, BackupOperationState>(
  BackupController.new,
);
