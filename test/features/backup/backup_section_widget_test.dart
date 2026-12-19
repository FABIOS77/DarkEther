import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';

import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/backup/application/backup_providers.dart';
import 'package:darkether/features/backup/data/backup_transfer_helper.dart';
import 'package:darkether/features/backup/data/dark_ether_backup_service.dart';
import 'package:darkether/features/backup/domain/backup_models.dart';
import 'package:darkether/features/backup/presentation/backup_section.dart';

class _FakeTransferHelper implements BackupTransferHelper {
  String? pickedPath;
  String? sharedPath;
  String? savedSourcePath;

  @override
  Future<String?> pickBackupFile() async => pickedPath;

  @override
  Future<String?> saveBackupToFolder({
    required String sourceArchivePath,
    required String suggestedFileName,
  }) async {
    savedSourcePath = sourceArchivePath;
    return '/downloads/$suggestedFileName';
  }

  @override
  Future<ShareResultStatus> shareBackup({
    required String archivePath,
    String? subject,
    String? text,
  }) async {
    sharedPath = archivePath;
    return ShareResultStatus.success;
  }
}

class _FakeBackupService implements DarkEtherBackupService {
  final StreamController<BackupProgress> _controller =
      StreamController<BackupProgress>.broadcast();

  bool failNextImport = false;
  int exportCallCount = 0;
  int importCallCount = 0;
  DateTime? lastExportedAt;

  @override
  Stream<BackupProgress> get progressStream => _controller.stream;

  @override
  void dispose() {
    _controller.close();
  }

  @override
  Future<OrphanCleanupResult> purgeOrphanedMediaFiles() async {
    return OrphanCleanupResult.empty;
  }

  @override
  Future<BackupExportResult> exportBackup({required String destinationPath}) {
    return exportFullBackup(destinationPath: destinationPath);
  }

  @override
  Future<BackupExportResult> exportFullBackup({
    required String destinationPath,
    BackupProgressCallback? onProgress,
  }) async {
    exportCallCount++;
    final now = DateTime.utc(2026, 12, 18, 19, 30);
    lastExportedAt = now;

    const mid = BackupProgress(
      operation: BackupOperationKind.export,
      stage: BackupStage.packagingArchive,
      progress: 0.5,
      message: 'Empaquetando archivos...',
    );
    onProgress?.call(mid);
    _controller.add(mid);

    const done = BackupProgress(
      operation: BackupOperationKind.export,
      stage: BackupStage.completed,
      progress: 1.0,
      message: 'Respaldo completado (12.4 KB).',
    );
    onProgress?.call(done);
    _controller.add(done);

    return BackupExportResult(
      archivePath: destinationPath,
      manifest: BackupManifest(
        appVersion: '1.0.0',
        exportedAt: now,
        sha256Db: 'a' * 64,
        trackCount: 4,
        playlistCount: 2,
      ),
      sizeBytes: 12698,
    );
  }

  @override
  Future<BackupManifest> inspectBackup({required String archivePath}) async {
    return BackupManifest(
      appVersion: '1.0.0',
      exportedAt: DateTime.utc(2026, 12, 18, 19, 30),
      sha256Db: 'a' * 64,
      trackCount: 4,
      playlistCount: 2,
    );
  }

  @override
  Future<BackupRestoreResult> importBackup({required String archivePath}) async {
    final summary = await importFullBackup(archivePath: archivePath);
    return summary.result;
  }

  @override
  Future<BackupImportSummary> importFullBackup({
    required String archivePath,
    Future<void> Function()? beforeSwap,
    BackupProgressCallback? onProgress,
  }) async {
    importCallCount++;
    if (failNextImport) {
      throw const BackupException(
        BackupErrorCode.checksumMismatch,
        'Checksum SHA-256 inválido. Biblioteca anterior intacta.',
      );
    }
    await beforeSwap?.call();
    const done = BackupProgress(
      operation: BackupOperationKind.import,
      stage: BackupStage.completed,
      progress: 1.0,
      message: 'Restauración 1:1 completada.',
    );
    onProgress?.call(done);
    _controller.add(done);

    final manifest = await inspectBackup(archivePath: archivePath);
    return BackupImportSummary(
      result: BackupRestoreResult(
        manifest: manifest,
        restoredTracks: 4,
        restoredPlaylists: 2,
      ),
      restoredAudioFiles: 4,
      restoredArtworkFiles: 2,
      restoredPreferencesCount: 5,
      totalArchiveBytes: 12698,
    );
  }

  @override
  Future<BackupStorageMetrics> getStorageMetrics() async {
    return BackupStorageMetrics(
      audioBytes: 1024 * 1024 * 12,
      artworkBytes: 1024 * 512,
      databaseBytes: 1024 * 64,
      audioFileCount: 4,
      artworkFileCount: 2,
      trackCount: 4,
      playlistCount: 2,
      lastBackupAt: lastExportedAt,
      lastBackupSizeBytes: lastExportedAt != null ? 12698 : null,
      lastBackupFileName: lastExportedAt != null
          ? 'DarkEther_Backup_20261218_1930.darkether'
          : null,
    );
  }
}

