import 'dart:async';

import 'package:audio_session/audio_session.dart';

import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/features/player/data/audio_player_backend.dart';
import 'package:darkether/features/player/data/audio_session_gateway.dart';
import 'package:darkether/features/player/domain/player_track_repository.dart';

/// Deterministic in-memory [AudioPlayerBackend] simulating `just_audio`
/// playlist transitions, repeat modes (`off`, `one`, `all`), seeking, volume
/// ducking, and stream lifecycle tracking for leak assertions.
class FakeAudioPlayerBackend implements AudioPlayerBackend {
  final StreamController<BackendPlaybackSnapshot> _snapshotController =
      StreamController<BackendPlaybackSnapshot>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<int?> _currentIndexController =
      StreamController<int?>.broadcast();
  final StreamController<Duration?> _durationController =
      StreamController<Duration?>.broadcast();

  final List<ResolvedAudioSource> sources = <ResolvedAudioSource>[];

  bool _isPlaying = false;
  DarkEtherProcessingState _processingState = DarkEtherProcessingState.idle;
  Duration _position = Duration.zero;
  Duration _bufferedPosition = Duration.zero;
  Duration? _duration;
  int? _currentIndex;
  double _volume = 1.0;
  final double _speed = 1.0;
  DarkEtherRepeatMode repeatMode = DarkEtherRepeatMode.off;

  bool isDisposed = false;
  int playCallCount = 0;
  int pauseCallCount = 0;
  int stopCallCount = 0;
  int moveCallCount = 0;
  int loopOneRestartCount = 0;

  bool get hasAnyListeners =>
      _snapshotController.hasListener ||
      _positionController.hasListener ||
      _currentIndexController.hasListener ||
      _durationController.hasListener;

  @override
  Stream<BackendPlaybackSnapshot> get snapshotStream =>
      _snapshotController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<int?> get currentIndexStream => _currentIndexController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  @override
  bool get isPlaying => _isPlaying;

  @override
  DarkEtherProcessingState get processingState => _processingState;

  @override
  Duration get position => _position;

  @override
  Duration get bufferedPosition => _bufferedPosition;

  @override
  Duration? get duration => _duration;

  @override
  int? get currentIndex => _currentIndex;

  @override
  double get volume => _volume;

  @override
  double get speed => _speed;

  @override
  Future<void> setAudioSources(
    List<ResolvedAudioSource> nextSources, {
    required int initialIndex,
    Duration initialPosition = Duration.zero,
  }) async {
    sources
      ..clear()
      ..addAll(nextSources);
    _processingState = DarkEtherProcessingState.loading;
    _currentIndex = sources.isEmpty ? null : initialIndex;
    _position = initialPosition;
    _bufferedPosition = initialPosition;
    _emitSnapshot();

    _processingState =
        sources.isEmpty ? DarkEtherProcessingState.idle : DarkEtherProcessingState.ready;
    _currentIndexController.add(_currentIndex);
    _positionController.add(_position);
    _emitSnapshot();
  }

  @override
  Future<void> addAudioSources(List<ResolvedAudioSource> nextSources) async {
    sources.addAll(nextSources);
  }

  @override
  Future<void> moveAudioSource(int currentIdx, int newIdx) async {
    moveCallCount++;
    final item = sources.removeAt(currentIdx);
    sources.insert(newIdx, item);

    final active = _currentIndex;
    if (active != null) {
      if (active == currentIdx) {
        _currentIndex = newIdx;
      } else if (currentIdx < active && newIdx >= active) {
        _currentIndex = active - 1;
      } else if (currentIdx > active && newIdx <= active) {
        _currentIndex = active + 1;
      }
    }
    _currentIndexController.add(_currentIndex);
  }

  @override
  Future<void> removeAudioSourceAt(int index) async {
    if (index < 0 || index >= sources.length) return;
    sources.removeAt(index);
    final active = _currentIndex;
    if (sources.isEmpty) {
      _currentIndex = null;
    } else if (active != null) {
      if (index < active) {
        _currentIndex = active - 1;
      } else if (index == active) {
        _currentIndex = active.clamp(0, sources.length - 1);
      }
    }
    _currentIndexController.add(_currentIndex);
  }

  @override
  Future<void> play() async {
    playCallCount++;
    _isPlaying = true;
    if (_processingState == DarkEtherProcessingState.idle ||
        _processingState == DarkEtherProcessingState.completed) {
      _processingState = DarkEtherProcessingState.ready;
    }
    _emitSnapshot();
  }

  @override
  Future<void> pause() async {
    pauseCallCount++;
    _isPlaying = false;
    _emitSnapshot();
  }

  @override
  Future<void> stop() async {
    stopCallCount++;
    _isPlaying = false;
    _processingState = DarkEtherProcessingState.idle;
    _position = Duration.zero;
    _positionController.add(_position);
    _emitSnapshot();
  }

  @override
  Future<void> seek(Duration position, {int? index}) async {
    _position = position;
    if (index != null && index >= 0 && index < sources.length) {
      _currentIndex = index;
      _currentIndexController.add(_currentIndex);
      if (_processingState == DarkEtherProcessingState.completed) {
        _processingState = DarkEtherProcessingState.ready;
      }
    }
    _positionController.add(_position);
    _emitSnapshot();
  }

