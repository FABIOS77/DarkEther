import 'dart:async';
import 'dart:ui' show Color;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/player/data/artwork_color_extractor.dart';
import 'package:darkether/features/player/data/audio_envelope_analyzer.dart';
import 'package:darkether/features/player/data/audio_player_backend.dart';
import 'package:darkether/features/player/data/audio_session_gateway.dart';
import 'package:darkether/features/player/data/dark_ether_audio_engine_controller.dart';
import 'package:darkether/features/player/data/dark_ether_audio_handler.dart';
import 'package:darkether/features/player/data/dark_ether_audio_service_config.dart';
import 'package:darkether/features/player/data/hyper_island_bridge.dart';
import 'package:darkether/features/player/data/sqlite_player_track_repository.dart';
import 'package:darkether/features/player/domain/player_track_repository.dart';

export 'package:darkether/features/player/application/xiaomi_battery_optimization_helper.dart';
export 'package:darkether/features/player/data/audio_envelope_analyzer.dart';
export 'package:darkether/features/player/data/hyper_island_bridge.dart';

/// Bootstraps the production [DarkEtherAudioHandler] via `AudioService.init`
/// using [DarkEtherAudioServiceConfig] and `AudioSessionConfiguration.music()`,
/// plus the Xiaomi HyperIsland Focus API bridge.
Future<DarkEtherAudioHandler> initDarkEtherAudioHandler({
  required MediaPathResolver pathResolver,
  required DarkEtherDatabase database,
  bool androidStopForegroundOnPause = false,
  bool? androidNotificationOngoing,
  bool initialAutoPlayEnabled = true,
  HyperIslandGateway? hyperIslandGateway,
}) async {
  final sessionGateway = await SystemAudioSessionGateway.create();
  final playerBackend = JustAudioPlayerBackend();
  final trackRepository = SqlitePlayerTrackRepository(database);
  final artworkColorExtractor = ArtworkColorExtractor(
    pathResolver: pathResolver,
  );
  final hyperIslandSync = HyperIslandPlaybackSync(
    gateway: hyperIslandGateway ?? const MethodChannelHyperIslandGateway(),
    pathResolver: pathResolver,
  );
  await hyperIslandSync.initialize();

  final handler = await AudioService.init<DarkEtherAudioHandler>(
    builder: () => DarkEtherAudioHandler(
      playerBackend: playerBackend,
      audioSession: sessionGateway,
      pathResolver: pathResolver,
      trackRepository: trackRepository,
      artworkColorExtractor: artworkColorExtractor,
      hyperIslandSync: hyperIslandSync,
      initialAutoPlayEnabled: initialAutoPlayEnabled,
    ),
    config: DarkEtherAudioServiceConfig.build(
      androidStopForegroundOnPause: androidStopForegroundOnPause,
      androidNotificationOngoing: androidNotificationOngoing,
    ),
  );

  await handler.initialize();
  return handler;
}

/// Provides the native Xiaomi HyperIsland MethodChannel gateway.
final hyperIslandGatewayProvider = Provider<HyperIslandGateway>((ref) {
  return const MethodChannelHyperIslandGateway();
});

/// Loader for [SharedPreferences] used by [hyperIslandSettingsProvider].
final hyperIslandPrefsLoaderProvider =
    Provider<Future<SharedPreferences> Function()>(
  (ref) => SharedPreferences.getInstance,
);

/// Settings state for the Xiaomi HyperIsland Focus API toggle.
@immutable
class HyperIslandSettingsState {
  const HyperIslandSettingsState({
    required this.isEnabled,
    required this.deviceInfo,
    this.hasExplicitPreference = false,
  });

  final bool isEnabled;
  final HyperIslandDeviceInfo deviceInfo;
  final bool hasExplicitPreference;

  HyperIslandSettingsState copyWith({
    bool? isEnabled,
    HyperIslandDeviceInfo? deviceInfo,
    bool? hasExplicitPreference,
  }) {
    return HyperIslandSettingsState(
      isEnabled: isEnabled ?? this.isEnabled,
      deviceInfo: deviceInfo ?? this.deviceInfo,
      hasExplicitPreference:
          hasExplicitPreference ?? this.hasExplicitPreference,
    );
  }
}

/// Manual Riverpod 3 [AsyncNotifier] managing the Xiaomi HyperIsland Focus API
/// preference (defaults to `true` on Xiaomi/Redmi/POCO devices).
class HyperIslandSettingsNotifier
    extends AsyncNotifier<HyperIslandSettingsState> {
  @override
  FutureOr<HyperIslandSettingsState> build() async {
    final gateway = ref.watch(hyperIslandGatewayProvider);
    final prefsLoader = ref.watch(hyperIslandPrefsLoaderProvider);

    final deviceInfo = await gateway.detectDevice();
    final prefs = await prefsLoader();
    final stored = prefs.getBool(HyperIslandPlaybackSync.enabledPrefKey);

    return HyperIslandSettingsState(
      isEnabled: stored ?? deviceInfo.isXiaomi,
      deviceInfo: deviceInfo,
      hasExplicitPreference: stored != null,
    );
  }

  /// Persists the toggle state and updates the live audio handler's HyperIsland sync.
  Future<void> setEnabled(bool enabled) async {
    final current = state.asData?.value ??
        const HyperIslandSettingsState(
          isEnabled: false,
          deviceInfo: HyperIslandDeviceInfo.unsupported,
        );

    state = AsyncData<HyperIslandSettingsState>(
      current.copyWith(isEnabled: enabled, hasExplicitPreference: true),
    );

    final prefs = await ref.read(hyperIslandPrefsLoaderProvider)();
    await prefs.setBool(HyperIslandPlaybackSync.enabledPrefKey, enabled);

    try {
      final handler = ref.read(darkEtherAudioHandlerProvider);
      await handler.hyperIslandSync?.setEnabled(enabled);
    } catch (_) {
      // Safe fallback when handler isn't mounted (e.g., isolated widget tests).
      if (!enabled) {
        await ref.read(hyperIslandGatewayProvider).dismissPlaybackIsland();
      }
    }
  }
}

