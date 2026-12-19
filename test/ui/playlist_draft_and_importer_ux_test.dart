import 'dart:io';

import 'package:flutter/material.dart';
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
import 'package:darkether/features/importer/application/importer_providers.dart';
import 'package:darkether/features/importer/data/local_audio_importer.dart';
import 'package:darkether/features/importer/presentation/importer_screen.dart';
import 'package:darkether/features/library/application/library_providers.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';
import 'package:darkether/features/playlists/presentation/playlist_editor_sheet.dart';

import 'fakes/ui_test_fakes.dart';

class _SuccessfulMockExtractorGateway extends FakeExtractorGateway {
  _SuccessfulMockExtractorGateway({required this.audioSourceBytes});

  final List<int> audioSourceBytes;

  @override
  Future<ExtractedTrackDto> extractFromUrl({
    required String url,
    required String outputDir,
    String format = 'm4a',
  }) async {
    final outFile = File(p.join(outputDir, 'extracted.$format'));
    outFile.parent.createSync(recursive: true);
    outFile.writeAsBytesSync(audioSourceBytes);
    return ExtractedTrackDto(
      filePath: outFile.path,
      title: 'TikTok Synth Gem',
      artist: 'Ether Creator',
      durationMs: 24000,
      sourcePlatform: 'tiktok',
      sourceUrl: url,
    );
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('PlaylistDraftNotifier persistence', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    test('persists create-playlist draft in SharedPreferences and restores on restart',
        () async {
      final container1 = ProviderContainer();
      addTearDown(container1.dispose);

      await container1.read(playlistDraftProvider.notifier).ensureLoaded();
      await container1.read(playlistDraftProvider.notifier).update(
            name: 'HyperOS Night Mix',
            description: 'Bajos profundos para ruta nocturna',
            category: 'Noche',
            styleTag: 'Phonk',
            localCoverPath: '/tmp/cover_night.jpg',
          );

      // Simulate app restart with a fresh ProviderContainer reading same SharedPreferences.
      final container2 = ProviderContainer();
      addTearDown(container2.dispose);

      final restored =
          await container2.read(playlistDraftProvider.notifier).ensureLoaded();
      expect(restored.name, 'HyperOS Night Mix');
      expect(restored.description, 'Bajos profundos para ruta nocturna');
      expect(restored.category, 'Noche');
      expect(restored.styleTag, 'Phonk');
      expect(restored.localCoverPath, '/tmp/cover_night.jpg');
      expect(restored.hasContent, isTrue);

      await container2.read(playlistDraftProvider.notifier).clear();
      expect(container2.read(playlistDraftProvider).isEmpty, isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PlaylistDraftNotifier.storageKey), isNull);
    });
  });

  group('PlaylistEditorSheet draft UX (Create vs Edit)', () {
    late Directory tempDir;
    late MediaPathResolver pathResolver;
    late InMemoryPlaylistRepository playlistRepo;

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = Directory.systemTemp.createTempSync('darkether_draft_ui_');
      pathResolver = MediaPathResolver.fromRoot(tempDir);
      pathResolver.audioDir.createSync(recursive: true);
      pathResolver.artworkDir.createSync(recursive: true);
      playlistRepo = InMemoryPlaylistRepository(libraryTracks: const <Track>[]);
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets(
      'restores create draft on reopen, supports Limpiar, clears on save, and never overwrites Edit mode',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(393, 873));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final existing = Playlist(
          id: 'pl-existing',
          name: 'Original Playlist',
          description: 'Original Desc',
          category: 'Focus',
          styleTag: 'Lo-Fi',
          createdAt: DateTime.utc(2026, 12, 18),
          updatedAt: DateTime.utc(2026, 12, 18),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              mediaPathResolverProvider.overrideWithValue(pathResolver),
              playlistRepositoryProvider.overrideWithValue(playlistRepo),
            ],
            child: MaterialApp(
              theme: DarkEtherTheme.dark(),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Column(
                    children: <Widget>[
                      ElevatedButton(
                        onPressed: () => PlaylistEditorSheet.show(context),
                        child: const Text('Open Create'),
                      ),
                      ElevatedButton(
                        onPressed: () => PlaylistEditorSheet.show(
                          context,
                          initialPlaylist: existing,
                        ),
                        child: const Text('Open Edit'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        // 1. Open Create modal, type draft, close without saving.
        await tester.tap(find.text('Open Create'));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextFormField, 'Nombre de la playlist'),
          'Gym Phonk Borrador',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Categoría'),
          'Gym',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Cancelar'));
        await tester.pumpAndSettle();

        // 2. Open Edit mode -> must show existing playlist and NOT show Limpiar or overwrite draft.
        await tester.tap(find.text('Open Edit'));
        await tester.pumpAndSettle();
        expect(find.text('Original Playlist'), findsOneWidget);
        expect(find.byKey(const Key('clear_playlist_draft_button')), findsNothing);
        await tester.tap(find.text('Cancelar'));
        await tester.pumpAndSettle();

        // 3. Reopen Create modal -> draft is restored automatically!
        await tester.tap(find.text('Open Create'));
        await tester.pumpAndSettle();
        expect(find.text('Gym Phonk Borrador'), findsOneWidget);
        expect(find.text('Gym'), findsOneWidget);
        expect(
          find.byKey(const Key('clear_playlist_draft_button')),
          findsOneWidget,
        );

        // 4. Tap "Limpiar" -> clears form fields and hides button.
        await tester.tap(find.byKey(const Key('clear_playlist_draft_button')));
        await tester.pumpAndSettle();
        expect(find.text('Gym Phonk Borrador'), findsNothing);
        expect(find.byKey(const Key('clear_playlist_draft_button')), findsNothing);

        // 5. Type new playlist and save -> draft cleared on reopen.
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Nombre de la playlist'),
          'Playlist Definitiva',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Crear'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Create'));
        await tester.pumpAndSettle();
        expect(find.text('Playlist Definitiva'), findsNothing);
      },
    );
  });

  group('ImporterScreen UX hierarchy, auto-scroll, and quick-play', () {
    late Directory tempDir;
    late MediaPathResolver pathResolver;
    late FakeDarkEtherAudioController audioController;
    late _SuccessfulMockExtractorGateway extractorGateway;

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = Directory.systemTemp.createTempSync('darkether_importer_ux_');
      pathResolver = MediaPathResolver.fromRoot(tempDir);
      pathResolver.audioDir.createSync(recursive: true);
      pathResolver.artworkDir.createSync(recursive: true);
      audioController = FakeDarkEtherAudioController();
      extractorGateway = _SuccessfulMockExtractorGateway(
        audioSourceBytes: <int>[1, 2, 3, 4],
      );
    });

    tearDown(() async {
      await audioController.dispose();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets(
      'places extraction queue above yt-dlp card and shows quick-play action when completed',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(393, 873));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final libraryRepo = InMemoryLibraryRepository(const <Track>[]);
        final playlistRepo = InMemoryPlaylistRepository(
          libraryTracks: const <Track>[],
        );

        final database = DarkEtherDatabase(
          databaseFactory: databaseFactoryFfi,
          overridePath: p.join(tempDir.path, DarkEtherDatabase.databaseFileName),
        );

        final fakeImporter = _InMemorySuccessAudioImporter(
          extractorGateway: extractorGateway,
          database: database,
          pathResolver: pathResolver,
        );

        Track? activeTrack;
        final trackSub = audioController.currentTrackStream.listen((track) {
          activeTrack = track;
        });
        addTearDown(trackSub.cancel);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              mediaPathResolverProvider.overrideWithValue(pathResolver),
              darkEtherDatabaseProvider.overrideWithValue(database),
              libraryRepositoryProvider.overrideWithValue(libraryRepo),
              playlistRepositoryProvider.overrideWithValue(playlistRepo),
              audioEngineControllerProvider.overrideWithValue(audioController),
              extractorGatewayProvider.overrideWithValue(extractorGateway),
              localAudioImporterProvider.overrideWithValue(fakeImporter),
            ],
            child: MaterialApp(
              theme: DarkEtherTheme.dark(),
              home: const Scaffold(body: ImporterScreen()),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Verify queue card appears strictly ABOVE yt-dlp engine card.
        final queueFinder = find.byKey(const Key('importer_extraction_queue_card'));
        final ytDlpFinder = find.byKey(const Key('importer_ytdlp_engine_card'));

        expect(queueFinder, findsOneWidget);
        expect(ytDlpFinder, findsOneWidget);
        expect(
          tester.getTopLeft(queueFinder).dy,
          lessThan(tester.getTopLeft(ytDlpFinder).dy),
        );

        // Submit a vt.tiktok.com link and verify auto-scroll + quick-play!
        await tester.enterText(
          find.byType(TextField).first,
          'https://vt.tiktok.com/ZSMdemo123/',
        );
        await tester.pump();

        await tester.tap(find.text('Extraer audio'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text('TikTok Synth Gem'), findsOneWidget);
        expect(find.text('Reproducir'), findsOneWidget);

        await tester.ensureVisible(find.text('Reproducir'));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Reproducir'));
        await tester.pump();

        expect(activeTrack?.title, 'TikTok Synth Gem');
      },
    );
  });
}

/// FakeAsync-safe importer override avoiding real Isolate/SQLite FFI calls
/// inside widget tests while exercising the full `ImporterQueueNotifier` flow.
class _InMemorySuccessAudioImporter extends LocalAudioImporter {
  _InMemorySuccessAudioImporter({
    required super.extractorGateway,
    required super.database,
    required super.pathResolver,
  });

  @override
  Future<Track> importFromUrl({
    required String url,
    String format = 'm4a',
    String? playlistId,
    String category = '',
    String genre = '',
    String? taskId,
  }) async {
    return Track(
      id: 'trk-ux-1',
      title: 'TikTok Synth Gem',
      artist: 'Ether Creator',
      genre: genre,
      category: category,
      durationMs: 24000,
      relativeAudioPath: 'audio/trk-ux-1.$format',
      sourceType: TrackSourceType.tiktok,
      createdAt: DateTime.utc(2026, 12, 18, 21),
    );
  }
}
