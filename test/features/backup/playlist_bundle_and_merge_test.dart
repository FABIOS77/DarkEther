import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/backup/application/backup_providers.dart';
import 'package:darkether/features/backup/application/incoming_archive_listener.dart';
import 'package:darkether/features/backup/data/dark_ether_backup_service.dart';
import 'package:darkether/features/backup/domain/backup_models.dart';
import 'package:darkether/features/backup/presentation/backup_section.dart';
import 'package:darkether/features/backup/presentation/incoming_archive_import_sheet.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';
import 'package:darkether/features/playlists/presentation/playlist_detail_screen.dart';
import 'package:darkether/features/playlists/presentation/playlists_screen.dart';

import '../../ui/fakes/ui_test_fakes.dart';

class _FastWidgetTestBackupService implements DarkEtherBackupService {
  _FastWidgetTestBackupService({required this.manifestToReturn});

  BackupManifest manifestToReturn;
  final StreamController<BackupProgress> _controller =
      StreamController<BackupProgress>.broadcast();

  @override
  Stream<BackupProgress> get progressStream => _controller.stream;

  @override
  void dispose() {
    _controller.close();
  }

  @override
  Future<BackupManifest> inspectBackup({required String archivePath}) async {
    return manifestToReturn;
  }

  @override
  Future<BackupStorageMetrics> getStorageMetrics() async {
    return const BackupStorageMetrics(
      audioBytes: 2048,
      artworkBytes: 512,
      databaseBytes: 1024,
      audioFileCount: 1,
      artworkFileCount: 1,
      trackCount: 1,
      playlistCount: 1,
    );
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
    return BackupExportResult(
      archivePath: destinationPath,
      manifest: manifestToReturn,
      sizeBytes: 1024,
    );
  }

  @override
  Future<BackupExportResult> exportPlaylistBundle({
    required String playlistId,
    required String destinationPath,
    BackupProgressCallback? onProgress,
  }) async {
    return BackupExportResult(
      archivePath: destinationPath,
      manifest: manifestToReturn,
      sizeBytes: 1024,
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
    return BackupImportSummary(
      result: BackupRestoreResult(
        manifest: manifestToReturn,
        restoredTracks: 1,
        restoredPlaylists: 1,
      ),
      restoredAudioFiles: 1,
      restoredArtworkFiles: 1,
      restoredPreferencesCount: 0,
      totalArchiveBytes: 1024,
    );
  }

  @override
  Future<BackupMergeSummary> mergeFullBackup({
    required String archivePath,
    BackupProgressCallback? onProgress,
  }) async {
    return BackupMergeSummary(
      manifest: manifestToReturn,
      addedTracks: 1,
      reusedTracks: 0,
      addedPlaylists: 1,
      updatedPlaylists: 0,
      copiedAudioFiles: 1,
      copiedArtworkFiles: 0,
      totalArchiveBytes: 1024,
    );
  }

  @override
  Future<BackupMergeSummary> mergePlaylistBundle({
    required String archivePath,
    PlaylistMergeStrategy strategy = PlaylistMergeStrategy.createIfNameExists,
    BackupProgressCallback? onProgress,
  }) async {
    return BackupMergeSummary(
      manifest: manifestToReturn,
      addedTracks: 1,
      reusedTracks: 0,
      addedPlaylists: 1,
      updatedPlaylists: 0,
      copiedAudioFiles: 1,
      copiedArtworkFiles: 0,
      totalArchiveBytes: 1024,
      targetPlaylistId: 'pl-1',
      targetPlaylistName: manifestToReturn.playlistName ?? 'Night Drive',
    );
  }
}

const List<({String name, Size size})> _hyperOsViewports =
    <({String name, Size size})>[
  (name: 'Xiaomi estándar (393x873)', size: Size(393, 873)),
  (name: 'Ventana flotante Xiaomi (280x440)', size: Size(280, 440)),
  (name: 'Pantalla dividida horizontal (640x360)', size: Size(640, 360)),
];

class _FakeIncomingChannel implements IncomingArchiveChannel {
  _FakeIncomingChannel({this.initialPath});

  String? initialPath;
  final StreamController<String> _controller =
      StreamController<String>.broadcast();

  void emitPath(String path) => _controller.add(path);

