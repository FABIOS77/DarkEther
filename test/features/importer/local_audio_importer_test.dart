import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/features/importer/importer.dart';

class _FakeFilePicker implements LocalFilePicker {
  _FakeFilePicker(this.paths);

  final List<String> paths;

  @override
  Future<List<String>> pickSupportedMediaFiles({
    bool allowMultiple = true,
  }) async {
    return paths;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  const methodChannel = MethodChannel(ExtractorChannels.methods);
  const progressChannel = EventChannel(ExtractorChannels.progress);
  const codec = StandardMethodCodec();

  group('LocalAudioImporter & Riverpod Importer Providers', () {
    late Directory tempRoot;
    late Directory externalSourcesDir;
    late MediaPathResolver pathResolver;
    late DarkEtherDatabase database;
    late KotlinExtractorGateway gateway;
    late int idCounter;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('darkether_importer_');
      externalSourcesDir = Directory(p.join(tempRoot.path, 'external_sources'));
      await externalSourcesDir.create(recursive: true);

      pathResolver = MediaPathResolver.fromRoot(tempRoot);
      await pathResolver.ensureDirectories();

      database = DarkEtherDatabase(
        databaseFactory: databaseFactoryFfi,
        overridePath: p.join(tempRoot.path, DarkEtherDatabase.databaseFileName),
      );
      await database.open();

      gateway = KotlinExtractorGateway(
        methodChannel: methodChannel,
        progressChannel: progressChannel,
      );
      idCounter = 0;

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
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    Future<Playlist> seedPlaylist(String id) async {
      final now = DateTime.utc(2026, 12, 18, 18, 0, 0);
      final playlist = Playlist(
        id: id,
        name: 'Obsidian Night',
        category: 'Night Drive',
        styleTag: 'Phonk',
        createdAt: now,
        updatedAt: now,
      );
      await database.upsertPlaylist(playlist);
      return playlist;
    }

    String nextId() => 'trk_${++idCounter}';

    test('imports .mp3/.m4a/.wav/.flac with relative SQLite paths and playlist order',
        () async {
      await seedPlaylist('pl-1');

      final mp3File = File(p.join(externalSourcesDir.path, 'Kordhell - Murder In My Mind.mp3'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      final flacFile = File(p.join(externalSourcesDir.path, 'Midnight_Echoes.flac'))
        ..writeAsBytesSync(<int>[5, 6, 7, 8]);

      final importer = LocalAudioImporter(
        extractorGateway: gateway,
        database: database,
        pathResolver: pathResolver,
        filePicker: _FakeFilePicker(<String>[mp3File.path, flacFile.path]),
        idGenerator: nextId,
        clock: () => DateTime.utc(2026, 12, 18, 18, 10, 0),
      );

      final imported = await importer.pickAndImportFiles(
        playlistId: 'pl-1',
        category: 'Night Drive',
        genre: 'Phonk',
      );

      expect(imported, hasLength(2));

      final first = imported[0];
      expect(first.title, 'Murder In My Mind');
      expect(first.artist, 'Kordhell');
      expect(first.sourceType, TrackSourceType.localAudio);
      expect(first.relativeAudioPath, 'audio/trk_1.mp3');
      expect(MediaPathResolver.isValidRelativePath(first.relativeAudioPath), isTrue);
      expect(pathResolver.resolveFile(first.relativeAudioPath).existsSync(), isTrue);

      final second = imported[1];
      expect(second.title, 'Midnight Echoes');
      expect(second.artist, isEmpty);
      expect(second.relativeAudioPath, 'audio/trk_2.flac');
      expect(pathResolver.resolveFile(second.relativeAudioPath).existsSync(), isTrue);

      final playlistTracks = await database.getTracksForPlaylist('pl-1');
      expect(playlistTracks.map((t) => t.id).toList(), <String>['trk_1', 'trk_2']);
    });

    test('imports local .mp4 video via mocked FFmpeg channel and persists relative paths',
        () async {
      await seedPlaylist('pl-video');

      final mp4Source = File(p.join(externalSourcesDir.path, 'live_session.mp4'))
        ..writeAsBytesSync(<int>[0, 0, 0, 24, 102, 116, 121, 112]);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        expect(call.method, 'extractFromLocalVideo');
        final args = call.arguments as Map<Object?, Object?>;
        final outDir = args['outputDir']! as String;
        final extractedAudio = File(p.join(outDir, 'de_out.m4a'))
          ..writeAsBytesSync(<int>[10, 20, 30, 40]);
        final extractedArt = File(p.join(outDir, 'de_out.jpg'))
          ..writeAsBytesSync(<int>[255, 216, 255, 217]);

        return <String, Object?>{
          'filePath': extractedAudio.path,
          'title': 'Live Session Audio',
          'artist': 'Local Artist',
          'durationMs': 95000,
          'artworkPath': extractedArt.path,
          'sourcePlatform': 'local_video',
          'sourceUrl': null,
        };
      });

      final importer = LocalAudioImporter(
        extractorGateway: gateway,
        database: database,
        pathResolver: pathResolver,
        idGenerator: nextId,
      );

      final track = await importer.importLocalFile(
        sourcePath: mp4Source.path,
        playlistId: 'pl-video',
      );

      expect(track.sourceType, TrackSourceType.localVideo);
      expect(track.title, 'Live Session Audio');
      expect(track.artist, 'Local Artist');
      expect(track.durationMs, 95000);
      expect(track.relativeAudioPath, 'audio/trk_2.m4a');
      expect(track.relativeArtworkPath, 'artwork/trk_2.jpg');
      expect(pathResolver.resolveFile(track.relativeAudioPath).existsSync(), isTrue);
      expect(
        pathResolver.resolveFile(track.relativeArtworkPath!).existsSync(),
        isTrue,
      );

      // Staging folder must be cleaned up after ingestion.
      final stagingDir = Directory(p.join(pathResolver.mediaRootDir.path, '.staging'));
      final remainingStagingEntries = stagingDir.existsSync()
          ? stagingDir.listSync()
          : const <FileSystemEntity>[];
      expect(remainingStagingEntries, isEmpty);

      final stored = await database.getTrackById(track.id);
      expect(stored, isNotNull);
      expect(stored!.relativeAudioPath, 'audio/trk_2.m4a');
      expect(stored.relativeArtworkPath, 'artwork/trk_2.jpg');

      final playlistTracks = await database.getTracksForPlaylist('pl-video');
      expect(playlistTracks.single.id, track.id);
    });

    test('imports valid YouTube URL via mocked MethodChannel and rejects unsupported formats',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        expect(call.method, 'extractFromUrl');
        final args = call.arguments as Map<Object?, Object?>;
        final outDir = args['outputDir']! as String;
        final audio = File(p.join(outDir, 'yt_audio.m4a'))
          ..writeAsBytesSync(<int>[1, 3, 5, 7]);
        final art = File(p.join(outDir, 'yt_audio.jpg'))
          ..writeAsBytesSync(<int>[255, 216, 255, 217]);

        return <String, Object?>{
          'filePath': audio.path,
          'title': 'Obsidian Horizon',
          'artist': 'DarkEther Lab',
          'durationMs': 184000,
          'artworkPath': art.path,
          'sourcePlatform': 'youtube',
          'sourceUrl': args['url'],
        };
      });

      final importer = LocalAudioImporter(
        extractorGateway: gateway,
        database: database,
        pathResolver: pathResolver,
        idGenerator: nextId,
      );

      final track = await importer.importFromUrl(
        url: 'https://www.youtube.com/watch?v=darkether01',
        genre: 'Synthwave',
      );

      expect(track.sourceType, TrackSourceType.youtube);
      expect(track.relativeAudioPath, startsWith('audio/'));
      expect(track.relativeArtworkPath, startsWith('artwork/'));
      expect(pathResolver.resolveFile(track.relativeAudioPath).existsSync(), isTrue);

      final unsupportedFile = File(p.join(externalSourcesDir.path, 'notes.txt'))
        ..writeAsStringSync('not audio');

      await expectLater(
        () => importer.importLocalFile(sourcePath: unsupportedFile.path),
        throwsA(
          isA<ImporterException>()
              .having((e) => e.code, 'code', ImporterErrorCode.unsupportedFormat),
        ),
      );
    });

