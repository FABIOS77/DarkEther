import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import 'package:darkether/core/models/track.dart';

/// Repeat mode supported by the DarkEther audio engine.
enum DarkEtherRepeatMode {
  /// Stop after the end of the queue (unless auto-play is enabled).
  off,

  /// Loop the current track indefinitely.
  one,

  /// Loop the entire queue indefinitely.
  all,
}

/// Processing lifecycle of the active audio item.
enum DarkEtherProcessingState {
  idle,
  loading,
  buffering,
  ready,
  completed,
}

/// Snapshot of playback state exposed by [DarkEtherAudioController].
@immutable
class DarkEtherPlaybackState {
  const DarkEtherPlaybackState({
    required this.isPlaying,
    required this.processingState,
    required this.position,
    required this.bufferedPosition,
    this.duration,
    this.queueIndex,
    this.errorMessage,
  });

  static const DarkEtherPlaybackState initial = DarkEtherPlaybackState(
    isPlaying: false,
    processingState: DarkEtherProcessingState.idle,
    position: Duration.zero,
    bufferedPosition: Duration.zero,
  );

  final bool isPlaying;
  final DarkEtherProcessingState processingState;
  final Duration position;
  final Duration bufferedPosition;
  final Duration? duration;
  final int? queueIndex;
  final String? errorMessage;

  DarkEtherPlaybackState copyWith({
    bool? isPlaying,
    DarkEtherProcessingState? processingState,
    Duration? position,
    Duration? bufferedPosition,
    Duration? duration,
    bool clearDuration = false,
    int? queueIndex,
    bool clearQueueIndex = false,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return DarkEtherPlaybackState(
      isPlaying: isPlaying ?? this.isPlaying,
      processingState: processingState ?? this.processingState,
      position: position ?? this.position,
      bufferedPosition: bufferedPosition ?? this.bufferedPosition,
      duration: clearDuration ? null : (duration ?? this.duration),
      queueIndex: clearQueueIndex ? null : (queueIndex ?? this.queueIndex),
      errorMessage:
          clearErrorMessage ? null : (errorMessage ?? this.errorMessage),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DarkEtherPlaybackState &&
        other.isPlaying == isPlaying &&
        other.processingState == processingState &&
        other.position == position &&
        other.bufferedPosition == bufferedPosition &&
        other.duration == duration &&
        other.queueIndex == queueIndex &&
        other.errorMessage == errorMessage;
  }

  @override
  int get hashCode => Object.hash(
        isPlaying,
        processingState,
        position,
        bufferedPosition,
        duration,
        queueIndex,
        errorMessage,
      );
}

/// Contract implemented in Wave 1A (AGENT-3) for background audio playback,
/// Bluetooth AVRCP controls, and Xiaomi HyperIsland integration.
abstract interface class DarkEtherAudioController {
  /// Stream of aggregated playback states.
  Stream<DarkEtherPlaybackState> get playbackStateStream;

  /// Stream of the currently active track, or `null` when idle.
  Stream<Track?> get currentTrackStream;

  /// Stream of the active playback queue.
  Stream<List<Track>> get queueStream;

  /// High-frequency stream of current playback position.
  Stream<Duration> get positionStream;

  /// Stream of the active repeat mode (`off`, `one`, `all`).
  Stream<DarkEtherRepeatMode> get repeatModeStream;

  /// Stream indicating whether shuffle mode is active.
  Stream<bool> get shuffleEnabledStream;

  /// Stream indicating whether smart auto-play after queue end is enabled.
  Stream<bool> get autoPlayEnabledStream;

  /// Stream of the dominant artwork accent color for reactive UI glows.
  Stream<Color?> get dominantColorStream;

  /// Starts playing [track], optionally replacing the active [queue].
  Future<void> playTrack(Track track, {List<Track>? queue});

  /// Toggles between playing and paused states.
  Future<void> togglePlayPause();

  /// Advances to the next track in the queue.
  Future<void> skipNext();

  /// Returns to the previous track or restarts the current track.
  Future<void> skipPrevious();

  /// Seeks to [position] within the current track.
  Future<void> seek(Duration position);

  /// Updates the active repeat mode.
  Future<void> setRepeatMode(DarkEtherRepeatMode mode);

  /// Toggles queue shuffle mode.
  Future<void> toggleShuffle();

  /// Toggles smart auto-play behavior when reaching the end of the queue.
  Future<void> toggleAutoPlay();

  /// Reorders an item in the active queue from [oldIndex] to [newIndex].
  Future<void> reorderQueue(int oldIndex, int newIndex);

  /// Updates metadata (title, artist, artwork, tags) of a [track] live inside
  /// the active queue/player, refreshing `MediaItem`, HyperIsland, and dominant color.
  Future<void> updateTrackMetadata(Track track);

  /// Removes [trackId] from the active queue safely, stopping or advancing
  /// playback when it is the active track so underlying media files can be deleted.
  Future<void> removeTrackFromQueue(String trackId);

  /// Releases audio resources and stream controllers.
  Future<void> dispose();
}