  Future<void> dispose() => _controller.close();

  @override
  Future<String?> getInitialIncomingFile() async {
    final p = initialPath;
    initialPath = null;
    return p;
  }

  @override
  Stream<String> get incomingFilesStream => _controller.stream;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('Playlist Bundle export/merge, Full Backup merge & v1 backward compatibility', () {
    late Directory sourceRoot;
    late Directory targetRoot;
    late Directory transferDir;
    late MediaPathResolver sourceResolver;
    late MediaPathResolver targetResolver;
    late DarkEtherDatabase sourceDb;
    late DarkEtherDatabase targetDb;
    late DarkEtherBackupService sourceService;
    late DarkEtherBackupService targetService;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      sourceRoot = await Directory.systemTemp.createTemp('darkether_src_');
      targetRoot = await Directory.systemTemp.createTemp('darkether_dst_');
      transferDir = await Directory.systemTemp.createTemp('darkether_xfer_');

      sourceResolver = MediaPathResolver.fromRoot(
        Directory(p.join(sourceRoot.path, 'media')),
      );
      targetResolver = MediaPathResolver.fromRoot(
        Directory(p.join(targetRoot.path, 'media')),
      );
      await sourceResolver.ensureDirectories();
      await targetResolver.ensureDirectories();

      sourceDb = DarkEtherDatabase(
        databaseFactory: databaseFactoryFfi,
        overridePath: p.join(sourceRoot.path, 'darkether.db'),
      );
      targetDb = DarkEtherDatabase(
        databaseFactory: databaseFactoryFfi,
        overridePath: p.join(targetRoot.path, 'darkether.db'),
      );
      await sourceDb.open();
      await targetDb.open();

      sourceService = DarkEtherBackupService(
        database: sourceDb,
        mediaPathResolver: sourceResolver,
        databaseFactory: databaseFactoryFfi,
        workingDirectory: sourceRoot,
        appVersion: '1.0.1',
      );
      targetService = DarkEtherBackupService(
        database: targetDb,
        mediaPathResolver: targetResolver,
        databaseFactory: databaseFactoryFfi,
        workingDirectory: targetRoot,
        appVersion: '1.0.1',
      );
    });

