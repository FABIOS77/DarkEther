import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/features/backup/application/backup_providers.dart';
import 'package:darkether/features/importer/application/importer_providers.dart';
import 'package:darkether/features/library/application/library_providers.dart';
import 'package:darkether/features/player/application/player_providers.dart';
import 'package:darkether/features/player/data/dark_ether_audio_engine_controller.dart';
import 'package:darkether/features/player/data/dark_ether_audio_handler.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';

/// Manual Riverpod 3 dependency graph for DarkEther.
///
/// Wave 0 defines the core foundation bindings and contract provider slots.
/// Wave 2 (`buildDarkEtherOverrides`) binds all concrete Wave 1 implementations
/// into `ProviderScope.overrides`.

/// Provides the runtime [MediaPathResolver] anchored at `ApplicationSupportDirectory`.
final mediaPathResolverProvider = Provider<MediaPathResolver>((ref) {
  throw UnimplementedError(
    'mediaPathResolverProvider must be overridden during app bootstrap.',
  );
});

/// Provides the shared [DarkEtherDatabase] instance.
final darkEtherDatabaseProvider = Provider<DarkEtherDatabase>((ref) {
  final db = DarkEtherDatabase();
  ref.onDispose(db.close);
  return db;
});

/// Contract slot bound in Wave 2 to [kotlinExtractorGatewayProvider] (AGENT-2).
final extractorGatewayProvider = Provider<ExtractorGateway>((ref) {
  throw UnimplementedError(
    'extractorGatewayProvider is bound in Wave 2 via buildDarkEtherOverrides.',
  );
});

/// Contract slot bound in Wave 2 to [darkEtherAudioControllerProvider] (AGENT-3).
final audioEngineControllerProvider = Provider<DarkEtherAudioController>((ref) {
  throw UnimplementedError(
    'audioEngineControllerProvider is bound in Wave 2 via buildDarkEtherOverrides.',
  );
});

/// Contract slot bound in Wave 2 to [darkEtherBackupServiceProvider] (AGENT-5).
final backupServiceProvider = Provider<BackupService>((ref) {
  throw UnimplementedError(
    'backupServiceProvider is bound in Wave 2 via buildDarkEtherOverrides.',
  );
});

/// Builds the complete production [ProviderScope.overrides] list wiring all
/// Wave 0 contracts to Wave 1 concrete implementations (AGENT-2/3/4/5).
List<Override> buildDarkEtherOverrides({
  required MediaPathResolver mediaPathResolver,
  required DarkEtherDatabase database,
  required DarkEtherAudioHandler audioHandler,
}) {
  return <Override>[
    mediaPathResolverProvider.overrideWithValue(mediaPathResolver),
    darkEtherDatabaseProvider.overrideWithValue(database),
    darkEtherAudioHandlerProvider.overrideWithValue(audioHandler),
    audioEngineControllerProvider.overrideWith(
      (ref) => ref.watch(darkEtherAudioControllerProvider),
    ),
    extractorGatewayProvider.overrideWith(
      (ref) => ref.watch(kotlinExtractorGatewayProvider),
    ),
    backupServiceProvider.overrideWith(
      (ref) => ref.watch(darkEtherBackupServiceProvider),
    ),
    ...buildBackupLifecycleOverrides(),
  ];
}

/// Builds the Wave 2 backup restore lifecycle overrides:
/// - [backupBeforeSwapCallbackProvider]: stops/pauses audio playback cleanly
///   before swapping `darkether.db` and `darkether_media/`.
/// - [backupAfterRestoreCallbackProvider]: invalidates library, playlists,
///   backup storage metrics, and Xiaomi HyperOS guide providers for hot 1:1 reload.
List<Override> buildBackupLifecycleOverrides() {
  return <Override>[
    backupBeforeSwapCallbackProvider.overrideWith((ref) {
      return () async {
        final controller = ref.read(audioEngineControllerProvider);
        if (controller is DarkEtherAudioEngineController) {
          await controller.handler.stop();
          return;
        }
        final playbackState = ref.read(playbackStateProvider).asData?.value;
        if (playbackState?.isPlaying ?? false) {
          await controller.togglePlayPause();
        }
      };
    }),
    backupAfterRestoreCallbackProvider.overrideWith((ref) {
      return (summary) async {
        ref.invalidate(libraryTracksProvider);
        ref.invalidate(playlistsProvider);
        ref.invalidate(playlistTrackCountsProvider);
        ref.invalidate(playlistTracksProvider);
        ref.invalidate(playlistAvailableTracksProvider);
        ref.invalidate(backupStorageMetricsProvider);
        ref.invalidate(xiaomiBatteryGuideProvider);
        ref.invalidate(hyperIslandSettingsProvider);
      };
    }),
  ];
}
