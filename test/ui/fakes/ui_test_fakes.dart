import 'dart:async';
import 'dart:ui' show Color;

import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/importer/data/file_picker_adapter.dart';
import 'package:darkether/features/library/data/sqlite_library_repository.dart';
import 'package:darkether/features/playlists/domain/playlist_repository.dart';

/// Deterministic in-memory [DarkEtherAudioController] for widget tests.
class FakeDarkEtherAudioController implements DarkEtherAudioController {
  FakeDarkEtherAudioController({
    List<Track> initialQueue = const <Track>[],
    Track? initialTrack,
    bool initiallyPlaying = false,
    Duration initialPosition = const Duration(seconds: 42),
    Duration? initialDuration,
    Color? initialDominantColor,
  })  : _queue = <Track>[...initialQueue],
        _currentTrack = initialTrack ??
            (initialQueue.isNotEmpty ? initialQueue.first : null),
        _dominantColor = initialDominantColor ?? DarkEtherPalette.primaryViolet {
    final activeTrack = _currentTrack;
    final resolvedDuration = initialDuration ??
        activeTrack?.duration ??
        const Duration(minutes: 3, seconds: 20);
    _state = DarkEtherPlaybackState(
      isPlaying: initiallyPlaying,
      processingState: activeTrack == null
          ? DarkEtherProcessingState.idle
          : DarkEtherProcessingState.ready,
      position: initialPosition,
      bufferedPosition: resolvedDuration,
      duration: resolvedDuration,
      queueIndex: activeTrack == null
          ? null
          : _queue.indexWhere((t) => t.id == activeTrack.id),
    );
  }

  final _playbackStateController =
      StreamController<DarkEtherPlaybackState>.broadcast();
  final _currentTrackController = StreamController<Track?>.broadcast();
  final _queueController = StreamController<List<Track>>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _repeatController = StreamController<DarkEtherRepeatMode>.broadcast();
  final _shuffleController = StreamController<bool>.broadcast();
  final _autoPlayController = StreamController<bool>.broadcast();
  final _dominantColorController = StreamController<Color?>.broadcast();

  late DarkEtherPlaybackState _state;
  Track? _currentTrack;
  List<Track> _queue;
  DarkEtherRepeatMode _repeatMode = DarkEtherRepeatMode.off;
  bool _shuffleEnabled = false;
  bool _autoPlayEnabled = true;
  final Color? _dominantColor;

  int skipNextCalls = 0;
  int skipPreviousCalls = 0;
  int togglePlayPauseCalls = 0;
  Duration? lastSeekPosition;

  Stream<T> _replay<T>(T Function() current, Stream<T> broadcast) {
    late StreamController<T> controller;
    StreamSubscription<T>? subscription;
    controller = StreamController<T>(
      onListen: () {
        controller.add(current());
        subscription = broadcast.listen(
          controller.add,
          onError: controller.addError,
          onDone: controller.close,
        );
      },
      onCancel: () => subscription?.cancel(),
    );
    return controller.stream;
  }

  @override
  Stream<DarkEtherPlaybackState> get playbackStateStream =>
      _replay(() => _state, _playbackStateController.stream);

  @override
  Stream<Track?> get currentTrackStream =>
      _replay(() => _currentTrack, _currentTrackController.stream);

  @override
  Stream<List<Track>> get queueStream =>
      _replay(() => List<Track>.unmodifiable(_queue), _queueController.stream);

  @override
  Stream<Duration> get positionStream =>
      _replay(() => _state.position, _positionController.stream);

  @override
  Stream<DarkEtherRepeatMode> get repeatModeStream =>
      _replay(() => _repeatMode, _repeatController.stream);

  @override
  Stream<bool> get shuffleEnabledStream =>
      _replay(() => _shuffleEnabled, _shuffleController.stream);

  @override
  Stream<bool> get autoPlayEnabledStream =>
      _replay(() => _autoPlayEnabled, _autoPlayController.stream);

  @override
  Stream<Color?> get dominantColorStream =>
      _replay(() => _dominantColor, _dominantColorController.stream);

  void setPlaying(bool isPlaying) {
    _state = _state.copyWith(isPlaying: isPlaying);
    _playbackStateController.add(_state);
  }

  @override
  Future<void> playTrack(Track track, {List<Track>? queue}) async {
    if (queue != null) {
      _queue = <Track>[...queue];
      _queueController.add(List<Track>.unmodifiable(_queue));
    } else if (!_queue.any((item) => item.id == track.id)) {
      _queue = <Track>[track, ..._queue];
      _queueController.add(List<Track>.unmodifiable(_queue));
    }

    _currentTrack = track;
    final idx = _queue.indexWhere((item) => item.id == track.id);
    _state = _state.copyWith(
      isPlaying: true,
      processingState: DarkEtherProcessingState.ready,
      position: Duration.zero,
      duration: track.durationMs > 0
          ? track.duration
          : const Duration(minutes: 3),
      queueIndex: idx >= 0 ? idx : 0,
    );
    _currentTrackController.add(_currentTrack);
    _playbackStateController.add(_state);
    _positionController.add(_state.position);
  }

