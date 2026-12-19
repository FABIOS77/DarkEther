import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' as sqflite;

import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';

/// Explicit-SQL local SQLite database for DarkEther (`darkether.db`).
///
/// Enforces relative-only media paths at both Dart and SQLite constraint levels
/// and supports atomic backup snapshots via `VACUUM INTO`.
class DarkEtherDatabase {
  DarkEtherDatabase({
    sqflite.DatabaseFactory? databaseFactory,
    String? overridePath,
  })  : _databaseFactory = databaseFactory ?? sqflite.databaseFactory,
        _overridePath = overridePath;

  static const String databaseFileName = 'darkether.db';
  static const int schemaVersion = 1;

  static const String tracksTable = 'tracks';
  static const String playlistsTable = 'playlists';
  static const String playlistTracksTable = 'playlist_tracks';

  final sqflite.DatabaseFactory _databaseFactory;
  final String? _overridePath;

  sqflite.Database? _db;
  String? _resolvedPath;

  /// Returns `true` when the underlying SQLite connection is currently open.
  bool get isOpen => _db != null && _db!.isOpen;

  /// Absolute path to the active SQLite file once [open] has completed.
  String? get databasePath => _resolvedPath;

  /// Opens (or returns the already-open) SQLite database and initializes tables/indexes.
  Future<sqflite.Database> open() async {
    final existing = _db;
    if (existing != null && existing.isOpen) {
      return existing;
    }

    final dbPath = await _resolveDatabasePath();
    _resolvedPath = dbPath;

    final parentDir = Directory(p.dirname(dbPath));
    if (!parentDir.existsSync()) {
      await parentDir.create(recursive: true);
    }

    final database = await _databaseFactory.openDatabase(
      dbPath,
      options: sqflite.OpenDatabaseOptions(
        version: schemaVersion,
        onConfigure: _onConfigure,
        onCreate: _onCreate,
      ),
    );

    _db = database;
    return database;
  }

  /// Closes the database connection cleanly.
  Future<void> close() async {
    final existing = _db;
    _db = null;
    if (existing != null && existing.isOpen) {
      await existing.close();
    }
  }

  Future<String> _resolveDatabasePath() async {
    if (_overridePath != null && _overridePath.isNotEmpty) {
      return _overridePath;
    }
    final dbRoot = await _databaseFactory.getDatabasesPath();
    return p.join(dbRoot, databaseFileName);
  }

  Future<void> _onConfigure(sqflite.Database db) async {
    await db.execute('PRAGMA foreign_keys = ON');
  }

