import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/features/importer/importer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel(ExtractorChannels.methods);
  const progressChannel = EventChannel(ExtractorChannels.progress);
  const codec = StandardMethodCodec();

  group('KotlinExtractorGateway (MethodChannel + EventChannel)', () {
    late KotlinExtractorGateway gateway;
    late List<MethodCall> recordedCalls;

    setUp(() {
      recordedCalls = <MethodCall>[];
      gateway = KotlinExtractorGateway(
        methodChannel: methodChannel,
        progressChannel: progressChannel,
      );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(progressChannel.name, null);
    });

    test('initEngine invokes native initEngine and returns true', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        recordedCalls.add(call);
        if (call.method == 'initEngine') return true;
        return null;
      });

      final result = await gateway.initEngine();

      expect(result, isTrue);
      expect(recordedCalls.single.method, 'initEngine');
    });

    test('initEngine wraps PlatformException in ImporterException', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        throw PlatformException(
          code: 'INIT_FAILED',
          message: 'Python unpack failed',
        );
      });

      await expectLater(
        () => gateway.initEngine(),
        throwsA(
          isA<ImporterException>()
              .having((e) => e.code, 'code', ImporterErrorCode.initFailed)
              .having((e) => e.message, 'message', contains('Python unpack')),
        ),
      );
    });

    test('updateYtDlp returns contract statuses and falls back to ERROR', () async {
      final responses = <Object?>[
        YtDlpUpdateResult.updated,
        YtDlpUpdateResult.alreadyUpToDate,
        'UNEXPECTED_VALUE',
      ];
      var index = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        if (call.method == 'updateYtDlp') {
          return responses[index++];
        }
        return null;
      });

      expect(await gateway.updateYtDlp(), YtDlpUpdateResult.updated);
      expect(await gateway.updateYtDlp(), YtDlpUpdateResult.alreadyUpToDate);
      expect(await gateway.updateYtDlp(), YtDlpUpdateResult.error);
    });

    test('extractFromUrl succeeds for valid YouTube and TikTok URLs', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        recordedCalls.add(call);
        final args = Map<Object?, Object?>.from(
          call.arguments as Map<Object?, Object?>,
        );
        final url = args['url']! as String;
        final isTikTok = url.contains('tiktok');
        return <String, Object?>{
          'filePath': '/tmp/out/extracted.m4a',
          'title': isTikTok ? 'TikTok Clean Audio' : 'YouTube Synth Mix',
          'artist': isTikTok ? 'CreatorTT' : 'EtherChannel',
          'durationMs': isTikTok ? 31000 : 214000,
          'artworkPath': '/tmp/out/extracted.jpg',
          'sourcePlatform': isTikTok ? 'tiktok' : 'youtube',
          'sourceUrl': url,
        };
      });

      final ytDto = await gateway.extractFromUrl(
        url: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
        outputDir: '/tmp/out',
        format: 'm4a',
        taskId: 'task-yt-1',
      );
      final ttDto = await gateway.extractFromUrl(
        url: 'https://vm.tiktok.com/ZM8example/',
        outputDir: '/tmp/out',
        format: 'M4A',
        taskId: 'task-tt-1',
      );

      expect(ytDto.sourcePlatform, 'youtube');
      expect(ytDto.title, 'YouTube Synth Mix');
      expect(ytDto.artworkPath, '/tmp/out/extracted.jpg');
      expect(ttDto.sourcePlatform, 'tiktok');
      expect(ttDto.durationMs, 31000);

      expect(recordedCalls, hasLength(2));
      expect(recordedCalls[0].method, 'extractFromUrl');
      expect(
        (recordedCalls[0].arguments as Map<Object?, Object?>)['taskId'],
        'task-yt-1',
      );
      expect(
        (recordedCalls[1].arguments as Map<Object?, Object?>)['format'],
        'm4a',
      );
    });

    test('extractFromUrl rejects invalid or unsupported URLs without calling native',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        recordedCalls.add(call);
        return null;
      });

      for (final invalidUrl in <String>[
        'not-a-url',
        'ftp://youtube.com/watch?v=123',
        'https://example.com/audio.mp3',
        'javascript:alert(1)',
      ]) {
        await expectLater(
          () => gateway.extractFromUrl(url: invalidUrl, outputDir: '/tmp/out'),
          throwsA(
            isA<ImporterException>()
                .having((e) => e.code, 'code', ImporterErrorCode.invalidUrl),
          ),
        );
      }

      expect(recordedCalls, isEmpty);
    });

    test('extractFromUrl maps native CANCELLED error and cancelTask returns true',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        recordedCalls.add(call);
        if (call.method == 'extractFromUrl') {
          throw PlatformException(
            code: 'CANCELLED',
            message: 'Extraction cancelled',
            details: 'task-cancel-1',
          );
        }
        if (call.method == 'cancelTask') {
          final args = call.arguments as Map<Object?, Object?>;
          return args['taskId'] == 'task-cancel-1';
        }
        return null;
      });

      await expectLater(
        () => gateway.extractFromUrl(
          url: 'https://youtu.be/abc123',
          outputDir: '/tmp/out',
          taskId: 'task-cancel-1',
        ),
        throwsA(
          isA<ImporterException>()
              .having((e) => e.isCancelled, 'isCancelled', isTrue)
              .having((e) => e.code, 'code', ImporterErrorCode.cancelled),
        ),
      );

      final cancelled = await gateway.cancelTask(taskId: 'task-cancel-1');
      expect(cancelled, isTrue);
      expect(recordedCalls.last.method, 'cancelTask');
    });

    test('extractFromLocalVideo extracts audio from local .mp4 via MethodChannel',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        recordedCalls.add(call);
        expect(call.method, 'extractFromLocalVideo');
        final args = call.arguments as Map<Object?, Object?>;
        expect(args['inputPath'], '/storage/emulated/0/DCIM/clip.mp4');
        expect(args['outputDir'], '/tmp/staging');
        expect(args['format'], 'm4a');
        return <String, Object?>{
          'filePath': '/tmp/staging/de_clip.m4a',
          'title': 'Gallery Concert Clip',
          'artist': '',
          'durationMs': 64500,
          'artworkPath': '/tmp/staging/de_clip.jpg',
          'sourcePlatform': 'local_video',
          'sourceUrl': null,
        };
      });

      final dto = await gateway.extractFromLocalVideo(
        inputPath: '/storage/emulated/0/DCIM/clip.mp4',
        outputDir: '/tmp/staging',
        format: 'm4a',
        taskId: 'video-task-1',
      );

      expect(dto.filePath, '/tmp/staging/de_clip.m4a');
      expect(dto.artworkPath, '/tmp/staging/de_clip.jpg');
      expect(dto.sourcePlatform, 'local_video');
      expect(dto.durationMs, 64500);
    });

    test('progressStream emits parsed ExtractionProgress events from EventChannel',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(progressChannel.name, (ByteData? message) async {
        final call = codec.decodeMethodCall(message);
        if (call.method == 'listen') {
          return codec.encodeSuccessEnvelope(null);
        }
        if (call.method == 'cancel') {
          return codec.encodeSuccessEnvelope(null);
        }
        return null;
      });

      final received = <ExtractionProgress>[];
      final sub = gateway.progressStream.listen(received.add);
      addTearDown(sub.cancel);

      Future<void> emitNativeEvent(Map<String, Object?> payload) async {
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
          progressChannel.name,
          codec.encodeSuccessEnvelope(payload),
          (_) {},
        );
      }

      await emitNativeEvent(<String, Object?>{
        'taskId': 't-live-1',
        'progress': 0.45,
        'stage': 'downloading',
        'etaSeconds': 8,
        'message': 'Downloading audio stream',
      });
      await emitNativeEvent(<String, Object?>{
        'taskId': 't-live-1',
        'progress': 1.0,
        'stage': 'done',
        'etaSeconds': 0,
        'message': 'Extraction complete',
      });

      await Future<void>.delayed(Duration.zero);

      expect(received, hasLength(2));
      expect(received[0].taskId, 't-live-1');
      expect(received[0].stage, ExtractionStage.downloading);
      expect(received[0].progress, 0.45);
      expect(received[0].etaSeconds, 8);
      expect(received[1].stage, ExtractionStage.done);
      expect(received[1].progress, 1.0);
    });
  });
}