  @override
  Future<void> togglePlayPause() async {
    togglePlayPauseCalls++;
    setPlaying(!_state.isPlaying);
  }

  @override
  Future<void> skipNext() async {
    skipNextCalls++;
    if (_queue.isEmpty) return;
    final currentIdx = _currentTrack == null
        ? -1
        : _queue.indexWhere((t) => t.id == _currentTrack!.id);
    final nextIdx = (currentIdx + 1) % _queue.length;
    await playTrack(_queue[nextIdx], queue: _queue);
  }

  @override
  Future<void> skipPrevious() async {
    skipPreviousCalls++;
    if (_queue.isEmpty) return;
    final currentIdx = _currentTrack == null
        ? 0
        : _queue.indexWhere((t) => t.id == _currentTrack!.id);
    final prevIdx = (currentIdx - 1 + _queue.length) % _queue.length;
    await playTrack(_queue[prevIdx], queue: _queue);
  }

  @override
  Future<void> seek(Duration position) async {
    lastSeekPosition = position;
    _state = _state.copyWith(position: position);
    _playbackStateController.add(_state);
    _positionController.add(position);
  }

  @override
  Future<void> setRepeatMode(DarkEtherRepeatMode mode) async {
    _repeatMode = mode;
    _repeatController.add(mode);
  }

  @override
  Future<void> toggleShuffle() async {
    _shuffleEnabled = !_shuffleEnabled;
    _shuffleController.add(_shuffleEnabled);
  }

  @override
  Future<void> toggleAutoPlay() async {
    _autoPlayEnabled = !_autoPlayEnabled;
    _autoPlayController.add(_autoPlayEnabled);
  }

  @override
  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    if (oldIndex < 0 ||
        oldIndex >= _queue.length ||
        newIndex < 0 ||
        newIndex >= _queue.length) {
      return;
    }
    final moved = _queue.removeAt(oldIndex);
    _queue.insert(newIndex, moved);
    _queueController.add(List<Track>.unmodifiable(_queue));
  }

  @override
  Future<void> updateTrackMetadata(Track track) async {
    var updatedQueue = false;
    for (var i = 0; i < _queue.length; i++) {
      if (_queue[i].id == track.id) {
        _queue[i] = track;
        updatedQueue = true;
      }
    }
    if (updatedQueue) {
      _queueController.add(List<Track>.unmodifiable(_queue));
    }
    if (_currentTrack?.id == track.id) {
      _currentTrack = track;
      _currentTrackController.add(_currentTrack);
    }
  }

  @override
  Future<void> removeTrackFromQueue(String trackId) async {
    final idx = _queue.indexWhere((t) => t.id == trackId);
    if (idx < 0 && _currentTrack?.id != trackId) return;
    if (idx >= 0) {
      _queue.removeAt(idx);
      _queueController.add(List<Track>.unmodifiable(_queue));
    }
    if (_currentTrack?.id == trackId) {
      if (_queue.isEmpty) {
        _currentTrack = null;
        _state = _state.copyWith(
          isPlaying: false,
          processingState: DarkEtherProcessingState.idle,
          clearQueueIndex: true,
        );
      } else {
        final nextIdx = idx.clamp(0, _queue.length - 1);
        _currentTrack = _queue[nextIdx];
        _state = _state.copyWith(queueIndex: nextIdx);
      }
      _currentTrackController.add(_currentTrack);
      _playbackStateController.add(_state);
    }
  }

  @override
  Future<void> dispose() async {
    await _playbackStateController.close();
    await _currentTrackController.close();
    await _queueController.close();
    await _positionController.close();
    await _repeatController.close();
    await _shuffleController.close();
    await _autoPlayController.close();
    await _dominantColorController.close();
  }
}

/// Fast FakeAsync-safe in-memory [LibraryRepository] for widget tests.
class InMemoryLibraryRepository implements LibraryRepository {
  InMemoryLibraryRepository(List<Track> initialTracks)
      : _tracks = <Track>[...initialTracks];

  final List<Track> _tracks;

  @override
  Future<List<Track>> getAllTracks() async => List<Track>.unmodifiable(_tracks);

  @override
  Future<void> setTrackFavorite(
    String trackId, {
    required bool isFavorite,
  }) async {
    final index = _tracks.indexWhere((t) => t.id == trackId);
    if (index >= 0) {
      _tracks[index] = _tracks[index].copyWith(isFavorite: isFavorite);
    }
  }

  @override
  Future<void> updateTrack(Track track) async {
    final index = _tracks.indexWhere((t) => t.id == track.id);
    if (index >= 0) {
      _tracks[index] = track;
    } else {
      _tracks.add(track);
    }
  }

  @override
  Future<void> deleteTrack(String trackId) async {
    _tracks.removeWhere((t) => t.id == trackId);
  }

