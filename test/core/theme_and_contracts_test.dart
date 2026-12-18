import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';

void main() {
  group('DarkEtherTheme', () {
    test('exposes exact DarkEtherColors tokens in ThemeExtension', () {
      final theme = DarkEtherTheme.dark();
      final colors = theme.extension<DarkEtherColors>();

      expect(theme.useMaterial3, isTrue);
      expect(theme.brightness, Brightness.dark);
      expect(colors, isNotNull);

      expect(colors!.obsidianBg, const Color(0xFF0B0A0F));
      expect(colors.surfaceDark, const Color(0xFF14121B));
      expect(colors.surfaceElevated, const Color(0xFF1E1A29));
      expect(colors.surfaceBorder, const Color(0xFF2E2640));
      expect(colors.primaryViolet, const Color(0xFF8B3DFF));
      expect(colors.deepViolet, const Color(0xFF5B1FA6));
      expect(colors.neonViolet, const Color(0xFFC77DFF));
      expect(colors.etherGlow, const Color(0xFFE0AAFF));
      expect(colors.textPrimary, const Color(0xFFF4F1FA));
      expect(colors.textSecondary, const Color(0xFFA59BB8));

      final modified = colors.copyWith(primaryViolet: const Color(0xFFFFFFFF));
      expect(modified.primaryViolet, const Color(0xFFFFFFFF));
      expect(colors.lerp(modified, 1.0).primaryViolet, const Color(0xFFFFFFFF));
    });
  });

  group('Core Contracts & DTOs', () {
    test('ExtractorChannels and DTO round-trip match master plan contract', () {
      expect(ExtractorChannels.methods, 'com.darkether.app/extractor/methods');
      expect(
        ExtractorChannels.progress,
        'com.darkether.app/extractor/progress',
      );

      final progress = ExtractionProgress.fromMap(<Object?, Object?>{
        'taskId': 'task-99',
        'progress': 1.4,
        'stage': 'converting',
        'etaSeconds': 4,
        'message': 'Remuxing M4A',
      });
      expect(progress.progress, 1.0);
      expect(progress.stage, ExtractionStage.converting);
      expect(ExtractionProgress.fromMap(progress.toMap()), progress);

      const dto = ExtractedTrackDto(
        filePath: '/tmp/extracted.m4a',
        title: 'Dark Horizon',
        artist: 'EtherLab',
        durationMs: 198000,
        artworkPath: '/tmp/cover.jpg',
        sourcePlatform: 'youtube',
        sourceUrl: 'https://youtube.com/watch?v=example',
      );
      expect(ExtractedTrackDto.fromMap(dto.toMap()), dto);
    });

    test('DarkEtherPlaybackState and repeat modes behave deterministically', () {
      expect(
        DarkEtherRepeatMode.values,
        <DarkEtherRepeatMode>[
          DarkEtherRepeatMode.off,
          DarkEtherRepeatMode.one,
          DarkEtherRepeatMode.all,
        ],
      );

      final updated = DarkEtherPlaybackState.initial.copyWith(
        isPlaying: true,
        processingState: DarkEtherProcessingState.ready,
        position: const Duration(seconds: 30),
        duration: const Duration(minutes: 3),
        queueIndex: 0,
      );
      expect(updated.isPlaying, isTrue);
      expect(updated.processingState, DarkEtherProcessingState.ready);
      expect(updated.duration, const Duration(minutes: 3));
    });

    test('BackupManifest serializes and deserializes v1 contract', () {
      final manifest = BackupManifest(
        appVersion: '1.0.0+1',
        exportedAt: DateTime.utc(2026, 12, 18, 21, 0, 0),
        sha256Db: 'abc123def456',
        trackCount: 42,
        playlistCount: 5,
      );

      final json = manifest.toJson();
      expect(json['schemaVersion'], 1);
      expect(BackupManifest.fromJson(json), manifest);
    });
  });
}
