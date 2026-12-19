import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/features/backup/data/dark_ether_backup_service.dart';
import 'package:darkether/features/backup/domain/backup_models.dart';

void main() {
  sqfliteFfiInit();

  group('DarkEtherBackupService', () {
    late Directory rootTempDir;

    setUp(() async {
      rootTempDir = await Directory.systemTemp.createTemp(
        'darkether_backup_test_',
      );
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    tearDown(() async {
      if (rootTempDir.existsSync()) {
        await rootTempDir.delete(recursive: true);
      }
    });

    test(
      'full 1:1 round-trip preserves tracks, playlists, order, prefs, and media bytes',
      () async {
        // 1. Setup source device environment.
        final sourceDir = Directory(p.join(rootTempDir.path, 'device_a'));
        await sourceDir.create(recursive: true);
        final sourceMedia = MediaPathResolver.fromRoot(sourceDir);
        await sourceMedia.ensureDirectories();

        final sourceDb = DarkEtherDatabase(
          databaseFactory: databaseFactoryFfi,
          overridePath: p.join(
            sourceDir.path,
            DarkEtherDatabase.databaseFileName,
          ),
        );
        addTearDown(sourceDb.close);
        await sourceDb.open();

        final now = DateTime.utc(2026, 12, 18, 18, 30, 0);
        final track1 = Track(
          id: 'trk-001',
          title: 'Obsidian Resonance',
          artist: 'DarkEther Core',
          album: 'Void Pulse',
          genre: 'Phonk',
          category: 'Night Drive',
          durationMs: 214500,
          relativeAudioPath: 'audio/trk-001.m4a',
          relativeArtworkPath: 'artwork/trk-001.jpg',
          sourceType: TrackSourceType.youtube,
          isFavorite: true,
          playCount: 14,
          createdAt: now,
        );
        final track2 = Track(
          id: 'trk-002',
          title: 'Metallic Violet',
          artist: 'HyperOS Drift',
          album: 'Neon Drift',
          genre: 'Synthwave',
          category: 'Focus',
          durationMs: 187250,
          relativeAudioPath: 'audio/trk-002.mp3',
          relativeArtworkPath: null,
          sourceType: TrackSourceType.localAudio,
          isFavorite: false,
          playCount: 3,
          createdAt: now.add(const Duration(minutes: 2)),
        );

        final playlist1 = Playlist(
          id: 'pl-001',
          name: 'Midnight Drive',
          description: 'Offline dark synth & phonk',
          category: 'Night Drive',
          styleTag: 'Dark Synth',
          relativeCoverPath: 'artwork/pl-001.jpg',
          sortOrder: 0,
          createdAt: now,
          updatedAt: now.add(const Duration(minutes: 5)),
        );
        final playlist2 = Playlist(
          id: 'pl-002',
          name: 'Deep Focus',
          description: 'Zero distractions',
          category: 'Focus',
          styleTag: 'Ambient',
          relativeCoverPath: null,
          sortOrder: 1,
          createdAt: now.add(const Duration(minutes: 1)),
          updatedAt: now.add(const Duration(minutes: 6)),
        );

        await sourceDb.upsertTrack(track1);
        await sourceDb.upsertTrack(track2);
        await sourceDb.upsertPlaylist(playlist1);
        await sourceDb.upsertPlaylist(playlist2);

        // Deliberate order: trk-002 at position 0, trk-001 at position 1.
        await sourceDb.addTrackToPlaylist(
          playlistId: 'pl-001',
          trackId: 'trk-002',
          position: 0,
          addedAt: now,
        );
        await sourceDb.addTrackToPlaylist(
          playlistId: 'pl-001',
          trackId: 'trk-001',
          position: 1,
          addedAt: now.add(const Duration(seconds: 5)),
        );
        await sourceDb.addTrackToPlaylist(
          playlistId: 'pl-002',
          trackId: 'trk-001',
          position: 0,
          addedAt: now,
        );

        // Write deterministic dummy audio & artwork files.
        final audio1Bytes = Uint8List.fromList(
          List<int>.generate(4096, (i) => (i * 31 + 7) % 256),
        );
        final audio2Bytes = Uint8List.fromList(
          List<int>.generate(6144, (i) => (i * 17 + 123) % 256),
        );
        final art1Bytes = Uint8List.fromList(<int>[
          0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.generate(512, (i) => i % 251),
        ]);
        final playlistCoverBytes = Uint8List.fromList(<int>[
          0xFF, 0xD8, 0xFF, 0xE1, ...List<int>.generate(384, (i) => (255 - i) % 256),
        ]);

        await sourceMedia.resolveFile('audio/trk-001.m4a').writeAsBytes(
              audio1Bytes,
              flush: true,
            );
        await sourceMedia.resolveFile('audio/trk-002.mp3').writeAsBytes(
              audio2Bytes,
              flush: true,
            );
        await sourceMedia.resolveFile('artwork/trk-001.jpg').writeAsBytes(
              art1Bytes,
              flush: true,
            );
        await sourceMedia.resolveFile('artwork/pl-001.jpg').writeAsBytes(
              playlistCoverBytes,
              flush: true,
            );

        // Populate SharedPreferences with every supported primitive type.
        SharedPreferences.setMockInitialValues(<String, Object>{
          'darkether_repeat_mode': 'all',
          'darkether_shuffle_enabled': true,
          'darkether_autoplay_enabled': true,
          'darkether_animations_intensity': 0.75,
          'darkether_sort_index': 2,
          'darkether_custom_categories': <String>[
            'Night Drive',
            'Focus',
            'Gym Phonk',
          ],
        });

        final sourceService = DarkEtherBackupService(
          database: sourceDb,
          mediaPathResolver: sourceMedia,
          databaseFactory: databaseFactoryFfi,
          appVersion: '1.0.0+1',
          clock: () => now,
        );
        expect(sourceService, isA<BackupService>());
        addTearDown(sourceService.dispose);

        // 2. Export .darkether archive and verify progress + ZIP internals.
        final archiveName = DarkEtherBackupService.buildBackupFileName(now);
        expect(archiveName, startsWith('DarkEther_Backup_'));
        expect(archiveName, endsWith('.darkether'));

        final archivePath = p.join(rootTempDir.path, 'exports', archiveName);
        final exportProgressEvents = <BackupProgress>[];
        final streamEvents = <BackupProgress>[];
        final progressSub = sourceService.progressStream.listen(streamEvents.add);
        addTearDown(progressSub.cancel);

        final exportResult = await sourceService.exportFullBackup(
          destinationPath: archivePath,
          onProgress: exportProgressEvents.add,
        );

        expect(File(exportResult.archivePath).existsSync(), isTrue);
        expect(exportResult.sizeBytes, greaterThan(0));
        expect(exportResult.manifest.schemaVersion, 1);
        expect(exportResult.manifest.trackCount, 2);
        expect(exportResult.manifest.playlistCount, 2);
        expect(exportResult.manifest.sha256Db, hasLength(64));
        expect(exportProgressEvents, isNotEmpty);
        expect(exportProgressEvents.last.stage, BackupStage.completed);
        expect(exportProgressEvents.last.progress, 1.0);

        // Inspect archive structure & verify STORE compression for audio entries.
        final inspectStream = InputFileStream(exportResult.archivePath);
        try {
          final decodedZip = ZipDecoder().decodeStream(
            inspectStream,
            verify: true,
            throwOnError: true,
          );
          final entryByName = <String, ArchiveFile>{
            for (final entry in decodedZip) entry.name: entry,
          };

          expect(
            entryByName.keys,
            containsAll(<String>[
              'manifest.json',
              'db/darkether.db',
              'prefs/settings.json',
              'media/audio/trk-001.m4a',
              'media/audio/trk-002.mp3',
              'media/artwork/trk-001.jpg',
              'media/artwork/pl-001.jpg',
            ]),
          );

          // Verify audio entries used STORE (no recompression).
          expect(
            entryByName['media/audio/trk-001.m4a']!.compression,
            CompressionType.none,
          );
          expect(
            entryByName['media/audio/trk-002.mp3']!.compression,
            CompressionType.none,
          );

          // Verify manifest.json includes totalBytes alongside BackupManifest fields.
          final manifestRaw = jsonDecode(
            utf8.decode(entryByName['manifest.json']!.readBytes()!),
          ) as Map<String, dynamic>;
          expect(manifestRaw['schemaVersion'], 1);
          expect(manifestRaw['trackCount'], 2);
          expect(manifestRaw['playlistCount'], 2);
          expect(manifestRaw['totalBytes'], isA<int>());
          expect(manifestRaw['totalBytes'] as int, greaterThan(10000));
        } finally {
          await inspectStream.close();
        }

        // Verify inspectBackup reads manifest cleanly.
        final inspectedManifest = await sourceService.inspectBackup(
          archivePath: exportResult.archivePath,
        );
        expect(inspectedManifest, exportResult.manifest);

        // 3. Clean destination device completely (simulate fresh Android device).
        final destDir = Directory(p.join(rootTempDir.path, 'device_b'));
        await destDir.create(recursive: true);
        final destMedia = MediaPathResolver.fromRoot(destDir);
        await destMedia.ensureDirectories();

        final destDb = DarkEtherDatabase(
          databaseFactory: databaseFactoryFfi,
          overridePath: p.join(
            destDir.path,
            DarkEtherDatabase.databaseFileName,
          ),
        );
        addTearDown(destDb.close);
        await destDb.open();

        // Wipe/replace SharedPreferences with unrelated values before restore.
        SharedPreferences.setMockInitialValues(<String, Object>{
          'darkether_repeat_mode': 'off',
          'darkether_shuffle_enabled': false,
          'stale_key_should_be_removed': 'old',
        });

        var beforeSwapCalled = false;
        final destService = DarkEtherBackupService(
          database: destDb,
          mediaPathResolver: destMedia,
          databaseFactory: databaseFactoryFfi,
        );
        addTearDown(destService.dispose);

        final importProgressEvents = <BackupProgress>[];
        final importSummary = await destService.importFullBackup(
          archivePath: exportResult.archivePath,
          beforeSwap: () async {
            beforeSwapCalled = true;
          },
          onProgress: importProgressEvents.add,
        );

        expect(beforeSwapCalled, isTrue);
        expect(importSummary.result.restoredTracks, 2);
        expect(importSummary.result.restoredPlaylists, 2);
        expect(importSummary.restoredAudioFiles, 2);
        expect(importSummary.restoredArtworkFiles, 2);
        expect(importSummary.restoredPreferencesCount, 6);
        expect(importProgressEvents.last.stage, BackupStage.completed);
        expect(importProgressEvents.last.progress, 1.0);

        // 4. Verify 1:1 fidelity across DB, ordering, preferences, and media bytes.
        final restoredTracks = await destDb.getAllTracks();
        expect(restoredTracks, <Track>[track2, track1]);

        final restoredPlaylists = await destDb.getAllPlaylists();
        expect(restoredPlaylists, <Playlist>[playlist1, playlist2]);

        final restoredPl1Tracks = await destDb.getTracksForPlaylist('pl-001');
        expect(
          restoredPl1Tracks.map((t) => t.id).toList(),
          <String>['trk-002', 'trk-001'],
        );
        final restoredPl2Tracks = await destDb.getTracksForPlaylist('pl-002');
        expect(
          restoredPl2Tracks.map((t) => t.id).toList(),
          <String>['trk-001'],
        );

        final restoredPrefs = await SharedPreferences.getInstance();
        expect(restoredPrefs.getString('darkether_repeat_mode'), 'all');
        expect(restoredPrefs.getBool('darkether_shuffle_enabled'), isTrue);
        expect(restoredPrefs.getBool('darkether_autoplay_enabled'), isTrue);
        expect(restoredPrefs.getDouble('darkether_animations_intensity'), 0.75);
        expect(restoredPrefs.getInt('darkether_sort_index'), 2);
        expect(
          restoredPrefs.getStringList('darkether_custom_categories'),
          <String>['Night Drive', 'Focus', 'Gym Phonk'],
        );
        expect(restoredPrefs.containsKey('stale_key_should_be_removed'), isFalse);

        expect(
          await destMedia.resolveFile('audio/trk-001.m4a').readAsBytes(),
          orderedEquals(audio1Bytes),
        );
        expect(
          await destMedia.resolveFile('audio/trk-002.mp3').readAsBytes(),
          orderedEquals(audio2Bytes),
        );
        expect(
          await destMedia.resolveFile('artwork/trk-001.jpg').readAsBytes(),
          orderedEquals(art1Bytes),
        );
        expect(
          await destMedia.resolveFile('artwork/pl-001.jpg').readAsBytes(),
          orderedEquals(playlistCoverBytes),
        );
      },
    );

    test(
      'rejects corrupt archive, bad SHA-256, Zip Slip, and invalid DB without touching existing library',
      () async {
        final liveDir = Directory(p.join(rootTempDir.path, 'live_device'));
        await liveDir.create(recursive: true);
        final liveMedia = MediaPathResolver.fromRoot(liveDir);
        await liveMedia.ensureDirectories();

        final liveDb = DarkEtherDatabase(
          databaseFactory: databaseFactoryFfi,
          overridePath: p.join(
            liveDir.path,
            DarkEtherDatabase.databaseFileName,
          ),
        );
        addTearDown(liveDb.close);
        await liveDb.open();

        final now = DateTime.utc(2026, 12, 18, 19, 0, 0);
        final existingTrack = Track(
          id: 'keep-1',
          title: 'Untouched Track',
          artist: 'SafeGuard',
          relativeAudioPath: 'audio/keep-1.m4a',
          relativeArtworkPath: 'artwork/keep-1.jpg',
          createdAt: now,
        );
        final existingPlaylist = Playlist(
          id: 'keep-pl',
          name: 'Untouched Playlist',
          createdAt: now,
          updatedAt: now,
        );
        await liveDb.upsertTrack(existingTrack);
        await liveDb.upsertPlaylist(existingPlaylist);
        await liveDb.addTrackToPlaylist(
          playlistId: 'keep-pl',
          trackId: 'keep-1',
          position: 0,
          addedAt: now,
        );

        final existingAudioBytes = Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6]);
        final existingArtBytes = Uint8List.fromList(<int>[9, 8, 7, 6, 5]);
        await liveMedia.resolveFile('audio/keep-1.m4a').writeAsBytes(
              existingAudioBytes,
              flush: true,
            );
        await liveMedia.resolveFile('artwork/keep-1.jpg').writeAsBytes(
              existingArtBytes,
              flush: true,
            );

        SharedPreferences.setMockInitialValues(<String, Object>{
          'darkether_repeat_mode': 'one',
          'darkether_shuffle_enabled': true,
        });

        final service = DarkEtherBackupService(
          database: liveDb,
          mediaPathResolver: liveMedia,
          databaseFactory: databaseFactoryFfi,
        );
        addTearDown(service.dispose);

        // Export a valid baseline archive to clone & tamper with.
        final validBackupPath = p.join(rootTempDir.path, 'valid.darkether');
        await service.exportFullBackup(destinationPath: validBackupPath);

        Future<void> assertLiveLibraryIntact() async {
          expect(await liveDb.getAllTracks(), <Track>[existingTrack]);
          expect(await liveDb.getAllPlaylists(), <Playlist>[existingPlaylist]);
          expect(
            await liveMedia.resolveFile('audio/keep-1.m4a').readAsBytes(),
            orderedEquals(existingAudioBytes),
          );
          expect(
            await liveMedia.resolveFile('artwork/keep-1.jpg').readAsBytes(),
            orderedEquals(existingArtBytes),
          );
          final prefs = await SharedPreferences.getInstance();
          expect(prefs.getString('darkether_repeat_mode'), 'one');
          expect(prefs.getBool('darkether_shuffle_enabled'), isTrue);
        }

        // Case A: Non-ZIP corrupt bytes.
        final garbagePath = p.join(rootTempDir.path, 'corrupt.darkether');
        await File(garbagePath).writeAsBytes(
          utf8.encode('NOT_A_VALID_DARKETHER_ZIP_ARCHIVE'),
          flush: true,
        );
        await expectLater(
          () => service.importFullBackup(archivePath: garbagePath),
          throwsA(
            isA<BackupException>().having(
              (e) => e.code,
              'code',
              BackupErrorCode.invalidArchive,
            ),
          ),
        );
        await assertLiveLibraryIntact();

        // Case B: Valid ZIP structure, but tampered SHA-256 in manifest.json.
        final badChecksumPath = p.join(
          rootTempDir.path,
          'bad_checksum.darkether',
        );
        final fakeDbBytes = utf8.encode('SQLite format 3\x00not_real_pages');
        await _writeCustomZip(badChecksumPath, <String, List<int>>{
          'manifest.json': utf8.encode(
            jsonEncode(<String, Object?>{
              'schemaVersion': 1,
              'appVersion': '1.0.0',
              'exportedAt': now.toIso8601String(),
              'sha256Db': '0' * 64,
              'trackCount': 1,
              'playlistCount': 1,
            }),
          ),
          'db/darkether.db': fakeDbBytes,
        });
        await expectLater(
          () => service.importFullBackup(archivePath: badChecksumPath),
          throwsA(
            isA<BackupException>().having(
              (e) => e.code,
              'code',
              BackupErrorCode.checksumMismatch,
            ),
          ),
        );
        await assertLiveLibraryIntact();

        // Case C: Zip Slip path traversal attack.
        final zipSlipPath = p.join(rootTempDir.path, 'zip_slip.darkether');
        await _writeCustomZip(zipSlipPath, <String, List<int>>{
          'manifest.json': utf8.encode(
            jsonEncode(<String, Object?>{
              'schemaVersion': 1,
              'appVersion': '1.0.0',
              'exportedAt': now.toIso8601String(),
              'sha256Db': 'a' * 64,
              'trackCount': 0,
              'playlistCount': 0,
            }),
          ),
          '../../escaped_evil.txt': utf8.encode('pwned'),
        });
        await expectLater(
          () => service.importFullBackup(archivePath: zipSlipPath),
          throwsA(
            isA<BackupException>().having(
              (e) => e.code,
              'code',
              BackupErrorCode.unsafePath,
            ),
          ),
        );
        expect(
          File(p.join(rootTempDir.path, 'escaped_evil.txt')).existsSync(),
          isFalse,
        );
        await assertLiveLibraryIntact();

        // Case D: Unsupported schemaVersion.
        final futureSchemaPath = p.join(rootTempDir.path, 'schema_99.darkether');
        await _writeCustomZip(futureSchemaPath, <String, List<int>>{
          'manifest.json': utf8.encode(
            jsonEncode(<String, Object?>{
              'schemaVersion': 99,
              'appVersion': '9.0.0',
              'exportedAt': now.toIso8601String(),
              'sha256Db': 'a' * 64,
              'trackCount': 0,
              'playlistCount': 0,
            }),
          ),
          'db/darkether.db': fakeDbBytes,
        });
        await expectLater(
          () => service.importFullBackup(archivePath: futureSchemaPath),
          throwsA(
            isA<BackupException>().having(
              (e) => e.code,
              'code',
              BackupErrorCode.unsupportedSchemaVersion,
            ),
          ),
        );
        await assertLiveLibraryIntact();

        // Case E: Forged SHA-256 matching non-SQLite garbage bytes.
        final forgedDbPath = p.join(rootTempDir.path, 'forged_db.darkether');
        final bogusBytes = utf8.encode('DEFINITELY_NOT_SQLITE_BYTES_1234567890');
        final bogusSha = sha256.convert(bogusBytes).toString();
        await _writeCustomZip(forgedDbPath, <String, List<int>>{
          'manifest.json': utf8.encode(
            jsonEncode(<String, Object?>{
              'schemaVersion': 1,
              'appVersion': '1.0.0',
              'exportedAt': now.toIso8601String(),
              'sha256Db': bogusSha,
              'trackCount': 0,
              'playlistCount': 0,
            }),
          ),
          'db/darkether.db': bogusBytes,
        });
        await expectLater(
          () => service.importFullBackup(archivePath: forgedDbPath),
          throwsA(
            isA<BackupException>().having(
              (e) => e.code,
              'code',
              BackupErrorCode.corruptDatabase,
            ),
          ),
        );
        await assertLiveLibraryIntact();
      },
    );

    test(
      'rolls back DB, media, and preferences intact when an error occurs mid-swap',
      () async {
        // Prepare archive from device A.
        final srcDir = Directory(p.join(rootTempDir.path, 'src_rollback'));
        await srcDir.create(recursive: true);
        final srcMedia = MediaPathResolver.fromRoot(srcDir);
        await srcMedia.ensureDirectories();
        final srcDb = DarkEtherDatabase(
          databaseFactory: databaseFactoryFfi,
          overridePath: p.join(srcDir.path, DarkEtherDatabase.databaseFileName),
        );
        addTearDown(srcDb.close);
        await srcDb.open();

        final now = DateTime.utc(2026, 12, 18, 20, 0, 0);
        await srcDb.upsertTrack(
          Track(
            id: 'incoming-1',
            title: 'Incoming Track',
            relativeAudioPath: 'audio/incoming-1.m4a',
            createdAt: now,
          ),
        );
        await srcMedia.resolveFile('audio/incoming-1.m4a').writeAsBytes(
              <int>[77, 88, 99],
              flush: true,
            );
        SharedPreferences.setMockInitialValues(<String, Object>{
          'darkether_theme_accent': 'incoming',
        });

        final srcService = DarkEtherBackupService(
          database: srcDb,
          mediaPathResolver: srcMedia,
          databaseFactory: databaseFactoryFfi,
        );
        addTearDown(srcService.dispose);
        final archivePath = p.join(rootTempDir.path, 'incoming.darkether');
        await srcService.exportFullBackup(destinationPath: archivePath);

        // Prepare live device B with existing library.
        final liveDir = Directory(p.join(rootTempDir.path, 'live_rollback'));
        await liveDir.create(recursive: true);
        final liveMedia = MediaPathResolver.fromRoot(liveDir);
        await liveMedia.ensureDirectories();
        final liveDb = DarkEtherDatabase(
          databaseFactory: databaseFactoryFfi,
          overridePath: p.join(
            liveDir.path,
            DarkEtherDatabase.databaseFileName,
          ),
        );
        addTearDown(liveDb.close);
        await liveDb.open();

        final originalTrack = Track(
          id: 'orig-1',
          title: 'Original Protected Track',
          relativeAudioPath: 'audio/orig-1.mp3',
          createdAt: now,
        );
        await liveDb.upsertTrack(originalTrack);
        await liveMedia.resolveFile('audio/orig-1.mp3').writeAsBytes(
              <int>[10, 20, 30, 40],
              flush: true,
            );
        SharedPreferences.setMockInitialValues(<String, Object>{
          'darkether_theme_accent': 'original',
        });

        final failingSwapService = DarkEtherBackupService(
          database: liveDb,
          mediaPathResolver: liveMedia,
          databaseFactory: databaseFactoryFfi,
          onDuringSwapForTest: () async {
            throw const FileSystemException('Simulated disk full mid-swap');
          },
        );
        addTearDown(failingSwapService.dispose);

        await expectLater(
          () => failingSwapService.importFullBackup(archivePath: archivePath),
          throwsA(
            isA<BackupException>().having(
              (e) => e.code,
              'code',
              BackupErrorCode.swapFailedRolledBack,
            ),
          ),
        );

        // Original DB, media, and preferences MUST be completely restored.
        expect(await liveDb.getAllTracks(), <Track>[originalTrack]);
        expect(
          await liveMedia.resolveFile('audio/orig-1.mp3').readAsBytes(),
          orderedEquals(<int>[10, 20, 30, 40]),
        );
        expect(
          liveMedia.resolveFile('audio/incoming-1.m4a').existsSync(),
          isFalse,
        );
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('darkether_theme_accent'), 'original');
      },
    );

    test('getStorageMetrics reports accurate media, DB, and last backup stats',
        () async {
      final dir = Directory(p.join(rootTempDir.path, 'metrics_device'));
      await dir.create(recursive: true);
      final media = MediaPathResolver.fromRoot(dir);
      await media.ensureDirectories();
      final db = DarkEtherDatabase(
        databaseFactory: databaseFactoryFfi,
        overridePath: p.join(dir.path, DarkEtherDatabase.databaseFileName),
      );
      addTearDown(db.close);
      await db.open();

      final now = DateTime.utc(2026, 12, 18, 21, 15, 0);
      await db.upsertTrack(
        Track(
          id: 'm1',
          title: 'Metric Track',
          relativeAudioPath: 'audio/m1.m4a',
          relativeArtworkPath: 'artwork/m1.jpg',
          createdAt: now,
        ),
      );
      await media.resolveFile('audio/m1.m4a').writeAsBytes(
            List<int>.filled(2048, 1),
            flush: true,
          );
      await media.resolveFile('artwork/m1.jpg').writeAsBytes(
            List<int>.filled(512, 2),
            flush: true,
          );

      final service = DarkEtherBackupService(
        database: db,
        mediaPathResolver: media,
        databaseFactory: databaseFactoryFfi,
        clock: () => now,
      );
      addTearDown(service.dispose);

      final beforeMetrics = await service.getStorageMetrics();
      expect(beforeMetrics.audioBytes, 2048);
      expect(beforeMetrics.artworkBytes, 512);
      expect(beforeMetrics.databaseBytes, greaterThan(0));
      expect(beforeMetrics.trackCount, 1);
      expect(beforeMetrics.playlistCount, 0);
      expect(beforeMetrics.lastBackupAt, isNull);

      final exportPath = p.join(rootTempDir.path, 'metrics.darkether');
      final exported = await service.exportFullBackup(
        destinationPath: exportPath,
      );

      final afterMetrics = await service.getStorageMetrics();
      expect(afterMetrics.lastBackupAt, now);
      expect(afterMetrics.lastBackupSizeBytes, exported.sizeBytes);
      expect(afterMetrics.lastBackupFileName, 'metrics.darkether');
    });
  });
}

Future<void> _writeCustomZip(
  String outputPath,
  Map<String, List<int>> files,
) async {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(
      ArchiveFile(entry.key, entry.value.length, entry.value),
    );
  }
  final encoded = ZipEncoder().encode(archive);
  final outFile = File(outputPath);
  await outFile.parent.create(recursive: true);
  await outFile.writeAsBytes(encoded, flush: true);
}
