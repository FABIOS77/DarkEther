import 'package:flutter/foundation.dart';

/// User-defined playlist persisted in SQLite with an optional relative cover path.
@immutable
class Playlist {
  const Playlist({
    required this.id,
    required this.name,
    this.description = '',
    this.category = '',
    this.styleTag = '',
    this.relativeCoverPath,
    this.sortOrder = 0,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String description;
  final String category;
  final String styleTag;

  /// Optional relative path under `darkether_media/` (e.g. `artwork/<id>.jpg`).
  final String? relativeCoverPath;

  final int sortOrder;
  final DateTime createdAt;
  final DateTime updatedAt;

  Playlist copyWith({
    String? id,
    String? name,
    String? description,
    String? category,
    String? styleTag,
    String? relativeCoverPath,
    bool clearCoverPath = false,
    int? sortOrder,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Playlist(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      category: category ?? this.category,
      styleTag: styleTag ?? this.styleTag,
      relativeCoverPath: clearCoverPath
          ? null
          : (relativeCoverPath ?? this.relativeCoverPath),
      sortOrder: sortOrder ?? this.sortOrder,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  /// Serializes this playlist to a SQLite row map.
  Map<String, Object?> toMap() {
    return <String, Object?>{
      'id': id,
      'name': name,
      'description': description,
      'category': category,
      'style_tag': styleTag,
      'relative_cover_path': relativeCoverPath,
      'sort_order': sortOrder,
      'created_at': createdAt.toUtc().millisecondsSinceEpoch,
      'updated_at': updatedAt.toUtc().millisecondsSinceEpoch,
    };
  }

  /// Reconstructs a [Playlist] from a SQLite row map.
  factory Playlist.fromMap(Map<String, Object?> map) {
    return Playlist(
      id: map['id']! as String,
      name: map['name']! as String,
      description: (map['description'] as String?) ?? '',
      category: (map['category'] as String?) ?? '',
      styleTag: (map['style_tag'] as String?) ?? '',
      relativeCoverPath: map['relative_cover_path'] as String?,
      sortOrder: (map['sort_order'] as int?) ?? 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (map['created_at'] as int?) ?? 0,
        isUtc: true,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        (map['updated_at'] as int?) ?? 0,
        isUtc: true,
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Playlist &&
        other.id == id &&
        other.name == name &&
        other.description == description &&
        other.category == category &&
        other.styleTag == styleTag &&
        other.relativeCoverPath == relativeCoverPath &&
        other.sortOrder == sortOrder &&
        other.createdAt.toUtc().millisecondsSinceEpoch ==
            createdAt.toUtc().millisecondsSinceEpoch &&
        other.updatedAt.toUtc().millisecondsSinceEpoch ==
            updatedAt.toUtc().millisecondsSinceEpoch;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        description,
        category,
        styleTag,
        relativeCoverPath,
        sortOrder,
        createdAt.toUtc().millisecondsSinceEpoch,
        updatedAt.toUtc().millisecondsSinceEpoch,
      );
}

/// Join entry associating a [Track] with a [Playlist] at a specific [position].
@immutable
class PlaylistTrackEntry {
  const PlaylistTrackEntry({
    required this.playlistId,
    required this.trackId,
    required this.position,
    required this.addedAt,
  });

  final String playlistId;
  final String trackId;
  final int position;
  final DateTime addedAt;

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'playlist_id': playlistId,
      'track_id': trackId,
      'position': position,
      'added_at': addedAt.toUtc().millisecondsSinceEpoch,
    };
  }

  factory PlaylistTrackEntry.fromMap(Map<String, Object?> map) {
    return PlaylistTrackEntry(
      playlistId: map['playlist_id']! as String,
      trackId: map['track_id']! as String,
      position: (map['position'] as int?) ?? 0,
      addedAt: DateTime.fromMillisecondsSinceEpoch(
        (map['added_at'] as int?) ?? 0,
        isUtc: true,
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlaylistTrackEntry &&
        other.playlistId == playlistId &&
        other.trackId == trackId &&
        other.position == position &&
        other.addedAt.toUtc().millisecondsSinceEpoch ==
            addedAt.toUtc().millisecondsSinceEpoch;
  }

  @override
  int get hashCode => Object.hash(
        playlistId,
        trackId,
        position,
        addedAt.toUtc().millisecondsSinceEpoch,
      );
}