    tearDown(() async {
      sourceService.dispose();
      targetService.dispose();
      await sourceDb.close();
      await targetDb.close();
      for (final dir in <Directory>[sourceRoot, targetRoot, transferDir]) {
        if (dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      }
    });

    test(
      'exports single playlist bundle and merges non-destructively without duplicating existing audio files',
      () async {
        final now = DateTime.utc(2026, 12, 20, 10);

        // Shared audio bytes present in BOTH source and target (with different IDs!).
        final sharedAudioBytes = List<int>.generate(2048, (i) => (i * 7) % 251);
        final uniqueAudioBytes = List<int>.generate(2048, (i) => (i * 13) % 251);
        final localOnlyAudioBytes = List<int>.generate(1024, (i) => (i * 3) % 251);
        final artBytes = const <int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9];

        // Seed SOURCE device with 2 tracks + 1 playlist with cover + 1 unrelated playlist.
        await sourceResolver
            .resolveFile('audio/src-shared.m4a')
            .writeAsBytes(sharedAudioBytes, flush: true);
        await sourceResolver
            .resolveFile('audio/src-new.mp3')
            .writeAsBytes(uniqueAudioBytes, flush: true);
        await sourceResolver
            .resolveFile('artwork/src-art-new.jpg')
            .writeAsBytes(artBytes, flush: true);
        await sourceResolver
            .resolveFile('artwork/src-pl-cover.jpg')
            .writeAsBytes(artBytes, flush: true);

        final srcShared = Track(
          id: 'src-shared',
          title: 'Midnight Signal',
          artist: 'Ether Pulse',
          genre: 'Synthwave',
          category: 'Noche',
          durationMs: 210000,
          relativeAudioPath: 'audio/src-shared.m4a',
          sourceType: TrackSourceType.youtube,
          createdAt: now,
        );
        final srcNew = Track(
          id: 'src-new',
          title: 'Obsidian Horizon',
          artist: 'Aoi Nocturne',
          genre: 'Phonk',
          category: 'Gym',
          durationMs: 185000,
          relativeAudioPath: 'audio/src-new.mp3',
          relativeArtworkPath: 'artwork/src-art-new.jpg',
          sourceType: TrackSourceType.tiktok,
          createdAt: now,
        );
        await sourceDb.upsertTrack(srcShared);
        await sourceDb.upsertTrack(srcNew);

        final srcPlaylist = Playlist(
          id: 'pl-share',
          name: 'Night Drive',
          description: 'Para compartir por WhatsApp',
          category: 'Noche',
          styleTag: 'Synthwave',
          relativeCoverPath: 'artwork/src-pl-cover.jpg',
          sortOrder: 0,
          createdAt: now,
          updatedAt: now,
        );
        await sourceDb.upsertPlaylist(srcPlaylist);
        await sourceDb.addTrackToPlaylist(
          playlistId: srcPlaylist.id,
          trackId: srcShared.id,
          position: 0,
        );
        await sourceDb.addTrackToPlaylist(
          playlistId: srcPlaylist.id,
          trackId: srcNew.id,
          position: 1,
        );

        // Export ONLY `pl-share` as `.darkether` playlist bundle.
        final fileName = DarkEtherBackupService.buildPlaylistBundleFileName(
          srcPlaylist.name,
          now,
        );
        expect(fileName, 'DarkEther_Playlist_Night_Drive_20261220.darkether');

        final bundlePath = p.join(transferDir.path, fileName);
        final exportResult = await sourceService.exportPlaylistBundle(
          playlistId: srcPlaylist.id,
          destinationPath: bundlePath,
        );
        expect(exportResult.manifest.kind, DarkEtherArchiveKind.playlistBundle);
        expect(exportResult.manifest.playlistName, 'Night Drive');
        expect(exportResult.manifest.playlistCategory, 'Noche');
        expect(exportResult.manifest.playlistStyle, 'Synthwave');
        expect(exportResult.manifest.trackCount, 2);
        expect(exportResult.manifest.playlistCount, 1);

        // Inspect on target without mutating state.
        final inspected = await targetService.inspectBackup(
          archivePath: bundlePath,
        );
        expect(inspected.isPlaylistBundle, isTrue);
        expect(inspected.playlistName, 'Night Drive');
        expect(inspected.trackCount, 2);

        // Seed TARGET device with an existing playlist AND a duplicate track
        // (different track ID, identical audio bytes -> SHA-256 deduplication!).
        await targetResolver
            .resolveFile('audio/dst-existing-dup.m4a')
            .writeAsBytes(sharedAudioBytes, flush: true);
        await targetResolver
            .resolveFile('audio/dst-local-only.m4a')
            .writeAsBytes(localOnlyAudioBytes, flush: true);

        final dstDup = Track(
          id: 'dst-existing-dup',
          title: 'Different Title Same Audio',
          artist: 'Other Artist',
          durationMs: 210000,
          relativeAudioPath: 'audio/dst-existing-dup.m4a',
          createdAt: now,
        );
        final dstLocalOnly = Track(
          id: 'dst-local-only',
          title: 'Local Exclusive',
          artist: 'Local Artist',
          durationMs: 140000,
          relativeAudioPath: 'audio/dst-local-only.m4a',
          createdAt: now,
        );
        await targetDb.upsertTrack(dstDup);
        await targetDb.upsertTrack(dstLocalOnly);

        final existingTargetPlaylist = Playlist(
          id: 'pl-local-keep',
          name: 'Mis Favoritas Locales',
          category: 'Focus',
          sortOrder: 0,
          createdAt: now,
          updatedAt: now,
        );
        await targetDb.upsertPlaylist(existingTargetPlaylist);
        await targetDb.addTrackToPlaylist(
          playlistId: existingTargetPlaylist.id,
          trackId: dstLocalOnly.id,
          position: 0,
        );

        // Merge playlist bundle into TARGET.
        final mergeSummary = await targetService.mergePlaylistBundle(
          archivePath: bundlePath,
        );

        expect(mergeSummary.addedTracks, 1);
        expect(mergeSummary.reusedTracks, 1);
        expect(mergeSummary.copiedAudioFiles, 1);
        expect(mergeSummary.addedPlaylists, 1);
        expect(mergeSummary.targetPlaylistName, 'Night Drive');

        // Existing playlist & tracks MUST remain completely intact.
        final targetPlaylists = await targetDb.getAllPlaylists();
        expect(targetPlaylists.length, 2);
        expect(
          targetPlaylists.any((pl) => pl.id == 'pl-local-keep'),
          isTrue,
        );

        final localKeepTracks = await targetDb.getTracksForPlaylist(
          'pl-local-keep',
        );
        expect(localKeepTracks.map((t) => t.id).toList(), <String>['dst-local-only']);

        // Disk MUST contain only 3 audio files total (2 original + 1 new, 0 duplicate!).
        final audioFilesOnDisk = targetResolver.audioDir
            .listSync()
            .whereType<File>()
            .toList();
        expect(audioFilesOnDisk.length, 3);

        // Imported playlist must have its cover + both tracks in exact order
        // (first reusing `dst-existing-dup`, second newly copied with artwork).
        final importedPl = targetPlaylists.firstWhere(
          (pl) => pl.name == 'Night Drive',
        );
        expect(importedPl.relativeCoverPath, isNotNull);
        expect(
          MediaPathResolver.isValidRelativePath(importedPl.relativeCoverPath!),
          isTrue,
        );
        expect(
          targetResolver.resolveFile(importedPl.relativeCoverPath!).existsSync(),
          isTrue,
        );

        final importedTracks = await targetDb.getTracksForPlaylist(importedPl.id);
        expect(importedTracks.length, 2);
        expect(importedTracks[0].id, 'dst-existing-dup');
        expect(importedTracks[1].title, 'Obsidian Horizon');
        expect(importedTracks[1].relativeArtworkPath, isNotNull);
        expect(
          targetResolver
              .resolveFile(importedTracks[1].relativeArtworkPath!)
              .existsSync(),
          isTrue,
        );

        // Re-importing same bundle with `createIfNameExists` creates "(Importada)"
        // and reuses BOTH tracks with 0 extra audio copies!
        final secondMerge = await targetService.mergePlaylistBundle(
          archivePath: bundlePath,
          strategy: PlaylistMergeStrategy.createIfNameExists,
        );
        expect(secondMerge.targetPlaylistName, 'Night Drive (Importada)');
        expect(secondMerge.addedTracks, 0);
        expect(secondMerge.reusedTracks, 2);
        expect(secondMerge.copiedAudioFiles, 0);

        // Importing again with `appendToExisting` updates without duplicating tracks.
        final thirdMerge = await targetService.mergePlaylistBundle(
          archivePath: bundlePath,
          strategy: PlaylistMergeStrategy.appendToExisting,
        );
        expect(thirdMerge.updatedPlaylists, 1);
        expect(thirdMerge.addedPlaylists, 0);
        final afterAppend = await targetDb.getTracksForPlaylist(importedPl.id);
        expect(afterAppend.length, 2);
      },
    );

