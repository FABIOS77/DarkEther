import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';

import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/player/data/artwork_color_extractor.dart';
import 'package:darkether/features/player/data/audio_player_backend.dart';
import 'package:darkether/features/player/data/audio_session_gateway.dart';
import 'package:darkether/features/player/data/dark_ether_audio_service_config.dart';
import 'package:darkether/features/player/data/hyper_island_bridge.dart';
import 'package:darkether/features/player/domain/playback_queue_manager.dart';
import 'package:darkether/features/player/domain/player_track_repository.dart';
import 'package:darkether/features/player/domain/replay_value_stream.dart';

/// Background audio service handler for DarkEther integrating `just_audio`,
/// `audio_service`, and `audio_session`.
///
/// Provides:
/// - Full `MediaItem` publication (title, artist, album, duration, local `artUri`)
///   for Xiaomi HyperIsland, Android lockscreen, and Bluetooth AVRCP displays.
/// - Audio focus interruption handling (pause/resume on calls & voice notes,
///   volume ducking on GPS/notifications, immediate pause on `becomingNoisy`
///   Bluetooth/headphone disconnects).
/// - Repeat modes (`off`, `one`, `all`), non-destructive `shuffle`, `reorderQueue`,
///   and genre/category-matched `autoPlay` at queue end.
/// - Reactive dominant artwork color extraction cached by `trackId`.
class DarkEtherAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  DarkEtherAudioHandler({
    required AudioPlayerBackend playerBackend,
    required AudioSessionGateway audioSession,
    required MediaPathResolver pathResolver,
    required PlayerTrackRepository trackRepository,
    required ArtworkColorExtractor artworkColorExtractor,
    HyperIslandPlaybackSync? hyperIslandSync,
    math.Random? shuffleRandom,
    this.duckVolumeFactor = 0.3,
    this.skipPreviousRestartThreshold = const Duration(seconds: 3),
    bool initialAutoPlayEnabled = true,
  })  : _playerBackend = playerBackend,
        _audioSession = audioSession,
        _pathResolver = pathResolver,
        _trackRepository = trackRepository,
        _artworkColorExtractor = artworkColorExtractor,
        _hyperIslandSync = hyperIslandSync,
        _queueManager = PlaybackQueueManager(random: shuffleRandom),
        _autoPlayEnabled = initialAutoPlayEnabled,
        _autoPlaySubject = ReplayValueSubject<bool>(initialAutoPlayEnabled),
        _dominantColorSubject =
            ReplayValueSubject<Color?>(artworkColorExtractor.fallbackColor);

  /// Custom notification action name that cycles repeat modes (`off -> all -> one -> off`).
  static const String cycleRepeatAction = 'com.darkether.action.cycle_repeat';

  /// Custom action name that toggles smart auto-play.
  static const String toggleAutoPlayAction =
      'com.darkether.action.toggle_auto_play';

  static const Set<MediaAction> _systemActions = <MediaAction>{
    MediaAction.play,
    MediaAction.pause,
    MediaAction.playPause,
    MediaAction.stop,
    MediaAction.seek,
    MediaAction.seekForward,
    MediaAction.seekBackward,
    MediaAction.skipToNext,
    MediaAction.skipToPrevious,
    MediaAction.skipToQueueItem,
    MediaAction.setRepeatMode,
    MediaAction.setShuffleMode,
  };

  final AudioPlayerBackend _playerBackend;
  final AudioSessionGateway _audioSession;
  final MediaPathResolver _pathResolver;
  final PlayerTrackRepository _trackRepository;
  final ArtworkColorExtractor _artworkColorExtractor;
  final HyperIslandPlaybackSync? _hyperIslandSync;
  final PlaybackQueueManager _queueManager;

  /// Optional Xiaomi HyperIsland Focus API synchronizer attached at bootstrap.
  HyperIslandPlaybackSync? get hyperIslandSync => _hyperIslandSync;

  /// Multiplier applied to volume during transient ducking interruptions.
  final double duckVolumeFactor;

  /// Position threshold past which [skipToPrevious] restarts the current track.
  final Duration skipPreviousRestartThreshold;

  final ReplayValueSubject<DarkEtherPlaybackState> _playbackStateSubject =
      ReplayValueSubject<DarkEtherPlaybackState>(DarkEtherPlaybackState.initial);
  final ReplayValueSubject<Track?> _currentTrackSubject =
      ReplayValueSubject<Track?>(null);
  final ReplayValueSubject<List<Track>> _queueSubject =
      ReplayValueSubject<List<Track>>(const <Track>[]);
  final ReplayValueSubject<Duration> _positionSubject =
      ReplayValueSubject<Duration>(Duration.zero);
  final ReplayValueSubject<DarkEtherRepeatMode> _repeatModeSubject =
      ReplayValueSubject<DarkEtherRepeatMode>(DarkEtherRepeatMode.off);
  final ReplayValueSubject<bool> _shuffleEnabledSubject =
      ReplayValueSubject<bool>(false);
  final ReplayValueSubject<bool> _autoPlaySubject;
  final ReplayValueSubject<Color?> _dominantColorSubject;

  DarkEtherRepeatMode _repeatMode = DarkEtherRepeatMode.off;
  bool _autoPlayEnabled;
  bool _isInitialized = false;
  bool _isDisposed = false;
  bool _isSyncingQueueOrder = false;
  bool _isHandlingAutoPlay = false;

  bool _resumeAfterInterruption = false;
  bool _isDucked = false;
  double _preDuckVolume = 1.0;

  String? _lastRecordedTrackId;
  int _colorRequestGeneration = 0;

  StreamSubscription<BackendPlaybackSnapshot>? _snapshotSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<int?>? _currentIndexSub;
  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSub;
  StreamSubscription<void>? _becomingNoisySub;

  // ---------------------------------------------------------------------------
  // Typed DarkEther streams & getters
  // ---------------------------------------------------------------------------

  Stream<DarkEtherPlaybackState> get playbackStateStream =>
      _playbackStateSubject.stream;

  Stream<Track?> get currentTrackStream => _currentTrackSubject.stream;

  Stream<List<Track>> get queueStream => _queueSubject.stream;

  Stream<Duration> get positionStream => _positionSubject.stream;

  Stream<DarkEtherRepeatMode> get repeatModeStream => _repeatModeSubject.stream;

  Stream<bool> get shuffleEnabledStream => _shuffleEnabledSubject.stream;

  Stream<bool> get autoPlayEnabledStream => _autoPlaySubject.stream;

  Stream<Color?> get dominantColorStream => _dominantColorSubject.stream;

  DarkEtherPlaybackState get currentPlaybackState => _playbackStateSubject.value;

  Track? get currentTrack => _currentTrackSubject.value;

  List<Track> get currentQueue => _queueSubject.value;

  List<Track> get originalQueue => _queueManager.originalQueue;

  DarkEtherRepeatMode get currentRepeatMode => _repeatMode;

  bool get isShuffleEnabled => _queueManager.shuffleEnabled;

  bool get isAutoPlayEnabled => _autoPlayEnabled;

  bool get isDisposed => _isDisposed;

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  /// Configures `AudioSessionConfiguration.music()` and wires all player and
  /// OS interruption streams. Idempotent if called more than once.
  Future<void> initialize() async {
    if (_isInitialized || _isDisposed) return;
    _isInitialized = true;

    await _audioSession.configure(const AudioSessionConfiguration.music());

    _snapshotSub = _playerBackend.snapshotStream.listen(_handleBackendSnapshot);
    _positionSub = _playerBackend.positionStream.listen((position) {
      if (_isDisposed) return;
      _positionSubject.add(position);
    });
    _currentIndexSub =
        _playerBackend.currentIndexStream.listen(_handleCurrentIndexChanged);
    _durationSub = _playerBackend.durationStream.listen(_handleDurationChanged);
    _interruptionSub =
        _audioSession.interruptionEventStream.listen(_handleInterruption);
    _becomingNoisySub =
        _audioSession.becomingNoisyEventStream.listen(_handleBecomingNoisy);

    _broadcastPlaybackState(
      BackendPlaybackSnapshot(
        isPlaying: false,
        processingState: DarkEtherProcessingState.idle,
        position: Duration.zero,
        bufferedPosition: Duration.zero,
        currentIndex: _queueManager.currentIndex,
      ),
    );
  }

  /// Releases all stream subscriptions, audio session focus, player resources,
  /// and replay subjects cleanly.
  Future<void> disposeEngine() async {
    if (_isDisposed) return;
    _isDisposed = true;

    await _snapshotSub?.cancel();
    await _positionSub?.cancel();
    await _currentIndexSub?.cancel();
    await _durationSub?.cancel();
    await _interruptionSub?.cancel();
    await _becomingNoisySub?.cancel();

    _snapshotSub = null;
    _positionSub = null;
    _currentIndexSub = null;
    _durationSub = null;
    _interruptionSub = null;
    _becomingNoisySub = null;

    try {
      await _hyperIslandSync?.dismiss();
    } catch (_) {
      // Never block engine disposal.
    }

    try {
      await _audioSession.setActive(false);
    } catch (error) {
      debugPrint('DarkEtherAudioHandler: failed to deactivate audio session: $error');
    }

    await _playerBackend.dispose();

    await _playbackStateSubject.close();
    await _currentTrackSubject.close();
    await _queueSubject.close();
    await _positionSubject.close();
    await _repeatModeSubject.close();
    await _shuffleEnabledSubject.close();
    await _autoPlaySubject.close();
    await _dominantColorSubject.close();
  }

  // ---------------------------------------------------------------------------
  // DarkEther high-level playback actions
  // ---------------------------------------------------------------------------

  /// Starts playing [track], optionally replacing the active [queue].
  Future<void> playTrack(Track track, {List<Track>? queue}) async {
    if (_isDisposed) return;
    if (!_isInitialized) {
      await initialize();
    }

    _resumeAfterInterruption = false;
    await _restoreVolumeIfDucked();

    final targetQueue =
        (queue == null || queue.isEmpty) ? <Track>[track] : queue;
    final initialIndex = _queueManager.setQueue(track, targetQueue);

    final activeTracks = _queueManager.activeQueue;
    final resolvedSources = activeTracks
        .map(_resolveAudioSource)
        .toList(growable: false);

    _publishQueue(activeTracks);
    _publishCurrentTrack(
      _queueManager.currentTrack,
      recordPlay: true,
      forceColorRefresh: true,
    );

    final hasFocus = await _audioSession.setActive(true);
    await _playerBackend.setAudioSources(
      resolvedSources,
      initialIndex: initialIndex,
      initialPosition: Duration.zero,
    );
    await _playerBackend.setRepeatMode(_repeatMode);

    if (hasFocus) {
      await _playerBackend.play();
    }
  }

  /// Toggles between playing and paused states.
  Future<void> togglePlayPause() async {
    if (_isDisposed) return;
    if (_playerBackend.isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  /// Updates the repeat mode (`off`, `one`, `all`).
  Future<void> setDarkEtherRepeatMode(DarkEtherRepeatMode mode) async {
    if (_isDisposed) return;
    _repeatMode = mode;
    _repeatModeSubject.add(mode, distinct: true);
    await _playerBackend.setRepeatMode(mode);
    _republishCurrentPlaybackState();
  }

  /// Toggles non-destructive shuffle mode while preserving playback continuity.
  Future<void> toggleShuffle() => setShuffleEnabled(!_queueManager.shuffleEnabled);

  /// Explicitly enables or disables non-destructive shuffle mode.
  Future<void> setShuffleEnabled(bool enabled) async {
    if (_isDisposed) return;
    if (_queueManager.shuffleEnabled == enabled) return;

    final previousOrder = List<Track>.from(_queueManager.activeQueue);
    _queueManager.setShuffleEnabled(enabled);
    final updatedOrder = _queueManager.activeQueue;

    _shuffleEnabledSubject.add(enabled, distinct: true);

    if (previousOrder.length > 1 && updatedOrder.length == previousOrder.length) {
      await _syncBackendQueueOrder(previousOrder, updatedOrder);
    }

    _publishQueue(updatedOrder);
    _republishCurrentPlaybackState();
  }

  /// Toggles smart auto-play after queue end in [DarkEtherRepeatMode.off].
  Future<void> toggleAutoPlay() => setAutoPlayEnabled(!_autoPlayEnabled);

  /// Explicitly enables or disables smart auto-play.
  Future<void> setAutoPlayEnabled(bool enabled) async {
    if (_isDisposed) return;
    _autoPlayEnabled = enabled;
    _autoPlaySubject.add(enabled, distinct: true);
  }

  /// Reorders an item in the active queue without interrupting playback.
  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    if (_isDisposed) return;
    final moved = _queueManager.reorder(oldIndex, newIndex);
    if (!moved) return;

    _isSyncingQueueOrder = true;
    try {
      await _playerBackend.moveAudioSource(oldIndex, newIndex);
    } finally {
      _isSyncingQueueOrder = false;
    }

    _publishQueue(_queueManager.activeQueue);
    _republishCurrentPlaybackState();
  }

  /// Updates metadata/artwork for [updatedTrack] live in the queue and active
  /// playback session (refreshing `MediaItem`, HyperIsland, and dominant color).
  Future<void> updateTrackMetadata(Track updatedTrack) async {
    if (_isDisposed) return;
    _artworkColorExtractor.evict(updatedTrack.id);

    final result = _queueManager.updateTrack(updatedTrack);
    if (!result.updatedInQueue) return;

    _publishQueue(_queueManager.activeQueue);
    if (result.updatedCurrent) {
      _publishCurrentTrack(
        _queueManager.currentTrack,
        recordPlay: false,
        forceColorRefresh: true,
      );
      _syncHyperIsland();
    }
  }

  /// Removes [trackId] safely from the active queue, stopping or advancing
  /// playback first so underlying media files can be deleted cleanly.
  Future<void> removeTrackFromQueue(String trackId) async {
    if (_isDisposed) return;
    _artworkColorExtractor.evict(trackId);

    final removal = _queueManager.removeTrack(trackId);
    if (!removal.wasInQueue) return;

    final remaining = _queueManager.activeQueue;
    if (remaining.isEmpty) {
      await stop();
      _publishQueue(const <Track>[]);
      _publishCurrentTrack(null);
      return;
    }

    if (removal.wasCurrent) {
      final wasPlaying = _playerBackend.isPlaying;
      await _playerBackend.stop();
      final nextIndex = _queueManager.currentIndex ?? 0;
      final resolvedSources =
          remaining.map(_resolveAudioSource).toList(growable: false);

      _isSyncingQueueOrder = true;
      try {
        await _playerBackend.setAudioSources(
          resolvedSources,
          initialIndex: nextIndex,
          initialPosition: Duration.zero,
        );
        await _playerBackend.setRepeatMode(_repeatMode);
      } finally {
        _isSyncingQueueOrder = false;
      }

      _publishQueue(remaining);
      _publishCurrentTrack(
        _queueManager.currentTrack,
        recordPlay: wasPlaying,
        forceColorRefresh: true,
      );
      if (wasPlaying) {
        await play();
      } else {
        _republishCurrentPlaybackState();
      }
      return;
    }

    final removedIdx = removal.removedActiveIndex;
    if (removedIdx != null) {
      _isSyncingQueueOrder = true;
      try {
        await _playerBackend.removeAudioSourceAt(removedIdx);
      } finally {
        _isSyncingQueueOrder = false;
      }
    }
    _publishQueue(remaining);
    _republishCurrentPlaybackState();
  }

  // ---------------------------------------------------------------------------
  // BaseAudioHandler overrides (HyperIsland, Lockscreen & Bluetooth AVRCP)
  // ---------------------------------------------------------------------------

  @override
  Future<void> play() async {
    if (_isDisposed) return;
    if (!_isInitialized) {
      await initialize();
    }
    if (_queueManager.activeQueue.isEmpty) return;

    _resumeAfterInterruption = false;
    final hasFocus = await _audioSession.setActive(true);
    if (!hasFocus) return;

    if (_playerBackend.processingState == DarkEtherProcessingState.completed) {
      final targetIndex = _queueManager.currentIndex ?? 0;
      await _playerBackend.seek(Duration.zero, index: targetIndex);
    }
    await _playerBackend.play();
  }

  @override
  Future<void> pause() async {
    if (_isDisposed) return;
    _resumeAfterInterruption = false;
    await _playerBackend.pause();
  }

  @override
  Future<void> stop() async {
    if (_isDisposed) return;
    _resumeAfterInterruption = false;
    await _restoreVolumeIfDucked();
    await _playerBackend.stop();
    await _audioSession.setActive(false);
    await _hyperIslandSync?.dismiss();
    _broadcastPlaybackState(
      BackendPlaybackSnapshot(
        isPlaying: false,
        processingState: DarkEtherProcessingState.idle,
        position: Duration.zero,
        bufferedPosition: Duration.zero,
        duration: _playerBackend.duration,
        currentIndex: _queueManager.currentIndex,
      ),
      suppressHyperIsland: true,
    );
  }

  @override
  Future<void> seek(Duration position) async {
    if (_isDisposed) return;
    final clamped = position < Duration.zero ? Duration.zero : position;
    await _playerBackend.seek(clamped);
    _positionSubject.add(clamped);
  }

  @override
  Future<void> skipToNext() async {
    if (_isDisposed) return;
    if (_queueManager.activeQueue.isEmpty) return;

    final nextIdx = _queueManager.nextIndex(_repeatMode);
    if (nextIdx == null) {
      if (_repeatMode == DarkEtherRepeatMode.off && _autoPlayEnabled) {
        await _tryAutoPlayContinuation();
      }
      return;
    }

    final shouldPlay = _playerBackend.isPlaying ||
        _playerBackend.processingState == DarkEtherProcessingState.completed;
    _queueManager.syncCurrentIndex(nextIdx);
    await _playerBackend.seek(Duration.zero, index: nextIdx);
    _publishCurrentTrack(_queueManager.currentTrack, recordPlay: true);
    if (shouldPlay) {
      await play();
    }
  }

  @override
  Future<void> skipToPrevious() async {
    if (_isDisposed) return;
    if (_queueManager.activeQueue.isEmpty) return;

    if (_playerBackend.position > skipPreviousRestartThreshold) {
      await seek(Duration.zero);
      return;
    }

    final prevIdx = _queueManager.previousIndex(_repeatMode);
    if (prevIdx == null) return;

    final shouldPlay = _playerBackend.isPlaying;
    _queueManager.syncCurrentIndex(prevIdx);
    await _playerBackend.seek(Duration.zero, index: prevIdx);
    _publishCurrentTrack(_queueManager.currentTrack, recordPlay: true);
    if (shouldPlay) {
      await play();
    }
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    if (_isDisposed) return;
    if (index < 0 || index >= _queueManager.activeQueue.length) return;

    _queueManager.syncCurrentIndex(index);
    await _playerBackend.seek(Duration.zero, index: index);
    _publishCurrentTrack(_queueManager.currentTrack, recordPlay: true);
    await play();
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) {
    final mapped = switch (repeatMode) {
      AudioServiceRepeatMode.none => DarkEtherRepeatMode.off,
      AudioServiceRepeatMode.one => DarkEtherRepeatMode.one,
      AudioServiceRepeatMode.all ||
      AudioServiceRepeatMode.group =>
        DarkEtherRepeatMode.all,
    };
    return setDarkEtherRepeatMode(mapped);
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) {
    final enabled = shuffleMode != AudioServiceShuffleMode.none;
    return setShuffleEnabled(enabled);
  }

  @override
  Future<dynamic> customAction(
    String name, [
    Map<String, dynamic>? extras,
  ]) async {
    switch (name) {
      case cycleRepeatAction:
        final nextMode = switch (_repeatMode) {
          DarkEtherRepeatMode.off => DarkEtherRepeatMode.all,
          DarkEtherRepeatMode.all => DarkEtherRepeatMode.one,
          DarkEtherRepeatMode.one => DarkEtherRepeatMode.off,
        };
        await setDarkEtherRepeatMode(nextMode);
        return nextMode.name;
      case toggleAutoPlayAction:
        await toggleAutoPlay();
        return _autoPlayEnabled;
      default:
        return super.customAction(name, extras);
    }
  }

  @override
  Future<void> onTaskRemoved() async {
    if (_isDisposed) return;
    if (!_playerBackend.isPlaying) {
      await stop();
    }
  }

  // ---------------------------------------------------------------------------
  // Internal reactive handlers
  // ---------------------------------------------------------------------------

  void _handleBackendSnapshot(BackendPlaybackSnapshot snapshot) {
    if (_isDisposed) return;

    if (!_isSyncingQueueOrder && snapshot.currentIndex != null) {
      _queueManager.syncCurrentIndex(snapshot.currentIndex);
    }

    _broadcastPlaybackState(snapshot);

    if (snapshot.processingState == DarkEtherProcessingState.completed &&
        _repeatMode == DarkEtherRepeatMode.off &&
        _autoPlayEnabled) {
      unawaited(_tryAutoPlayContinuation());
    }
  }

  void _handleCurrentIndexChanged(int? index) {
    if (_isDisposed || _isSyncingQueueOrder) return;
    if (index == null ||
        index < 0 ||
        index >= _queueManager.activeQueue.length) {
      return;
    }

    final previousTrackId = _currentTrackSubject.value?.id;
    _queueManager.syncCurrentIndex(index);
    final nextTrack = _queueManager.currentTrack;
    final trackChanged = nextTrack?.id != previousTrackId;

    _publishCurrentTrack(
      nextTrack,
      recordPlay: trackChanged,
      forceColorRefresh: trackChanged,
    );
  }

  void _handleDurationChanged(Duration? duration) {
    if (_isDisposed || duration == null || duration <= Duration.zero) return;
    final track = _queueManager.currentTrack;
    if (track == null) return;

    final currentItem = mediaItem.valueOrNull;
    if (currentItem != null &&
        currentItem.id == track.id &&
        currentItem.duration != duration) {
      mediaItem.add(currentItem.copyWith(duration: duration));
    }
  }

  void _handleBecomingNoisy(void _) {
    if (_isDisposed) return;
    _resumeAfterInterruption = false;
    unawaited(_restoreVolumeIfDucked());
    if (_playerBackend.isPlaying) {
      unawaited(_playerBackend.pause());
    }
  }

  void _handleInterruption(AudioInterruptionEvent event) {
    if (_isDisposed) return;

    if (event.begin) {
      switch (event.type) {
        case AudioInterruptionType.duck:
          if (!_isDucked) {
            _preDuckVolume = _playerBackend.volume;
            _isDucked = true;
            final ducked = (_preDuckVolume * duckVolumeFactor).clamp(0.0, 1.0);
            unawaited(_playerBackend.setVolume(ducked));
          }
          break;
        case AudioInterruptionType.pause:
          if (_playerBackend.isPlaying) {
            _resumeAfterInterruption = true;
            unawaited(_playerBackend.pause());
          }
          break;
        case AudioInterruptionType.unknown:
          _resumeAfterInterruption = false;
          if (_playerBackend.isPlaying) {
            unawaited(_playerBackend.pause());
          }
          break;
      }
      return;
    }

    switch (event.type) {
      case AudioInterruptionType.duck:
        unawaited(_restoreVolumeIfDucked());
        break;
      case AudioInterruptionType.pause:
        if (_resumeAfterInterruption) {
          _resumeAfterInterruption = false;
          unawaited(play());
        }
        break;
      case AudioInterruptionType.unknown:
        _resumeAfterInterruption = false;
        break;
    }
  }

  Future<void> _restoreVolumeIfDucked() async {
    if (!_isDucked) return;
    _isDucked = false;
    await _playerBackend.setVolume(_preDuckVolume.clamp(0.0, 1.0));
  }

  Future<void> _tryAutoPlayContinuation() async {
    if (_isDisposed || _isHandlingAutoPlay) return;
    final seedTrack = _queueManager.currentTrack;
    if (seedTrack == null) return;

    _isHandlingAutoPlay = true;
    try {
      final excluded = _queueManager.activeQueue.map((track) => track.id).toSet();
      final candidates = await _trackRepository.findAutoPlayCandidates(
        seedTrack: seedTrack,
        excludedTrackIds: excluded,
      );
      if (_isDisposed || candidates.isEmpty) return;

      final firstNewIndex = _queueManager.activeQueue.length;
      final appended = _queueManager.appendUnique(candidates);
      if (appended.isEmpty) return;

      final resolvedSources =
          appended.map(_resolveAudioSource).toList(growable: false);
      await _playerBackend.addAudioSources(resolvedSources);
      _publishQueue(_queueManager.activeQueue);

      _queueManager.syncCurrentIndex(firstNewIndex);
      await _playerBackend.seek(Duration.zero, index: firstNewIndex);
      _publishCurrentTrack(
        _queueManager.currentTrack,
        recordPlay: true,
        forceColorRefresh: true,
      );

      final hasFocus = await _audioSession.setActive(true);
      if (hasFocus && !_isDisposed) {
        await _playerBackend.play();
      }
    } catch (error, stackTrace) {
      debugPrint(
        'DarkEtherAudioHandler: autoPlay continuation failed: $error\n$stackTrace',
      );
    } finally {
      _isHandlingAutoPlay = false;
    }
  }

  /// Transforms the player backend's playlist from [currentOrder] into
  /// [targetOrder] using minimal `moveAudioSource` calls so playback of the
  /// active track continues seamlessly without audio glitches.
  Future<void> _syncBackendQueueOrder(
    List<Track> currentOrder,
    List<Track> targetOrder,
  ) async {
    final working = List<Track>.from(currentOrder);
    _isSyncingQueueOrder = true;
    try {
      for (var targetIdx = 0; targetIdx < targetOrder.length; targetIdx++) {
        final desiredId = targetOrder[targetIdx].id;
        final currentIdx =
            working.indexWhere((track) => track.id == desiredId, targetIdx);
        if (currentIdx == -1 || currentIdx == targetIdx) continue;

        await _playerBackend.moveAudioSource(currentIdx, targetIdx);
        final moved = working.removeAt(currentIdx);
        working.insert(targetIdx, moved);
      }
    } finally {
      _isSyncingQueueOrder = false;
    }
  }

  void _publishQueue(List<Track> tracks) {
    final immutable = List<Track>.unmodifiable(tracks);
    _queueSubject.add(immutable);
    queue.add(immutable.map(_trackToMediaItem).toList(growable: false));
  }

  void _publishCurrentTrack(
    Track? track, {
    bool recordPlay = false,
    bool forceColorRefresh = false,
  }) {
    _currentTrackSubject.add(track);
    if (track == null) {
      mediaItem.add(null);
      _dominantColorSubject.add(
        _artworkColorExtractor.fallbackColor,
        distinct: true,
      );
      return;
    }

    final liveDuration = _playerBackend.duration;
    final media = _trackToMediaItem(
      track,
      overrideDuration:
          (liveDuration != null && liveDuration > Duration.zero)
              ? liveDuration
              : null,
    );
    mediaItem.add(media);

    if (recordPlay && _lastRecordedTrackId != track.id) {
      _lastRecordedTrackId = track.id;
      unawaited(_trackRepository.recordTrackPlayed(track.id));
    }

    if (forceColorRefresh || _artworkColorExtractor.getCachedColor(track.id) == null) {
      unawaited(_updateDominantColor(track));
    } else {
      _dominantColorSubject.add(
        _artworkColorExtractor.getCachedColor(track.id) ??
            DarkEtherPalette.primaryViolet,
        distinct: true,
      );
    }
  }

  Future<void> _updateDominantColor(Track track) async {
    final generation = ++_colorRequestGeneration;
    final cached = _artworkColorExtractor.getCachedColor(track.id);
    if (cached != null) {
      if (!_isDisposed && generation == _colorRequestGeneration) {
        _dominantColorSubject.add(cached, distinct: true);
      }
      return;
    }

    final color = await _artworkColorExtractor.extractDominantColor(track);
    if (_isDisposed || generation != _colorRequestGeneration) return;
    if (_currentTrackSubject.value?.id != track.id) return;
    _dominantColorSubject.add(color, distinct: true);
    _syncHyperIsland(accentColorOverride: color);
  }

  void _syncHyperIsland({
    Duration? positionOverride,
    Color? accentColorOverride,
  }) {
    final sync = _hyperIslandSync;
    if (sync == null || _isDisposed) return;
    final activeTrack = _queueManager.currentTrack;
    if (activeTrack == null) return;
    final state = _playbackStateSubject.value;
    if (state.processingState == DarkEtherProcessingState.idle &&
        !state.isPlaying) {
      return;
    }

    sync.onPlaybackUpdated(
      track: activeTrack,
      isPlaying: state.isPlaying,
      position: positionOverride ?? _positionSubject.value,
      duration: state.duration ?? _playerBackend.duration,
      accentColor: accentColorOverride ??
          _dominantColorSubject.value ??
          DarkEtherPalette.primaryViolet,
    );
  }

  void _republishCurrentPlaybackState() {
    _broadcastPlaybackState(
      BackendPlaybackSnapshot(
        isPlaying: _playerBackend.isPlaying,
        processingState: _playerBackend.processingState,
        position: _playerBackend.position,
        bufferedPosition: _playerBackend.bufferedPosition,
        duration: _playerBackend.duration,
        currentIndex: _queueManager.currentIndex,
        speed: _playerBackend.speed,
        errorMessage: _playbackStateSubject.value.errorMessage,
      ),
    );
  }

  void _broadcastPlaybackState(
    BackendPlaybackSnapshot snapshot, {
    bool suppressHyperIsland = false,
  }) {
    final queueIndex = _queueManager.currentIndex ?? snapshot.currentIndex;
    final activeTrack = _queueManager.currentTrack;
    final resolvedDuration = snapshot.duration ??
        (activeTrack != null && activeTrack.durationMs > 0
            ? activeTrack.duration
            : null);

    final domainState = DarkEtherPlaybackState(
      isPlaying: snapshot.isPlaying,
      processingState: snapshot.processingState,
      position: snapshot.position,
      bufferedPosition: snapshot.bufferedPosition,
      duration: resolvedDuration,
      queueIndex: queueIndex,
      errorMessage: snapshot.errorMessage,
    );
    _playbackStateSubject.add(domainState);

    final controls = <MediaControl>[
      MediaControl.skipToPrevious,
      snapshot.isPlaying ? MediaControl.pause : MediaControl.play,
      MediaControl.skipToNext,
      _buildRepeatControl(_repeatMode),
    ];

    playbackState.add(
      PlaybackState(
        controls: controls,
        systemActions: _systemActions,
        androidCompactActionIndices: const <int>[0, 1, 2],
        processingState: _mapToAudioServiceProcessingState(
          snapshot.processingState,
        ),
        playing: snapshot.isPlaying,
        updatePosition: snapshot.position,
        bufferedPosition: snapshot.bufferedPosition,
        speed: snapshot.speed,
        queueIndex: queueIndex,
        repeatMode: _mapToAudioServiceRepeatMode(_repeatMode),
        shuffleMode: _queueManager.shuffleEnabled
            ? AudioServiceShuffleMode.all
            : AudioServiceShuffleMode.none,
        errorMessage: snapshot.errorMessage,
      ),
    );

    if (!suppressHyperIsland) {
      _syncHyperIsland(positionOverride: snapshot.position);
    }
  }

  ResolvedAudioSource _resolveAudioSource(Track track) {
    final audioPath = _pathResolver.resolve(track.relativeAudioPath);
    return ResolvedAudioSource(
      trackId: track.id,
      fileUri: Uri.file(audioPath),
    );
  }

  MediaItem _trackToMediaItem(Track track, {Duration? overrideDuration}) {
    Uri? artUri;
    final relativeArtwork = track.relativeArtworkPath?.trim();
    if (relativeArtwork != null && relativeArtwork.isNotEmpty) {
      try {
        final File artworkFile = _pathResolver.resolveFile(relativeArtwork);
        if (artworkFile.existsSync()) {
          artUri = Uri.file(artworkFile.path);
        }
      } on ArgumentError {
        artUri = null;
      }
    }

    final album = track.album.isNotEmpty
        ? track.album
        : (track.category.isNotEmpty ? track.category : 'DarkEther');

    return MediaItem(
      id: track.id,
      title: track.title,
      artist: track.artist.isNotEmpty ? track.artist : 'Unknown Artist',
      album: album,
      genre: track.genre.isNotEmpty ? track.genre : null,
      duration:
          overrideDuration ?? (track.durationMs > 0 ? track.duration : null),
      artUri: artUri,
      extras: <String, dynamic>{
        'trackId': track.id,
        'genre': track.genre,
        'category': track.category,
        'relativeAudioPath': track.relativeAudioPath,
        'relativeArtworkPath': track.relativeArtworkPath,
      },
    );
  }

  static MediaControl _buildRepeatControl(DarkEtherRepeatMode mode) {
    final label = switch (mode) {
      DarkEtherRepeatMode.off => 'Repeat Off',
      DarkEtherRepeatMode.all => 'Repeat All',
      DarkEtherRepeatMode.one => 'Repeat One',
    };
    return MediaControl.custom(
      androidIcon: DarkEtherAudioServiceConfig.notificationIcon,
      label: label,
      name: cycleRepeatAction,
      extras: <String, dynamic>{'repeatMode': mode.name},
    );
  }

  static AudioProcessingState _mapToAudioServiceProcessingState(
    DarkEtherProcessingState state,
  ) {
    return switch (state) {
      DarkEtherProcessingState.idle => AudioProcessingState.idle,
      DarkEtherProcessingState.loading => AudioProcessingState.loading,
      DarkEtherProcessingState.buffering => AudioProcessingState.buffering,
      DarkEtherProcessingState.ready => AudioProcessingState.ready,
      DarkEtherProcessingState.completed => AudioProcessingState.completed,
    };
  }

  static AudioServiceRepeatMode _mapToAudioServiceRepeatMode(
    DarkEtherRepeatMode mode,
  ) {
    return switch (mode) {
      DarkEtherRepeatMode.off => AudioServiceRepeatMode.none,
      DarkEtherRepeatMode.one => AudioServiceRepeatMode.one,
      DarkEtherRepeatMode.all => AudioServiceRepeatMode.all,
    };
  }
}