    test('Riverpod ImporterQueueNotifier and YtDlpUpdateNotifier manage lifecycle cleanly',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        switch (call.method) {
          case 'initEngine':
            return true;
          case 'updateYtDlp':
            return YtDlpUpdateResult.updated;
          case 'extractFromUrl':
            final args = call.arguments as Map<Object?, Object?>;
            final outDir = args['outputDir']! as String;
            final audio = File(p.join(outDir, 'tt_clean.m4a'))
              ..writeAsBytesSync(<int>[9, 8, 7]);
            return <String, Object?>{
              'filePath': audio.path,
              'title': 'Clean TikTok Audio',
              'artist': 'DJ Ether',
              'durationMs': 28000,
              'artworkPath': null,
              'sourcePlatform': 'tiktok',
              'sourceUrl': args['url'],
            };
          case 'cancelTask':
            return true;
          default:
            return null;
        }
      });

      final container = ProviderContainer(
        overrides: [
          extractorGatewayProvider.overrideWithValue(gateway),
          darkEtherDatabaseProvider.overrideWithValue(database),
          mediaPathResolverProvider.overrideWithValue(pathResolver),
        ],
      );
      addTearDown(container.dispose);

      // Verify yt-dlp updater notifier
      final updateResult =
          await container.read(ytDlpUpdateProvider.notifier).checkAndUpdate();
      expect(updateResult, YtDlpUpdateResult.updated);
      expect(
        container.read(ytDlpUpdateProvider).status,
        YtDlpUpdateStatus.updated,
      );

      // Verify URL extraction queue notifier
      final track = await container.read(importerQueueProvider.notifier).enqueueUrl(
            url: 'https://www.tiktok.com/@djether/video/1234567890',
          );

      expect(track, isNotNull);
      expect(track!.sourceType, TrackSourceType.tiktok);
      expect(track.title, 'Clean TikTok Audio');

      final queueState = container.read(importerQueueProvider);
      expect(queueState.engineInitialized, isTrue);
      expect(queueState.tasks, hasLength(1));
      expect(queueState.tasks.single.status, ImportTaskStatus.completed);
      expect(queueState.tasks.single.progress, 1.0);

      // Verify clearing finished tasks works cleanly
      container.read(importerQueueProvider.notifier).clearFinished();
      expect(container.read(importerQueueProvider).tasks, isEmpty);
    });

    test('ImporterQueueNotifier recovers immediately after initEngine/extraction failure',
        () async {
      var initAttempts = 0;
      var extractAttempts = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        switch (call.method) {
          case 'initEngine':
            initAttempts += 1;
            if (initAttempts == 1) {
              throw PlatformException(
                code: 'INIT_FAILED',
                message: 'Transient unpack failure',
              );
            }
            return true;
          case 'extractFromUrl':
            extractAttempts += 1;
            final args = call.arguments as Map<Object?, Object?>;
            final outDir = args['outputDir']! as String;
            final audio = File(p.join(outDir, 'vt_ok.m4a'))
              ..writeAsBytesSync(<int>[4, 5, 6]);
            return <String, Object?>{
              'filePath': audio.path,
              'title': 'Short TikTok Track',
              'artist': 'VT Creator',
              'durationMs': 19000,
              'artworkPath': null,
              'sourcePlatform': 'tiktok',
              'sourceUrl': args['url'],
            };
          default:
            return null;
        }
      });

      final container = ProviderContainer(
        overrides: [
          extractorGatewayProvider.overrideWithValue(gateway),
          darkEtherDatabaseProvider.overrideWithValue(database),
          mediaPathResolverProvider.overrideWithValue(pathResolver),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(importerQueueProvider.notifier);

      // Enqueue two tasks back-to-back: first fails initEngine, second must recover cleanly.
      final firstFuture = notifier.enqueueUrl(
        url: 'https://vt.tiktok.com/ZSMfail1/',
      );
      final secondFuture = notifier.enqueueUrl(
        url: 'https://vt.tiktok.com/ZSMpass2/',
      );

      final results = await Future.wait(<Future<Track?>>[firstFuture, secondFuture]);
      expect(results[0], isNull);
      expect(results[1], isNotNull);
      expect(results[1]!.title, 'Short TikTok Track');
      expect(results[1]!.sourceType, TrackSourceType.tiktok);
      expect(initAttempts, 2);
      expect(extractAttempts, 1);

      final tasks = container.read(importerQueueProvider).tasks;
      expect(tasks, hasLength(2));
      expect(
        tasks.where((t) => t.status == ImportTaskStatus.failed),
        hasLength(1),
      );
      expect(
        tasks.where((t) => t.status == ImportTaskStatus.completed),
        hasLength(1),
      );
      expect(container.read(importerQueueProvider).engineInitialized, isTrue);
    });

    test('pickAndEnqueueFiles releases queue turn after failing mp4 and imports next mp3',
        () async {
      var initEngineCalled = false;
      final mp4Source = File(p.join(externalSourcesDir.path, 'broken_clip.mp4'))
        ..writeAsBytesSync(<int>[0, 1, 2]);
      final mp3Source = File(p.join(externalSourcesDir.path, 'Artist - Good Track.mp3'))
        ..writeAsBytesSync(<int>[7, 8, 9, 10]);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        if (call.method == 'initEngine') {
          initEngineCalled = true;
          return true;
        }
        if (call.method == 'extractFromLocalVideo') {
          throw PlatformException(
            code: 'EXTRACTION_FAILED',
            message: 'Corrupted MP4 container',
          );
        }
        return null;
      });

      final container = ProviderContainer(
        overrides: [
          extractorGatewayProvider.overrideWithValue(gateway),
          darkEtherDatabaseProvider.overrideWithValue(database),
          mediaPathResolverProvider.overrideWithValue(pathResolver),
          localFilePickerProvider.overrideWithValue(
            _FakeFilePicker(<String>[mp4Source.path, mp3Source.path]),
          ),
        ],
      );
      addTearDown(container.dispose);

      final imported = await container
          .read(importerQueueProvider.notifier)
          .pickAndEnqueueFiles();

      expect(initEngineCalled, isFalse);
      expect(imported, hasLength(1));
      expect(imported.single.title, 'Good Track');
      expect(imported.single.artist, 'Artist');

      final tasks = container.read(importerQueueProvider).tasks;
      expect(tasks, hasLength(2));
      expect(
        tasks.where((t) => t.status == ImportTaskStatus.failed),
        hasLength(1),
      );
      expect(
        tasks.where((t) => t.status == ImportTaskStatus.completed),
        hasLength(1),
      );
    });
  });
}
