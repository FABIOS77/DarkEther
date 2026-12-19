import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/features/player/domain/playback_queue_manager.dart';

Track _track(String id) => Track(
      id: id,
      title: 'Track $id',
      artist: 'Artist $id',
      genre: 'Synthwave',
      category: 'Night',
      durationMs: 180000,
      relativeAudioPath: 'audio/$id.m4a',
      createdAt: DateTime.utc(2026, 12, 18),
    );

void main() {
  group('PlaybackQueueManager', () {
    test('non-destructive shuffle pins active track and restores exact original order', () {
      final tracks = <Track>[
        _track('t1'),
        _track('t2'),
        _track('t3'),
        _track('t4'),
        _track('t5'),
      ];
      final manager = PlaybackQueueManager(random: math.Random(42));

      final initialIdx = manager.setQueue(tracks[2], tracks);
      expect(initialIdx, 2);
      expect(manager.currentTrack?.id, 't3');
      expect(manager.originalQueue.map((t) => t.id), <String>['t1', 't2', 't3', 't4', 't5']);

      // Enable shuffle: t3 moves to index 0, remaining tracks shuffled, original intact.
      manager.setShuffleEnabled(true);
      expect(manager.shuffleEnabled, isTrue);
      expect(manager.currentIndex, 0);
      expect(manager.currentTrack?.id, 't3');
      expect(manager.activeQueue.first.id, 't3');
      expect(
        manager.activeQueue.map((t) => t.id).toSet(),
        <String>{'t1', 't2', 't3', 't4', 't5'},
      );
      expect(
        manager.originalQueue.map((t) => t.id),
        <String>['t1', 't2', 't3', 't4', 't5'],
      );

      // Disable shuffle: exact original order restored and currentIndex points back to t3 (index 2).
      manager.setShuffleEnabled(false);
      expect(manager.shuffleEnabled, isFalse);
      expect(
        manager.activeQueue.map((t) => t.id),
        <String>['t1', 't2', 't3', 't4', 't5'],
      );
      expect(manager.currentIndex, 2);
      expect(manager.currentTrack?.id, 't3');
    });

    test('computes nextIndex and previousIndex accurately for off, one, and all', () {
      final tracks = <Track>[_track('t1'), _track('t2'), _track('t3')];
      final manager = PlaybackQueueManager();

      // At index 0
      manager.setQueue(tracks[0], tracks);
      expect(manager.previousIndex(DarkEtherRepeatMode.off), 0);
      expect(manager.previousIndex(DarkEtherRepeatMode.one), 0);
      expect(manager.previousIndex(DarkEtherRepeatMode.all), 2);
      expect(manager.nextIndex(DarkEtherRepeatMode.off), 1);

      // At last index (2)
      manager.syncCurrentIndex(2);
      expect(manager.nextIndex(DarkEtherRepeatMode.off), isNull);
      expect(manager.nextIndex(DarkEtherRepeatMode.one), 2);
      expect(manager.nextIndex(DarkEtherRepeatMode.all), 0);
      expect(manager.previousIndex(DarkEtherRepeatMode.off), 1);
    });

    test('reorder updates currentIndex and syncs originalQueue when not shuffled', () {
      final tracks = <Track>[_track('t1'), _track('t2'), _track('t3'), _track('t4')];
      final manager = PlaybackQueueManager();
      manager.setQueue(tracks[1], tracks); // t2 at index 1

      // Move active track t2 from index 1 -> index 3
      expect(manager.reorder(1, 3), isTrue);
      expect(manager.activeQueue.map((t) => t.id), <String>['t1', 't3', 't4', 't2']);
      expect(manager.originalQueue.map((t) => t.id), <String>['t1', 't3', 't4', 't2']);
      expect(manager.currentIndex, 3);
      expect(manager.currentTrack?.id, 't2');

      // Move t4 from index 2 -> index 0 (before active track at 3 -> still 3)
      expect(manager.reorder(2, 0), isTrue);
      expect(manager.activeQueue.map((t) => t.id), <String>['t4', 't1', 't3', 't2']);
      expect(manager.currentIndex, 3);

      // Move t4 from index 0 -> index 3 (passes active track -> active shifts to 2)
      expect(manager.reorder(0, 3), isTrue);
      expect(manager.activeQueue.map((t) => t.id), <String>['t1', 't3', 't2', 't4']);
      expect(manager.currentIndex, 2);
      expect(manager.currentTrack?.id, 't2');
    });

    test('appendUnique skips duplicate track IDs and adds only new items', () {
      final manager = PlaybackQueueManager();
      manager.setQueue(_track('t1'), <Track>[_track('t1'), _track('t2')]);

      final appended = manager.appendUnique(<Track>[
        _track('t2'),
        _track('t3'),
        _track('t3'),
        _track('t4'),
      ]);

      expect(appended.map((t) => t.id), <String>['t3', 't4']);
      expect(manager.activeQueue.map((t) => t.id), <String>['t1', 't2', 't3', 't4']);
    });
  });
}
