import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/importer/application/importer_providers.dart';
import 'package:darkether/features/importer/presentation/importer_screen.dart';
import 'package:darkether/features/library/application/library_providers.dart';
import 'package:darkether/features/library/presentation/library_screen.dart';
import 'package:darkether/features/library/presentation/settings_screen.dart';
import 'package:darkether/features/player/application/xiaomi_battery_optimization_helper.dart';
import 'package:darkether/features/player/presentation/full_screen_player_screen.dart';
import 'package:darkether/features/player/presentation/mini_player_bar.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';
import 'package:darkether/features/playlists/domain/playlist_repository.dart';
import 'package:darkether/features/playlists/presentation/playlist_detail_screen.dart';
import 'package:darkether/features/playlists/presentation/playlists_screen.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';
import 'package:darkether/shared/widgets/dark_ether_responsive.dart';
import 'package:darkether/shared/widgets/dark_ether_shell.dart';
import 'package:darkether/shared/widgets/ether_aura_background.dart';
import 'package:darkether/shared/widgets/playing_equalizer_indicator.dart';

import 'fakes/ui_test_fakes.dart';

const List<({String name, Size size})> _xiaomiTestViewports =
    <({String name, Size size})>[
  (name: 'Xiaomi estándar (393x873)', size: Size(393, 873)),
  (name: 'Ventana flotante Xiaomi (280x440)', size: Size(280, 440)),
  (name: 'Pantalla dividida horizontal (640x360)', size: Size(640, 360)),
];

