import 'dart:math' as math;

import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/models/track.dart';

/// Pure, deterministic playback queue manager supporting non-destructive
/// shuffle, repeat modes (`off`, `one`, `all`), reordering, and auto-play
/// queue extension.
class PlaybackQueueManager {
  PlaybackQueueManager({math.Random? random})
      : _random = random ?? math.Random();

  final math.Random _random;

  List<Track> _originalQueue = <Track>[];
  List<Track> _activeQueue = <Track>[];
  int? _currentIndex;
  bool _shuffleEnabled = false;

  /// Unmodifiable view of the original, unshuffled queue order.
  List<Track> get originalQueue => List<Track>.unmodifiable(_originalQueue);

  /// Unmodifiable view of the active playback queue (shuffled if enabled).
  List<Track> get activeQueue => List<Track>.unmodifiable(_activeQueue);

  /// Active index inside [activeQueue], or `null` when empty.
  int? get currentIndex => _currentIndex;

  /// Whether non-destructive shuffle mode is currently enabled.
  bool get shuffleEnabled => _shuffleEnabled;

  /// Currently selected [Track], or `null` when the queue is empty.
  Track? get currentTrack {
    final idx = _currentIndex;
    if (idx == null || idx < 0 || idx >= _activeQueue.length) {
      return null;
    }
    return _activeQueue[idx];
  }

  /// Replaces the queue with [tracks] and selects [initialTrack].
  ///
  /// If [tracks] is empty or omits [initialTrack], [initialTrack] is included.
  /// When shuffle is currently enabled, [initialTrack] is placed first while
  /// remaining tracks are shuffled non-destructively and [_originalQueue]
  /// preserves the caller's original order.
  int setQueue(Track initialTrack, List<Track> tracks) {
    final normalized = tracks.isEmpty
        ? <Track>[initialTrack]
        : List<Track>.from(tracks);

    if (!normalized.any((track) => track.id == initialTrack.id)) {
      normalized.insert(0, initialTrack);
    }

    _originalQueue = List<Track>.from(normalized);

    if (_shuffleEnabled && normalized.length > 1) {
      final anchorIndex =
          normalized.indexWhere((track) => track.id == initialTrack.id);
      final anchor = normalized[anchorIndex];
      final rest = <Track>[
        ...normalized.sublist(0, anchorIndex),
        ...normalized.sublist(anchorIndex + 1),
      ]..shuffle(_random);
      _activeQueue = <Track>[anchor, ...rest];
      _currentIndex = 0;
    } else {
      _activeQueue = List<Track>.from(normalized);
      _currentIndex =
          _activeQueue.indexWhere((track) => track.id == initialTrack.id);
    }

    return _currentIndex!;
  }

  /// Updates [currentIndex] safely when the player advances or jumps to [index].
  void syncCurrentIndex(int? index) {
    if (_activeQueue.isEmpty || index == null) {
      _currentIndex = _activeQueue.isEmpty ? null : _currentIndex;
      return;
    }
    if (index >= 0 && index < _activeQueue.length) {
      _currentIndex = index;
    }
  }

  /// Enables or disables non-destructive shuffle mode.
  ///
  /// When enabling shuffle, the currently playing track is pinned at index `0`
  /// and all remaining tracks are shuffled while [_originalQueue] remains
  /// untouched. When disabling shuffle, [_originalQueue] is restored verbatim
  /// and [currentIndex] points back to the currently playing track.
  void setShuffleEnabled(bool enabled) {
    if (_shuffleEnabled == enabled) return;
    _shuffleEnabled = enabled;

    if (_activeQueue.isEmpty) {
      _currentIndex = null;
      return;
    }

    final activeTrack = currentTrack;
    if (enabled) {
      if (_originalQueue.length <= 1) {
        _activeQueue = List<Track>.from(_originalQueue);
        _currentIndex = _activeQueue.isEmpty ? null : 0;
        return;
      }

      final anchor = activeTrack ?? _originalQueue.first;
      final anchorIdx =
          _originalQueue.indexWhere((track) => track.id == anchor.id);
      final rest = <Track>[
        ..._originalQueue.sublist(0, anchorIdx),
        ..._originalQueue.sublist(anchorIdx + 1),
      ]..shuffle(_random);

      _activeQueue = <Track>[anchor, ...rest];
      _currentIndex = 0;
    } else {
      _activeQueue = List<Track>.from(_originalQueue);
      if (activeTrack != null) {
        final restoredIdx =
            _activeQueue.indexWhere((track) => track.id == activeTrack.id);
        _currentIndex = restoredIdx >= 0 ? restoredIdx : 0;
      } else {
        _currentIndex = _activeQueue.isEmpty ? null : 0;
      }
    }
  }

