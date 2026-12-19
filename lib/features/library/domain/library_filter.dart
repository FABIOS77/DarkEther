import 'package:flutter/foundation.dart';

/// Preset quick filters available at the top of the DarkEther Library screen.
enum LibraryQuickFilter {
  all('Todas'),
  favorites('Favoritos'),
  recent('Recientes'),
  mostPlayed('Más escuchadas');

  const LibraryQuickFilter(this.label);

  final String label;
}

/// Immutable filter state for instant local searching and chip filtering.
@immutable
class LibraryFilterState {
  const LibraryFilterState({
    this.searchQuery = '',
    this.selectedCategory,
    this.selectedGenre,
    this.quickFilter = LibraryQuickFilter.all,
  });

  final String searchQuery;
  final String? selectedCategory;
  final String? selectedGenre;
  final LibraryQuickFilter quickFilter;

  bool get hasActiveFilters =>
      searchQuery.trim().isNotEmpty ||
      selectedCategory != null ||
      selectedGenre != null ||
      quickFilter != LibraryQuickFilter.all;

  LibraryFilterState copyWith({
    String? searchQuery,
    String? selectedCategory,
    bool clearCategory = false,
    String? selectedGenre,
    bool clearGenre = false,
    LibraryQuickFilter? quickFilter,
  }) {
    return LibraryFilterState(
      searchQuery: searchQuery ?? this.searchQuery,
      selectedCategory:
          clearCategory ? null : (selectedCategory ?? this.selectedCategory),
      selectedGenre:
          clearGenre ? null : (selectedGenre ?? this.selectedGenre),
      quickFilter: quickFilter ?? this.quickFilter,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LibraryFilterState &&
        other.searchQuery == searchQuery &&
        other.selectedCategory == selectedCategory &&
        other.selectedGenre == selectedGenre &&
        other.quickFilter == quickFilter;
  }

  @override
  int get hashCode =>
      Object.hash(searchQuery, selectedCategory, selectedGenre, quickFilter);
}