List<Track> _sampleTracks() {
  return <Track>[
    Track(
      id: 'trk-1',
      title: 'Midnight Obsidian Drift (Extended HyperOS Mix)',
      artist: 'Ether Pulse',
      album: 'Dark Sessions',
      genre: 'Synthwave',
      category: 'Noche',
      durationMs: 214000,
      relativeAudioPath: 'audio/trk-1.m4a',
      sourceType: TrackSourceType.youtube,
      isFavorite: true,
      playCount: 18,
      createdAt: DateTime.utc(2026, 12, 18, 12),
    ),
    Track(
      id: 'trk-2',
      title: 'Neon Violet Overdrive',
      artist: 'Kuroi Beats',
      genre: 'Phonk',
      category: 'Gym',
      durationMs: 168000,
      relativeAudioPath: 'audio/trk-2.mp3',
      sourceType: TrackSourceType.tiktok,
      isFavorite: false,
      playCount: 42,
      createdAt: DateTime.utc(2026, 12, 17, 10),
    ),
    Track(
      id: 'trk-3',
      title: 'Velvet Rain Lo-Fi',
      artist: 'Aoi Nocturne',
      genre: 'Lo-Fi',
      category: 'Focus',
      durationMs: 192000,
      relativeAudioPath: 'audio/trk-3.m4a',
      sourceType: TrackSourceType.localAudio,
      isFavorite: true,
      playCount: 7,
      createdAt: DateTime.utc(2026, 12, 16, 8),
    ),
  ];
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('Widget responsive matrix across Xiaomi HyperOS viewports (0 overflow)', () {
    late Directory tempDir;
    late MediaPathResolver pathResolver;
    late FakeDarkEtherAudioController audioController;
    late FakeExtractorGateway extractorGateway;
    late List<Track> tracks;
    late Playlist seededPlaylist;
    late InMemoryLibraryRepository libraryRepo;
    late InMemoryPlaylistRepository playlistRepo;

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = Directory.systemTemp.createTempSync('darkether_ui_widget_');
      pathResolver = MediaPathResolver.fromRoot(tempDir);
      pathResolver.audioDir.createSync(recursive: true);
      pathResolver.artworkDir.createSync(recursive: true);

      tracks = _sampleTracks();
      seededPlaylist = Playlist(
        id: 'pl-night',
        name: 'Night Drive Violet',
        description: 'Sesiones oscuras de alta energía para carretera',
        category: 'Noche',
        styleTag: 'Synthwave',
        sortOrder: 0,
        createdAt: DateTime.utc(2026, 12, 18),
        updatedAt: DateTime.utc(2026, 12, 18),
      );

      libraryRepo = InMemoryLibraryRepository(tracks);
      playlistRepo = InMemoryPlaylistRepository(
        libraryTracks: tracks,
        initialPlaylists: <Playlist>[seededPlaylist],
        initialTrackLinks: <String, List<String>>{
          seededPlaylist.id: tracks.map((t) => t.id).toList(),
        },
      );

      audioController = FakeDarkEtherAudioController(
        initialQueue: tracks,
        initialTrack: tracks.first,
        initiallyPlaying: true,
      );
      extractorGateway = FakeExtractorGateway();
    });

    tearDown(() async {
      await audioController.dispose();
      await extractorGateway.close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    Widget wrapWithScope(Widget child, {PlaylistCoverPicker? coverPicker}) {
      return ProviderScope(
        overrides: [
          mediaPathResolverProvider.overrideWithValue(pathResolver),
          libraryRepositoryProvider.overrideWithValue(libraryRepo),
          playlistRepositoryProvider.overrideWithValue(playlistRepo),
          audioEngineControllerProvider.overrideWithValue(audioController),
          extractorGatewayProvider.overrideWithValue(extractorGateway),
          localFilePickerProvider.overrideWithValue(
            const FakeLocalFilePicker(<String>[]),
          ),
          xiaomiBatteryHelperProvider.overrideWithValue(
            XiaomiBatteryOptimizationHelper(isAndroidOverride: true),
          ),
          if (coverPicker != null)
            playlistCoverPickerProvider.overrideWithValue(coverPicker),
        ],
        child: MaterialApp(
          theme: DarkEtherTheme.dark(),
          home: child,
        ),
      );
    }

    Future<void> pumpAtViewport(
      WidgetTester tester,
      Size viewport,
      Widget widget,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = viewport;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(widget);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
    }

    for (final viewport in _xiaomiTestViewports) {
      testWidgets('FullScreenPlayerScreen renders with 0 overflow on ${viewport.name}',
          (tester) async {
        await pumpAtViewport(
          tester,
          viewport.size,
          wrapWithScope(const FullScreenPlayerScreen()),
        );

        expect(find.text(tracks.first.title), findsAtLeastNWidgets(1));
        expect(find.byKey(const Key('player_play_pause_button')), findsOneWidget);
        expect(find.byKey(const Key('player_shuffle_button')), findsOneWidget);
        expect(find.byKey(const Key('player_prev_button')), findsOneWidget);
        expect(find.byKey(const Key('player_next_button')), findsOneWidget);
        expect(find.byKey(const Key('player_repeat_button')), findsOneWidget);
        expect(find.byKey(const Key('player_autoplay_toggle')), findsOneWidget);

        // Verify >= 48x48dp touch targets on standard and landscape panes.
        if (viewport.size.width >= 340) {
          for (final key in const <Key>[
            Key('player_shuffle_button'),
            Key('player_prev_button'),
            Key('player_play_pause_button'),
            Key('player_next_button'),
            Key('player_repeat_button'),
          ]) {
            final size = tester.getSize(find.byKey(key));
            expect(size.width, greaterThanOrEqualTo(48));
            expect(size.height, greaterThanOrEqualTo(48));
          }
        }

        // Landscape split-screen embeds the reorderable queue directly.
        if (viewport.size == const Size(640, 360)) {
          expect(find.textContaining('Cola de reproducción'), findsOneWidget);
        }

        await tester.tap(find.byKey(const Key('player_play_pause_button')));
        await tester.pump(const Duration(milliseconds: 50));
        expect(audioController.togglePlayPauseCalls, 1);

        await tester.tap(find.byKey(const Key('player_next_button')));
        await tester.pump(const Duration(milliseconds: 50));
        expect(audioController.skipNextCalls, 1);
        expect(tester.takeException(), isNull);
      });

      testWidgets(
          'DarkEtherShell & all 4 tabs render with 0 overflow on ${viewport.name}',
          (tester) async {
        final shell = DarkEtherShell(
          libraryTab: const LibraryScreen(),
          playlistsTab: const PlaylistsScreen(),
          importerTab: const ImporterScreen(),
          settingsTab: const SettingsScreen(
            backupSection: Card(
              key: Key('custom_backup_slot'),
              child: ListTile(
                title: Text('Backup AGENT-5 conectado'),
              ),
            ),
          ),
          miniPlayer: const MiniPlayerBar(),
        );

        await pumpAtViewport(tester, viewport.size, wrapWithScope(shell));

        expect(find.byKey(const Key('mini_player_bar')), findsOneWidget);

        if (viewport.size == const Size(640, 360)) {
          expect(find.byType(NavigationRail), findsOneWidget);
          expect(find.byKey(const Key('darkether_bottom_dock')), findsNothing);
        } else if (viewport.size == const Size(393, 873)) {
          expect(find.byKey(const Key('darkether_bottom_dock')), findsOneWidget);
          expect(find.byType(NavigationBar), findsNothing);
          // Verify dock tab items keep >= 48dp touch targets.
          for (final tab in DarkEtherTab.values) {
            final itemSize =
                tester.getSize(find.byKey(Key('darkether_dock_item_${tab.name}')));
            expect(itemSize.width, greaterThanOrEqualTo(48));
            expect(itemSize.height, greaterThanOrEqualTo(48));
          }
          expect(
            find.byKey(const Key('library_offline_counter_pill')),
            findsOneWidget,
          );
          expect(find.text('3 pistas · Offline'), findsOneWidget);
          expect(
            find.text('Buscar canciones, artistas o estilos...'),
            findsOneWidget,
          );
        } else {
          expect(find.byType(NavigationRail), findsNothing);
          expect(find.byKey(const Key('darkether_bottom_dock')), findsNothing);
        }

        // Switch to Playlists tab.
        await tester.tap(find.byIcon(Icons.queue_music_outlined));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Night Drive Violet'), findsOneWidget);
        if (viewport.size == const Size(393, 873)) {
          expect(
            find.byKey(const Key('playlist_card_menu_backdrop')),
            findsOneWidget,
          );
        }
        expect(tester.takeException(), isNull);

        // Switch to Importer tab.
        await tester.tap(find.byIcon(Icons.download_for_offline_outlined));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Extraer audio'), findsOneWidget);
        expect(find.text('Actualizar motor yt-dlp'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Switch to Settings tab.
        await tester.tap(find.byIcon(Icons.tune_outlined));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const Key('custom_backup_slot')), findsOneWidget);
        expect(find.text('Guía Xiaomi HyperOS & HyperIsland'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets(
          'PlaylistDetailScreen renders ReorderableListView with 0 overflow on ${viewport.name}',
          (tester) async {
        await pumpAtViewport(
          tester,
          viewport.size,
          wrapWithScope(PlaylistDetailScreen(playlist: seededPlaylist)),
        );

        expect(find.byType(ReorderableListView), findsOneWidget);
        expect(find.text('Night Drive Violet'), findsAtLeastNWidgets(1));
        final playFinder = find.byKey(const Key('playlist_header_play_button'));
        final shuffleFinder =
            find.byKey(const Key('playlist_header_shuffle_button'));
        expect(playFinder, findsOneWidget);
        expect(shuffleFinder, findsOneWidget);
        expect(find.text('Pistas'), findsNothing);
        expect(
          tester.getTopLeft(playFinder).dy,
          closeTo(tester.getTopLeft(shuffleFinder).dy, 1.0),
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('MiniPlayerBar horizontal swipe skips next and previous tracks',
        (tester) async {
      await pumpAtViewport(
        tester,
        const Size(393, 873),
        wrapWithScope(
          const Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: MiniPlayerBar(),
            ),
          ),
        ),
      );

      await tester.fling(
        find.byKey(const Key('mini_player_bar')),
        const Offset(-220, 0),
        900,
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(audioController.skipNextCalls, 1);

      await tester.fling(
        find.byKey(const Key('mini_player_bar')),
        const Offset(220, 0),
        900,
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(audioController.skipPreviousCalls, 1);
    });

    testWidgets('SettingsScreen marks Xiaomi HyperOS battery guide as verified',
        (tester) async {
      await pumpAtViewport(
        tester,
        const Size(393, 873),
        wrapWithScope(const Scaffold(body: SettingsScreen())),
      );

      expect(find.text('Pendiente'), findsOneWidget);
      final verifyBtn = find.text('Marcar como configurado');
      await tester.dragUntilVisible(
        verifyBtn,
        find.byType(ListView),
        const Offset(0, -250),
      );
      await tester.pump();
      await tester.tap(verifyBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      // Scroll back to top of Settings card to verify the status badge flipped.
      await tester.drag(find.byType(ListView), const Offset(0, 600));
      await tester.pump();
      expect(find.text('Verificado'), findsOneWidget);

      // Scroll to the bottom brand card to verify the OTA patch version label.
      final otaLabel = find.text('DarkEther v1.0.1+2 · Patch 1 (Artwork Sync Fix)');
      await tester.dragUntilVisible(
        otaLabel,
        find.byType(ListView),
        const Offset(0, -300),
      );
      await tester.pump();
      expect(otaLabel, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('DarkEtherResponsive.modeFor ignores keyboard inset when classifying layout', () {
      // Portrait 393x873 with status bar + soft keyboard shrinks body height
      // below compactHeightThreshold (520), yet stays portraitStandard.
      expect(
        DarkEtherResponsive.modeFor(
          const BoxConstraints(maxWidth: 393, maxHeight: 497),
          bottomInset: 340,
        ),
        DarkEtherLayoutMode.portraitStandard,
      );

      // Genuine Xiaomi floating window (280x440, no keyboard) stays compact.
      expect(
        DarkEtherResponsive.modeFor(
          const BoxConstraints(maxWidth: 280, maxHeight: 440),
          bottomInset: 0,
        ),
        DarkEtherLayoutMode.floatingCompact,
      );

      // Genuine horizontal split-screen (640x360, no keyboard) stays landscape.
      expect(
        DarkEtherResponsive.modeFor(
          const BoxConstraints(maxWidth: 640, maxHeight: 360),
          bottomInset: 0,
        ),
        DarkEtherLayoutMode.splitLandscape,
      );
    });

    testWidgets(
      'DarkEtherShell preserves TextField focus and hides/restores dock when soft keyboard opens and closes',
      (tester) async {
        final viewInsetsNotifier = ValueNotifier<EdgeInsets>(EdgeInsets.zero);
        addTearDown(viewInsetsNotifier.dispose);

        final shell = DarkEtherShell(
          libraryTab: const LibraryScreen(),
          playlistsTab: const PlaylistsScreen(),
          importerTab: const ImporterScreen(),
          settingsTab: const SettingsScreen(),
          miniPlayer: const MiniPlayerBar(),
        );

        await pumpAtViewport(
          tester,
          const Size(393, 873),
          wrapWithScope(
            ValueListenableBuilder<EdgeInsets>(
              valueListenable: viewInsetsNotifier,
              builder: (context, insets, child) {
                return MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    // Simulate HyperOS status bar + soft keyboard dropping
                    // available height below 520px (873 - 36 - 340 = 497).
                    padding: const EdgeInsets.only(top: 36),
                    viewInsets: insets,
                  ),
                  child: child!,
                );
              },
              child: shell,
            ),
          ),
        );

        expect(find.byKey(const Key('darkether_bottom_dock')), findsOneWidget);
        expect(find.byKey(const Key('mini_player_bar')), findsOneWidget);

        // 1. Focus LibraryScreen search TextField and open soft keyboard.
        final libraryField = find.byType(TextField).first;
        await tester.tap(libraryField);
        await tester.pump();

        EditableText libraryEditable() => tester.widget<EditableText>(
              find.descendant(
                of: libraryField,
                matching: find.byType(EditableText),
              ),
            );
        expect(libraryEditable().focusNode.hasPrimaryFocus, isTrue);

        // Simulate Android IME opening with 340px bottom inset.
        viewInsetsNotifier.value = const EdgeInsets.only(bottom: 340);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // Focus stays intact, dock & mini-player hide cleanly, 0 overflow.
        expect(libraryEditable().focusNode.hasPrimaryFocus, isTrue);
        expect(find.byKey(const Key('darkether_bottom_dock')), findsNothing);
        expect(find.byKey(const Key('mini_player_bar')), findsNothing);
        expect(tester.takeException(), isNull);

        // Enter text while keyboard is open without losing focus.
        await tester.enterText(libraryField, 'Synthwave');
        await tester.pump();
        expect(libraryEditable().focusNode.hasPrimaryFocus, isTrue);
        expect(find.text('Synthwave'), findsAtLeastNWidgets(1));
        expect(tester.takeException(), isNull);

        // Close soft keyboard -> dock & mini-player reappear cleanly.
        viewInsetsNotifier.value = EdgeInsets.zero;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(const Key('darkether_bottom_dock')), findsOneWidget);
        expect(find.byKey(const Key('mini_player_bar')), findsOneWidget);

        // 2. Switch to ImporterScreen, focus URL TextField and open keyboard.
        await tester.tap(find.byIcon(Icons.download_for_offline_outlined));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        final urlField = find.byType(TextField).first;
        await tester.tap(urlField);
        await tester.pump();

        EditableText urlEditable() => tester.widget<EditableText>(
              find.descendant(
                of: urlField,
                matching: find.byType(EditableText),
              ),
            );
        expect(urlEditable().focusNode.hasPrimaryFocus, isTrue);

        viewInsetsNotifier.value = const EdgeInsets.only(bottom: 340);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(urlEditable().focusNode.hasPrimaryFocus, isTrue);
        expect(find.byKey(const Key('darkether_bottom_dock')), findsNothing);
        expect(tester.takeException(), isNull);

        const sampleUrl = 'https://youtu.be/dQw4w9WgXcQ';
        await tester.enterText(urlField, sampleUrl);
        await tester.pump();
        expect(urlEditable().focusNode.hasPrimaryFocus, isTrue);
        expect(find.text(sampleUrl), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Close keyboard again -> dock reappears cleanly.
        viewInsetsNotifier.value = EdgeInsets.zero;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(const Key('darkether_bottom_dock')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'FullScreenPlayerScreen keeps artwork PageView synced across keyboard insets and multi-window resizes',
      (tester) async {
        final queueWithArt = <Track>[
          tracks[0].copyWith(relativeArtworkPath: 'artwork/trk-1.jpg'),
          tracks[1].copyWith(relativeArtworkPath: 'artwork/trk-2.jpg'),
          tracks[2].copyWith(relativeArtworkPath: 'artwork/trk-3.jpg'),
        ];
        final localAudio = FakeDarkEtherAudioController(
          initialQueue: queueWithArt,
          initialTrack: queueWithArt[0],
          initiallyPlaying: true,
        );
        addTearDown(localAudio.dispose);

        final viewInsetsNotifier = ValueNotifier<EdgeInsets>(EdgeInsets.zero);
        addTearDown(viewInsetsNotifier.dispose);

        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(393, 873);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              mediaPathResolverProvider.overrideWithValue(pathResolver),
              libraryRepositoryProvider.overrideWithValue(
                InMemoryLibraryRepository(queueWithArt),
              ),
              playlistRepositoryProvider.overrideWithValue(playlistRepo),
              audioEngineControllerProvider.overrideWithValue(localAudio),
              extractorGatewayProvider.overrideWithValue(extractorGateway),
            ],
            child: MaterialApp(
              theme: DarkEtherTheme.dark(),
              home: ValueListenableBuilder<EdgeInsets>(
                valueListenable: viewInsetsNotifier,
                builder: (context, insets, child) {
                  return MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      padding: const EdgeInsets.only(top: 36),
                      viewInsets: insets,
                    ),
                    child: child!,
                  );
                },
                child: const FullScreenPlayerScreen(),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        double currentPagerPage() {
          final pageView = tester.widget<PageView>(find.byType(PageView));
          return pageView.controller!.page!;
        }

        // Starts at index 0 (Track A).
        expect(currentPagerPage(), closeTo(0.0, 0.01));
        expect(find.text(queueWithArt[0].title), findsAtLeastNWidgets(1));

        // 1. Advance to index 1 (Track B) and verify artwork corresponds to Track B.
        await tester.tap(find.byKey(const Key('player_next_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(localAudio.skipNextCalls, 1);
        expect(localAudio.skipPreviousCalls, 0);
        expect(currentPagerPage(), closeTo(1.0, 0.01));
        expect(find.text(queueWithArt[1].title), findsAtLeastNWidgets(1));
        expect(
          tester
              .widgetList<DarkEtherArtwork>(find.byType(DarkEtherArtwork))
              .any((art) => art.relativePath == 'artwork/trk-2.jpg'),
          isTrue,
        );

        // 2. Simulate soft keyboard opening from TrackEditorSheet (bottom=340) & closing.
        viewInsetsNotifier.value = const EdgeInsets.only(bottom: 340);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(currentPagerPage(), closeTo(1.0, 0.01));
        expect(localAudio.skipPreviousCalls, 0);
        expect(tester.takeException(), isNull);

        viewInsetsNotifier.value = EdgeInsets.zero;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(currentPagerPage(), closeTo(1.0, 0.01));
        expect(localAudio.skipPreviousCalls, 0);
        expect(tester.takeException(), isNull);

        // 3. Simulate real Xiaomi multi-window resize: 393x873 -> 280x440 -> 393x873.
        tester.view.physicalSize = const Size(280, 440);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(currentPagerPage(), closeTo(1.0, 0.01));
        expect(find.text(queueWithArt[1].title), findsAtLeastNWidgets(1));
        expect(localAudio.skipPreviousCalls, 0);
        expect(tester.takeException(), isNull);

        tester.view.physicalSize = const Size(393, 873);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(currentPagerPage(), closeTo(1.0, 0.01));
        expect(find.text(queueWithArt[1].title), findsAtLeastNWidgets(1));
        expect(localAudio.skipPreviousCalls, 0);
        expect(tester.takeException(), isNull);

        // 4. Advance to next track -> cleanly reaches index 2 (Track C) with zero desync.
        await tester.tap(find.byKey(const Key('player_next_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(localAudio.skipNextCalls, 2);
        expect(localAudio.skipPreviousCalls, 0);
        expect(currentPagerPage(), closeTo(2.0, 0.01));
        expect(find.text(queueWithArt[2].title), findsAtLeastNWidgets(1));
        expect(
          tester
              .widgetList<DarkEtherArtwork>(find.byType(DarkEtherArtwork))
              .any((art) => art.relativePath == 'artwork/trk-3.jpg'),
          isTrue,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Controlled animations pause on !isPlaying and background AppLifecycleState', () {
    testWidgets(
        'EtherAuraBackground & PlayingEqualizerIndicator pause on pause and lifecycle change',
        (tester) async {
      final auraKey = GlobalKey<EtherAuraBackgroundState>();
      final eqKey = GlobalKey<PlayingEqualizerIndicatorState>();

      Widget buildScene({required bool isPlaying}) {
        return MaterialApp(
          theme: DarkEtherTheme.dark(),
          home: Scaffold(
            body: EtherAuraBackground(
              key: auraKey,
              isPlaying: isPlaying,
              child: Center(
                child: PlayingEqualizerIndicator(
                  key: eqKey,
                  isPlaying: isPlaying,
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildScene(isPlaying: true));
      await tester.pump(const Duration(milliseconds: 50));
      expect(auraKey.currentState!.isAnimating, isTrue);
      expect(eqKey.currentState!.isAnimating, isTrue);

      // Simulate backgrounding on HyperOS -> animations stop immediately.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(auraKey.currentState!.isAnimating, isFalse);
      expect(eqKey.currentState!.isAnimating, isFalse);

      // Returning to foreground while still playing -> resumes smoothly.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(auraKey.currentState!.isAnimating, isTrue);
      expect(eqKey.currentState!.isAnimating, isTrue);

      // Pausing audio playback -> animations stop immediately.
      await tester.pumpWidget(buildScene(isPlaying: false));
      await tester.pump();
      expect(auraKey.currentState!.isAnimating, isFalse);
      expect(eqKey.currentState!.isAnimating, isFalse);
    });
  });

  group('SQLite Playlists CRUD, relative cover persistence & track reorder', () {
    test(
        'imports local gallery cover to relative path and persists track reorder in SQLite',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('darkether_pl_db_');
      final externalDir =
          await Directory.systemTemp.createTemp('darkether_cover_src_');
      final pathResolver = MediaPathResolver.fromRoot(tempDir);
      await pathResolver.ensureDirectories();

      final database = DarkEtherDatabase(
        databaseFactory: databaseFactoryFfi,
        overridePath: p.join(tempDir.path, 'darkether.db'),
      );
      await database.open();

      addTearDown(() async {
        await database.close();
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        if (externalDir.existsSync()) await externalDir.delete(recursive: true);
      });

      final tracks = _sampleTracks();
      for (final track in tracks) {
        await database.upsertTrack(track);
      }

      final seededPlaylist = Playlist(
        id: 'pl-night',
        name: 'Night Drive Violet',
        category: 'Noche',
        styleTag: 'Synthwave',
        createdAt: DateTime.utc(2026, 12, 18),
        updatedAt: DateTime.utc(2026, 12, 18),
      );
      await database.upsertPlaylist(seededPlaylist);
      for (var i = 0; i < tracks.length; i++) {
        await database.addTrackToPlaylist(
          playlistId: seededPlaylist.id,
          trackId: tracks[i].id,
          position: i,
        );
      }

      final fakeCover = File(p.join(externalDir.path, 'cover_art.jpg'));
      await fakeCover.writeAsBytes(const <int>[0xFF, 0xD8, 0xFF, 0xD9]);

      final container = ProviderContainer(
        overrides: [
          mediaPathResolverProvider.overrideWithValue(pathResolver),
          darkEtherDatabaseProvider.overrideWithValue(database),
          playlistCoverPickerProvider.overrideWithValue(
            FakePlaylistCoverPicker(fakeCover.path),
          ),
        ],
      );
      addTearDown(container.dispose);

      final created = await container
          .read(playlistsProvider.notifier)
          .createPlaylist(
            name: 'Gym Dark Phonk',
            description: 'Entrenamiento intenso',
            category: 'Gym',
            styleTag: 'Phonk',
            sourceCoverFilePath: fakeCover.path,
          );

      expect(created.relativeCoverPath, isNotNull);
      expect(
        MediaPathResolver.isValidRelativePath(created.relativeCoverPath!),
        isTrue,
      );
      expect(created.relativeCoverPath!.startsWith('artwork/'), isTrue);
      expect(
        pathResolver.resolveFile(created.relativeCoverPath!).existsSync(),
        isTrue,
      );

      final initialTracks = await container.read(
        playlistTracksProvider(seededPlaylist.id).future,
      );
      expect(
        initialTracks.map((t) => t.id).toList(),
        <String>['trk-1', 'trk-2', 'trk-3'],
      );

      await container
          .read(playlistTracksProvider(seededPlaylist.id).notifier)
          .reorderTracks(0, 3);

      final reloadedFromDb =
          await database.getTracksForPlaylist(seededPlaylist.id);
      expect(
        reloadedFromDb.map((t) => t.id).toList(),
        <String>['trk-2', 'trk-3', 'trk-1'],
      );
    });
  });
}
