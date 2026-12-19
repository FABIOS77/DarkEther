import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/importer/importer.dart';
import 'package:darkether/features/importer/presentation/importer_screen.dart';
import 'package:darkether/features/library/application/library_providers.dart';
import 'package:darkether/features/player/application/player_providers.dart';
import 'package:darkether/features/player/presentation/full_screen_player_screen.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';
import 'package:darkether/features/playlists/presentation/playlists_screen.dart';
import 'package:darkether/shared/widgets/ether_reactive_artwork_frame.dart';

import 'fakes/ui_test_fakes.dart';

const List<({String name, Size size})> _xiaomiViewports =
    <({String name, Size size})>[
  (name: 'Xiaomi estándar (393x873)', size: Size(393, 873)),
  (name: 'Ventana flotante (280x440)', size: Size(280, 440)),
  (name: 'Split landscape (640x360)', size: Size(640, 360)),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('EtherReactiveArtworkFrame lifecycle & rhythm curve', () {
    testWidgets('pauses AnimationController on !isPlaying and background AppLifecycleState',
        (tester) async {
      final frameKey = GlobalKey<EtherReactiveArtworkFrameState>();

      Widget buildFrame({required bool isPlaying}) {
        return MaterialApp(
          theme: DarkEtherTheme.dark(),
          home: Scaffold(
            body: Center(
              child: EtherReactiveArtworkFrame(
                key: frameKey,
                isPlaying: isPlaying,
                dominantColor: DarkEtherPalette.primaryViolet,
                position: const Duration(seconds: 24),
                duration: const Duration(minutes: 3),
                envelope: const <double>[0.2, 0.8, 0.5, 0.9],
                child: const SizedBox(width: 120, height: 120),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildFrame(isPlaying: true));
      await tester.pump(const Duration(milliseconds: 50));
      expect(frameKey.currentState!.isAnimating, isTrue);

      // Pause when playback pauses
      await tester.pumpWidget(buildFrame(isPlaying: false));
      await tester.pump();
      expect(frameKey.currentState!.isAnimating, isFalse);

      // Resume playback
      await tester.pumpWidget(buildFrame(isPlaying: true));
      await tester.pump();
      expect(frameKey.currentState!.isAnimating, isTrue);

      // Pause when app goes to background
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(frameKey.currentState!.isAnimating, isFalse);

      // Resume when app returns to foreground
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(frameKey.currentState!.isAnimating, isTrue);
    });

    test('computeEnergyAt interpolates real envelope and stays serene on fallback',
        () {
      final realLow = EtherReactiveArtworkFrame.computeEnergyAt(
        envelope: const <double>[0.1, 0.9],
        position: Duration.zero,
        duration: const Duration(seconds: 100),
        phase: 0.0,
      );
      final realHigh = EtherReactiveArtworkFrame.computeEnergyAt(
        envelope: const <double>[0.1, 0.9],
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 100),
        phase: 0.0,
      );
      expect(realHigh, greaterThan(realLow));

      // Pending/empty envelope fallback remains gently alive (0.22..0.52).
      final serene = EtherReactiveArtworkFrame.computeEnergyAt(
        envelope: const <double>[],
        position: const Duration(milliseconds: 4250),
        duration: const Duration(minutes: 3),
        phase: 0.35,
      );
      expect(serene, inInclusiveRange(0.22, 0.52));
    });

    test('smoothEnergy applies musical attack (0.24) / smooth release (0.08) and fluid rotation (7.2s->3.6s)',
        () {
      final afterAttack = EtherReactiveArtworkFrame.smoothEnergy(
        current: 0.0,
        target: 1.0,
        dtSeconds: 1.0 / 60.0,
      );
      final afterRelease = EtherReactiveArtworkFrame.smoothEnergy(
        current: 1.0,
        target: 0.0,
        dtSeconds: 1.0 / 60.0,
      );
      expect(afterAttack, closeTo(0.24, 0.002));
      expect(1.0 - afterRelease, closeTo(0.08, 0.002));
      expect(afterAttack, greaterThan(1.0 - afterRelease));
      expect(EtherReactiveArtworkFrameState.haloBlurStyle, BlurStyle.outer);

      // Fluid rotation period: 7.2s calm/pending -> 3.6s high sustained energy.
      expect(
        EtherReactiveArtworkFrame.rotationPeriodSeconds(
          sustainedEnergy: 0.9,
          hasEnvelope: false,
        ),
        closeTo(7.2, 0.001),
      );
      expect(
        EtherReactiveArtworkFrame.rotationPeriodSeconds(
          sustainedEnergy: 0.0,
          hasEnvelope: true,
        ),
        closeTo(7.2, 0.001),
      );
      expect(
        EtherReactiveArtworkFrame.rotationPeriodSeconds(
          sustainedEnergy: 1.0,
          hasEnvelope: true,
        ),
        closeTo(3.6, 0.001),
      );
    });

    testWidgets('clips child artwork with concentric anti-aliased ClipRRect, outerGlowSpace and smooths energy',
        (tester) async {
      final frameKey = GlobalKey<EtherReactiveArtworkFrameState>();
      const outerRadius = 20.0;
      final expectedGlowSpace =
          EtherReactiveArtworkFrame.outerGlowSpaceFor(compact: false);
      final expectedInset = EtherReactiveArtworkFrame.computeInset(
        EtherReactiveArtworkFrame.maxBorderWidth(compact: false),
      );
      final expectedInnerRadius = EtherReactiveArtworkFrame.computeInnerRadius(
        outerRadius,
        expectedInset,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: DarkEtherTheme.dark(),
          home: Scaffold(
            body: Center(
              child: EtherReactiveArtworkFrame(
                key: frameKey,
                isPlaying: true,
                dominantColor: DarkEtherPalette.primaryViolet,
                position: const Duration(seconds: 50),
                duration: const Duration(seconds: 100),
                envelope: List<double>.filled(120, 1.0),
                borderRadius: outerRadius,
                child: const SizedBox(width: 140, height: 140),
              ),
            ),
          ),
        ),
      );

      final glowPadding = tester.widget<Padding>(
        find.byKey(const Key('ether_reactive_artwork_glow_space')),
      );
      expect(glowPadding.padding, EdgeInsets.all(expectedGlowSpace));
      expect(expectedGlowSpace, 8.0);
      expect(EtherReactiveArtworkFrame.outerGlowSpaceFor(compact: true), 3.0);

      final paddingWidget = tester.widget<Padding>(
        find.byKey(const Key('ether_reactive_artwork_padding')),
      );
      expect(paddingWidget.padding, EdgeInsets.all(expectedInset));

      final clipWidget = tester.widget<ClipRRect>(
        find.byKey(const Key('ether_reactive_artwork_clip')),
      );
      expect(clipWidget.clipBehavior, Clip.antiAlias);
      expect(clipWidget.borderRadius, BorderRadius.circular(expectedInnerRadius));

      // Pump a single 16ms frame -> energy rises smoothly (not jumping straight to 1.0).
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      final energyEarly = frameKey.currentState!.smoothedEnergy;
      expect(energyEarly, greaterThan(0.10));
      expect(energyEarly, lessThan(0.65));

      // Pump additional frames -> energy climbs gradually while rotation advances smoothly.
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(frameKey.currentState!.smoothedEnergy, greaterThan(energyEarly));
      expect(frameKey.currentState!.rotationRadians, greaterThan(0.0));
      expect(frameKey.currentState!.rotationRadians, lessThan(0.50));
    });
  });

  group('AudioEnvelopeAnalyzer caching & CBR fallback', () {
    const channel = MethodChannel(ExtractorChannels.methods);
    late Directory tempDir;
    late MediaPathResolver pathResolver;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('darkether_env_test_');
      pathResolver = MediaPathResolver.fromRoot(tempDir);
      pathResolver.audioDir.createSync(recursive: true);
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('caches native envelope by trackId and handles empty CBR response',
        () async {
      var nativeCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'analyzeAudioEnvelope') {
          nativeCalls += 1;
          final args = call.arguments as Map<Object?, Object?>;
          final path = args['filePath']! as String;
          if (path.contains('cbr')) return <double>[];
          return List<double>.generate(320, (i) => (i % 10) / 10.0);
        }
        return null;
      });

      final vbrFile = pathResolver.resolveFile('audio/vbr-1.m4a')
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final cbrFile = pathResolver.resolveFile('audio/cbr-1.mp3')
        ..writeAsBytesSync(<int>[4, 5, 6]);
      expect(vbrFile.existsSync(), isTrue);
      expect(cbrFile.existsSync(), isTrue);

      final analyzer = AudioEnvelopeAnalyzer(pathResolver: pathResolver);
      final vbrTrack = Track(
        id: 'vbr-1',
        title: 'VBR Song',
        relativeAudioPath: 'audio/vbr-1.m4a',
        createdAt: DateTime.utc(2026, 12, 18),
      );
      final cbrTrack = Track(
        id: 'cbr-1',
        title: 'CBR Song',
        relativeAudioPath: 'audio/cbr-1.mp3',
        createdAt: DateTime.utc(2026, 12, 18),
      );

      final first = await analyzer.getEnvelope(vbrTrack);
      final second = await analyzer.getEnvelope(vbrTrack);
      expect(first, hasLength(320));
      expect(second, hasLength(320));
      expect(analyzer.getCachedEnvelope(vbrTrack.id), hasLength(320));
      expect(nativeCalls, 1);

      final cbrResult = await analyzer.getEnvelope(cbrTrack);
      expect(cbrResult, isEmpty);
      expect(nativeCalls, 2);
    });
  });

  group('YouTube multi-stage progress & yt-dlp version display', () {
    const methodChannel = MethodChannel(ExtractorChannels.methods);
    const progressChannel = EventChannel(ExtractorChannels.progress);
    const codec = StandardMethodCodec();

    late Directory tempDir;
    late MediaPathResolver pathResolver;
    late DarkEtherDatabase database;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('darkether_yt_prog_');
      pathResolver = MediaPathResolver.fromRoot(tempDir);
      await pathResolver.ensureDirectories();
      database = DarkEtherDatabase(
        databaseFactory: databaseFactoryFfi,
        overridePath: p.join(tempDir.path, DarkEtherDatabase.databaseFileName),
      );
      await database.open();

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(progressChannel.name, (ByteData? message) async {
        final call = codec.decodeMethodCall(message);
        if (call.method == 'listen' || call.method == 'cancel') {
          return codec.encodeSuccessEnvelope(null);
        }
        return null;
      });
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(progressChannel.name, null);
      await database.close();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('tracks multi-stage YouTube progress events and reports yt-dlp version',
        () async {
      final extractCompleter = Completer<Map<String, Object?>>();
      String? capturedTaskId;
      String? capturedOutDir;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (call) async {
        switch (call.method) {
          case 'initEngine':
            return true;
          case 'getYtDlpVersion':
            return '2026.12.18';
          case 'updateYtDlp':
            return YtDlpUpdateResult.updated;
          case 'extractFromUrl':
            final args = call.arguments as Map<Object?, Object?>;
            capturedTaskId = args['taskId'] as String?;
            capturedOutDir = args['outputDir'] as String?;
            return extractCompleter.future;
          default:
            return null;
        }
      });

      final gateway = KotlinExtractorGateway(
        methodChannel: methodChannel,
        progressChannel: progressChannel,
      );

      final container = ProviderContainer(
        overrides: [
          extractorGatewayProvider.overrideWithValue(gateway),
          darkEtherDatabaseProvider.overrideWithValue(database),
          mediaPathResolverProvider.overrideWithValue(pathResolver),
        ],
      );
      addTearDown(container.dispose);

      // Verify version loading on update
      await container.read(ytDlpUpdateProvider.notifier).checkAndUpdate();
      expect(container.read(ytDlpUpdateProvider).installedVersion, '2026.12.18');

      // Start YouTube extraction and emit real multi-stage events
      final enqueueFuture = container.read(importerQueueProvider.notifier).enqueueUrl(
            url: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
          );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(capturedTaskId, isNotNull);

      Future<void> emitStage(String stage, double progress, String message) async {
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
          progressChannel.name,
          codec.encodeSuccessEnvelope(<String, Object?>{
            'taskId': capturedTaskId,
            'progress': progress,
            'stage': stage,
            'message': message,
          }),
          (_) {},
        );
        await Future<void>.delayed(Duration.zero);
      }

      await emitStage('fetching', 0.14, 'Obteniendo metadatos de YouTube...');
      var task = container.read(importerQueueProvider).tasks.single;
      expect(task.status, ImportTaskStatus.fetching);
      expect(task.progress, closeTo(0.14, 0.001));

      await emitStage('downloading', 0.54, 'Descargando audio (55%)...');
      task = container.read(importerQueueProvider).tasks.single;
      expect(task.status, ImportTaskStatus.downloading);
      expect(task.progress, closeTo(0.54, 0.001));

      await emitStage('converting', 0.88, 'Convirtiendo audio...');
      task = container.read(importerQueueProvider).tasks.single;
      expect(task.status, ImportTaskStatus.converting);
      expect(task.progress, closeTo(0.88, 0.001));

      final audioOut = File(p.join(capturedOutDir!, 'yt_track.m4a'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      extractCompleter.complete(<String, Object?>{
        'filePath': audioOut.path,
        'title': 'YouTube Live Progress Track',
        'artist': 'DarkEther',
        'durationMs': 180000,
        'artworkPath': null,
        'sourcePlatform': 'youtube',
        'sourceUrl': 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      });

      final track = await enqueueFuture;
      expect(track, isNotNull);
      expect(track!.title, 'YouTube Live Progress Track');
      expect(
        container.read(importerQueueProvider).tasks.single.status,
        ImportTaskStatus.completed,
      );
    });
  });

  group('Responsive Playlists CTA & FullScreenPlayerScreen reactive border', () {
    late Directory tempDir;
    late MediaPathResolver pathResolver;
    late FakeDarkEtherAudioController audioController;
    late FakeExtractorGateway extractorGateway;

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = Directory.systemTemp.createTempSync('darkether_polish_ui_');
      pathResolver = MediaPathResolver.fromRoot(tempDir);
      pathResolver.audioDir.createSync(recursive: true);
      pathResolver.artworkDir.createSync(recursive: true);

      final track = Track(
        id: 'p-trk-1',
        title: 'Obsidian Resonance',
        artist: 'DarkEther',
        genre: 'Phonk',
        category: 'Night',
        durationMs: 195000,
        relativeAudioPath: 'audio/p-trk-1.m4a',
        createdAt: DateTime.utc(2026, 12, 18),
      );
      audioController = FakeDarkEtherAudioController(
        initialQueue: <Track>[track],
        initialTrack: track,
        initiallyPlaying: true,
      );
      extractorGateway = FakeExtractorGateway();
    });

    tearDown(() async {
      await audioController.dispose();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    for (final viewport in _xiaomiViewports) {
      testWidgets(
          'PlaylistsScreen CTA (>=48dp) & FullScreenPlayerScreen reactive border render cleanly on ${viewport.name}',
          (tester) async {
        await tester.binding.setSurfaceSize(viewport.size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final playlistRepo = InMemoryPlaylistRepository(
          libraryTracks: const <Track>[],
          initialPlaylists: <Playlist>[
            Playlist(
              id: 'pl-1',
              name: 'Midnight Drive',
              category: 'Noche',
              styleTag: 'Synthwave',
              createdAt: DateTime.utc(2026, 12, 18),
              updatedAt: DateTime.utc(2026, 12, 18),
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey<String>('playlists_scope'),
            overrides: [
              mediaPathResolverProvider.overrideWithValue(pathResolver),
              playlistRepositoryProvider.overrideWithValue(playlistRepo),
              audioEngineControllerProvider.overrideWithValue(audioController),
              extractorGatewayProvider.overrideWithValue(extractorGateway),
            ],
            child: MaterialApp(
              theme: DarkEtherTheme.dark(),
              home: const Scaffold(body: PlaylistsScreen()),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        final ctaFinder = find.byKey(const Key('darkether_new_playlist_button'));
        expect(ctaFinder, findsOneWidget);
        final ctaSize = tester.getSize(ctaFinder);
        expect(ctaSize.width, greaterThanOrEqualTo(48));
        expect(ctaSize.height, greaterThanOrEqualTo(48));
        expect(tester.takeException(), isNull);

        if (viewport.size.width >= 340) {
          expect(
            find.text('Colecciones offline por categoría y estilo'),
            findsOneWidget,
          );
        }

        // Now verify FullScreenPlayerScreen with EtherReactiveArtworkFrame active
        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey<String>('player_scope'),
            overrides: [
              mediaPathResolverProvider.overrideWithValue(pathResolver),
              libraryRepositoryProvider.overrideWithValue(
                InMemoryLibraryRepository(const <Track>[]),
              ),
              audioEngineControllerProvider.overrideWithValue(audioController),
              extractorGatewayProvider.overrideWithValue(extractorGateway),
            ],
            child: MaterialApp(
              theme: DarkEtherTheme.dark(),
              home: const FullScreenPlayerScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        expect(find.byType(EtherReactiveArtworkFrame), findsAtLeastNWidgets(1));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('ImporterScreen displays installed yt-dlp version when available',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 873));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const channel = MethodChannel(ExtractorChannels.methods);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getYtDlpVersion') return '2026.12.18';
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final gateway = KotlinExtractorGateway(methodChannel: channel);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mediaPathResolverProvider.overrideWithValue(pathResolver),
            libraryRepositoryProvider.overrideWithValue(
              InMemoryLibraryRepository(const <Track>[]),
            ),
            playlistRepositoryProvider.overrideWithValue(
              InMemoryPlaylistRepository(libraryTracks: const <Track>[]),
            ),
            audioEngineControllerProvider.overrideWithValue(audioController),
            extractorGatewayProvider.overrideWithValue(gateway),
          ],
          child: MaterialApp(
            theme: DarkEtherTheme.dark(),
            home: const Scaffold(body: ImporterScreen()),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.text('Versión instalada: 2026.12.18'), findsOneWidget);
      expect(find.byKey(const Key('ytdlp_version_badge')), findsOneWidget);
    });
  });
}
