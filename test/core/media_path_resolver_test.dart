import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:darkether/core/storage/media_path_resolver.dart';

void main() {
  group('MediaPathResolver', () {
    late Directory tempRoot;
    late MediaPathResolver resolver;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('darkether_paths_');
      resolver = MediaPathResolver.fromRoot(tempRoot);
      await resolver.ensureDirectories();
    });

    tearDown(() async {
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('creates darkether_media audio and artwork subdirectories', () {
      expect(resolver.mediaRootDir.existsSync(), isTrue);
      expect(resolver.audioDir.existsSync(), isTrue);
      expect(resolver.artworkDir.existsSync(), isTrue);
    });

    test('builds normalized POSIX relative paths for audio and artwork', () {
      expect(
        resolver.relativeAudioPath('track-001', '.M4A'),
        'audio/track-001.m4a',
      );
      expect(
        resolver.relativeArtworkPath('art-001', extension: '.JPG'),
        'artwork/art-001.jpg',
      );
    });

    test('resolves relative paths and converts back via toRelative', () async {
      final relAudio = resolver.relativeAudioPath('trk_42', 'mp3');
      final resolvedFile = resolver.resolveFile(relAudio);
      await resolvedFile.writeAsBytes(<int>[1, 2, 3, 4]);

      expect(resolvedFile.existsSync(), isTrue);
      expect(
        p.isWithin(resolver.mediaRootDir.path, resolvedFile.path),
        isTrue,
      );
      expect(resolver.toRelative(resolvedFile.path), 'audio/trk_42.mp3');
    });

    test('supports 1:1 cross-device migration via relative paths', () async {
      final deviceBRoot =
          await Directory.systemTemp.createTemp('darkether_device_b_');
      addTearDown(() async {
        if (deviceBRoot.existsSync()) {
          await deviceBRoot.delete(recursive: true);
        }
      });

      final resolverB = MediaPathResolver.fromRoot(deviceBRoot);
      await resolverB.ensureDirectories();

      const storedRelativePath = 'audio/song_abc.flac';
      final fileOnDeviceA = resolver.resolveFile(storedRelativePath);
      final fileOnDeviceB = resolverB.resolveFile(storedRelativePath);

      await fileOnDeviceA.writeAsString('obsidian-audio');
      await fileOnDeviceA.copy(fileOnDeviceB.path);

      expect(fileOnDeviceB.existsSync(), isTrue);
      expect(await fileOnDeviceB.readAsString(), 'obsidian-audio');
      expect(resolverB.toRelative(fileOnDeviceB.path), storedRelativePath);
    });

    test('rejects absolute paths, URI schemes, and traversal segments', () {
      const invalidPaths = <String>[
        '',
        '   ',
        '/data/user/0/com.darkether.darkether/files/audio/1.mp3',
        r'C:\Users\user\Music\track.mp3',
        r'\\server\share\track.mp3',
        'file:///storage/emulated/0/Music/track.mp3',
        '../outside.mp3',
        'audio/../../escape.mp3',
        './audio/track.mp3',
      ];

      for (final invalid in invalidPaths) {
        expect(
          MediaPathResolver.isValidRelativePath(invalid),
          isFalse,
          reason: 'Expected "$invalid" to be rejected',
        );
        expect(
          () => resolver.resolve(invalid),
          throwsArgumentError,
          reason: 'Expected resolve("$invalid") to throw ArgumentError',
        );
      }
    });

    test('toRelative throws for files outside mediaRootDir', () {
      final outsideFile = File(p.join(tempRoot.path, 'outside.m4a'));
      expect(
        () => resolver.toRelative(outsideFile.path),
        throwsArgumentError,
      );
    });
  });
}
