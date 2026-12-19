import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'package:darkether/core/contracts/audio_engine_controller.dart';

/// Descriptor of an audio source ready for [AudioPlayerBackend].
@immutable
class ResolvedAudioSource {
  const ResolvedAudioSource({
    required this.trackId,
    required this.fileUri,
  });

  final String trackId;
  final Uri fileUri;
}

/// Normalized snapshot emitted by an [AudioPlayerBackend].
@immutable
class BackendPlaybackSnapshot {
  const BackendPlaybackSnapshot({
    required this.isPlaying,
    required this.processingState,
    required this.position,
    required this.bufferedPosition,
    this.duration,
    this.currentIndex,
    this.speed = 1.0,
    this.errorMessage,
  });

  final bool isPlaying;
  final DarkEtherProcessingState processingState;
  final Duration position;
  final Duration bufferedPosition;
  final Duration? duration;
  final int? currentIndex;
  final double speed;
  final String? errorMessage;
}

/// Thin abstraction over `just_audio`'s [ja.AudioPlayer] so the audio engine's
/// queue, repeat, auto-play, and Bluetooth interruption logic can be verified
/// deterministically in unit tests while delegating 1:1 to `just_audio` in production.
abstract interface class AudioPlayerBackend {
  Stream<BackendPlaybackSnapshot> get snapshotStream;

  Stream<Duration> get positionStream;

  Stream<int?> get currentIndexStream;

  Stream<Duration?> get durationStream;

  bool get isPlaying;

  DarkEtherProcessingState get processingState;

  Duration get position;

  Duration get bufferedPosition;

  Duration? get duration;

  int? get currentIndex;

  double get volume;

  double get speed;

  Future<void> setAudioSources(
    List<ResolvedAudioSource> sources, {
    required int initialIndex,
    Duration initialPosition = Duration.zero,
  });

  Future<void> addAudioSources(List<ResolvedAudioSource> sources);

  Future<void> moveAudioSource(int currentIndex, int newIndex);

  Future<void> removeAudioSourceAt(int index);

  Future<void> play();

  Future<void> pause();

  Future<void> stop();

  Future<void> seek(Duration position, {int? index});

  Future<void> setRepeatMode(DarkEtherRepeatMode mode);

  Future<void> setVolume(double volume);

  Future<void> dispose();
}

/// Production [AudioPlayerBackend] backed by `just_audio` (`AudioPlayer`).
///
/// Interruption and audio-session activation are managed explicitly by
/// `DarkEtherAudioHandler` using `audio_session` (`AudioSessionConfiguration.music()`)
/// so ducking, pause/resume, and Bluetooth `becomingNoisy` behavior are unified.
class JustAudioPlayerBackend implements AudioPlayerBackend {
  JustAudioPlayerBackend({ja.AudioPlayer? player})
      : _player = player ??
            ja.AudioPlayer(
              handleInterruptions: false,
              handleAudioSessionActivation: false,
            );

  final ja.AudioPlayer _player;

  @override
  Stream<BackendPlaybackSnapshot> get snapshotStream =>
      _player.playerEventStream.map(_mapPlayerEvent);

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<int?> get currentIndexStream => _player.currentIndexStream;

  @override
  Stream<Duration?> get durationStream => _player.durationStream;

  @override
  bool get isPlaying => _player.playing;

  @override
  DarkEtherProcessingState get processingState =>
      _mapProcessingState(_player.processingState);

  @override
  Duration get position => _player.position;

  @override
  Duration get bufferedPosition => _player.bufferedPosition;

  @override
  Duration? get duration => _player.duration;

  @override
  int? get currentIndex => _player.currentIndex;

  @override
  double get volume => _player.volume;

  @override
  double get speed => _player.speed;

  @override
  Future<void> setAudioSources(
    List<ResolvedAudioSource> sources, {
    required int initialIndex,
    Duration initialPosition = Duration.zero,
  }) async {
    final audioSources = sources
        .map((source) => ja.AudioSource.uri(source.fileUri, tag: source.trackId))
        .toList(growable: false);

    await _player.setAudioSources(
      audioSources,
      initialIndex: initialIndex,
      initialPosition: initialPosition,
    );
  }

  @override
  Future<void> addAudioSources(List<ResolvedAudioSource> sources) async {
    if (sources.isEmpty) return;
    final audioSources = sources
        .map((source) => ja.AudioSource.uri(source.fileUri, tag: source.trackId))
        .toList(growable: false);
    await _player.addAudioSources(audioSources);
  }

  @override
  Future<void> moveAudioSource(int currentIndex, int newIndex) async {
    await _player.moveAudioSource(currentIndex, newIndex);
  }

  @override
  Future<void> removeAudioSourceAt(int index) async {
    await _player.removeAudioSourceAt(index);
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position, {int? index}) =>
      _player.seek(position, index: index);

  @override
  Future<void> setRepeatMode(DarkEtherRepeatMode mode) {
    final loopMode = switch (mode) {
      DarkEtherRepeatMode.off => ja.LoopMode.off,
      DarkEtherRepeatMode.one => ja.LoopMode.one,
      DarkEtherRepeatMode.all => ja.LoopMode.all,
    };
    return _player.setLoopMode(loopMode);
  }

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume.clamp(0.0, 1.0));

  @override
  Future<void> dispose() => _player.dispose();

  BackendPlaybackSnapshot _mapPlayerEvent(ja.PlayerEvent event) {
    final playbackEvent = event.playbackEvent;
    return BackendPlaybackSnapshot(
      isPlaying: event.playing,
      processingState: _mapProcessingState(playbackEvent.processingState),
      position: playbackEvent.updatePosition,
      bufferedPosition: playbackEvent.bufferedPosition,
      duration: playbackEvent.duration,
      currentIndex: playbackEvent.currentIndex,
      speed: _player.speed,
      errorMessage: playbackEvent.errorMessage,
    );
  }

  static DarkEtherProcessingState _mapProcessingState(ja.ProcessingState state) {
    return switch (state) {
      ja.ProcessingState.idle => DarkEtherProcessingState.idle,
      ja.ProcessingState.loading => DarkEtherProcessingState.loading,
      ja.ProcessingState.buffering => DarkEtherProcessingState.buffering,
      ja.ProcessingState.ready => DarkEtherProcessingState.ready,
      ja.ProcessingState.completed => DarkEtherProcessingState.completed,
    };
  }
}
