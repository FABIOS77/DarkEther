import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';

/// Repository contract for local library track queries and metadata mutations.
abstract interface class LibraryRepository {
  Future<List<Track>> getAllTracks();

  Future<void> setTrackFavorite(String trackId, {required bool isFavorite});

  Future<void> updateTrack(Track track);

  Future<void> deleteTrack(String trackId);
}

/// SQLite implementation backed exclusively by [DarkEtherDatabase].
class SqliteLibraryRepository implements LibraryRepository {
  const SqliteLibraryRepository(this._database);

  final DarkEtherDatabase _database;

  @override
  Future<List<Track>> getAllTracks() => _database.getAllTracks();

  @override
  Future<void> setTrackFavorite(
    String trackId, {
    required bool isFavorite,
  }) {
    return _database.setTrackFavorite(trackId, isFavorite: isFavorite);
  }

  @override
  Future<void> updateTrack(Track track) async {
    final existing = await _database.getTrackById(track.id);
    if (existing == null) {
      await _database.upsertTrack(track);
      return;
    }

    // Use SQL UPDATE instead of INSERT OR REPLACE so foreign key
    // `ON DELETE CASCADE` on `playlist_tracks` preserves playlist memberships.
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

    final db = await _database.open();
    await db.update(
      DarkEtherDatabase.tracksTable,
      sanitized.toMap(),
      where: 'id = ?',
      whereArgs: <Object?>[track.id],
    );
  }

  @override
  Future<void> deleteTrack(String trackId) async {
    await _database.deleteTrack(trackId);
  }
}
