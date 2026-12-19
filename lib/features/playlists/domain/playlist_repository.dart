import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';

/// Abstraction over platform image picking so playlist cover selection can be
/// tested deterministically without invoking native picker dialogs.
abstract interface class PlaylistCoverPicker {
  /// Opens the gallery/file picker for a single image and returns its local
  /// filesystem path, or `null` if cancelled.
  Future<String?> pickCoverImagePath();
}

/// Repository contract for playlist CRUD, track association, reordering,
/// and portable relative cover storage.
abstract interface class PlaylistRepository {
  Future<List<Playlist>> getAllPlaylists();

  Future<Playlist?> getPlaylistById(String id);

  Future<void> upsertPlaylist(Playlist playlist);

  Future<void> deletePlaylist(String id);

  Future<List<Track>> getTracksForPlaylist(String playlistId);

  Future<List<Track>> getAllLibraryTracks();

  Future<void> addTrackToPlaylist({
    required String playlistId,
    required String trackId,
  });

  Future<void> removeTrackFromPlaylist({
    required String playlistId,
    required String trackId,
  });

  /// Persists the exact track order (`0..n-1`) for [playlistId].
  Future<void> reorderPlaylistTracks({
    required String playlistId,
    required List<String> orderedTrackIds,
  });

  /// Returns a map of `playlistId -> trackCount`.
  Future<Map<String, int>> getTrackCountsByPlaylist();

  /// Copies a user-selected cover image into `MediaPathResolver.artworkDir`
  /// and returns ONLY the normalized POSIX relative path (`artwork/...`).
  Future<String> importPlaylistCover({
    required String playlistId,
    required String sourceFilePath,
  });
}
