import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/backup/application/backup_providers.dart';
import 'package:darkether/features/backup/data/dark_ether_backup_service.dart';
import 'package:darkether/features/backup/presentation/backup_section.dart';
import 'package:darkether/features/library/application/library_providers.dart';
import 'package:darkether/features/library/data/sqlite_library_repository.dart';
import 'package:darkether/features/library/presentation/track_editor_sheet.dart';
import 'package:darkether/features/player/data/artwork_color_extractor.dart';
import 'package:darkether/features/player/data/dark_ether_audio_handler.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';
import 'package:darkether/features/playlists/data/sqlite_playlist_repository.dart';

import '../player/fakes/fake_audio_player_backend.dart';
import '../../ui/fakes/ui_test_fakes.dart';

class _FakeTrackArtworkPicker implements TrackArtworkPicker {
  const _FakeTrackArtworkPicker(this.path);

  final String? path;

  @override
  Future<String?> pickArtworkImagePath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory tempDir;
  late MediaPathResolver pathResolver;
  late DarkEtherDatabase database;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempDir = await Directory.systemTemp.createTemp('darkether_cleanup_test_');
    pathResolver = MediaPathResolver.fromRoot(tempDir);
    await pathResolver.ensureDirectories();
    database = DarkEtherDatabase(
      databaseFactory: databaseFactoryFfi,
      overridePath: p.join(tempDir.path, DarkEtherDatabase.databaseFileName),
    );
    await database.open();
  });

  tearDown(() async {
    await database.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Physical file deletion & reference safety', () {
    test('deleteTrack removes unreferenced audio and artwork files while preserving shared files',
        () async {
      final repo = SqliteLibraryRepository(
        database,
        pathResolver: pathResolver,
      );

      final audio1 = pathResolver.resolveFile('audio/t1.m4a')
        ..writeAsBytesSync(List<int>.filled(2048, 7));
      final art1 = pathResolver.resolveFile('artwork/t1.jpg')
        ..writeAsBytesSync(List<int>.filled(512, 3));
      final sharedAudio = pathResolver.resolveFile('audio/shared.m4a')
        ..writeAsBytesSync(List<int>.filled(1024, 9));
      final sharedArt = pathResolver.resolveFile('artwork/shared.jpg')
        ..writeAsBytesSync(List<int>.filled(512, 5));

      final now = DateTime.utc(2026, 12, 19);
      await database.upsertTrack(
        Track(
          id: 't1',
          title: 'Solo Track',
          relativeAudioPath: 'audio/t1.m4a',
          relativeArtworkPath: 'artwork/t1.jpg',
          createdAt: now,
        ),
      );
      await database.upsertTrack(
        Track(
          id: 't2',
          title: 'Shared A',
          relativeAudioPath: 'audio/shared.m4a',
          relativeArtworkPath: 'artwork/shared.jpg',
          createdAt: now,
        ),
      );
      await database.upsertTrack(
        Track(
          id: 't3',
          title: 'Shared B',
          relativeAudioPath: 'audio/shared.m4a',
          relativeArtworkPath: 'artwork/shared.jpg',
          createdAt: now,
        ),
      );

      // Deleting t1 removes its exclusive audio + artwork from disk.
      await repo.deleteTrack('t1');
      expect(audio1.existsSync(), isFalse);
      expect(art1.existsSync(), isFalse);

      // Deleting t2 preserves shared files because t3 still references them.
      await repo.deleteTrack('t2');
      expect(sharedAudio.existsSync(), isTrue);
      expect(sharedArt.existsSync(), isTrue);

      // Deleting t3 removes the now-unreferenced shared files from disk.
      await repo.deleteTrack('t3');
      expect(sharedAudio.existsSync(), isFalse);
      expect(sharedArt.existsSync(), isFalse);
    });

    test('SqlitePlaylistRepository deletes old cover on replace/delete unless referenced elsewhere',
        () async {
      final playlistRepo = SqlitePlaylistRepository(
        database: database,
        pathResolver: pathResolver,
      );
      final coverOld = pathResolver.resolveFile('artwork/pl_old.jpg')
        ..writeAsBytesSync(List<int>.filled(600, 1));
      final coverNew = pathResolver.resolveFile('artwork/pl_new.jpg')
        ..writeAsBytesSync(List<int>.filled(600, 2));

      final now = DateTime.utc(2026, 12, 19);
      final pl = Playlist(
        id: 'pl-clean',
        name: 'Night Synth',
        relativeCoverPath: 'artwork/pl_old.jpg',
        createdAt: now,
        updatedAt: now,
      );
      await playlistRepo.upsertPlaylist(pl);

      // Replacing cover removes old cover file from disk.
      await playlistRepo.upsertPlaylist(
        pl.copyWith(relativeCoverPath: 'artwork/pl_new.jpg'),
      );
      expect(coverOld.existsSync(), isFalse);
      expect(coverNew.existsSync(), isTrue);

      // Deleting playlist removes its current cover file from disk.
      await playlistRepo.deletePlaylist('pl-clean');
      expect(coverNew.existsSync(), isFalse);
    });
  });

  group('Orphan media cleanup & Backup integration', () {
    test('purgeOrphanedMediaFiles removes orphans, drops storage metrics, and keeps backups lean',
        () async {
      final activeAudio = pathResolver.resolveFile('audio/active.m4a')
        ..writeAsBytesSync(List<int>.filled(1024, 1));
      final activeArt = pathResolver.resolveFile('artwork/active.jpg')
        ..writeAsBytesSync(List<int>.filled(256, 2));
      final orphanAudio = pathResolver.resolveFile('audio/deleted_old.m4a')
        ..writeAsBytesSync(List<int>.filled(65536, 4));
      final orphanArt = pathResolver.resolveFile('artwork/deleted_old.jpg')
        ..writeAsBytesSync(List<int>.filled(16384, 6));

      await database.upsertTrack(
        Track(
          id: 'trk-active',
          title: 'Active Song',
          relativeAudioPath: 'audio/active.m4a',
          relativeArtworkPath: 'artwork/active.jpg',
          createdAt: DateTime.utc(2026, 12, 19),
        ),
      );

      final backupService = DarkEtherBackupService(
        database: database,
        mediaPathResolver: pathResolver,
        databaseFactory: databaseFactoryFfi,
        workingDirectory: Directory(p.join(tempDir.path, 'work')),
      );
      addTearDown(backupService.dispose);

      final beforeMetrics = await backupService.getStorageMetrics();
      expect(beforeMetrics.audioFileCount, 2);
      expect(beforeMetrics.artworkFileCount, 2);
      expect(beforeMetrics.audioBytes, 1024 + 65536);

      final cleanup = await backupService.purgeOrphanedMediaFiles();
      expect(cleanup.deletedFilesCount, 2);
      expect(cleanup.freedBytes, 65536 + 16384);
      expect(orphanAudio.existsSync(), isFalse);
      expect(orphanArt.existsSync(), isFalse);
      expect(activeAudio.existsSync(), isTrue);
      expect(activeArt.existsSync(), isTrue);

      final afterMetrics = await backupService.getStorageMetrics();
      expect(afterMetrics.audioFileCount, 1);
      expect(afterMetrics.artworkFileCount, 1);
      expect(afterMetrics.audioBytes, 1024);
      expect(afterMetrics.artworkBytes, 256);

      // Recreate another orphan and verify exportFullBackup purges it automatically.
      final autoOrphan = pathResolver.resolveFile('audio/stale_pre_export.m4a')
        ..writeAsBytesSync(List<int>.filled(32768, 8));
      expect(autoOrphan.existsSync(), isTrue);

      final archivePath = p.join(tempDir.path, 'clean_export.darkether');
      final exported = await backupService.exportFullBackup(
        destinationPath: archivePath,
      );
      expect(autoOrphan.existsSync(), isFalse);
      expect(exported.sizeBytes, lessThan(32768));
    });

    testWidgets('BackupSection exposes Limpiar archivos residuales button and refreshes metrics',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 873));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final orphan = pathResolver.resolveFile('audio/orphan_ui.m4a')
        ..writeAsBytesSync(List<int>.filled(4096, 5));
      expect(orphan.existsSync(), isTrue);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            darkEtherDatabaseProvider.overrideWithValue(database),
            mediaPathResolverProvider.overrideWithValue(pathResolver),
            backupDatabaseFactoryProvider.overrideWithValue(databaseFactoryFfi),
          ],
          child: MaterialApp(
            theme: DarkEtherTheme.dark(),
            home: const Scaffold(
              body: SingleChildScrollView(child: BackupSection()),
            ),
          ),
        ),
      );

      // Let real SQLite FFI & Isolate disk metrics complete cleanly outside FakeAsync.
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
      await tester.pump();

      final cleanBtn = find.byKey(const Key('backup_purge_orphans_button'));
      expect(cleanBtn, findsOneWidget);
      expect(find.text('Limpiar archivos residuales'), findsOneWidget);

      await tester.ensureVisible(cleanBtn);
      await tester.pump();
      await tester.tap(cleanBtn);
      // Drain sequential real dart:io + sqflite_common_ffi async hops cleanly.
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }

      expect(orphan.existsSync(), isFalse);
      expect(find.textContaining('1 archivo(s) residuales'), findsOneWidget);
    });
  });

  group('Manual Track Artwork & Metadata Editor + Live Audio Sync', () {
    test('updating track cover preserves other tracks, cleans old cover, and updates DarkEtherAudioHandler live',
        () async {
      final audio1 = pathResolver.resolveFile('audio/song1.m4a')
        ..writeAsBytesSync(List<int>.filled(512, 1));
      final audio2 = pathResolver.resolveFile('audio/song2.m4a')
        ..writeAsBytesSync(List<int>.filled(512, 2));
      final oldCover = pathResolver.resolveFile('artwork/old_cover_1.jpg')
        ..writeAsBytesSync(List<int>.filled(300, 3));
      final untouchedCover = pathResolver.resolveFile('artwork/cover_2.jpg')
        ..writeAsBytesSync(List<int>.filled(300, 4));
      final gallerySource = File(p.join(tempDir.path, 'picked_gallery.jpg'))
        ..writeAsBytesSync(List<int>.filled(450, 9));
      expect(audio1.existsSync() && audio2.existsSync(), isTrue);

      final now = DateTime.utc(2026, 12, 19);
      final track1 = Track(
        id: 'trk-edit-1',
        title: 'Original Title',
        artist: 'Old Artist',
        durationMs: 120000,
        relativeAudioPath: 'audio/song1.m4a',
        relativeArtworkPath: 'artwork/old_cover_1.jpg',
        createdAt: now,
      );
      final track2 = Track(
        id: 'trk-edit-2',
        title: 'Other Track',
        artist: 'Untouched',
        durationMs: 120000,
        relativeAudioPath: 'audio/song2.m4a',
        relativeArtworkPath: 'artwork/cover_2.jpg',
        createdAt: now,
      );
      await database.upsertTrack(track1);
      await database.upsertTrack(track2);

      // Wire real DarkEtherAudioHandler with fake backend & deterministic color extractor.
      final fakeBackend = FakeAudioPlayerBackend();
      final fakeSession = FakeAudioSessionGateway();
      var colorExtractions = 0;
      final colorExtractor = ArtworkColorExtractor(
        pathResolver: pathResolver,
        colorSchemeLoader: (_) async {
          colorExtractions += 1;
          return ColorScheme.fromSeed(
            seedColor: colorExtractions == 1
                ? const Color(0xFF8B3DFF)
                : const Color(0xFF00D4FF),
            brightness: Brightness.dark,
          );
        },
      );
      final handler = DarkEtherAudioHandler(
        playerBackend: fakeBackend,
        audioSession: fakeSession,
        pathResolver: pathResolver,
        trackRepository: InMemoryPlayerTrackRepository(<Track>[track1, track2]),
        artworkColorExtractor: colorExtractor,
      );
      await handler.initialize();
      addTearDown(() async {
        await handler.disposeEngine();
        await fakeSession.close();
      });

      await handler.playTrack(track1, queue: <Track>[track1, track2]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(colorExtractions, 1);

      final repo = SqliteLibraryRepository(database, pathResolver: pathResolver);
      final importedRelative = await repo.importTrackArtwork(
        trackId: track1.id,
        sourceFilePath: gallerySource.path,
      );
      expect(MediaPathResolver.isValidRelativePath(importedRelative), isTrue);
      expect(pathResolver.resolveFile(importedRelative).existsSync(), isTrue);

      final editedTrack = track1.copyWith(
        title: 'Updated Title',
        artist: 'New Artist',
        relativeArtworkPath: importedRelative,
      );
      await repo.updateTrack(editedTrack);
      await handler.updateTrackMetadata(editedTrack);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Old cover was deleted; other track's cover and row remain untouched.
      expect(oldCover.existsSync(), isFalse);
      expect(untouchedCover.existsSync(), isTrue);
      final allTracks = await database.getAllTracks();
      expect(allTracks, hasLength(2));
      expect(
        allTracks.firstWhere((t) => t.id == track2.id).relativeArtworkPath,
        'artwork/cover_2.jpg',
      );

      // Active handler state, MediaItem artUri, and dominant color refreshed live!
      expect(handler.currentTrack?.title, 'Updated Title');
      expect(handler.currentTrack?.relativeArtworkPath, importedRelative);
      expect(
        handler.mediaItem.valueOrNull?.artUri?.toFilePath(),
        pathResolver.resolve(importedRelative),
      );
      expect(colorExtractions, 2);
    });

    testWidgets('TrackEditorSheet saves edited title, tags, and picked gallery artwork',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 873));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final galleryFile = File(p.join(tempDir.path, 'new_art.png'))
        ..writeAsBytesSync(List<int>.filled(256, 7));

      final initialTrack = Track(
        id: 'trk-sheet-1',
        title: 'Before Edit',
        artist: 'Artist A',
        category: 'Gym',
        genre: 'Phonk',
        relativeAudioPath: 'audio/sheet1.m4a',
        createdAt: DateTime.utc(2026, 12, 19),
      );
      final audioController = FakeDarkEtherAudioController(
        initialQueue: <Track>[initialTrack],
        initialTrack: initialTrack,
        initiallyPlaying: true,
      );
      addTearDown(audioController.dispose);

      final inMemoryRepo = InMemoryLibraryRepository(<Track>[initialTrack]);
      final inMemoryPlaylists = InMemoryPlaylistRepository(
        libraryTracks: <Track>[initialTrack],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mediaPathResolverProvider.overrideWithValue(pathResolver),
            darkEtherDatabaseProvider.overrideWithValue(database),
            libraryRepositoryProvider.overrideWithValue(inMemoryRepo),
            playlistRepositoryProvider.overrideWithValue(inMemoryPlaylists),
            trackArtworkPickerProvider.overrideWithValue(
              _FakeTrackArtworkPicker(galleryFile.path),
            ),
            audioEngineControllerProvider.overrideWithValue(audioController),
          ],
          child: MaterialApp(
            theme: DarkEtherTheme.dark(),
            home: Scaffold(
              body: TrackEditorSheet(track: initialTrack),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.enterText(
        find.byKey(const Key('track_editor_title_field')),
        'After Edit',
      );
      await tester.tap(
        find.byKey(const Key('track_editor_pick_artwork_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Clear-artwork button becomes available after selecting an image.
      expect(
        find.byKey(const Key('track_editor_clear_artwork_button')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('track_editor_save_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final savedTracks = await inMemoryRepo.getAllTracks();
      expect(savedTracks.single.title, 'After Edit');
      expect(
        savedTracks.single.relativeArtworkPath,
        'artwork/track_trk-sheet-1_custom.jpg',
      );
      final liveTrack = await tester.runAsync(
        () => audioController.currentTrackStream.first,
      );
      expect(liveTrack?.title, 'After Edit');
    });
  });
}