  /// Reorders an item in [activeQueue] from [oldIndex] to [newIndex].
  ///
  /// When shuffle is disabled, [_originalQueue] is updated identically.
  /// Returns `true` if a reorder actually occurred.
  bool reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 ||
        oldIndex >= _activeQueue.length ||
        newIndex < 0 ||
        newIndex >= _activeQueue.length ||
        oldIndex == newIndex) {
      return false;
    }

    final moved = _activeQueue.removeAt(oldIndex);
    _activeQueue.insert(newIndex, moved);

    if (!_shuffleEnabled) {
      final originalMoved = _originalQueue.removeAt(oldIndex);
      _originalQueue.insert(newIndex, originalMoved);
    }

    final current = _currentIndex;
    if (current != null) {
      if (current == oldIndex) {
        _currentIndex = newIndex;
      } else if (oldIndex < current && newIndex >= current) {
        _currentIndex = current - 1;
      } else if (oldIndex > current && newIndex <= current) {
        _currentIndex = current + 1;
      }
    }

    return true;
  }

  /// Replaces metadata for [updated] in both [_originalQueue] and [_activeQueue].
  ({bool updatedInQueue, bool updatedCurrent}) updateTrack(Track updated) {
    var updatedInQueue = false;
    for (var i = 0; i < _originalQueue.length; i++) {
      if (_originalQueue[i].id == updated.id) {
        _originalQueue[i] = updated;
        updatedInQueue = true;
      }
    }
    for (var i = 0; i < _activeQueue.length; i++) {
      if (_activeQueue[i].id == updated.id) {
        _activeQueue[i] = updated;
        updatedInQueue = true;
      }
    }
    final isCurrent = currentTrack?.id == updated.id;
    return (updatedInQueue: updatedInQueue, updatedCurrent: isCurrent);
  }

  /// Removes [trackId] from both queues, preserving valid [currentIndex].
  ({bool wasInQueue, bool wasCurrent, int? removedActiveIndex}) removeTrack(
    String trackId,
  ) {
    final activeIdx = _activeQueue.indexWhere((track) => track.id == trackId);
    final originalRemoved = _originalQueue.any((track) => track.id == trackId);
    _originalQueue.removeWhere((track) => track.id == trackId);

    if (activeIdx < 0) {
      return (
        wasInQueue: originalRemoved,
        wasCurrent: false,
        removedActiveIndex: null,
      );
    }

    final current = _currentIndex;
    final wasCurrent = current != null && current == activeIdx;
    _activeQueue.removeAt(activeIdx);

    if (_activeQueue.isEmpty) {
      _currentIndex = null;
    } else if (current != null) {
      if (activeIdx < current) {
        _currentIndex = current - 1;
      } else if (activeIdx == current) {
        _currentIndex = current.clamp(0, _activeQueue.length - 1);
      }
    }

    return (
      wasInQueue: true,
      wasCurrent: wasCurrent,
      removedActiveIndex: activeIdx,
    );
  }

  /// Appends [tracks] (typically from smart auto-play) to both [_originalQueue]
  /// and [_activeQueue], skipping any track IDs already present.
  ///
  /// Returns the newly appended tracks in the order they were added to
  /// [activeQueue].
  List<Track> appendUnique(List<Track> tracks) {
    if (tracks.isEmpty) return const <Track>[];

    final existingIds = _activeQueue.map((track) => track.id).toSet();
    final unique = <Track>[];
    for (final track in tracks) {
      if (existingIds.add(track.id)) {
        unique.add(track);
      }
    }
    if (unique.isEmpty) return const <Track>[];

    _originalQueue.addAll(unique);

    final toAppendActive = List<Track>.from(unique);
    if (_shuffleEnabled && toAppendActive.length > 1) {
      toAppendActive.shuffle(_random);
    }
    _activeQueue.addAll(toAppendActive);
    return List<Track>.unmodifiable(toAppendActive);
  }

  /// Computes the next queue index for a manual skip-next action given [mode].
  ///
  /// Returns `null` if the queue is empty or at the end in [DarkEtherRepeatMode.off].
  int? nextIndex(DarkEtherRepeatMode mode) {
    if (_activeQueue.isEmpty) return null;
    final current = _currentIndex ?? 0;

    if (current + 1 < _activeQueue.length) {
      return current + 1;
    }

    return switch (mode) {
      DarkEtherRepeatMode.all => 0,
      DarkEtherRepeatMode.one => current,
      DarkEtherRepeatMode.off => null,
    };
  }

  /// Computes the previous queue index for a skip-previous action given [mode].
  ///
  /// Returns `null` if the queue is empty.
  int? previousIndex(DarkEtherRepeatMode mode) {
    if (_activeQueue.isEmpty) return null;
    final current = _currentIndex ?? 0;

    if (current > 0) {
      return current - 1;
    }

    return switch (mode) {
      DarkEtherRepeatMode.all => _activeQueue.length - 1,
      DarkEtherRepeatMode.one => current,
      DarkEtherRepeatMode.off => 0,
    };
  }

  /// Clears both queues and resets [currentIndex].
  void clear() {
    _originalQueue = <Track>[];
    _activeQueue = <Track>[];
    _currentIndex = null;
  }
}
