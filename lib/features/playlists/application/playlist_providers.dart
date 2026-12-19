import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/features/playlists/data/sqlite_playlist_repository.dart';
import 'package:darkether/features/playlists/domain/playlist_repository.dart';

/// Manual Riverpod 3 provider for gallery cover picking.
final playlistCoverPickerProvider = Provider<PlaylistCoverPicker>((ref) {
  return const FilePickerCoverAdapter();
});

/// Manual Riverpod 3 provider for the SQLite-backed [PlaylistRepository].
final playlistRepositoryProvider = Provider<PlaylistRepository>((ref) {
  return SqlitePlaylistRepository(
    database: ref.watch(darkEtherDatabaseProvider),
    pathResolver: ref.watch(mediaPathResolverProvider),
  );
});

/// Manages all user playlists with full CRUD and portable cover persistence.
final playlistsProvider =
    AsyncNotifierProvider<PlaylistsNotifier, List<Playlist>>(
  PlaylistsNotifier.new,
);

/// Reactive map of `playlistId -> trackCount` updated whenever playlists change.
final playlistTrackCountsProvider =
    FutureProvider<Map<String, int>>((ref) async {
  ref.watch(playlistsProvider);
  final repo = ref.watch(playlistRepositoryProvider);
  return repo.getTrackCountsByPlaylist();
});

/// Reactive list of tracks inside a specific playlist with add/remove/reorder.
final playlistTracksProvider =
    AsyncNotifierProvider.family<PlaylistTracksNotifier, List<Track>, String>(
  PlaylistTracksNotifier.new,
);

/// Provides all library tracks for adding into playlists from [PlaylistDetailScreen].
final playlistAvailableTracksProvider = FutureProvider<List<Track>>((ref) {
  final repo = ref.watch(playlistRepositoryProvider);
  return repo.getAllLibraryTracks();
});

class PlaylistsNotifier extends AsyncNotifier<List<Playlist>> {
  static const Uuid _uuid = Uuid();

  @override
  FutureOr<List<Playlist>> build() {
    final repo = ref.watch(playlistRepositoryProvider);
    return repo.getAllPlaylists();
  }

  /// Reloads playlists from SQLite.
  Future<void> refresh() async {
    final repo = ref.read(playlistRepositoryProvider);
    state = AsyncData<List<Playlist>>(await repo.getAllPlaylists());
  }

  /// Creates a new playlist, optionally importing a gallery cover into a
  /// portable relative path via [MediaPathResolver].
  Future<Playlist> createPlaylist({
    required String name,
    String description = '',
    String category = '',
    String styleTag = '',
    String? sourceCoverFilePath,
  }) async {
    final repo = ref.read(playlistRepositoryProvider);
    final existing = state.asData?.value ?? await repo.getAllPlaylists();
    final id = _uuid.v4();
    final now = DateTime.now().toUtc();

    String? relativeCoverPath;
    if (sourceCoverFilePath != null && sourceCoverFilePath.trim().isNotEmpty) {
      relativeCoverPath = await repo.importPlaylistCover(
        playlistId: id,
        sourceFilePath: sourceCoverFilePath,
      );
    }

    final playlist = Playlist(
      id: id,
      name: name.trim(),
      description: description.trim(),
      category: category.trim(),
      styleTag: styleTag.trim(),
      relativeCoverPath: relativeCoverPath,
      sortOrder: existing.length,
      createdAt: now,
      updatedAt: now,
    );

    await repo.upsertPlaylist(playlist);
    state = AsyncData<List<Playlist>>(await repo.getAllPlaylists());
    ref.invalidate(playlistTrackCountsProvider);
    return playlist;
  }

  /// Updates an existing playlist's metadata and/or relative cover path.
  Future<Playlist> updatePlaylist(
    Playlist playlist, {
    String? sourceCoverFilePath,
    bool clearCover = false,
  }) async {
    final repo = ref.read(playlistRepositoryProvider);
    String? relativeCoverPath = playlist.relativeCoverPath;

    if (clearCover) {
      relativeCoverPath = null;
    } else if (sourceCoverFilePath != null &&
        sourceCoverFilePath.trim().isNotEmpty) {
      relativeCoverPath = await repo.importPlaylistCover(
        playlistId: playlist.id,
        sourceFilePath: sourceCoverFilePath,
      );
    }

    final updated = playlist.copyWith(
      name: playlist.name.trim(),
      description: playlist.description.trim(),
      category: playlist.category.trim(),
      styleTag: playlist.styleTag.trim(),
      relativeCoverPath: relativeCoverPath,
      clearCoverPath: relativeCoverPath == null,
      updatedAt: DateTime.now().toUtc(),
    );

    await repo.upsertPlaylist(updated);
    state = AsyncData<List<Playlist>>(await repo.getAllPlaylists());
    return updated;
  }

  /// Deletes a playlist and its track join entries.
  Future<void> deletePlaylist(String playlistId) async {
    final repo = ref.read(playlistRepositoryProvider);
    await repo.deletePlaylist(playlistId);
    state = AsyncData<List<Playlist>>(await repo.getAllPlaylists());
    ref.invalidate(playlistTrackCountsProvider);
  }
}

class PlaylistTracksNotifier extends AsyncNotifier<List<Track>> {
  PlaylistTracksNotifier(this.playlistId);

  final String playlistId;

  @override
  FutureOr<List<Track>> build() {
    final repo = ref.watch(playlistRepositoryProvider);
    return repo.getTracksForPlaylist(playlistId);
  }

  /// Reloads ordered tracks for this playlist.
  Future<void> refresh() async {
    final repo = ref.read(playlistRepositoryProvider);
    state = AsyncData<List<Track>>(await repo.getTracksForPlaylist(playlistId));
  }

  /// Adds a track to the end of this playlist.
  Future<void> addTrack(String trackId) async {
    final repo = ref.read(playlistRepositoryProvider);
    await repo.addTrackToPlaylist(playlistId: playlistId, trackId: trackId);
    state = AsyncData<List<Track>>(await repo.getTracksForPlaylist(playlistId));
    ref.invalidate(playlistTrackCountsProvider);
  }

  /// Removes a track from this playlist and re-indexes remaining positions.
  Future<void> removeTrack(String trackId) async {
    final repo = ref.read(playlistRepositoryProvider);
    await repo.removeTrackFromPlaylist(
      playlistId: playlistId,
      trackId: trackId,
    );
    state = AsyncData<List<Track>>(await repo.getTracksForPlaylist(playlistId));
    ref.invalidate(playlistTrackCountsProvider);
  }

  /// Reorders tracks using [ReorderableListView] indices (`oldIndex`, `newIndex`).
  Future<void> reorderTracks(int oldIndex, int newIndex) async {
    final current = state.asData?.value;
    if (current == null || current.isEmpty) return;
    if (oldIndex < 0 || oldIndex >= current.length) return;

    var targetIndex = newIndex;
    if (targetIndex > oldIndex) {
      targetIndex -= 1;
    }
    targetIndex = targetIndex.clamp(0, current.length - 1);
    if (oldIndex == targetIndex) return;

    final reordered = <Track>[...current];
    final moved = reordered.removeAt(oldIndex);
    reordered.insert(targetIndex, moved);

    // Optimistic update for 60/120fps drag smoothness.
    state = AsyncData<List<Track>>(List<Track>.unmodifiable(reordered));

    final repo = ref.read(playlistRepositoryProvider);
    await repo.reorderPlaylistTracks(
      playlistId: playlistId,
      orderedTrackIds: reordered.map((track) => track.id).toList(growable: false),
    );
  }
}