    test(
      'mergeFullBackup combines full archive without deleting locally created playlists or tracks',
      () async {
        final now = DateTime.utc(2026, 12, 20, 11);
        final audioA = List<int>.generate(1024, (i) => (i + 11) % 251);
        final audioB = List<int>.generate(1024, (i) => (i + 29) % 251);
        final audioLocal = List<int>.generate(1024, (i) => (i + 47) % 251);

        // Seed SOURCE full backup: tracks A & B + playlist "Roadtrip" containing A & B.
        await sourceResolver.resolveFile('audio/trk-a.m4a').writeAsBytes(audioA);
        await sourceResolver.resolveFile('audio/trk-b.m4a').writeAsBytes(audioB);
        await sourceDb.upsertTrack(
          Track(
            id: 'trk-a',
            title: 'Track A',
            artist: 'Artist A',
            durationMs: 180000,
            relativeAudioPath: 'audio/trk-a.m4a',
            createdAt: now,
          ),
        );
        await sourceDb.upsertTrack(
          Track(
            id: 'trk-b',
            title: 'Track B',
            artist: 'Artist B',
            durationMs: 190000,
            relativeAudioPath: 'audio/trk-b.m4a',
            createdAt: now,
          ),
        );
        await sourceDb.upsertPlaylist(
          Playlist(
            id: 'pl-road',
            name: 'Roadtrip',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await sourceDb.addTrackToPlaylist(
          playlistId: 'pl-road',
          trackId: 'trk-a',
          position: 0,
        );
        await sourceDb.addTrackToPlaylist(
          playlistId: 'pl-road',
          trackId: 'trk-b',
          position: 1,
        );

        final fullBackupPath = p.join(transferDir.path, 'full.darkether');
        await sourceService.exportFullBackup(destinationPath: fullBackupPath);

        // Seed TARGET with:
        // - Already has Track A (same content) inside existing "Roadtrip"
        // - Has a BRAND NEW local playlist "Recién Creada" with Track Local
        await targetResolver.resolveFile('audio/trk-a.m4a').writeAsBytes(audioA);
        await targetResolver
            .resolveFile('audio/trk-local.m4a')
            .writeAsBytes(audioLocal);
        await targetDb.upsertTrack(
          Track(
            id: 'trk-a',
            title: 'Track A',
            artist: 'Artist A',
            durationMs: 180000,
            relativeAudioPath: 'audio/trk-a.m4a',
            createdAt: now,
          ),
        );
        await targetDb.upsertTrack(
          Track(
            id: 'trk-local',
            title: 'Local New Gem',
            artist: 'Me',
            durationMs: 150000,
            relativeAudioPath: 'audio/trk-local.m4a',
            createdAt: now,
          ),
        );
        await targetDb.upsertPlaylist(
          Playlist(
            id: 'pl-road-local',
            name: 'Roadtrip',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await targetDb.addTrackToPlaylist(
          playlistId: 'pl-road-local',
          trackId: 'trk-a',
          position: 0,
        );
        await targetDb.upsertPlaylist(
          Playlist(
            id: 'pl-brand-new',
            name: 'Recién Creada',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await targetDb.addTrackToPlaylist(
          playlistId: 'pl-brand-new',
          trackId: 'trk-local',
          position: 0,
        );

        // Perform non-destructive merge of the full backup!
        final summary = await targetService.mergeFullBackup(
          archivePath: fullBackupPath,
        );
        expect(summary.addedTracks, 1); // Only Track B added
        expect(summary.reusedTracks, 1); // Track A reused
        expect(summary.updatedPlaylists, 1); // Roadtrip got Track B appended

        // Brand-new local playlist & track MUST still exist intact!
        final targetPlaylists = await targetDb.getAllPlaylists();
        expect(targetPlaylists.length, 2);
        expect(
          targetPlaylists.any((pl) => pl.name == 'Recién Creada'),
          isTrue,
        );
        final brandNewTracks =
            await targetDb.getTracksForPlaylist('pl-brand-new');
        expect(brandNewTracks.map((t) => t.id).toList(), <String>['trk-local']);

        // Roadtrip now has [trk-a, trk-b] in order without wiping trk-a!
        final roadTracks = await targetDb.getTracksForPlaylist('pl-road-local');
        expect(roadTracks.map((t) => t.id).toList(), <String>['trk-a', 'trk-b']);

        // Total audio files on disk = 3 (trk-a, trk-local, trk-b — zero duplicates).
        expect(
          targetResolver.audioDir.listSync().whereType<File>().length,
          3,
        );
      },
    );

    test(
      'backward compatibility: legacy v1 manifest.json without kind defaults to fullBackup',
      () async {
        // Pure DTO check.
        final parsedDto = BackupManifest.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'appVersion': '1.0.0',
          'exportedAt': '2026-12-18T12:00:00.000Z',
          'sha256Db': 'a' * 64,
          'trackCount': 7,
          'playlistCount': 2,
        });
        expect(parsedDto.kind, DarkEtherArchiveKind.fullBackup);
        expect(parsedDto.isFullBackup, isTrue);
        expect(parsedDto.playlistName, isNull);

        // Full ZIP inspectBackup check on a synthetic v1 archive lacking `kind`.
        final snapshotPath = p.join(transferDir.path, 'legacy.db');
        await sourceDb.exportSnapshotTo(snapshotPath);
        final dbBytes = await File(snapshotPath).readAsBytes();
        final dbSha = sha256.convert(dbBytes).toString().toLowerCase();

        final legacyManifestBytes = utf8.encode(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'appVersion': '1.0.0',
            'exportedAt': '2026-12-18T12:00:00.000Z',
            'sha256Db': dbSha,
            'trackCount': 0,
            'playlistCount': 0,
          }),
        );

        final legacyArchive = Archive()
          ..addFile(
            ArchiveFile('manifest.json', legacyManifestBytes.length, legacyManifestBytes),
          )
          ..addFile(
            ArchiveFile('db/darkether.db', dbBytes.length, dbBytes),
          );
        final legacyPath = p.join(transferDir.path, 'legacy_v1.darkether');
        await File(legacyPath).writeAsBytes(
          ZipEncoder().encode(legacyArchive),
          flush: true,
        );

        final inspected = await targetService.inspectBackup(
          archivePath: legacyPath,
        );
        expect(inspected.kind, DarkEtherArchiveKind.fullBackup);
        expect(inspected.appVersion, '1.0.0');
        expect(inspected.sha256Db, dbSha);
      },
    );
  });

