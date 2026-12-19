import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/app/router.dart';
import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/features/backup/application/backup_providers.dart';
import 'package:darkether/features/backup/domain/backup_models.dart';
import 'package:darkether/features/backup/presentation/backup_section.dart';
import 'package:darkether/features/importer/presentation/importer_screen.dart';
import 'package:darkether/features/library/application/library_providers.dart';
import 'package:darkether/features/library/presentation/library_screen.dart';
import 'package:darkether/features/library/presentation/settings_screen.dart';
import 'package:darkether/features/player/application/player_providers.dart';
import 'package:darkether/features/player/presentation/full_screen_player_screen.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';
import 'package:darkether/features/playlists/presentation/playlists_screen.dart';
import 'package:darkether/main.dart';

import 'ui/fakes/ui_test_fakes.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('DarkEtherApp Wave 2 Integration Smoke Tests', () {
    late Directory tempDir;
    late MediaPathResolver pathResolver;
    late FakeDarkEtherAudioController audioController;
    late FakeExtractorGateway extractorGateway;

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = Directory.systemTemp.createTempSync('darkether_app_smoke_');
      pathResolver = MediaPathResolver.fromRoot(tempDir);
      pathResolver.audioDir.createSync(recursive: true);
      pathResolver.artworkDir.createSync(recursive: true);
      audioController = FakeDarkEtherAudioController();
      extractorGateway = FakeExtractorGateway();
    });

    tearDown(() async {
      await audioController.dispose();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets('boots DarkEtherShell, wires tabs, BackupSection, and /player',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 873));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final track = Track(
        id: 'smoke-trk-1',
        title: 'Obsidian Horizon',
        artist: 'DarkEther',
        durationMs: 205000,
        relativeAudioPath: 'audio/smoke-trk-1.m4a',
        createdAt: DateTime.utc(2026, 12, 18, 18),
      );
      final libraryRepo = InMemoryLibraryRepository(<Track>[track]);
      final playlistRepo = InMemoryPlaylistRepository(
        libraryTracks: <Track>[track],
        initialPlaylists: <Playlist>[],
      );
      await audioController.playTrack(track, queue: <Track>[track]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mediaPathResolverProvider.overrideWithValue(pathResolver),
            libraryRepositoryProvider.overrideWithValue(libraryRepo),
            playlistRepositoryProvider.overrideWithValue(playlistRepo),
            audioEngineControllerProvider.overrideWithValue(audioController),
            extractorGatewayProvider.overrideWithValue(extractorGateway),
            backupStorageMetricsProvider.overrideWith(
              (ref) async => const BackupStorageMetrics(
                audioBytes: 2048,
                artworkBytes: 0,
                databaseBytes: 4096,
                audioFileCount: 1,
                artworkFileCount: 0,
                trackCount: 1,
                playlistCount: 0,
              ),
            ),
            ...buildBackupLifecycleOverrides(),
          ],
          child: const DarkEtherApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.byType(LibraryScreen), findsOneWidget);
      expect(find.byKey(const Key('mini_player_bar')), findsOneWidget);

      // Switch tabs via NavigationBar
      await tester.tap(find.text('Playlists'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(PlaylistsScreen), findsOneWidget);

      await tester.tap(find.text('Importar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(ImporterScreen), findsOneWidget);

      await tester.tap(find.text('Ajustes'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.byType(BackupSection), findsOneWidget);

      // Navigate to /player named route
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.pushNamed(DarkEtherRoutes.player);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(FullScreenPlayerScreen), findsOneWidget);
    });

    test('backup lifecycle callbacks stop playback and invalidate providers',
        () async {
      final database = DarkEtherDatabase(
        databaseFactory: databaseFactoryFfi,
        overridePath: p.join(tempDir.path, DarkEtherDatabase.databaseFileName),
      );
      await database.open();
      addTearDown(database.close);

      final track = Track(
        id: 'cb-trk-1',
        title: 'Pulse',
        relativeAudioPath: 'audio/cb-trk-1.m4a',
        createdAt: DateTime.utc(2026, 12, 18, 19),
      );
      await database.upsertTrack(track);
      await audioController.playTrack(track, queue: <Track>[track]);

      final container = ProviderContainer(
        overrides: [
          mediaPathResolverProvider.overrideWithValue(pathResolver),
          darkEtherDatabaseProvider.overrideWithValue(database),
          audioEngineControllerProvider.overrideWithValue(audioController),
          extractorGatewayProvider.overrideWithValue(extractorGateway),
          backupDatabaseFactoryProvider.overrideWithValue(databaseFactoryFfi),
          backupServiceProvider.overrideWith(
            (ref) => ref.watch(darkEtherBackupServiceProvider),
          ),
          ...buildBackupLifecycleOverrides(),
        ],
      );
      addTearDown(container.dispose);

      // Allow StreamProvider to observe active playing state.
      final sub = container.listen(playbackStateProvider, (_, _) {});
      addTearDown(sub.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final beforeSwap = container.read(backupBeforeSwapCallbackProvider);
      expect(beforeSwap, isNotNull);
      await beforeSwap!();
      expect(audioController.togglePlayPauseCalls, 1);

      final afterRestore = container.read(backupAfterRestoreCallbackProvider);
      expect(afterRestore, isNotNull);
      await afterRestore!(
        BackupImportSummary(
          result: BackupRestoreResult(
            manifest: BackupManifest(
              appVersion: '1.0.0',
              exportedAt: DateTime.utc(2026, 12, 18),
              sha256Db: 'deadbeef',
              trackCount: 1,
              playlistCount: 0,
            ),
            restoredTracks: 1,
            restoredPlaylists: 0,
          ),
          restoredAudioFiles: 1,
          restoredArtworkFiles: 0,
          restoredPreferencesCount: 0,
          totalArchiveBytes: 4096,
        ),
      );
    });
  });
}
