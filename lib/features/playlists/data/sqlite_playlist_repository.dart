import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;

import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_file_garbage_collector.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/features/playlists/domain/playlist_repository.dart';

/// Default `file_picker` adapter for picking a local gallery image for playlist covers.
class FilePickerCoverAdapter implements PlaylistCoverPicker {
  const FilePickerCoverAdapter();

  @override
  Future<String?> pickCoverImagePath() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) {
      return null;
    }
    final path = result.files.first.path?.trim();
    if (path == null || path.isEmpty) {
      return null;
    }
    return path;
  }
}

/// SQLite-backed [PlaylistRepository] enforcing relative-only cover paths via
/// [MediaPathResolver] and delegating all persistence to [DarkEtherDatabase].
class SqlitePlaylistRepository implements PlaylistRepository {
  SqlitePlaylistRepository({
    required DarkEtherDatabase database,
    required MediaPathResolver pathResolver,
  })  : _database = database,
        _pathResolver = pathResolver;

  final DarkEtherDatabase _database;
  final MediaPathResolver _pathResolver;

  @override
  Future<List<Playlist>> getAllPlaylists() {
    return _database.getAllPlaylists();
  }

  @override
  Future<Playlist?> getPlaylistById(String id) {
    return _database.getPlaylistById(id);
  }

  @override
  Future<void> upsertPlaylist(Playlist playlist) async {
    final existing = await _database.getPlaylistById(playlist.id);
    if (existing == null) {
      await _database.upsertPlaylist(playlist);
      return;
    }

    // Use SQL UPDATE instead of INSERT OR REPLACE so SQLite foreign key
    // `ON DELETE CASCADE` on `playlist_tracks` never wipes existing tracks.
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

    final db = await _database.open();
    await db.update(
      DarkEtherDatabase.playlistsTable,
      sanitized.toMap(),
      where: 'id = ?',
      whereArgs: <Object?>[playlist.id],
    );

    final previousCover = existing.relativeCoverPath?.trim();
    if (previousCover != null &&
        previousCover.isNotEmpty &&
        previousCover != normalizedCoverPath) {
      final gc = MediaFileGarbageCollector(
        database: _database,
        pathResolver: _pathResolver,
      );
      await gc.deleteIfUnreferenced(previousCover);
    }
  }

  @override
  Future<void> deletePlaylist(String id) async {
    final existing = await _database.getPlaylistById(id);
    await _database.deletePlaylist(id);

    if (existing != null) {
      final gc = MediaFileGarbageCollector(
        database: _database,
        pathResolver: _pathResolver,
      );
      await gc.deleteIfUnreferenced(existing.relativeCoverPath);
    }
  }

  @override
  Future<List<Track>> getTracksForPlaylist(String playlistId) {
    return _database.getTracksForPlaylist(playlistId);
  }

  @override
  Future<List<Track>> getAllLibraryTracks() {
    return _database.getAllTracks();
  }

  @override
  Future<void> addTrackToPlaylist({
    required String playlistId,
    required String trackId,
  }) async {
    final existing = await _database.getTracksForPlaylist(playlistId);
    final alreadyPresent = existing.any((track) => track.id == trackId);
    if (alreadyPresent) return;

    await _database.addTrackToPlaylist(
      playlistId: playlistId,
      trackId: trackId,
      position: existing.length,
    );
    await _touchPlaylistUpdatedAt(playlistId);
  }

  @override
  Future<void> removeTrackFromPlaylist({
    required String playlistId,
    required String trackId,
  }) async {
    await _database.removeTrackFromPlaylist(
      playlistId: playlistId,
      trackId: trackId,
    );
    final remaining = await _database.getTracksForPlaylist(playlistId);
    for (var i = 0; i < remaining.length; i++) {
      await _database.addTrackToPlaylist(
        playlistId: playlistId,
        trackId: remaining[i].id,
        position: i,
      );
    }
    await _touchPlaylistUpdatedAt(playlistId);
  }

  @override
  Future<void> reorderPlaylistTracks({
    required String playlistId,
    required List<String> orderedTrackIds,
  }) async {
    final now = DateTime.now().toUtc();
    for (var i = 0; i < orderedTrackIds.length; i++) {
      await _database.addTrackToPlaylist(
        playlistId: playlistId,
        trackId: orderedTrackIds[i],
        position: i,
        addedAt: now,
      );
    }
    await _touchPlaylistUpdatedAt(playlistId);
  }

  @override
  Future<Map<String, int>> getTrackCountsByPlaylist() async {
    final playlists = await _database.getAllPlaylists();
    final counts = <String, int>{};
    for (final playlist in playlists) {
      final tracks = await _database.getTracksForPlaylist(playlist.id);
      counts[playlist.id] = tracks.length;
    }
    return counts;
  }

  @override
  Future<String> importPlaylistCover({
    required String playlistId,
    required String sourceFilePath,
  }) async {
    final trimmedSource = sourceFilePath.trim();
    if (trimmedSource.isEmpty || !File(trimmedSource).existsSync()) {
      throw ArgumentError.value(
        sourceFilePath,
        'sourceFilePath',
        'Cover image file does not exist.',
      );
    }

    await _pathResolver.ensureDirectories();

    final ext = p.extension(trimmedSource).replaceFirst(RegExp(r'^\.+'), '');
    final safeId = playlistId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
    final relativePath = _pathResolver.relativeArtworkPath(
      'playlist_${safeId}_$stamp',
      extension: ext.isEmpty ? 'jpg' : ext,
    );
    final destinationPath = _pathResolver.resolve(relativePath);

    await Isolate.run(() {
      final destination = File(destinationPath);
      destination.parent.createSync(recursive: true);
      File(trimmedSource).copySync(destinationPath);
    });

    return MediaPathResolver.assertValidRelativePath(
      relativePath,
      fieldName: 'relativeCoverPath',
    );
  }

  Future<void> _touchPlaylistUpdatedAt(String playlistId) async {
    final db = await _database.open();
    await db.update(
      DarkEtherDatabase.playlistsTable,
      <String, Object?>{
        'updated_at': DateTime.now().toUtc().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: <Object?>[playlistId],
    );
  }
}
