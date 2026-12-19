import 'package:darkether/core/models/track.dart';

/// Repository contract used by the player engine to fetch local auto-play
/// recommendations and update track play statistics.
abstract interface class PlayerTrackRepository {
  /// Finds local tracks matching [seedTrack]'s genre and/or category while
  /// excluding tracks whose IDs appear in [excludedTrackIds].
  Future<List<Track>> findAutoPlayCandidates({
    required Track seedTrack,
    required Set<String> excludedTrackIds,
    int limit = 20,
  });

  /// Records that the track with [trackId] started playing.
  Future<void> recordTrackPlayed(String trackId);
}
