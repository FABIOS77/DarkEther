import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/library/presentation/settings_screen.dart';
import 'package:darkether/features/player/application/player_providers.dart';

class _FakeHyperIslandGateway implements HyperIslandGateway {
  _FakeHyperIslandGateway({
    required this.deviceInfo,
  });

  final HyperIslandDeviceInfo deviceInfo;
  final List<Map<String, Object?>> updates = <Map<String, Object?>>[];
  int dismissCalls = 0;

  @override
  Future<HyperIslandDeviceInfo> detectDevice() async => deviceInfo;

  @override
  Future<bool> updatePlaybackIsland({
    String? trackId,
    required String title,
    required String artist,
    required bool isPlaying,
    required int progressPercent,
    String? artworkPath,
    String? accentHex,
  }) async {
    updates.add(<String, Object?>{
      'trackId': trackId,
      'title': title,
      'artist': artist,
      'isPlaying': isPlaying,
      'progressPercent': progressPercent,
      'artworkPath': artworkPath,
      'accentHex': accentHex,
    });
    return true;
  }

  @override
  Future<void> dismissPlaybackIsland() async {
    dismissCalls += 1;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(MethodChannelHyperIslandGateway.channelName);

  group('MethodChannelHyperIslandGateway', () {
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('parses Xiaomi HyperOS info and forwards island update/dismiss calls',
        () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'isXiaomiHyperOs') {
          return <String, Object?>{
            'isXiaomi': true,
            'isHyperOs': true,
            'isFocusSupported': true,
            'manufacturer': 'Xiaomi',
            'brand': 'POCO',
            'model': '24069PC21G',
            'hyperOsVersion': 'OS4.0.104.0',
          };
        }
        if (call.method == 'updatePlaybackIsland') {
          return true;
        }
        if (call.method == 'dismissPlaybackIsland') {
          return true;
        }
        return null;
      });

      const gateway = MethodChannelHyperIslandGateway();
      final info = await gateway.detectDevice();
      expect(info.isXiaomi, isTrue);
      expect(info.isHyperOs, isTrue);
      expect(info.isFocusSupported, isTrue);
      expect(info.hyperOsVersion, 'OS4.0.104.0');

      final posted = await gateway.updatePlaybackIsland(
        trackId: 'trk-1',
        title: 'Obsidian Wave',
        artist: 'DarkEther',
        isPlaying: true,
        progressPercent: 48,
        artworkPath: '/tmp/art.jpg',
        accentHex: '#8B3DFF',
      );
      expect(posted, isTrue);

      await gateway.dismissPlaybackIsland();
      expect(calls.map((c) => c.method).toList(), <String>[
        'isXiaomiHyperOs',
        'updatePlaybackIsland',
        'dismissPlaybackIsland',
      ]);
    });

    test('fails safely without throwing when native plugin is absent', () async {
      const gateway = MethodChannelHyperIslandGateway();
      final info = await gateway.detectDevice();
      expect(info, HyperIslandDeviceInfo.unsupported);
      expect(
        await gateway.updatePlaybackIsland(
          trackId: 'trk-1',
          title: 'Track',
          artist: 'Artist',
          isPlaying: true,
          progressPercent: 10,
        ),
        isFalse,
      );
      await gateway.dismissPlaybackIsland();
    });
  });

  group('HyperIslandPlaybackSync & Settings Toggle', () {
    late Directory tempDir;
    late MediaPathResolver pathResolver;

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = Directory.systemTemp.createTempSync('darkether_hi_sync_');
      pathResolver = MediaPathResolver.fromRoot(tempDir);
      pathResolver.audioDir.createSync(recursive: true);
      pathResolver.artworkDir.createSync(recursive: true);
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('defaults enabled on Xiaomi, only emits on track or play/pause changes, and dismisses when disabled',
        () async {
      final now = DateTime.utc(2026, 12, 19, 0, 0, 0);
      final gateway = _FakeHyperIslandGateway(
        deviceInfo: const HyperIslandDeviceInfo(
          isXiaomi: true,
          isHyperOs: true,
          isFocusSupported: true,
          hyperOsVersion: 'OS4.0.1.0',
        ),
      );
      final sync = HyperIslandPlaybackSync(
        gateway: gateway,
        pathResolver: pathResolver,
      );
      await sync.initialize();
      expect(sync.isEnabled, isTrue);

      final track1 = Track(
        id: 'trk-hi-1',
        title: 'Ether Pulse',
        artist: 'DarkEther',
        durationMs: 100000,
        relativeAudioPath: 'audio/trk-hi-1.m4a',
        createdAt: now,
      );
      final track2 = Track(
        id: 'trk-hi-2',
        title: 'Obsidian Echo',
        artist: 'DarkEther',
        durationMs: 120000,
        relativeAudioPath: 'audio/trk-hi-2.m4a',
        createdAt: now,
      );

      sync.onPlaybackUpdated(
        track: track1,
        isPlaying: true,
        position: const Duration(seconds: 10),
        duration: const Duration(seconds: 100),
        accentColor: DarkEtherPalette.primaryViolet,
      );
      await Future<void>.delayed(Duration.zero);
      expect(gateway.updates, hasLength(1));
      expect(gateway.updates.first['trackId'], 'trk-hi-1');
      expect(gateway.updates.first['isPlaying'], isTrue);
      expect(gateway.updates.first['accentHex'], '#8B3DFF');

      // Progress ticks without track or play/pause change -> MUST NOT re-post.
      sync.onPlaybackUpdated(
        track: track1,
        isPlaying: true,
        position: const Duration(seconds: 25),
        duration: const Duration(seconds: 100),
        accentColor: DarkEtherPalette.primaryViolet,
      );
      sync.onPlaybackUpdated(
        track: track1,
        isPlaying: true,
        position: const Duration(seconds: 50),
        duration: const Duration(seconds: 100),
        accentColor: DarkEtherPalette.neonViolet,
      );
      await Future<void>.delayed(Duration.zero);
      expect(gateway.updates, hasLength(1));

      // Pause transition -> emits immediately.
      sync.onPlaybackUpdated(
        track: track1,
        isPlaying: false,
        position: const Duration(seconds: 52),
        duration: const Duration(seconds: 100),
        accentColor: DarkEtherPalette.primaryViolet,
      );
      await Future<void>.delayed(Duration.zero);
      expect(gateway.updates, hasLength(2));
      expect(gateway.updates.last['isPlaying'], isFalse);

      // Track change -> emits immediately.
      sync.onPlaybackUpdated(
        track: track2,
        isPlaying: true,
        position: Duration.zero,
        duration: const Duration(seconds: 120),
        accentColor: DarkEtherPalette.primaryViolet,
      );
      await Future<void>.delayed(Duration.zero);
      expect(gateway.updates, hasLength(3));
      expect(gateway.updates.last['trackId'], 'trk-hi-2');

      // Disabling immediately dismisses the island.
      await sync.setEnabled(false);
      expect(gateway.dismissCalls, 1);
    });

    testWidgets('SettingsScreen toggles Xiaomi HyperIsland experimental preference',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 873));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final gateway = _FakeHyperIslandGateway(
        deviceInfo: const HyperIslandDeviceInfo(
          isXiaomi: true,
          isHyperOs: true,
          isFocusSupported: true,
          hyperOsVersion: 'OS4.0.2.0',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            hyperIslandGatewayProvider.overrideWithValue(gateway),
          ],
          child: MaterialApp(
            theme: DarkEtherTheme.dark(),
            home: const Scaffold(body: SettingsScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Xiaomi HyperIsland experimental (Focus API)'),
        findsOneWidget,
      );
      expect(find.text('OS4.0.2.0'), findsOneWidget);

      final toggleFinder = find.byKey(const Key('hyperisland_focus_toggle'));
      expect(tester.widget<Switch>(toggleFinder).value, isTrue);

      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();

      expect(tester.widget<Switch>(toggleFinder).value, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(HyperIslandPlaybackSync.enabledPrefKey), isFalse);
    });
  });
}
