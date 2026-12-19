import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/features/library/data/sqlite_library_repository.dart';
import 'package:darkether/features/library/domain/library_filter.dart';

/// Manual Riverpod 3 provider for the SQLite-backed [LibraryRepository].
final libraryRepositoryProvider = Provider<LibraryRepository>((ref) {
  return SqliteLibraryRepository(ref.watch(darkEtherDatabaseProvider));
});

/// Manual Riverpod 3 provider exposing the application version / Shorebird label.
///
/// Overridable by `MERGE-GATE` in `di.dart` with runtime patch metadata if desired.
final appVersionLabelProvider = Provider<String>((ref) {
  return 'DarkEther v1.0.0+1 · Shorebird OTA Ready';
});

/// Manages all locally stored tracks in `darkether.db`.
final libraryTracksProvider =
    AsyncNotifierProvider<LibraryTracksNotifier, List<Track>>(
  LibraryTracksNotifier.new,
);

/// Manages active search query, quick access mode, category, and genre chips.
final libraryFilterProvider =
    NotifierProvider<LibraryFilterNotifier, LibraryFilterState>(
  LibraryFilterNotifier.new,
);

/// Distinct non-empty track categories sorted alphabetically.
final libraryCategoriesProvider = Provider<List<String>>((ref) {
  final tracks = ref.watch(libraryTracksProvider).asData?.value ?? const <Track>[];
  final categories = tracks
      .map((track) => track.category.trim())
      .where((value) => value.isNotEmpty)
      .toSet()
      .toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return categories;
});

/// Distinct non-empty track styles / genres sorted alphabetically.
final libraryGenresProvider = Provider<List<String>>((ref) {
  final tracks = ref.watch(libraryTracksProvider).asData?.value ?? const <Track>[];
  final genres = tracks
      .map((track) => track.genre.trim())
      .where((value) => value.isNotEmpty)
      .toSet()
      .toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return genres;
});

/// Instant locally filtered and sorted track list driven by [libraryFilterProvider].
final filteredLibraryTracksProvider = Provider<AsyncValue<List<Track>>>((ref) {
  final tracksAsync = ref.watch(libraryTracksProvider);
  final filter = ref.watch(libraryFilterProvider);

  return tracksAsync.whenData((tracks) {
    final query = filter.searchQuery.trim().toLowerCase();
    final selectedCategory = filter.selectedCategory?.trim().toLowerCase();
    final selectedGenre = filter.selectedGenre?.trim().toLowerCase();

    var results = tracks.where((track) {
      if (filter.quickFilter == LibraryQuickFilter.favorites &&
          !track.isFavorite) {
        return false;
      }

      if (selectedCategory != null &&
          selectedCategory.isNotEmpty &&
          track.category.trim().toLowerCase() != selectedCategory) {
        return false;
      }

      if (selectedGenre != null &&
          selectedGenre.isNotEmpty &&
          track.genre.trim().toLowerCase() != selectedGenre) {
        return false;
      }

      if (query.isNotEmpty) {
        final haystack = <String>[
          track.title,
          track.artist,
          track.album,
          track.genre,
          track.category,
        ].join(' ').toLowerCase();
        if (!haystack.contains(query)) {
          return false;
        }
      }

      return true;
    }).toList();

    switch (filter.quickFilter) {
      case LibraryQuickFilter.all:
      case LibraryQuickFilter.favorites:
      case LibraryQuickFilter.recent:
        results.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      case LibraryQuickFilter.mostPlayed:
        results.sort((a, b) {
          final byPlayCount = b.playCount.compareTo(a.playCount);
          if (byPlayCount != 0) return byPlayCount;
          return b.createdAt.compareTo(a.createdAt);
        });
    }

    return List<Track>.unmodifiable(results);
  });
});

class LibraryTracksNotifier extends AsyncNotifier<List<Track>> {
  @override
  FutureOr<List<Track>> build() {
    final repo = ref.watch(libraryRepositoryProvider);
    return repo.getAllTracks();
  }

  /// Reloads all tracks from SQLite.
  Future<void> refresh() async {
    final repo = ref.read(libraryRepositoryProvider);
    state = AsyncData<List<Track>>(await repo.getAllTracks());
  }

  /// Toggles favorite status for [track] with immediate optimistic feedback.
  Future<void> toggleFavorite(Track track) async {
    final nextFavorite = !track.isFavorite;
    final current = state.asData?.value;
    if (current != null) {
      state = AsyncData<List<Track>>(
        current
            .map(
              (item) => item.id == track.id
                  ? item.copyWith(isFavorite: nextFavorite)
                  : item,
            )
            .toList(growable: false),
      );
    }

    final repo = ref.read(libraryRepositoryProvider);
    await repo.setTrackFavorite(track.id, isFavorite: nextFavorite);
  }

  /// Updates track metadata (e.g. category, genre, title, artist).
  Future<void> updateTrack(Track updatedTrack) async {
    final repo = ref.read(libraryRepositoryProvider);
    await repo.updateTrack(updatedTrack);
    state = AsyncData<List<Track>>(await repo.getAllTracks());
  }

  /// Removes a track entry from SQLite.
  Future<void> deleteTrack(String trackId) async {
    final repo = ref.read(libraryRepositoryProvider);
    await repo.deleteTrack(trackId);
    state = AsyncData<List<Track>>(await repo.getAllTracks());
  }
}

class LibraryFilterNotifier extends Notifier<LibraryFilterState> {
  @override
  LibraryFilterState build() => const LibraryFilterState();

  void setSearchQuery(String query) {
    state = state.copyWith(searchQuery: query);
  }

  void setQuickFilter(LibraryQuickFilter quickFilter) {
    state = state.copyWith(quickFilter: quickFilter);
  }

  void toggleCategory(String category) {
    if (state.selectedCategory == category) {
      state = state.copyWith(clearCategory: true);
    } else {
      state = state.copyWith(selectedCategory: category);
    }
  }

  void toggleGenre(String genre) {
    if (state.selectedGenre == genre) {
      state = state.copyWith(clearGenre: true);
    } else {
      state = state.copyWith(selectedGenre: genre);
    }
  }

  void clearAll() {
    state = const LibraryFilterState();
  }
}
