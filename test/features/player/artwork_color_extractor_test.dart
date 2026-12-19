import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/player/data/artwork_color_extractor.dart';

Track _trackWithArtwork(String id, {String? artwork}) => Track(
      id: id,
      title: 'Track $id',
      relativeAudioPath: 'audio/$id.m4a',
      relativeArtworkPath: artwork,
      createdAt: DateTime.utc(2026, 12, 18),
    );

void main() {
  late Directory tempDir;
  late MediaPathResolver pathResolver;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('darkether_color_test_');
    pathResolver = MediaPathResolver.fromRoot(tempDir);
    await pathResolver.ensureDirectories();
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('ArtworkColorExtractor', () {
    test('falls back to etherViolet (#8B3DFF) when track has no artwork', () async {
      var loaderCalls = 0;
      final extractor = ArtworkColorExtractor(
        pathResolver: pathResolver,
        colorSchemeLoader: (_) async {
          loaderCalls++;
          return ColorScheme.fromSeed(seedColor: Colors.teal);
        },
      );

      final color = await extractor.extractDominantColor(
        _trackWithArtwork('no-art'),
      );

      expect(color, DarkEtherPalette.primaryViolet);
      expect(color, const Color(0xFF8B3DFF));
      expect(loaderCalls, 0);
      expect(extractor.getCachedColor('no-art'), DarkEtherPalette.primaryViolet);
    });

    test('falls back to etherViolet when artwork file does not exist on disk', () async {
      var loaderCalls = 0;
      final extractor = ArtworkColorExtractor(
        pathResolver: pathResolver,
        colorSchemeLoader: (_) async {
          loaderCalls++;
          return ColorScheme.fromSeed(seedColor: Colors.orange);
        },
      );

      final color = await extractor.extractDominantColor(
        _trackWithArtwork('missing-file', artwork: 'artwork/missing.jpg'),
      );

      expect(color, DarkEtherPalette.primaryViolet);
      expect(loaderCalls, 0);
    });

    test('extracts dominant color via ColorScheme loader and caches by trackId', () async {
      final artFile = pathResolver.resolveFile('artwork/cover1.jpg');
      await artFile.writeAsBytes(<int>[1, 2, 3, 4]);

      const expectedAccent = Color(0xFF00D1FF);
      var loaderCalls = 0;
      final extractor = ArtworkColorExtractor(
        pathResolver: pathResolver,
        colorSchemeLoader: (provider) async {
          loaderCalls++;
          expect(provider, isA<ResizeImage>());
          return ColorScheme.fromSeed(
            seedColor: expectedAccent,
            brightness: Brightness.dark,
          ).copyWith(primary: expectedAccent);
        },
      );

      final track = _trackWithArtwork('t1', artwork: 'artwork/cover1.jpg');

      final first = await extractor.extractDominantColor(track);
      final second = await extractor.extractDominantColor(track);

      expect(first, expectedAccent);
      expect(second, expectedAccent);
      expect(loaderCalls, 1);
      expect(extractor.getCachedColor('t1'), expectedAccent);

      // Changing relativeArtworkPath invalidates previous cache entry automatically.
      final artFile2 = pathResolver.resolveFile('artwork/cover2.jpg');
      await artFile2.writeAsBytes(<int>[5, 6, 7, 8]);
      final updatedTrack = track.copyWith(relativeArtworkPath: 'artwork/cover2.jpg');
      final third = await extractor.extractDominantColor(updatedTrack);
      expect(third, expectedAccent);
      expect(loaderCalls, 2);
    });

    test('falls back to etherViolet gracefully when image decoding throws', () async {
      final artFile = pathResolver.resolveFile('artwork/corrupt.jpg');
      await artFile.writeAsBytes(<int>[0, 0, 0]);

      final extractor = ArtworkColorExtractor(
        pathResolver: pathResolver,
        colorSchemeLoader: (_) async {
          throw StateError('Corrupt image bytes');
        },
      );

      final color = await extractor.extractDominantColor(
        _trackWithArtwork('corrupt', artwork: 'artwork/corrupt.jpg'),
      );

      expect(color, DarkEtherPalette.primaryViolet);
    });

    test('deduplicates concurrent in-flight extractions for the same trackId', () async {
      final artFile = pathResolver.resolveFile('artwork/concurrent.jpg');
      await artFile.writeAsBytes(<int>[9, 9, 9]);

      var loaderCalls = 0;
      const accent = Color(0xFFFF4D8D);
      final extractor = ArtworkColorExtractor(
        pathResolver: pathResolver,
        colorSchemeLoader: (_) async {
          loaderCalls++;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return ColorScheme.fromSeed(
            seedColor: accent,
            brightness: Brightness.dark,
          ).copyWith(primary: accent);
        },
      );

      final track = _trackWithArtwork('t-conc', artwork: 'artwork/concurrent.jpg');
      final results = await Future.wait<Color>(<Future<Color>>[
        extractor.extractDominantColor(track),
        extractor.extractDominantColor(track),
        extractor.extractDominantColor(track),
      ]);

      expect(results, <Color>[accent, accent, accent]);
      expect(loaderCalls, 1);
    });
  });
}
