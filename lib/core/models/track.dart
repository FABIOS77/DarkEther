import 'package:flutter/foundation.dart';

/// Origin platform or import source for a locally managed [Track].
enum TrackSourceType {
  youtube('youtube'),
  tiktok('tiktok'),
  localVideo('local_video'),
  localAudio('local_audio');

  const TrackSourceType(this.wireValue);

  /// Stable serialized identifier stored in SQLite and platform channels.
  final String wireValue;

  /// Parses a serialized [wireValue], falling back to [TrackSourceType.localAudio].
  static TrackSourceType fromWireValue(String? value) {
    return switch (value) {
      'youtube' => TrackSourceType.youtube,
      'tiktok' => TrackSourceType.tiktok,
      'local_video' => TrackSourceType.localVideo,
      'local_audio' => TrackSourceType.localAudio,
      _ => TrackSourceType.localAudio,
    };
  }
}

/// Core local audio track entity persisted in SQLite with relative media paths.
@immutable
class Track {
  const Track({
    required this.id,
    required this.title,
    this.artist = '',
    this.album = '',
    this.genre = '',
    this.category = '',
    this.durationMs = 0,
    required this.relativeAudioPath,
    this.relativeArtworkPath,
    this.sourceType = TrackSourceType.localAudio,
    this.isFavorite = false,
    this.playCount = 0,
    required this.createdAt,
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final String genre;
  final String category;
  final int durationMs;

  /// Relative path under `darkether_media/` (e.g. `audio/<id>.m4a`).
  final String relativeAudioPath;

  /// Optional relative path under `darkether_media/` (e.g. `artwork/<id>.jpg`).
  final String? relativeArtworkPath;

  final TrackSourceType sourceType;
  final bool isFavorite;
  final int playCount;
  final DateTime createdAt;

  Duration get duration => Duration(milliseconds: durationMs);

  Track copyWith({
    String? id,
    String? title,
    String? artist,
    String? album,
    String? genre,
    String? category,
    int? durationMs,
    String? relativeAudioPath,
    String? relativeArtworkPath,
    bool clearArtworkPath = false,
    TrackSourceType? sourceType,
    bool? isFavorite,
    int? playCount,
    DateTime? createdAt,
  }) {
    return Track(
      id: id ?? this.id,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      genre: genre ?? this.genre,
      category: category ?? this.category,
      durationMs: durationMs ?? this.durationMs,
      relativeAudioPath: relativeAudioPath ?? this.relativeAudioPath,
      relativeArtworkPath: clearArtworkPath
          ? null
          : (relativeArtworkPath ?? this.relativeArtworkPath),
      sourceType: sourceType ?? this.sourceType,
      isFavorite: isFavorite ?? this.isFavorite,
      playCount: playCount ?? this.playCount,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  /// Serializes this track to a SQLite row map.
  Map<String, Object?> toMap() {
    return <String, Object?>{
      'id': id,
      'title': title,
      'artist': artist,
      'album': album,
      'genre': genre,
      'category': category,
      'duration_ms': durationMs,
      'relative_audio_path': relativeAudioPath,
      'relative_artwork_path': relativeArtworkPath,
      'source_type': sourceType.wireValue,
      'is_favorite': isFavorite ? 1 : 0,
      'play_count': playCount,
      'created_at': createdAt.toUtc().millisecondsSinceEpoch,
    };
  }

  /// Reconstructs a [Track] from a SQLite row map.
  factory Track.fromMap(Map<String, Object?> map) {
    return Track(
      id: map['id']! as String,
      title: map['title']! as String,
      artist: (map['artist'] as String?) ?? '',
      album: (map['album'] as String?) ?? '',
      genre: (map['genre'] as String?) ?? '',
      category: (map['category'] as String?) ?? '',
      durationMs: (map['duration_ms'] as int?) ?? 0,
      relativeAudioPath: map['relative_audio_path']! as String,
      relativeArtworkPath: map['relative_artwork_path'] as String?,
      sourceType: TrackSourceType.fromWireValue(map['source_type'] as String?),
      isFavorite: ((map['is_favorite'] as int?) ?? 0) != 0,
      playCount: (map['play_count'] as int?) ?? 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (map['created_at'] as int?) ?? 0,
        isUtc: true,
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Track &&
        other.id == id &&
        other.title == title &&
        other.artist == artist &&
        other.album == album &&
        other.genre == genre &&
        other.category == category &&
        other.durationMs == durationMs &&
        other.relativeAudioPath == relativeAudioPath &&
        other.relativeArtworkPath == relativeArtworkPath &&
        other.sourceType == sourceType &&
        other.isFavorite == isFavorite &&
        other.playCount == playCount &&
        other.createdAt.toUtc().millisecondsSinceEpoch ==
            createdAt.toUtc().millisecondsSinceEpoch;
  }

  @override
  int get hashCode => Object.hash(
        id,
        title,
        artist,
        album,
        genre,
        category,
        durationMs,
        relativeAudioPath,
        relativeArtworkPath,
        sourceType,
        isFavorite,
        playCount,
        createdAt.toUtc().millisecondsSinceEpoch,
      );
}
