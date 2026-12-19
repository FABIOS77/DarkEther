import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/player/data/artwork_color_extractor.dart';
import 'package:darkether/features/player/data/dark_ether_audio_engine_controller.dart';
import 'package:darkether/features/player/data/dark_ether_audio_handler.dart';
import 'package:darkether/features/player/data/dark_ether_audio_service_config.dart';

import 'fakes/fake_audio_player_backend.dart';

Track _makeTrack(
  String id, {
  String? title,
  String artist = 'EtherLab',
  String album = 'Obsidian',
  String genre = 'Synthwave',
  String category = 'Focus',
  int durationMs = 210000,
  String? artwork,
}) {
  return Track(
    id: id,
    title: title ?? 'Track $id',
    artist: artist,
    album: album,
    genre: genre,
    category: category,
    durationMs: durationMs,
    relativeAudioPath: 'audio/$id.m4a',
    relativeArtworkPath: artwork,
    createdAt: DateTime.utc(2026, 12, 18),
  );
}

void main() {
  late Directory tempDir;
  late MediaPathResolver pathResolver;
  late FakeAudioPlayerBackend playerBackend;
  late FakeAudioSessionGateway audioSession;
  late InMemoryPlayerTrackRepository trackRepository;
  late ArtworkColorExtractor colorExtractor;
  late DarkEtherAudioHandler handler;
  late DarkEtherAudioEngineController controller;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('darkether_handler_test_');
    pathResolver = MediaPathResolver.fromRoot(tempDir);
    await pathResolver.ensureDirectories();

    playerBackend = FakeAudioPlayerBackend();
    audioSession = FakeAudioSessionGateway();
    trackRepository = InMemoryPlayerTrackRepository(<Track>[
      _makeTrack('t1', genre: 'Synthwave', category: 'Focus'),
      _makeTrack('t2', genre: 'Synthwave', category: 'Focus'),
      _makeTrack('t3', genre: 'Synthwave', category: 'Night'),
      _makeTrack('t4', genre: 'Ambient', category: 'Focus'),
      _makeTrack('t5', genre: 'Reggaeton', category: 'Party'),
    ]);
    colorExtractor = ArtworkColorExtractor(
      pathResolver: pathResolver,
      colorSchemeLoader: (_) async => ColorScheme.fromSeed(
        seedColor: const Color(0xFF00E5FF),
        brightness: Brightness.dark,
      ).copyWith(primary: const Color(0xFF00E5FF)),
    );

    handler = DarkEtherAudioHandler(
      playerBackend: playerBackend,
      audioSession: audioSession,
      pathResolver: pathResolver,
      trackRepository: trackRepository,
      artworkColorExtractor: colorExtractor,
      shuffleRandom: math.Random(7),
      initialAutoPlayEnabled: true,
    );
    await handler.initialize();
    controller = DarkEtherAudioEngineController(handler);
  });

  tearDown(() async {
    await controller.dispose();
    await audioSession.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('DarkEtherAudioHandler & Controller', () {
    test('configures AudioSessionConfiguration.music() and publishes full MediaItem & HyperIsland controls', () async {
      expect(audioSession.configuredHistory.length, 1);
      expect(
        audioSession.configuredHistory.first.androidAudioAttributes?.contentType,
        AndroidAudioContentType.music,
      );

      final artFile = pathResolver.resolveFile('artwork/t1.jpg');
      await artFile.writeAsBytes(<int>[10, 20, 30]);

      final track1 = _makeTrack(
        't1',
        title: 'Violet Horizon',
        artist: 'DarkEther',
        album: 'Midnight Prism',
        durationMs: 195000,
        artwork: 'artwork/t1.jpg',
      );

      await controller.playTrack(track1);
      await Future<void>.delayed(Duration.zero);

      final mediaItem = handler.mediaItem.valueOrNull;
      expect(mediaItem, isNotNull);
      expect(mediaItem!.id, 't1');
      expect(mediaItem.title, 'Violet Horizon');
      expect(mediaItem.artist, 'DarkEther');
      expect(mediaItem.album, 'Midnight Prism');
      expect(mediaItem.duration, const Duration(milliseconds: 195000));
      expect(mediaItem.artUri, Uri.file(artFile.path));

      final ps = handler.playbackState.value;
      expect(ps.playing, isTrue);
      expect(ps.processingState, AudioProcessingState.ready);
      expect(ps.androidCompactActionIndices, <int>[0, 1, 2]);
      expect(ps.controls.length, 4);
      expect(ps.controls[0].action, MediaAction.skipToPrevious);
      expect(ps.controls[1].action, MediaAction.pause);
      expect(ps.controls[2].action, MediaAction.skipToNext);
      expect(ps.controls[3].action, MediaAction.custom);
      expect(
        ps.controls[3].customAction?.name,
        DarkEtherAudioHandler.cycleRepeatAction,
      );
      expect(
        ps.controls[3].androidIcon,
        DarkEtherAudioServiceConfig.notificationIcon,
      );
      expect(ps.systemActions, contains(MediaAction.seek));
      expect(ps.systemActions, contains(MediaAction.skipToNext));
      expect(ps.systemActions, contains(MediaAction.skipToPrevious));

      // Dominant artwork color extracted from artwork file.
      final dominantColor = await controller.dominantColorStream.first;
      expect(dominantColor, const Color(0xFF00E5FF));
      expect(trackRepository.recordedPlayIds, <String>['t1']);

      // Live duration update from player updates MediaItem duration.
      playerBackend.emitDuration(const Duration(seconds: 204));
      await Future<void>.delayed(Duration.zero);
      expect(handler.mediaItem.valueOrNull?.duration, const Duration(seconds: 204));
    });

    test('falls back to etherViolet dominant color when track has no artwork', () async {
      final trackNoArt = _makeTrack('t-no-art', artwork: null);
      await controller.playTrack(trackNoArt);
      await Future<void>.delayed(Duration.zero);

      expect(handler.mediaItem.valueOrNull?.artUri, isNull);
      expect(
        await controller.dominantColorStream.first,
        DarkEtherPalette.primaryViolet,
      );
    });

    test('repeat mode one loops single track infinitely without advancing', () async {
      final t1 = _makeTrack('t1');
      final t2 = _makeTrack('t2');

      await controller.playTrack(t1, queue: <Track>[t1, t2]);
      await controller.setRepeatMode(DarkEtherRepeatMode.one);

      expect(await controller.repeatModeStream.first, DarkEtherRepeatMode.one);
      expect(playerBackend.repeatMode, DarkEtherRepeatMode.one);
      expect(handler.playbackState.value.repeatMode, AudioServiceRepeatMode.one);

      // Simulate reaching end of track multiple times: stays on t1 and keeps playing.
      playerBackend.simulateCurrentTrackEnded();
      playerBackend.simulateCurrentTrackEnded();
      await Future<void>.delayed(Duration.zero);

      expect(playerBackend.loopOneRestartCount, 2);
      expect(handler.currentTrack?.id, 't1');
      expect(handler.currentPlaybackState.isPlaying, isTrue);
    });

    test('repeat mode all loops entire playlist infinitely and wraps skipNext/skipPrevious', () async {
      final t1 = _makeTrack('t1');
      final t2 = _makeTrack('t2');
      final t3 = _makeTrack('t3');

      await controller.playTrack(t1, queue: <Track>[t1, t2, t3]);
      await controller.setRepeatMode(DarkEtherRepeatMode.all);

      expect(handler.playbackState.value.repeatMode, AudioServiceRepeatMode.all);

      // Wrap backwards from index 0 -> index 2 (t3)
      await controller.skipPrevious();
      expect(handler.currentTrack?.id, 't3');

      // Reaching end of last track loops back to index 0 (t1)
      playerBackend.simulateCurrentTrackEnded();
      await Future<void>.delayed(Duration.zero);
      expect(handler.currentTrack?.id, 't1');
      expect(handler.currentPlaybackState.isPlaying, isTrue);

      // Custom notification action cycles repeat modes: all -> one -> off -> all
      await handler.customAction(DarkEtherAudioHandler.cycleRepeatAction);
      expect(handler.currentRepeatMode, DarkEtherRepeatMode.one);
      await handler.customAction(DarkEtherAudioHandler.cycleRepeatAction);
      expect(handler.currentRepeatMode, DarkEtherRepeatMode.off);
      await handler.customAction(DarkEtherAudioHandler.cycleRepeatAction);
      expect(handler.currentRepeatMode, DarkEtherRepeatMode.all);
    });

    test('non-destructive shuffle preserves original queue and avoids interrupting playback', () async {
      final queue = <Track>[
        _makeTrack('t1'),
        _makeTrack('t2'),
        _makeTrack('t3'),
        _makeTrack('t4'),
        _makeTrack('t5'),
      ];

      await controller.playTrack(queue[2], queue: queue);
      expect(handler.currentTrack?.id, 't3');
      expect(playerBackend.pauseCallCount, 0);

      await controller.toggleShuffle();
      expect(await controller.shuffleEnabledStream.first, isTrue);
      expect(handler.currentTrack?.id, 't3');
      expect(handler.currentQueue.first.id, 't3');
      expect(handler.originalQueue.map((t) => t.id), <String>['t1', 't2', 't3', 't4', 't5']);
      expect(playerBackend.isPlaying, isTrue);
      expect(playerBackend.pauseCallCount, 0);
      expect(handler.playbackState.value.shuffleMode, AudioServiceShuffleMode.all);

      // Disable shuffle: restores exact original order seamlessly.
      await controller.toggleShuffle();
      expect(await controller.shuffleEnabledStream.first, isFalse);
      expect(handler.currentQueue.map((t) => t.id), <String>['t1', 't2', 't3', 't4', 't5']);
      expect(handler.currentTrack?.id, 't3');
      expect(handler.currentPlaybackState.queueIndex, 2);
      expect(playerBackend.isPlaying, isTrue);
    });

    test('autoPlay enqueues same genre/category tracks when queue ends in repeat off mode', () async {
      final seed = trackRepository.libraryTracks.first; // t1: Synthwave / Focus
      await controller.playTrack(seed);
      await controller.setRepeatMode(DarkEtherRepeatMode.off);
      expect(await controller.autoPlayEnabledStream.first, isTrue);

      // Simulate end of single-track queue.
      playerBackend.simulateCurrentTrackEnded();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // t2 (both genre+category), t3 (genre), t4 (category) enqueued; t5 (Reggaeton/Party) excluded!
      final queueIds = handler.currentQueue.map((t) => t.id).toList();
      expect(queueIds, <String>['t1', 't2', 't3', 't4']);
      expect(queueIds, isNot(contains('t5')));

      // Automatically advances and starts playing first auto-played track (t2).
      expect(handler.currentTrack?.id, 't2');
      expect(playerBackend.isPlaying, isTrue);
    });

    test('does NOT auto-enqueue when autoPlay is disabled', () async {
      final seed = trackRepository.libraryTracks.first;
      await controller.toggleAutoPlay();
      expect(await controller.autoPlayEnabledStream.first, isFalse);

      await controller.playTrack(seed);
      playerBackend.simulateCurrentTrackEnded();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(handler.currentQueue.map((t) => t.id), <String>['t1']);
      expect(handler.currentPlaybackState.isPlaying, isFalse);
      expect(
        handler.currentPlaybackState.processingState,
        DarkEtherProcessingState.completed,
      );
    });

    test('pauses immediately on becomingNoisy (Bluetooth/headphone disconnect) and does not auto-resume', () async {
      final t1 = _makeTrack('t1');
      await controller.playTrack(t1);
      expect(playerBackend.isPlaying, isTrue);

      audioSession.emitBecomingNoisy();
      await Future<void>.delayed(Duration.zero);

      expect(playerBackend.isPlaying, isFalse);
      expect(handler.currentPlaybackState.isPlaying, isFalse);

      // Even if a transient interruption end arrives afterward, it must stay paused.
      audioSession.emitInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      await Future<void>.delayed(Duration.zero);
      expect(playerBackend.isPlaying, isFalse);
    });

    test('handles audio interruptions: ducking volume, transient pause/resume, and permanent loss', () async {
      final t1 = _makeTrack('t1');
      await controller.playTrack(t1);
      await playerBackend.setVolume(0.8);

      // 1. Ducking (GPS navigation prompt): lowers volume to 30% and restores on end.
      audioSession.emitInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.duck),
      );
      await Future<void>.delayed(Duration.zero);
      expect(playerBackend.volume, closeTo(0.24, 0.001));
      expect(playerBackend.isPlaying, isTrue);

      audioSession.emitInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.duck),
      );
      await Future<void>.delayed(Duration.zero);
      expect(playerBackend.volume, closeTo(0.8, 0.001));

      // 2. Transient pause (incoming phone call / voice note): pauses & resumes on end.
      audioSession.emitInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      await Future<void>.delayed(Duration.zero);
      expect(playerBackend.isPlaying, isFalse);

      audioSession.emitInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      await Future<void>.delayed(Duration.zero);
      expect(playerBackend.isPlaying, isTrue);

      // 3. Permanent focus loss (unknown): pauses and stays paused when ended.
      audioSession.emitInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.unknown),
      );
      await Future<void>.delayed(Duration.zero);
      expect(playerBackend.isPlaying, isFalse);

      audioSession.emitInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.unknown),
      );
      await Future<void>.delayed(Duration.zero);
      expect(playerBackend.isPlaying, isFalse);
    });

    test('skipPrevious restarts current track when position exceeds 3 seconds', () async {
      final t1 = _makeTrack('t1');
      final t2 = _makeTrack('t2');
      await controller.playTrack(t2, queue: <Track>[t1, t2]);

      playerBackend.emitPosition(const Duration(seconds: 12));
      await controller.skipPrevious();

      expect(handler.currentTrack?.id, 't2');
      expect(playerBackend.position, Duration.zero);

      // Calling skipPrevious again while at 0s moves to previous track t1.
      await controller.skipPrevious();
      expect(handler.currentTrack?.id, 't1');
    });

    test('reorderQueue moves tracks cleanly and preserves current playback', () async {
      final tracks = <Track>[_makeTrack('t1'), _makeTrack('t2'), _makeTrack('t3')];
      await controller.playTrack(tracks[1], queue: tracks);

      await controller.reorderQueue(0, 2);

      expect(handler.currentQueue.map((t) => t.id), <String>['t2', 't3', 't1']);
      expect(handler.currentTrack?.id, 't2');
      expect(handler.currentPlaybackState.queueIndex, 0);
      expect(playerBackend.isPlaying, isTrue);
    });

    test('dispose cancels all stream subscriptions and releases resources with zero leaks', () async {
      final t1 = _makeTrack('t1');
      await controller.playTrack(t1);

      expect(playerBackend.hasAnyListeners, isTrue);
      expect(audioSession.hasAnyListeners, isTrue);
      expect(audioSession.isActive, isTrue);

      await controller.dispose();

      expect(handler.isDisposed, isTrue);
      expect(playerBackend.isDisposed, isTrue);
      expect(playerBackend.hasAnyListeners, isFalse);
      expect(audioSession.hasAnyListeners, isFalse);
      expect(audioSession.isActive, isFalse);
    });
  });
}