/// Manual Riverpod 3 provider for the Xiaomi HyperIsland toggle.
final hyperIslandSettingsProvider = AsyncNotifierProvider<
    HyperIslandSettingsNotifier, HyperIslandSettingsState>(
  HyperIslandSettingsNotifier.new,
);

/// Provides the native/cached [AudioEnvelopeAnalyzer] used by
/// `EtherReactiveArtworkFrame` for zero-permission rhythm reactivity.
final audioEnvelopeAnalyzerProvider = Provider<AudioEnvelopeAnalyzer>((ref) {
  final pathResolver = ref.watch(mediaPathResolverProvider);
  return AudioEnvelopeAnalyzer(pathResolver: pathResolver);
});

/// Cached normalized bass-weighted PCM RMS audio energy envelope (~4/sec,
/// `160..640` buckets) for a given [Track].
///
/// Returns an empty list on fallback or unsupported platforms so the UI stays
/// serene and unhurried.
final trackAudioEnvelopeProvider =
    FutureProvider.family<List<double>, Track?>((ref, track) async {
  if (track == null) return const <double>[];
  final analyzer = ref.watch(audioEnvelopeAnalyzerProvider);
  final cached = analyzer.getCachedEnvelope(track.id);
  if (cached != null) return cached;
  return analyzer.getEnvelope(track);
});

/// Provides the SQLite-backed [PlayerTrackRepository] used for smart auto-play
/// genre/category continuation and play count updates.
final playerTrackRepositoryProvider = Provider<PlayerTrackRepository>((ref) {
  final database = ref.watch(darkEtherDatabaseProvider);
  return SqlitePlayerTrackRepository(database);
});

/// Provides the Material 3 [ArtworkColorExtractor] with in-memory `trackId`
/// caching and fallback to `DarkEtherPalette.primaryViolet` (`#8B3DFF`).
final artworkColorExtractorProvider = Provider<ArtworkColorExtractor>((ref) {
  final pathResolver = ref.watch(mediaPathResolverProvider);
  return ArtworkColorExtractor(pathResolver: pathResolver);
});

/// Slot for the bootstrapped [DarkEtherAudioHandler] registered via
/// [initDarkEtherAudioHandler] in `ProviderScope.overrides`.
final darkEtherAudioHandlerProvider = Provider<DarkEtherAudioHandler>((ref) {
  throw UnimplementedError(
    'darkEtherAudioHandlerProvider must be overridden with an initialized '
    'DarkEtherAudioHandler during app bootstrap.',
  );
});

/// Concrete [DarkEtherAudioController] bound to [darkEtherAudioHandlerProvider].
final darkEtherAudioControllerProvider = Provider<DarkEtherAudioController>((ref) {
  final handler = ref.watch(darkEtherAudioHandlerProvider);
  final controller = DarkEtherAudioEngineController(handler);
  ref.onDispose(() {
    controller.dispose();
  });
  return controller;
});

/// Reactive playback state stream (playing, processingState, position, duration, queueIndex).
final playbackStateProvider = StreamProvider<DarkEtherPlaybackState>((ref) {
  final controller = ref.watch(audioEngineControllerProvider);
  return controller.playbackStateStream;
});

/// Reactive stream of the active [Track], or `null` when idle.
final currentTrackProvider = StreamProvider<Track?>((ref) {
  final controller = ref.watch(audioEngineControllerProvider);
  return controller.currentTrackStream;
});

/// Reactive stream of the active playback queue.
final playbackQueueProvider = StreamProvider<List<Track>>((ref) {
  final controller = ref.watch(audioEngineControllerProvider);
  return controller.queueStream;
});

/// High-frequency stream of current track playback position.
final playbackPositionProvider = StreamProvider<Duration>((ref) {
  final controller = ref.watch(audioEngineControllerProvider);
  return controller.positionStream;
});

/// Reactive stream of the active [DarkEtherRepeatMode].
final repeatModeProvider = StreamProvider<DarkEtherRepeatMode>((ref) {
  final controller = ref.watch(audioEngineControllerProvider);
  return controller.repeatModeStream;
});

/// Reactive stream indicating whether non-destructive shuffle mode is active.
final shuffleEnabledProvider = StreamProvider<bool>((ref) {
  final controller = ref.watch(audioEngineControllerProvider);
  return controller.shuffleEnabledStream;
});

/// Reactive stream indicating whether genre/category auto-play is enabled.
final autoPlayEnabledProvider = StreamProvider<bool>((ref) {
  final controller = ref.watch(audioEngineControllerProvider);
  return controller.autoPlayEnabledStream;
});

/// Reactive stream of the current track's dominant artwork color, always
/// resolving to a non-null [Color] (fallback: `DarkEtherPalette.primaryViolet` `#8B3DFF`).
final dominantArtworkColorProvider = StreamProvider<Color>((ref) {
  final controller = ref.watch(audioEngineControllerProvider);
  return controller.dominantColorStream.map(
    (color) => color ?? DarkEtherPalette.primaryViolet,
  );
});