void main() {
  group('BackupSection widget', () {
    Widget buildHarness({
      required _FakeBackupService service,
      required _FakeTransferHelper helper,
      Future<void> Function()? beforeSwap,
      Future<void> Function(BackupImportSummary)? onAfterRestore,
      Size surfaceSize = const Size(412, 915),
    }) {
      return ProviderScope(
        overrides: [
          darkEtherBackupServiceProvider.overrideWith((ref) {
            ref.onDispose(service.dispose);
            return service;
          }),
          backupTransferHelperProvider.overrideWithValue(helper),
          backupExportDirectoryProvider.overrideWithValue(
            () async => Directory.systemTemp,
          ),
        ],
        child: MaterialApp(
          theme: DarkEtherTheme.dark(),
          home: MediaQuery(
            data: MediaQueryData(size: surfaceSize),
            child: Scaffold(
              body: SingleChildScrollView(
                child: BackupSection(
                  beforeSwap: beforeSwap,
                  onAfterRestore: onAfterRestore,
                ),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets(
      'renders cleanly across compact floating window and wide split-screen without overflow',
      (tester) async {
        final service = _FakeBackupService();
        final helper = _FakeTransferHelper();

        // Compact Xiaomi HyperOS floating window dimensions.
        await tester.binding.setSurfaceSize(const Size(300, 480));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          buildHarness(
            service: service,
            helper: helper,
            surfaceSize: const Size(300, 480),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Respaldo Portable 1:1'), findsOneWidget);
        expect(find.text('4 pistas'), findsOneWidget);
        expect(find.text('2 playlists'), findsOneWidget);
        expect(find.text('Exportar respaldo .darkether'), findsOneWidget);
        expect(find.text('Importar respaldo .darkether'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Wide split-screen / landscape dimensions.
        await tester.binding.setSurfaceSize(const Size(720, 500));
        await tester.pumpWidget(
          buildHarness(
            service: service,
            helper: helper,
            surfaceSize: const Size(720, 500),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Almacenamiento ocupado'), findsOneWidget);
        expect(find.text('Acciones de migración'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'exports archive, exposes share/save actions, and confirms before importing',
      (tester) async {
        final service = _FakeBackupService();
        final helper = _FakeTransferHelper();
        var beforeSwapCalled = false;
        BackupImportSummary? restoredSummary;

        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          buildHarness(
            service: service,
            helper: helper,
            beforeSwap: () async => beforeSwapCalled = true,
            onAfterRestore: (summary) async => restoredSummary = summary,
          ),
        );
        await tester.pumpAndSettle();

        // Export archive.
        await tester.tap(find.text('Exportar respaldo .darkether'));
        await tester.pumpAndSettle();

        expect(service.exportCallCount, 1);
        expect(find.text('Compartir'), findsOneWidget);
        expect(find.text('Guardar en carpeta'), findsOneWidget);

        // Share & save to folder.
        await tester.tap(find.text('Compartir'));
        await tester.pumpAndSettle();
        expect(helper.sharedPath, isNotNull);

        await tester.tap(find.text('Guardar en carpeta'));
        await tester.pumpAndSettle();
        expect(helper.savedSourcePath, isNotNull);

        // Import flow with mandatory replacement confirmation dialog.
        helper.pickedPath = helper.sharedPath;
        await tester.tap(find.text('Importar respaldo .darkether'));
        await tester.pumpAndSettle();

        expect(find.text('¿Reemplazar biblioteca actual?'), findsOneWidget);
        expect(find.textContaining('Pistas: 4'), findsOneWidget);

        await tester.tap(find.text('Reemplazar y restaurar'));
        await tester.pumpAndSettle();

        expect(beforeSwapCalled, isTrue);
        expect(service.importCallCount, 1);
        expect(restoredSummary, isNotNull);
        expect(restoredSummary!.result.restoredTracks, 4);
        expect(restoredSummary!.result.restoredPlaylists, 2);
      },
    );

    testWidgets(
      'displays error banner when restore fails with checksum mismatch',
      (tester) async {
        final service = _FakeBackupService()..failNextImport = true;
        final helper = _FakeTransferHelper()
          ..pickedPath = '/tmp/corrupt.darkether';

        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          buildHarness(service: service, helper: helper),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Importar respaldo .darkether'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Reemplazar y restaurar'));
        await tester.pumpAndSettle();

        expect(
          find.text('Checksum SHA-256 inválido. Biblioteca anterior intacta.'),
          findsOneWidget,
        );
      },
    );
  });
}
