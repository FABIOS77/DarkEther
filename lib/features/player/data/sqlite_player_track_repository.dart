import 'package:flutter/foundation.dart';

import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/features/player/domain/player_track_repository.dart';

/// SQLite-backed [PlayerTrackRepository] that selects local auto-play
/// continuations matching genre and/or category and records play counts.
class SqlitePlayerTrackRepository implements PlayerTrackRepository {
  SqlitePlayerTrackRepository(this._database);

  final DarkEtherDatabase _database;

  @override
  Future<List<Track>> findAutoPlayCandidates({
    required Track seedTrack,
    required Set<String> excludedTrackIds,
    int limit = 20,
  }) async {
    if (limit <= 0) return const <Track>[];

    final seedGenre = _normalizeTag(seedTrack.genre);
    final seedCategory = _normalizeTag(seedTrack.category);
    if (seedGenre.isEmpty && seedCategory.isEmpty) {
      return const <Track>[];
    }

    final allTracks = await _database.getAllTracks();
    final scored = <({Track track, int score})>[];

    for (final candidate in allTracks) {
      if (candidate.id == seedTrack.id ||
          excludedTrackIds.contains(candidate.id)) {
        continue;
      }

      final candidateGenre = _normalizeTag(candidate.genre);
      final candidateCategory = _normalizeTag(candidate.category);

      final genreMatch = seedGenre.isNotEmpty && candidateGenre == seedGenre;
      final categoryMatch =
          seedCategory.isNotEmpty && candidateCategory == seedCategory;

      if (!genreMatch && !categoryMatch) continue;

      final score = (genreMatch ? 2 : 0) + (categoryMatch ? 1 : 0);
      scored.add((track: candidate, score: score));
    }

    scored.sort((a, b) {
      final scoreCmp = b.score.compareTo(a.score);
      if (scoreCmp != 0) return scoreCmp;

      final favCmp = (b.track.isFavorite ? 1 : 0)
          .compareTo(a.track.isFavorite ? 1 : 0);
      if (favCmp != 0) return favCmp;

      final playCmp = b.track.playCount.compareTo(a.track.playCount);
      if (playCmp != 0) return playCmp;

      return b.track.createdAt.compareTo(a.track.createdAt);
    });

    return scored
        .take(limit)
        .map((entry) => entry.track)
        .toList(growable: false);
  }

  @override
  Future<void> recordTrackPlayed(String trackId) async {
    try {
      await _database.incrementPlayCount(trackId);
    } catch (error, stackTrace) {
      debugPrint(
        'SqlitePlayerTrackRepository: failed to increment play count for "$trackId": $error\n$stackTrace',
      );
    }
  }

  static String _normalizeTag(String value) => value.trim().toLowerCase();
}
