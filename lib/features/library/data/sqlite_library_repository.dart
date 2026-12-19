import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;

import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_file_garbage_collector.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';

/// Picker abstraction for choosing a local gallery image for track artwork.
abstract interface class TrackArtworkPicker {
  Future<String?> pickArtworkImagePath();
}

/// Default `file_picker` adapter for selecting local track artwork images.
class FilePickerTrackArtworkAdapter implements TrackArtworkPicker {
  const FilePickerTrackArtworkAdapter();

  @override
  Future<String?> pickArtworkImagePath() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) {
      return null;
    }
    final path = result.files.first.path?.trim();
    if (path == null || path.isEmpty) {
      return null;
    }
    return path;
  }
}

/// Repository contract for local library track queries, metadata/artwork mutations,
/// and physical disk cleanup.
abstract interface class LibraryRepository {
  Future<List<Track>> getAllTracks();

  Future<void> setTrackFavorite(String trackId, {required bool isFavorite});

  Future<void> updateTrack(Track track);

  Future<void> deleteTrack(String trackId);

  Future<String> importTrackArtwork({
    required String trackId,
    required String sourceFilePath,
  });
}

/// SQLite implementation backed by [DarkEtherDatabase] and [MediaPathResolver]
/// with safe physical file deletion and reference-checked artwork replacement.
class SqliteLibraryRepository implements LibraryRepository {
  SqliteLibraryRepository(
    this._database, {
    MediaPathResolver? pathResolver,
  }) : _pathResolver = pathResolver;

  final DarkEtherDatabase _database;
  final MediaPathResolver? _pathResolver;

  @override
  Future<List<Track>> getAllTracks() => _database.getAllTracks();

  @override
  Future<void> setTrackFavorite(
    String trackId, {
    required bool isFavorite,
  }) {
    return _database.setTrackFavorite(trackId, isFavorite: isFavorite);
  }

  @override
  Future<void> updateTrack(Track track) async {
    final existing = await _database.getTrackById(track.id);
    if (existing == null) {
      await _database.upsertTrack(track);
      return;
    }

    // Use SQL UPDATE instead of INSERT OR REPLACE so foreign key
    // `ON DELETE CASCADE` on `playlist_tracks` preserves playlist memberships.
    final normalizedAudioPath = MediaPathResolver.assertValidRelativePath(
      track.relativeAudioPath,
      fieldName: 'relativeAudioPath',
    );
    final normalizedArtworkPath = track.relativeArtworkPath == null
        ? null
        : MediaPathResolver.assertValidRelativePath(
            track.relativeArtworkPath!,
            fieldName: 'relativeArtworkPath',
          );
    final sanitized = track.copyWith(
      relativeAudioPath: normalizedAudioPath,
      relativeArtworkPath: normalizedArtworkPath,
      clearArtworkPath: normalizedArtworkPath == null,
    );

    final db = await _database.open();
    await db.update(
      DarkEtherDatabase.tracksTable,
      sanitized.toMap(),
      where: 'id = ?',
      whereArgs: <Object?>[track.id],
    );

    // If the track's artwork was replaced or cleared, delete the old file ONLY
    // if no other track or playlist still references it.
    final previousArtwork = existing.relativeArtworkPath?.trim();
    if (_pathResolver != null &&
        previousArtwork != null &&
        previousArtwork.isNotEmpty &&
        previousArtwork != normalizedArtworkPath) {
      final gc = MediaFileGarbageCollector(
        database: _database,
        pathResolver: _pathResolver,
      );
      await gc.deleteIfUnreferenced(previousArtwork);
    }
  }

  @override
  Future<void> deleteTrack(String trackId) async {
    final existing = await _database.getTrackById(trackId);
    await _database.deleteTrack(trackId);

    if (existing != null && _pathResolver != null) {
      final gc = MediaFileGarbageCollector(
        database: _database,
        pathResolver: _pathResolver,
      );
      await gc.deleteIfUnreferenced(existing.relativeAudioPath);
      await gc.deleteIfUnreferenced(existing.relativeArtworkPath);
    }
  }

  @override
  Future<String> importTrackArtwork({
    required String trackId,
    required String sourceFilePath,
  }) async {
    final resolver = _pathResolver;
    if (resolver == null) {
      throw StateError(
        'MediaPathResolver must be provided to SqliteLibraryRepository to import artwork.',
      );
    }

    final trimmedSource = sourceFilePath.trim();
    if (trimmedSource.isEmpty || !File(trimmedSource).existsSync()) {
      throw ArgumentError.value(
        sourceFilePath,
        'sourceFilePath',
        'Artwork image file does not exist.',
      );
    }

    await resolver.ensureDirectories();

    final ext = p.extension(trimmedSource).replaceFirst(RegExp(r'^\.+'), '');
    final safeId = trackId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
    final relativePath = resolver.relativeArtworkPath(
      'track_${safeId}_$stamp',
      extension: ext.isEmpty ? 'jpg' : ext,
    );
    final destinationPath = resolver.resolve(relativePath);

    await Isolate.run(() {
      final destination = File(destinationPath);
      destination.parent.createSync(recursive: true);
      File(trimmedSource).copySync(destinationPath);
    });

    return MediaPathResolver.assertValidRelativePath(
      relativePath,
      fieldName: 'relativeArtworkPath',
    );
  }
}