  Future<void> _onCreate(sqflite.Database db, int version) async {
    await db.execute('''
      CREATE TABLE $tracksTable (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        artist TEXT NOT NULL DEFAULT '',
        album TEXT NOT NULL DEFAULT '',
        genre TEXT NOT NULL DEFAULT '',
        category TEXT NOT NULL DEFAULT '',
        duration_ms INTEGER NOT NULL DEFAULT 0,
        relative_audio_path TEXT NOT NULL
          CHECK (
            length(trim(relative_audio_path)) > 0
            AND relative_audio_path NOT LIKE '/%'
            AND relative_audio_path NOT LIKE '\\%'
            AND relative_audio_path NOT LIKE '_:%'
            AND relative_audio_path NOT LIKE '%..%'
          ),
        relative_artwork_path TEXT
          CHECK (
            relative_artwork_path IS NULL OR (
              length(trim(relative_artwork_path)) > 0
              AND relative_artwork_path NOT LIKE '/%'
              AND relative_artwork_path NOT LIKE '\\%'
              AND relative_artwork_path NOT LIKE '_:%'
              AND relative_artwork_path NOT LIKE '%..%'
            )
          ),
        source_type TEXT NOT NULL,
        is_favorite INTEGER NOT NULL DEFAULT 0,
        play_count INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE $playlistsTable (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        category TEXT NOT NULL DEFAULT '',
        style_tag TEXT NOT NULL DEFAULT '',
        relative_cover_path TEXT
          CHECK (
            relative_cover_path IS NULL OR (
              length(trim(relative_cover_path)) > 0
              AND relative_cover_path NOT LIKE '/%'
              AND relative_cover_path NOT LIKE '\\%'
              AND relative_cover_path NOT LIKE '_:%'
              AND relative_cover_path NOT LIKE '%..%'
            )
          ),
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE $playlistTracksTable (
        playlist_id TEXT NOT NULL,
        track_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        added_at INTEGER NOT NULL,
        PRIMARY KEY (playlist_id, track_id),
        FOREIGN KEY (playlist_id) REFERENCES $playlistsTable(id) ON DELETE CASCADE,
        FOREIGN KEY (track_id) REFERENCES $tracksTable(id) ON DELETE CASCADE
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_tracks_category ON $tracksTable (category)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_genre ON $tracksTable (genre)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_is_favorite ON $tracksTable (is_favorite)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_created_at ON $tracksTable (created_at DESC)',
    );
    await db.execute(
      'CREATE INDEX idx_playlists_sort_order ON $playlistsTable (sort_order ASC)',
    );
    await db.execute(
      'CREATE INDEX idx_playlist_tracks_playlist_position '
      'ON $playlistTracksTable (playlist_id, position ASC)',
    );
  }

  /// Inserts or replaces a [Track], validating that all media paths are relative.
  Future<void> upsertTrack(Track track) async {
    final normalizedAudioPath = MediaPathResolver.assertValidRelativePath(
      track.relativeAudioPath,
      fieldName: 'relativeAudioPath',
    );
    final normalizedArtworkPath = track.relativeArtworkPath == null
        ? null
        : MediaPathResolver.assertValidRelativePath(
            track.relativeArtworkPath!,
            fieldName: 'relativeArtworkPath',
          );

    final sanitized = track.copyWith(
      relativeAudioPath: normalizedAudioPath,
      relativeArtworkPath: normalizedArtworkPath,
      clearArtworkPath: normalizedArtworkPath == null,
    );

    final db = await open();
    await db.insert(
      tracksTable,
      sanitized.toMap(),
      conflictAlgorithm: sqflite.ConflictAlgorithm.replace,
    );
  }

  /// Fetches a single [Track] by [id], or `null` if absent.
  Future<Track?> getTrackById(String id) async {
    final db = await open();
    final rows = await db.query(
      tracksTable,
      where: 'id = ?',
      whereArgs: <Object?>[id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Track.fromMap(rows.first);
  }

  /// Lists all tracks ordered by most recently created first.
  Future<List<Track>> getAllTracks() async {
    final db = await open();
    final rows = await db.query(
      tracksTable,
      orderBy: 'created_at DESC',
    );
    return rows.map(Track.fromMap).toList(growable: false);
  }

  /// Deletes a track by [id] (cascades `playlist_tracks` links).
  Future<int> deleteTrack(String id) async {
    final db = await open();
    return db.delete(
      tracksTable,
      where: 'id = ?',
      whereArgs: <Object?>[id],
    );
  }

  /// Updates the favorite flag for a track.
  Future<void> setTrackFavorite(String id, {required bool isFavorite}) async {
    final db = await open();
    await db.update(
      tracksTable,
      <String, Object?>{'is_favorite': isFavorite ? 1 : 0},
      where: 'id = ?',
      whereArgs: <Object?>[id],
    );
  }

  /// Increments the play count of a track atomically.
  Future<void> incrementPlayCount(String id) async {
    final db = await open();
    await db.rawUpdate(
      'UPDATE $tracksTable SET play_count = play_count + 1 WHERE id = ?',
      <Object?>[id],
    );
  }

  /// Inserts or replaces a [Playlist], validating that any cover path is relative.
  Future<void> upsertPlaylist(Playlist playlist) async {
    final normalizedCoverPath = playlist.relativeCoverPath == null
        ? null
        : MediaPathResolver.assertValidRelativePath(
            playlist.relativeCoverPath!,
            fieldName: 'relativeCoverPath',
          );

    final sanitized = playlist.copyWith(
      relativeCoverPath: normalizedCoverPath,
      clearCoverPath: normalizedCoverPath == null,
    );

    final db = await open();
    await db.insert(
      playlistsTable,
      sanitized.toMap(),
      conflictAlgorithm: sqflite.ConflictAlgorithm.replace,
    );
  }

  /// Fetches a single [Playlist] by [id], or `null` if absent.
  Future<Playlist?> getPlaylistById(String id) async {
    final db = await open();
    final rows = await db.query(
      playlistsTable,
      where: 'id = ?',
      whereArgs: <Object?>[id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Playlist.fromMap(rows.first);
  }

  /// Lists all playlists ordered by `sort_order ASC, created_at DESC`.
  Future<List<Playlist>> getAllPlaylists() async {
    final db = await open();
    final rows = await db.query(
      playlistsTable,
      orderBy: 'sort_order ASC, created_at DESC',
    );
    return rows.map(Playlist.fromMap).toList(growable: false);
  }

  /// Deletes a playlist by [id] (cascades `playlist_tracks` links).
  Future<int> deletePlaylist(String id) async {
    final db = await open();
    return db.delete(
      playlistsTable,
      where: 'id = ?',
      whereArgs: <Object?>[id],
    );
  }

  /// Associates [trackId] with [playlistId] at [position].
  Future<void> addTrackToPlaylist({
    required String playlistId,
    required String trackId,
    required int position,
    DateTime? addedAt,
  }) async {
    final db = await open();
    final entry = PlaylistTrackEntry(
      playlistId: playlistId,
      trackId: trackId,
      position: position,
      addedAt: (addedAt ?? DateTime.now()).toUtc(),
    );
    await db.insert(
      playlistTracksTable,
      entry.toMap(),
      conflictAlgorithm: sqflite.ConflictAlgorithm.replace,
    );
  }

  /// Fetches all tracks belonging to [playlistId] ordered by `position ASC`.
  Future<List<Track>> getTracksForPlaylist(String playlistId) async {
    final db = await open();
    final rows = await db.rawQuery(
      '''
      SELECT t.*
      FROM $tracksTable t
      INNER JOIN $playlistTracksTable pt ON pt.track_id = t.id
      WHERE pt.playlist_id = ?
      ORDER BY pt.position ASC
      ''',
      <Object?>[playlistId],
    );
    return rows.map(Track.fromMap).toList(growable: false);
  }

  /// Removes a single track from a playlist.
  Future<int> removeTrackFromPlaylist({
    required String playlistId,
    required String trackId,
  }) async {
    final db = await open();
    return db.delete(
      playlistTracksTable,
      where: 'playlist_id = ? AND track_id = ?',
      whereArgs: <Object?>[playlistId, trackId],
    );
  }

  /// Returns total row count in `tracks`.
  Future<int> countTracks() async {
    final db = await open();
    final result = await db.rawQuery('SELECT COUNT(*) FROM $tracksTable');
    return sqflite.Sqflite.firstIntValue(result) ?? 0;
  }

  /// Returns total row count in `playlists`.
  Future<int> countPlaylists() async {
    final db = await open();
    final result = await db.rawQuery('SELECT COUNT(*) FROM $playlistsTable');
    return sqflite.Sqflite.firstIntValue(result) ?? 0;
  }

  /// Collects every active POSIX relative media path referenced by `tracks`
  /// (`relative_audio_path`, `relative_artwork_path`) and `playlists`
  /// (`relative_cover_path`).
  Future<Set<String>> getAllReferencedRelativeMediaPaths() async {
    final db = await open();
    final referenced = <String>{};

    final trackRows = await db.rawQuery(
      'SELECT relative_audio_path, relative_artwork_path FROM $tracksTable',
    );
    for (final row in trackRows) {
      final audioPath = (row['relative_audio_path'] as String?)?.trim();
      if (audioPath != null && audioPath.isNotEmpty) {
        referenced.add(audioPath);
      }
      final artPath = (row['relative_artwork_path'] as String?)?.trim();
      if (artPath != null && artPath.isNotEmpty) {
        referenced.add(artPath);
      }
    }

    final playlistRows = await db.rawQuery(
      'SELECT relative_cover_path FROM $playlistsTable '
      'WHERE relative_cover_path IS NOT NULL',
    );
    for (final row in playlistRows) {
      final coverPath = (row['relative_cover_path'] as String?)?.trim();
      if (coverPath != null && coverPath.isNotEmpty) {
        referenced.add(coverPath);
      }
    }

    return referenced;
  }

  /// Returns `true` if any row in `tracks` or `playlists` still references
  /// [relativePath] (audio, artwork, or playlist cover).
  Future<bool> isRelativeMediaPathReferenced(String relativePath) async {
    final normalized = relativePath.trim();
    if (normalized.isEmpty) return false;

    final db = await open();
    final trackHit = await db.rawQuery(
      'SELECT 1 FROM $tracksTable '
      'WHERE relative_audio_path = ? OR relative_artwork_path = ? LIMIT 1',
      <Object?>[normalized, normalized],
    );
    if (trackHit.isNotEmpty) return true;

    final playlistHit = await db.rawQuery(
      'SELECT 1 FROM $playlistsTable '
      'WHERE relative_cover_path = ? LIMIT 1',
      <Object?>[normalized],
    );
    return playlistHit.isNotEmpty;
  }

  /// Exports a consistent, standalone SQLite snapshot to [destinationPath]
  /// using SQLite's atomic `VACUUM INTO` statement.
  Future<File> exportSnapshotTo(String destinationPath) async {
    if (destinationPath.trim().isEmpty) {
      throw ArgumentError.value(
        destinationPath,
        'destinationPath',
        'Destination path cannot be empty.',
      );
    }

    final db = await open();
    final targetFile = File(destinationPath);
    final parent = targetFile.parent;
    if (!parent.existsSync()) {
      await parent.create(recursive: true);
    }
    if (targetFile.existsSync()) {
      await targetFile.delete();
    }

    final escapedPath = targetFile.path.replaceAll("'", "''");
    await db.execute("VACUUM INTO '$escapedPath'");
    return targetFile;
  }
}