  @override
  Future<void> setRepeatMode(DarkEtherRepeatMode mode) async {
    repeatMode = mode;
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, 1.0);
  }

  @override
  Future<void> dispose() async {
    isDisposed = true;
    await _snapshotController.close();
    await _positionController.close();
    await _currentIndexController.close();
    await _durationController.close();
  }

  /// Simulates live playback progress updates.
  void emitPosition(Duration position) {
    _position = position;
    _positionController.add(position);
    _emitSnapshot();
  }

  /// Simulates ExoPlayer resolving the actual track duration from file metadata.
  void emitDuration(Duration duration) {
    _duration = duration;
    _durationController.add(duration);
    _emitSnapshot();
  }

  /// Simulates the currently playing track reaching its end, obeying [repeatMode]
  /// identically to `just_audio` / ExoPlayer.
  void simulateCurrentTrackEnded() {
    if (sources.isEmpty || _currentIndex == null) return;

    switch (repeatMode) {
      case DarkEtherRepeatMode.one:
        loopOneRestartCount++;
        _position = Duration.zero;
        _processingState = DarkEtherProcessingState.ready;
        _isPlaying = true;
        _positionController.add(_position);
        _emitSnapshot();
        return;

      case DarkEtherRepeatMode.all:
        final nextIdx = (_currentIndex! + 1) % sources.length;
        _currentIndex = nextIdx;
        _position = Duration.zero;
        _processingState = DarkEtherProcessingState.ready;
        _isPlaying = true;
        _currentIndexController.add(_currentIndex);
        _positionController.add(_position);
        _emitSnapshot();
        return;

      case DarkEtherRepeatMode.off:
        if (_currentIndex! + 1 < sources.length) {
          _currentIndex = _currentIndex! + 1;
          _position = Duration.zero;
          _processingState = DarkEtherProcessingState.ready;
          _currentIndexController.add(_currentIndex);
          _positionController.add(_position);
          _emitSnapshot();
        } else {
          _isPlaying = false;
          _processingState = DarkEtherProcessingState.completed;
          _emitSnapshot();
        }
        return;
    }
  }

  void _emitSnapshot() {
    if (_snapshotController.isClosed) return;
    _snapshotController.add(
      BackendPlaybackSnapshot(
        isPlaying: _isPlaying,
        processingState: _processingState,
        position: _position,
        bufferedPosition: _bufferedPosition,
        duration: _duration,
        currentIndex: _currentIndex,
        speed: _speed,
      ),
    );
  }
}

/// Deterministic in-memory [AudioSessionGateway] for simulating calls,
/// GPS ducking, permanent focus loss, and Bluetooth `becomingNoisy` events.
class FakeAudioSessionGateway implements AudioSessionGateway {
  final StreamController<AudioInterruptionEvent> _interruptionController =
      StreamController<AudioInterruptionEvent>.broadcast();
  final StreamController<void> _becomingNoisyController =
      StreamController<void>.broadcast();

  final List<AudioSessionConfiguration> configuredHistory =
      <AudioSessionConfiguration>[];
  bool isActive = false;
  bool allowActivation = true;

  bool get hasAnyListeners =>
      _interruptionController.hasListener || _becomingNoisyController.hasListener;

  @override
  Future<void> configure(AudioSessionConfiguration configuration) async {
    configuredHistory.add(configuration);
  }

  @override
  Future<bool> setActive(bool active) async {
    if (active && !allowActivation) {
      isActive = false;
      return false;
    }
    isActive = active;
    return true;
  }

  @override
  Stream<AudioInterruptionEvent> get interruptionEventStream =>
      _interruptionController.stream;

  @override
  Stream<void> get becomingNoisyEventStream => _becomingNoisyController.stream;

  void emitBecomingNoisy() {
    _becomingNoisyController.add(null);
  }

  void emitInterruption(AudioInterruptionEvent event) {
    _interruptionController.add(event);
  }

  Future<void> close() async {
    await _interruptionController.close();
    await _becomingNoisyController.close();
  }
}

/// In-memory [PlayerTrackRepository] mirroring SQLite genre/category scoring.
class InMemoryPlayerTrackRepository implements PlayerTrackRepository {
  InMemoryPlayerTrackRepository(this.libraryTracks);

  final List<Track> libraryTracks;
  final List<String> recordedPlayIds = <String>[];

  @override
  Future<List<Track>> findAutoPlayCandidates({
    required Track seedTrack,
    required Set<String> excludedTrackIds,
    int limit = 20,
  }) async {
    final seedGenre = seedTrack.genre.trim().toLowerCase();
    final seedCategory = seedTrack.category.trim().toLowerCase();
    if (seedGenre.isEmpty && seedCategory.isEmpty) return const <Track>[];

    final scored = <({Track track, int score})>[];
    for (final track in libraryTracks) {
      if (track.id == seedTrack.id || excludedTrackIds.contains(track.id)) {
        continue;
      }
      final genreMatch =
          seedGenre.isNotEmpty && track.genre.trim().toLowerCase() == seedGenre;
      final categoryMatch = seedCategory.isNotEmpty &&
          track.category.trim().toLowerCase() == seedCategory;
      if (!genreMatch && !categoryMatch) continue;

      scored.add((
        track: track,
        score: (genreMatch ? 2 : 0) + (categoryMatch ? 1 : 0),
      ));
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    return scored.take(limit).map((e) => e.track).toList(growable: false);
  }

  @override
  Future<void> recordTrackPlayed(String trackId) async {
    recordedPlayIds.add(trackId);
  }
}
