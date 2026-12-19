import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/player/application/player_providers.dart';
import 'package:darkether/features/player/data/artwork_color_extractor.dart';
import 'package:darkether/features/player/data/dark_ether_audio_handler.dart';
import 'package:darkether/features/player/data/dark_ether_audio_service_config.dart';
import 'package:darkether/features/player/data/sqlite_player_track_repository.dart';

import 'fakes/fake_audio_player_backend.dart';

Track _dbTrack(
  String id, {
  String genre = '',
  String category = '',
  bool isFavorite = false,
  int playCount = 0,
}) {
  return Track(
    id: id,
    title: 'Track $id',
    artist: 'Artist $id',
    genre: genre,
    category: category,
    durationMs: 180000,
    relativeAudioPath: 'audio/$id.m4a',
    isFavorite: isFavorite,
    playCount: playCount,
    createdAt: DateTime.utc(2026, 12, 18),
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('DarkEtherAudioServiceConfig', () {
    test('builds valid AudioServiceConfig for both foreground pause modes', () {
      final keepForeground = DarkEtherAudioServiceConfig.build(
        androidStopForegroundOnPause: false,
      );
      expect(keepForeground.androidNotificationChannelId, 'com.darkether.app.channel.audio');
      expect(keepForeground.androidNotificationChannelName, 'DarkEther Playback');
      expect(keepForeground.notificationColor, const Color(0xFF5B1FA6));
      expect(keepForeground.androidNotificationIcon, 'drawable/ic_stat_darkether');
      expect(keepForeground.androidStopForegroundOnPause, isFalse);
      expect(keepForeground.androidNotificationOngoing, isFalse);

      final stopOnPauseOngoing = DarkEtherAudioServiceConfig.build(
        androidStopForegroundOnPause: true,
      );
      expect(stopOnPauseOngoing.androidStopForegroundOnPause, isTrue);
      expect(stopOnPauseOngoing.androidNotificationOngoing, isTrue);
    });
  });

  group('SqlitePlayerTrackRepository', () {
    late Directory tempDir;
    late DarkEtherDatabase database;
    late SqlitePlayerTrackRepository repository;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('darkether_player_repo_');
      database = DarkEtherDatabase(
        databaseFactory: databaseFactoryFfi,
        overridePath: p.join(tempDir.path, 'darkether.db'),
      );
      await database.open();
      repository = SqlitePlayerTrackRepository(database);
    });

    tearDown(() async {
      await database.close();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('prioritizes genre+category > genre > category and increments play count', () async {
      final seed = _dbTrack('seed', genre: 'Phonk', category: 'Gym');
      final exact = _dbTrack('exact', genre: 'phonk', category: 'GYM');
      final sameGenre = _dbTrack('same-genre', genre: 'Phonk', category: 'Drive');
      final sameCategory = _dbTrack('same-cat', genre: 'House', category: 'Gym');
      final excluded = _dbTrack('excluded', genre: 'Phonk', category: 'Gym');
      final unrelated = _dbTrack('unrelated', genre: 'Jazz', category: 'Sleep');

      for (final track in <Track>[
        seed,
        exact,
        sameGenre,
        sameCategory,
        excluded,
        unrelated,
      ]) {
        await database.upsertTrack(track);
      }

      final candidates = await repository.findAutoPlayCandidates(
        seedTrack: seed,
        excludedTrackIds: <String>{'excluded'},
      );

      expect(
        candidates.map((t) => t.id).toList(),
        <String>['exact', 'same-genre', 'same-cat'],
      );

      await repository.recordTrackPlayed('seed');
      await repository.recordTrackPlayed('seed');
      final reloaded = await database.getTrackById('seed');
      expect(reloaded?.playCount, 2);
    });
  });

  group('Manual Riverpod 3 Player Providers & XiaomiBatteryOptimizationHelper', () {
    late Directory tempDir;
    late MediaPathResolver pathResolver;
    late FakeAudioPlayerBackend playerBackend;
    late FakeAudioSessionGateway audioSession;
    late DarkEtherAudioHandler handler;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = await Directory.systemTemp.createTemp('darkether_providers_');
      pathResolver = MediaPathResolver.fromRoot(tempDir);
      await pathResolver.ensureDirectories();

      playerBackend = FakeAudioPlayerBackend();
      audioSession = FakeAudioSessionGateway();
      handler = DarkEtherAudioHandler(
        playerBackend: playerBackend,
        audioSession: audioSession,
        pathResolver: pathResolver,
        trackRepository: InMemoryPlayerTrackRepository(const <Track>[]),
        artworkColorExtractor: ArtworkColorExtractor(pathResolver: pathResolver),
      );
      await handler.initialize();
    });

    tearDown(() async {
      await audioSession.close();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('exposes reactive player streams through manual Riverpod 3 providers', () async {
      final container = ProviderContainer(
        overrides: [
          mediaPathResolverProvider.overrideWithValue(pathResolver),
          darkEtherAudioHandlerProvider.overrideWithValue(handler),
          audioEngineControllerProvider.overrideWith(
            (ref) => ref.watch(darkEtherAudioControllerProvider),
          ),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(audioEngineControllerProvider);
      final track = _dbTrack('p1', genre: 'Synthwave', category: 'Focus');
      await controller.playTrack(track);
      await controller.setRepeatMode(DarkEtherRepeatMode.all);

      // Riverpod 3 pauses unlistened StreamProviders; keep active subscriptions
      // just as UI widgets do via ref.watch / ref.listen.
      final subs = [
        container.listen(playbackStateProvider, (_, _) {}),
        container.listen(currentTrackProvider, (_, _) {}),
        container.listen(playbackQueueProvider, (_, _) {}),
        container.listen(repeatModeProvider, (_, _) {}),
        container.listen(shuffleEnabledProvider, (_, _) {}),
        container.listen(autoPlayEnabledProvider, (_, _) {}),
        container.listen(dominantArtworkColorProvider, (_, _) {}),
      ];
      addTearDown(() {
        for (final sub in subs) {
          sub.close();
        }
      });

      final playbackState = await container.read(playbackStateProvider.future);
      final currentTrack = await container.read(currentTrackProvider.future);
      final queue = await container.read(playbackQueueProvider.future);
      final repeatMode = await container.read(repeatModeProvider.future);
      final shuffleEnabled = await container.read(shuffleEnabledProvider.future);
      final autoPlayEnabled = await container.read(autoPlayEnabledProvider.future);
      final dominantColor = await container.read(dominantArtworkColorProvider.future);

      expect(playbackState.isPlaying, isTrue);
      expect(currentTrack?.id, 'p1');
      expect(queue.map((t) => t.id), <String>['p1']);
      expect(repeatMode, DarkEtherRepeatMode.all);
      expect(shuffleEnabled, isFalse);
      expect(autoPlayEnabled, isTrue);
      expect(dominantColor, DarkEtherPalette.primaryViolet);
    });

    test('XiaomiBatteryOptimizationHelper persists verification and dismissal via Riverpod 3 AsyncNotifier', () async {
      final helper = XiaomiBatteryOptimizationHelper(isAndroidOverride: true);
      final container = ProviderContainer(
        overrides: [
          xiaomiBatteryHelperProvider.overrideWithValue(helper),
        ],
      );
      addTearDown(container.dispose);

      final initial = await container.read(xiaomiBatteryGuideProvider.future);
      expect(initial.isAndroidPlatform, isTrue);
      expect(initial.isVerifiedByUser, isFalse);
      expect(initial.isDismissed, isFalse);
      expect(initial.shouldShowBanner, isTrue);
      expect(initial.steps.length, 4);

      await container.read(xiaomiBatteryGuideProvider.notifier).dismissBanner();
      final dismissed = container.read(xiaomiBatteryGuideProvider).requireValue;
      expect(dismissed.isDismissed, isTrue);
      expect(dismissed.shouldShowBanner, isFalse);

      await container.read(xiaomiBatteryGuideProvider.notifier).markVerified();
      final verified = container.read(xiaomiBatteryGuideProvider).requireValue;
      expect(verified.isVerifiedByUser, isTrue);
      expect(verified.isDismissed, isFalse);
      expect(verified.shouldShowBanner, isFalse);

      await container.read(xiaomiBatteryGuideProvider.notifier).resetGuide();
      final reset = container.read(xiaomiBatteryGuideProvider).requireValue;
      expect(reset.isVerifiedByUser, isFalse);
      expect(reset.isDismissed, isFalse);
      expect(reset.shouldShowBanner, isTrue);
    });

    test('XiaomiBatteryOptimizationHelper hides banner on non-Android platforms', () async {
      final helper = XiaomiBatteryOptimizationHelper(isAndroidOverride: false);
      final state = await helper.loadState();
      expect(state.isAndroidPlatform, isFalse);
      expect(state.shouldShowBanner, isFalse);
    });
  });
}