  @override
  Future<String> importTrackArtwork({
    required String trackId,
    required String sourceFilePath,
  }) async {
    return 'artwork/track_${trackId}_custom.jpg';
  }
}

/// Fast FakeAsync-safe in-memory [PlaylistRepository] for widget tests.
class InMemoryPlaylistRepository implements PlaylistRepository {
  InMemoryPlaylistRepository({
    required List<Track> libraryTracks,
    List<Playlist> initialPlaylists = const <Playlist>[],
    Map<String, List<String>> initialTrackLinks = const <String, List<String>>{},
  })  : _libraryTracks = <Track>[...libraryTracks],
        _playlists = <Playlist>[...initialPlaylists],
        _links = <String, List<String>>{
          for (final entry in initialTrackLinks.entries)
            entry.key: <String>[...entry.value],
        };

  final List<Track> _libraryTracks;
  final List<Playlist> _playlists;
  final Map<String, List<String>> _links;

  @override
  Future<List<Playlist>> getAllPlaylists() async =>
      List<Playlist>.unmodifiable(_playlists);

  @override
  Future<Playlist?> getPlaylistById(String id) async {
    for (final p in _playlists) {
      if (p.id == id) return p;
    }
    return null;
  }

  @override
  Future<void> upsertPlaylist(Playlist playlist) async {
    final idx = _playlists.indexWhere((p) => p.id == playlist.id);
    if (idx >= 0) {
      _playlists[idx] = playlist;
    } else {
      _playlists.add(playlist);
    }
  }

  @override
  Future<void> deletePlaylist(String id) async {
    _playlists.removeWhere((p) => p.id == id);
    _links.remove(id);
  }

  @override
  Future<List<Track>> getTracksForPlaylist(String playlistId) async {
    final ids = _links[playlistId] ?? const <String>[];
    final byId = <String, Track>{for (final t in _libraryTracks) t.id: t};
    return ids.map((id) => byId[id]).whereType<Track>().toList(growable: false);
  }

  @override
  Future<List<Track>> getAllLibraryTracks() async =>
      List<Track>.unmodifiable(_libraryTracks);

  @override
  Future<void> addTrackToPlaylist({
    required String playlistId,
    required String trackId,
  }) async {
    final list = _links.putIfAbsent(playlistId, () => <String>[]);
    if (!list.contains(trackId)) {
      list.add(trackId);
    }
  }

  @override
  Future<void> removeTrackFromPlaylist({
    required String playlistId,
    required String trackId,
  }) async {
    _links[playlistId]?.remove(trackId);
  }

  @override
  Future<void> reorderPlaylistTracks({
    required String playlistId,
    required List<String> orderedTrackIds,
  }) async {
    _links[playlistId] = <String>[...orderedTrackIds];
  }

  @override
  Future<Map<String, int>> getTrackCountsByPlaylist() async {
    return <String, int>{
      for (final p in _playlists) p.id: (_links[p.id] ?? const <String>[]).length,
    };
  }

  @override
  Future<String> importPlaylistCover({
    required String playlistId,
    required String sourceFilePath,
  }) async {
    return 'artwork/playlist_$playlistId.jpg';
  }
}

/// Fake [ExtractorGateway] for Importer UI widget tests.
class FakeExtractorGateway implements ExtractorGateway {
  final _progressController = StreamController<ExtractionProgress>.broadcast();
  int updateCalls = 0;
  final List<String> cancelledTaskIds = <String>[];

  @override
  Stream<ExtractionProgress> get progressStream => _progressController.stream;

  void emitProgress(ExtractionProgress progress) {
    _progressController.add(progress);
  }

  @override
  Future<bool> initEngine() async => true;

  @override
  Future<String> updateYtDlp() async {
    updateCalls++;
    return YtDlpUpdateResult.updated;
  }

  @override
  Future<ExtractedTrackDto> extractFromUrl({
    required String url,
    required String outputDir,
    String format = 'm4a',
  }) async {
    throw UnimplementedError('Not invoked directly in UI smoke test');
  }

  @override
  Future<ExtractedTrackDto> extractFromLocalVideo({
    required String inputPath,
    required String outputDir,
    String format = 'm4a',
  }) async {
    throw UnimplementedError('Not invoked directly in UI smoke test');
  }

  @override
  Future<bool> cancelTask({required String taskId}) async {
    cancelledTaskIds.add(taskId);
    return true;
  }

  Future<void> close() => _progressController.close();
}

/// Fake [LocalFilePicker] returning deterministic paths.
class FakeLocalFilePicker implements LocalFilePicker {
  const FakeLocalFilePicker(this.paths);

  final List<String> paths;

  @override
  Future<List<String>> pickSupportedMediaFiles({bool allowMultiple = true}) async {
    return paths;
  }
}

/// Fake [PlaylistCoverPicker] returning a deterministic image file path.
class FakePlaylistCoverPicker implements PlaylistCoverPicker {
  const FakePlaylistCoverPicker(this.coverPath);

  final String? coverPath;

  @override
  Future<String?> pickCoverImagePath() async => coverPath;
}