  group('Responsive UI matrix (0 overflow) & IncomingArchiveListener cleanup', () {
    late Directory tempDir;
    late MediaPathResolver pathResolver;
    late _FastWidgetTestBackupService backupService;
    late FakeDarkEtherAudioController audioController;
    late InMemoryPlaylistRepository playlistRepo;
    late Playlist samplePlaylist;
    late List<Track> sampleTracks;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = Directory.systemTemp.createTempSync('darkether_ui_101_');
      pathResolver = MediaPathResolver.fromRoot(
        Directory(p.join(tempDir.path, 'media')),
      );
      pathResolver.audioDir.createSync(recursive: true);
      pathResolver.artworkDir.createSync(recursive: true);

      final now = DateTime.utc(2026, 12, 20);
      backupService = _FastWidgetTestBackupService(
        manifestToReturn: BackupManifest(
          kind: DarkEtherArchiveKind.playlistBundle,
          appVersion: '1.0.1',
          exportedAt: now,
          sha256Db: 'e' * 64,
          trackCount: 3,
          playlistCount: 1,
          playlistName: 'Night Drive',
          playlistCategory: 'Noche',
          playlistStyle: 'Synthwave',
        ),
      );

      sampleTracks = <Track>[
        Track(
          id: 't1',
          title: 'Obsidian Echo',
          artist: 'DarkEther',
          durationMs: 200000,
          relativeAudioPath: 'audio/t1.m4a',
          createdAt: now,
        ),
      ];
      samplePlaylist = Playlist(
        id: 'pl-1',
        name: 'Night Drive',
        description: 'Synthwave nocturno',
        category: 'Noche',
        styleTag: 'Synthwave',
        createdAt: now,
        updatedAt: now,
      );
      audioController = FakeDarkEtherAudioController(
        initialQueue: sampleTracks,
        initialTrack: sampleTracks.first,
      );
      playlistRepo = InMemoryPlaylistRepository(
        libraryTracks: sampleTracks,
        initialPlaylists: <Playlist>[samplePlaylist],
        initialTrackLinks: <String, List<String>>{
          samplePlaylist.id: <String>['t1'],
        },
      );
    });

