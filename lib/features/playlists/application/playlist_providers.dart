import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/features/backup/application/backup_providers.dart';
import 'package:darkether/features/playlists/data/sqlite_playlist_repository.dart';
import 'package:darkether/features/playlists/domain/playlist_repository.dart';

/// Persisted draft state for the "Crear playlist" modal bottom sheet.
@immutable
class PlaylistDraft {
  const PlaylistDraft({
    this.name = '',
    this.description = '',
    this.category = '',
    this.styleTag = '',
    this.localCoverPath,
  });

  final String name;
  final String description;
  final String category;
  final String styleTag;
  final String? localCoverPath;

  bool get isEmpty =>
      name.trim().isEmpty &&
      description.trim().isEmpty &&
      category.trim().isEmpty &&
      styleTag.trim().isEmpty &&
      (localCoverPath == null || localCoverPath!.trim().isEmpty);

  bool get hasContent => !isEmpty;

  PlaylistDraft copyWith({
    String? name,
    String? description,
    String? category,
    String? styleTag,
    String? localCoverPath,
    bool clearLocalCoverPath = false,
  }) {
    return PlaylistDraft(
      name: name ?? this.name,
      description: description ?? this.description,
      category: category ?? this.category,
      styleTag: styleTag ?? this.styleTag,
      localCoverPath: clearLocalCoverPath
          ? null
          : (localCoverPath ?? this.localCoverPath),
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'name': name,
      'description': description,
      'category': category,
      'styleTag': styleTag,
      'localCoverPath': localCoverPath,
    };
  }

  factory PlaylistDraft.fromJson(Map<String, Object?> json) {
    final rawCover = json['localCoverPath'] as String?;
    return PlaylistDraft(
      name: (json['name'] as String?) ?? '',
      description: (json['description'] as String?) ?? '',
      category: (json['category'] as String?) ?? '',
      styleTag: (json['styleTag'] as String?) ?? '',
      localCoverPath:
          rawCover != null && rawCover.trim().isNotEmpty ? rawCover : null,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlaylistDraft &&
        other.name == name &&
        other.description == description &&
        other.category == category &&
        other.styleTag == styleTag &&
        other.localCoverPath == localCoverPath;
  }

  @override
  int get hashCode =>
      Object.hash(name, description, category, styleTag, localCoverPath);
}

/// Loader for [SharedPreferences] used by [PlaylistDraftNotifier], overridable in tests.
final playlistDraftPrefsLoaderProvider =
    Provider<Future<SharedPreferences> Function()>(
  (ref) => SharedPreferences.getInstance,
);

/// Manual Riverpod 3 provider persisting the in-progress Create Playlist draft
/// across modal dismissals and app restarts via [SharedPreferences].
final playlistDraftProvider =
    NotifierProvider<PlaylistDraftNotifier, PlaylistDraft>(
  PlaylistDraftNotifier.new,
);

class PlaylistDraftNotifier extends Notifier<PlaylistDraft> {
  static const String storageKey = 'darkether_create_playlist_draft_v1';

  int _revision = 0;
  bool _disposed = false;
  Future<PlaylistDraft>? _initialLoadFuture;

  @override
  PlaylistDraft build() {
    _revision = 0;
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
    });

    _initialLoadFuture = _loadFromPreferences();
    return const PlaylistDraft();
  }

  /// Ensures any persisted draft from [SharedPreferences] has finished loading
  /// and returns the current [PlaylistDraft].
  Future<PlaylistDraft> ensureLoaded() async {
    final pending = _initialLoadFuture;
    if (pending != null) {
      await pending;
    }
    return state;
  }

  Future<PlaylistDraft> _loadFromPreferences() async {
    final startRevision = _revision;
    try {
      final prefs = await ref.read(playlistDraftPrefsLoaderProvider)();
      final rawJson = prefs.getString(storageKey);
      if (_disposed || _revision != startRevision) {
        return state;
      }
      if (rawJson == null || rawJson.trim().isEmpty) {
        return state;
      }
      final decoded = jsonDecode(rawJson);
      if (decoded is Map<Object?, Object?>) {
        final typed = decoded.map<String, Object?>(
          (key, value) => MapEntry(key.toString(), value),
        );
        final restored = PlaylistDraft.fromJson(typed);
        if (!_disposed && _revision == startRevision) {
          state = restored;
        }
        return restored;
      }
    } catch (_) {
      // Corrupt draft payloads fall back cleanly to an empty draft.
    }
    return state;
  }

  /// Updates the create-playlist draft synchronously and persists it to [SharedPreferences].
  Future<void> update({
    String? name,
    String? description,
    String? category,
    String? styleTag,
    String? localCoverPath,
    bool clearLocalCoverPath = false,
  }) async {
    _revision += 1;
    final next = state.copyWith(
      name: name,
      description: description,
      category: category,
      styleTag: styleTag,
      localCoverPath: localCoverPath,
      clearLocalCoverPath: clearLocalCoverPath,
    );
    state = next;
    await _persist(next);
  }

  /// Clears the draft both in memory and in [SharedPreferences].
  Future<void> clear() async {
    _revision += 1;
    state = const PlaylistDraft();
    try {
      final prefs = await ref.read(playlistDraftPrefsLoaderProvider)();
      await prefs.remove(storageKey);
    } catch (_) {
      // Best-effort persistence cleanup.
    }
  }

  Future<void> _persist(PlaylistDraft draft) async {
    try {
      final prefs = await ref.read(playlistDraftPrefsLoaderProvider)();
      if (draft.isEmpty) {
        await prefs.remove(storageKey);
      } else {
        await prefs.setString(storageKey, jsonEncode(draft.toJson()));
      }
    } catch (_) {
      // Best-effort draft save.
    }
  }
}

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
    ref.invalidate(backupStorageMetricsProvider);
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
    ref.invalidate(backupStorageMetricsProvider);
    return updated;
  }

  /// Deletes a playlist, its track join entries, and its cover if unreferenced.
  Future<void> deletePlaylist(String playlistId) async {
    final repo = ref.read(playlistRepositoryProvider);
    await repo.deletePlaylist(playlistId);
    state = AsyncData<List<Playlist>>(await repo.getAllPlaylists());
    ref.invalidate(playlistTrackCountsProvider);
    ref.invalidate(backupStorageMetricsProvider);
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
