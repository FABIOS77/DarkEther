import 'dart:ui' show Color;

import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/features/player/data/dark_ether_audio_handler.dart';

/// Concrete [DarkEtherAudioController] implementation delegating playback,
/// queue management, HyperIsland/lockscreen state, and Bluetooth audio-focus
/// handling to [DarkEtherAudioHandler].
class DarkEtherAudioEngineController implements DarkEtherAudioController {
  DarkEtherAudioEngineController(this._handler);

  final DarkEtherAudioHandler _handler;

  /// Underlying `audio_service` handler instance.
  DarkEtherAudioHandler get handler => _handler;

  @override
  Stream<DarkEtherPlaybackState> get playbackStateStream =>
      _handler.playbackStateStream;

  @override
  Stream<Track?> get currentTrackStream => _handler.currentTrackStream;

  @override
  Stream<List<Track>> get queueStream => _handler.queueStream;

  @override
  Stream<Duration> get positionStream => _handler.positionStream;

  @override
  Stream<DarkEtherRepeatMode> get repeatModeStream => _handler.repeatModeStream;

  @override
  Stream<bool> get shuffleEnabledStream => _handler.shuffleEnabledStream;

  @override
  Stream<bool> get autoPlayEnabledStream => _handler.autoPlayEnabledStream;

  @override
  Stream<Color?> get dominantColorStream => _handler.dominantColorStream;

  @override
  Future<void> playTrack(Track track, {List<Track>? queue}) =>
      _handler.playTrack(track, queue: queue);

  @override
  Future<void> togglePlayPause() => _handler.togglePlayPause();

  @override
  Future<void> skipNext() => _handler.skipToNext();

  @override
  Future<void> skipPrevious() => _handler.skipToPrevious();

  @override
  Future<void> seek(Duration position) => _handler.seek(position);

  @override
  Future<void> setRepeatMode(DarkEtherRepeatMode mode) =>
      _handler.setDarkEtherRepeatMode(mode);

  @override
  Future<void> toggleShuffle() => _handler.toggleShuffle();

  @override
  Future<void> toggleAutoPlay() => _handler.toggleAutoPlay();

  @override
  Future<void> reorderQueue(int oldIndex, int newIndex) =>
      _handler.reorderQueue(oldIndex, newIndex);

  @override
  Future<void> updateTrackMetadata(Track track) =>
      _handler.updateTrackMetadata(track);

  @override
  Future<void> removeTrackFromQueue(String trackId) =>
      _handler.removeTrackFromQueue(trackId);

  @override
  Future<void> dispose() => _handler.disposeEngine();
}