    tearDown(() async {
      backupService.dispose();
      await audioController.dispose();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    Widget wrapApp(
      Widget child, {
      IncomingArchiveChannel? incomingChannel,
    }) {
      return ProviderScope(
        overrides: [
          mediaPathResolverProvider.overrideWithValue(pathResolver),
          darkEtherBackupServiceProvider.overrideWithValue(backupService),
          playlistRepositoryProvider.overrideWithValue(playlistRepo),
          audioEngineControllerProvider.overrideWithValue(audioController),
          if (incomingChannel != null)
            incomingArchiveChannelProvider.overrideWithValue(incomingChannel),
        ],
        child: MaterialApp(
          theme: DarkEtherTheme.dark(),
          home: child,
        ),
      );
    }

    for (final viewport in _hyperOsViewports) {
      testWidgets(
        'PlaylistsScreen, PlaylistDetailScreen, BackupSection & IncomingArchiveImportSheet render with 0 overflow on ${viewport.name}',
        (tester) async {
          tester.view.devicePixelRatio = 1.0;
          tester.view.physicalSize = viewport.size;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          // 1. PlaylistsScreen with compact import button & + Nueva CTA (>= 48dp)
          await tester.pumpWidget(
            wrapApp(const Scaffold(body: PlaylistsScreen())),
          );
          await tester.pumpAndSettle();

          final importBtn = find.byKey(
            const Key('playlists_import_bundle_button'),
          );
          final newBtn = find.byKey(
            const Key('darkether_new_playlist_button'),
          );
          expect(importBtn, findsOneWidget);
          expect(newBtn, findsOneWidget);
          expect(tester.getSize(importBtn).width, greaterThanOrEqualTo(48));
          expect(tester.getSize(importBtn).height, greaterThanOrEqualTo(48));
          expect(tester.takeException(), isNull);

          // 2. PlaylistDetailScreen with AppBar share button
          await tester.pumpWidget(
            wrapApp(PlaylistDetailScreen(playlist: samplePlaylist)),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('playlist_detail_share_button')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          // 3. BackupSection
          await tester.pumpWidget(
            wrapApp(const Scaffold(body: SingleChildScrollView(child: BackupSection()))),
          );
          await tester.pumpAndSettle();
          expect(find.text('Respaldo Portable 1:1'), findsOneWidget);
          expect(tester.takeException(), isNull);

          // 4. IncomingArchiveImportSheet (playlist_bundle with name collision)
          final playlistManifest = BackupManifest(
            kind: DarkEtherArchiveKind.playlistBundle,
            appVersion: '1.0.1',
            exportedAt: DateTime.utc(2026, 12, 20),
            sha256Db: 'c' * 64,
            trackCount: 8,
            playlistCount: 1,
            playlistName: 'Night Drive',
            playlistCategory: 'Noche',
            playlistStyle: 'Synthwave',
          );
          await tester.pumpWidget(
            wrapApp(
              Scaffold(
                body: IncomingArchiveImportSheet(
                  archivePath: '/cache/incoming_darkether/night.darkether',
                  manifest: playlistManifest,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Integrar playlist'), findsOneWidget);
          expect(
            find.byKey(const Key('playlist_strategy_create_copy')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('playlist_strategy_append_existing')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          // 5. IncomingArchiveImportSheet (full_backup Merge vs Replace)
          final fullManifest = BackupManifest(
            kind: DarkEtherArchiveKind.fullBackup,
            appVersion: '1.0.1',
            exportedAt: DateTime.utc(2026, 12, 20),
            sha256Db: 'd' * 64,
            trackCount: 25,
            playlistCount: 4,
          );
          await tester.pumpWidget(
            wrapApp(
              Scaffold(
                body: IncomingArchiveImportSheet(
                  archivePath: '/cache/incoming_darkether/full.darkether',
                  manifest: fullManifest,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Combinar con mi biblioteca (recomendado)'),
            findsOneWidget,
          );
          expect(find.text('Reemplazar todo 1:1'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'IncomingArchiveListener opens sheet on incoming .darkether and cleans up incoming_darkether cache in finally',
      (tester) async {
        final incomingDir = Directory(p.join(tempDir.path, 'incoming_darkether'))
          ..createSync(recursive: true);

        final stagedArchive = p.join(incomingDir.path, 'incoming_123.darkether');
        File(stagedArchive).writeAsBytesSync(const <int>[0x50, 0x4B, 0x03, 0x04]);
        expect(File(stagedArchive).existsSync(), isTrue);

        final fakeChannel = _FakeIncomingChannel(initialPath: stagedArchive);
        addTearDown(fakeChannel.dispose);

        await tester.pumpWidget(
          wrapApp(
            const IncomingArchiveListener(
              child: Scaffold(body: Center(child: Text('DarkEther Home'))),
            ),
            incomingChannel: fakeChannel,
          ),
        );
        await tester.pump();
        await tester.pumpAndSettle();

        expect(find.text('Importar playlist .darkether'), findsOneWidget);
        expect(find.text('Integrar playlist'), findsOneWidget);

        // Dismiss sheet -> finally MUST delete the cached incoming file.
        await tester.tap(find.byKey(const Key('incoming_import_cancel_button')));
        await tester.pumpAndSettle();

        expect(File(stagedArchive).existsSync(), isFalse);
      },
    );
  });
}
