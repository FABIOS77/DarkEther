import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';

void main() {
  sqfliteFfiInit();

  group('DarkEtherDatabase', () {
    late Directory tempDir;
    late DarkEtherDatabase database;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('darkether_db_test_');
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

    test('creates tracks, playlists, playlist_tracks tables and indexes', () async {
      final db = await database.open();

      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final tableNames = tables.map((row) => row['name'] as String).toSet();
      expect(
        tableNames,
        containsAll(<String>['tracks', 'playlists', 'playlist_tracks']),
      );

      final indexes = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index'",
      );
      final indexNames = indexes.map((row) => row['name'] as String).toSet();
      expect(
        indexNames,
        containsAll(<String>[
          'idx_tracks_category',
          'idx_tracks_genre',
          'idx_tracks_is_favorite',
          'idx_tracks_created_at',
          'idx_playlists_sort_order',
          'idx_playlist_tracks_playlist_position',
        ]),
      );
    });

    test('persists tracks, playlists, ordered join entries, and cascades deletes',
        () async {
      final now = DateTime.utc(2026, 12, 18, 12, 0, 0);
      final track1 = Track(
        id: 't1',
        title: 'Obsidian Drift',
        artist: 'DarkEther',
        album: 'Void Sessions',
        genre: 'Phonk',
        category: 'Night Drive',
        durationMs: 215000,
        relativeAudioPath: 'audio/t1.m4a',
        relativeArtworkPath: 'artwork/t1.jpg',
        sourceType: TrackSourceType.youtube,
        createdAt: now,
      );
      final track2 = Track(
        id: 't2',
        title: 'Violet Pulse',
        artist: 'DarkEther',
        genre: 'Synthwave',
        category: 'Focus',
        durationMs: 189000,
        relativeAudioPath: 'audio/t2.mp3',
        sourceType: TrackSourceType.localAudio,
        createdAt: now.add(const Duration(seconds: 10)),
      );
      final playlist = Playlist(
        id: 'p1',
        name: 'Late Night Violet',
        description: 'Offline synth & phonk',
        category: 'Night Drive',
        styleTag: 'Dark Synth',
        relativeCoverPath: 'artwork/p1.jpg',
        sortOrder: 1,
        createdAt: now,
        updatedAt: now,
      );

      await database.upsertTrack(track1);
      await database.upsertTrack(track2);
      await database.upsertPlaylist(playlist);

      await database.addTrackToPlaylist(
        playlistId: 'p1',
        trackId: 't2',
        position: 0,
        addedAt: now,
      );
      await database.addTrackToPlaylist(
        playlistId: 'p1',
        trackId: 't1',
        position: 1,
        addedAt: now,
      );

      await database.setTrackFavorite('t1', isFavorite: true);
      await database.incrementPlayCount('t1');
      await database.incrementPlayCount('t1');

      final fetchedTrack1 = await database.getTrackById('t1');
      expect(fetchedTrack1, isNotNull);
      expect(fetchedTrack1!.isFavorite, isTrue);
      expect(fetchedTrack1.playCount, 2);
      expect(fetchedTrack1.relativeAudioPath, 'audio/t1.m4a');

      final playlistTracks = await database.getTracksForPlaylist('p1');
      expect(playlistTracks.map((t) => t.id).toList(), <String>['t2', 't1']);
      expect(await database.countTracks(), 2);
      expect(await database.countPlaylists(), 1);

      // Deleting a track cascades playlist_tracks links.
      await database.deleteTrack('t2');
      final remaining = await database.getTracksForPlaylist('p1');
      expect(remaining.map((t) => t.id).toList(), <String>['t1']);
    });

    test('rejects absolute paths at Dart and SQLite constraint levels', () async {
      final now = DateTime.utc(2026, 12, 18, 12, 0, 0);

      final absoluteUnixTrack = Track(
        id: 'bad-unix',
        title: 'Bad Unix Path',
        relativeAudioPath: '/data/user/0/com.darkether/files/audio/bad.mp3',
        createdAt: now,
      );
      final absoluteWinTrack = Track(
        id: 'bad-win',
        title: 'Bad Win Path',
        relativeAudioPath: r'C:\Users\saldi\audio\bad.mp3',
        createdAt: now,
      );
      final badArtworkTrack = Track(
        id: 'bad-art',
        title: 'Bad Artwork',
        relativeAudioPath: 'audio/ok.m4a',
        relativeArtworkPath: '/storage/emulated/0/cover.jpg',
        createdAt: now,
      );
      final badPlaylist = Playlist(
        id: 'bad-pl',
        name: 'Bad Cover',
        relativeCoverPath: '../escape.jpg',
        createdAt: now,
        updatedAt: now,
      );

      await expectLater(
        () => database.upsertTrack(absoluteUnixTrack),
        throwsArgumentError,
      );
      await expectLater(
        () => database.upsertTrack(absoluteWinTrack),
        throwsArgumentError,
      );
      await expectLater(
        () => database.upsertTrack(badArtworkTrack),
        throwsArgumentError,
      );
      await expectLater(
        () => database.upsertPlaylist(badPlaylist),
        throwsArgumentError,
      );

      // Verify SQLite CHECK constraint blocks raw SQL inserts with absolute paths.
      final rawDb = await database.open();
      await expectLater(
        () => rawDb.rawInsert(
          '''
          INSERT INTO tracks (
            id, title, relative_audio_path, source_type, created_at
          ) VALUES (?, ?, ?, ?, ?)
          ''',
          <Object?>[
            'raw-bad',
            'Raw Absolute',
            '/data/user/0/com.darkether/audio/raw.mp3',
            'local_audio',
            now.millisecondsSinceEpoch,
          ],
        ),
        throwsA(isA<DatabaseException>()),
      );
    });

    test('exportSnapshotTo creates an atomic VACUUM INTO copy with full data',
        () async {
      final now = DateTime.utc(2026, 12, 18, 15, 30, 0);
      await database.upsertTrack(
        Track(
          id: 'snap-t1',
          title: 'Ether Echo',
          artist: 'Nebula',
          durationMs: 240000,
          relativeAudioPath: 'audio/snap-t1.m4a',
          relativeArtworkPath: 'artwork/snap-t1.jpg',
          sourceType: TrackSourceType.tiktok,
          isFavorite: true,
          playCount: 7,
          createdAt: now,
        ),
      );
      await database.upsertPlaylist(
        Playlist(
          id: 'snap-p1',
          name: 'Backup Verification',
          category: 'Favorites',
          styleTag: 'Ambient',
          relativeCoverPath: 'artwork/snap-p1.jpg',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await database.addTrackToPlaylist(
        playlistId: 'snap-p1',
        trackId: 'snap-t1',
        position: 0,
        addedAt: now,
      );

      final snapshotPath = p.join(tempDir.path, 'snapshots', 'backup.db');
      final snapshotFile = await database.exportSnapshotTo(snapshotPath);

      expect(snapshotFile.existsSync(), isTrue);
      expect(await snapshotFile.length(), greaterThan(0));

      // Verify second call cleanly overwrites an existing snapshot file.
      final overwrittenFile = await database.exportSnapshotTo(snapshotPath);
      expect(overwrittenFile.existsSync(), isTrue);

      // Open snapshot independently and verify 1:1 data fidelity.
      final restoredDb = DarkEtherDatabase(
        databaseFactory: databaseFactoryFfi,
        overridePath: snapshotFile.path,
      );
      addTearDown(restoredDb.close);

      final restoredTracks = await restoredDb.getAllTracks();
      final restoredPlaylists = await restoredDb.getAllPlaylists();
      final restoredPlaylistTracks =
          await restoredDb.getTracksForPlaylist('snap-p1');

      expect(restoredTracks, hasLength(1));
      expect(restoredTracks.first.id, 'snap-t1');
      expect(restoredTracks.first.relativeAudioPath, 'audio/snap-t1.m4a');
      expect(restoredTracks.first.playCount, 7);
      expect(restoredPlaylists, hasLength(1));
      expect(restoredPlaylists.first.name, 'Backup Verification');
      expect(restoredPlaylistTracks.map((t) => t.id).toList(), <String>['snap-t1']);
    });
  });
}
