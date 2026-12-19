import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/features/importer/data/file_picker_adapter.dart';
import 'package:darkether/features/importer/data/kotlin_extractor_gateway.dart';
import 'package:darkether/features/importer/domain/import_models.dart';

/// Generates unique identifiers for imported tracks and staging folders.
typedef ImporterIdGenerator = String Function();

/// Clock provider for deterministic timestamps in tests.
typedef ImporterClock = DateTime Function();

/// Coordinates local audio (`.mp3`, `.m4a`, `.wav`, `.flac`), local video
/// (`.mp4`), and remote YouTube/TikTok audio imports into `darkether_media/`.
///
/// Guarantees 1:1 backup portability by copying/moving every imported media
/// artifact into [MediaPathResolver] and persisting ONLY POSIX relative paths
/// (`audio/<track_id>.<ext>`, `artwork/<track_id>.jpg`) in [DarkEtherDatabase].
class LocalAudioImporter {
  LocalAudioImporter({
    required ExtractorGateway extractorGateway,
    required DarkEtherDatabase database,
    required MediaPathResolver pathResolver,
    LocalFilePicker? filePicker,
    ImporterIdGenerator? idGenerator,
    ImporterClock? clock,
  })  : _extractorGateway = extractorGateway,
        _database = database,
        _pathResolver = pathResolver,
        _filePicker = filePicker ?? const FilePickerAdapter(),
        _idGenerator = idGenerator ?? const Uuid().v4,
        _clock = clock ?? (() => DateTime.now().toUtc());

  static const String _stagingFolderName = '.staging';

  final ExtractorGateway _extractorGateway;
  final DarkEtherDatabase _database;
  final MediaPathResolver _pathResolver;
  final LocalFilePicker _filePicker;
  final ImporterIdGenerator _idGenerator;
  final ImporterClock _clock;

  /// Opens the platform picker for supported audio/video files and imports each
  /// selected item into DarkEther's portable media library.
  Future<List<Track>> pickAndImportFiles({
    String format = 'm4a',
    String? playlistId,
    String category = '',
    String genre = '',
    bool allowMultiple = true,
  }) async {
    final paths = await _filePicker.pickSupportedMediaFiles(
      allowMultiple: allowMultiple,
    );
    if (paths.isEmpty) {
      return const <Track>[];
    }

    final importedTracks = <Track>[];
    for (final filePath in paths) {
      final track = await importLocalFile(
        sourcePath: filePath,
        format: format,
        playlistId: playlistId,
        category: category,
        genre: genre,
      );
      importedTracks.add(track);
    }
    return importedTracks;
  }

  /// Imports a local audio file (`.mp3`/`.m4a`/`.wav`/`.flac`) directly or
  /// extracts audio from a local `.mp4` gallery video via the native FFmpeg bridge.
  Future<Track> importLocalFile({
    required String sourcePath,
    String format = 'm4a',
    String? playlistId,
    String category = '',
    String genre = '',
    String? taskId,
  }) async {
    final trimmedPath = sourcePath.trim();
    if (trimmedPath.isEmpty) {
      throw const ImporterException(
        code: ImporterErrorCode.invalidArguments,
        message: 'Source file path cannot be empty.',
      );
    }

    final sourceFile = File(trimmedPath);
    if (!sourceFile.existsSync()) {
      throw ImporterException(
        code: ImporterErrorCode.fileNotFound,
        message: 'Selected media file does not exist: $trimmedPath',
      );
    }

    if (SupportedMediaFormats.isSupportedAudio(trimmedPath)) {
      return _importDirectAudioFile(
        sourceFile: sourceFile,
        playlistId: playlistId,
        category: category,
        genre: genre,
      );
    }

    if (SupportedMediaFormats.isSupportedVideo(trimmedPath)) {
      return _importLocalVideoFile(
        sourceFile: sourceFile,
        format: format,
        playlistId: playlistId,
        category: category,
        genre: genre,
        taskId: taskId,
      );
    }

    throw ImporterException(
      code: ImporterErrorCode.unsupportedFormat,
      message:
          'Unsupported file extension "${SupportedMediaFormats.extensionOf(trimmedPath)}". '
          'Supported formats: ${SupportedMediaFormats.allExtensions.join(', ')}.',
    );
  }

  /// Extracts watermark-free audio + thumbnail from a YouTube or TikTok URL,
  /// moves outputs into `darkether_media/`, and persists relative paths to SQLite.
  Future<Track> importFromUrl({
    required String url,
    String format = 'm4a',
    String? playlistId,
    String category = '',
    String genre = '',
    String? taskId,
  }) async {
    final trimmedUrl = url.trim();
    final detectedPlatform =
        SupportedMediaFormats.detectSupportedRemotePlatform(trimmedUrl);
    if (detectedPlatform == null) {
      throw ImporterException(
        code: ImporterErrorCode.invalidUrl,
        message: 'Only valid YouTube and TikTok URLs are supported: $trimmedUrl',
      );
    }

    await _pathResolver.ensureDirectories();
    final effectiveTaskId = _effectiveTaskId(taskId);
    final stagingDir = await _createStagingDir(effectiveTaskId);

    try {
      final dto = await _extractUrlWithOptionalTaskId(
        url: trimmedUrl,
        outputDir: stagingDir.path,
        format: SupportedMediaFormats.sanitizeOutputFormat(format),
        taskId: effectiveTaskId,
      );

      return await _ingestExtractedDto(
        dto: dto,
        fallbackSourceType: detectedPlatform,
        playlistId: playlistId,
        category: category,
        genre: genre,
      );
    } finally {
      await _deleteDirectoryQuietly(stagingDir);
    }
  }

  Future<Track> _importDirectAudioFile({
    required File sourceFile,
    String? playlistId,
    required String category,
    required String genre,
  }) async {
    await _pathResolver.ensureDirectories();

    final trackId = _generateSafeId();
    final ext = SupportedMediaFormats.extensionOf(sourceFile.path);
    final relativeAudioPath = _pathResolver.relativeAudioPath(trackId, ext);
    final destinationFile = _pathResolver.resolveFile(relativeAudioPath);

    await _copyFileOffUiThread(sourceFile.path, destinationFile.path);

    final parsedMeta = _parseMetadataFromFilename(
      p.basenameWithoutExtension(sourceFile.path),
    );

    final track = Track(
      id: trackId,
      title: parsedMeta.title,
      artist: parsedMeta.artist,
      genre: genre.trim(),
      category: category.trim(),
      durationMs: 0,
      relativeAudioPath: relativeAudioPath,
      sourceType: TrackSourceType.localAudio,
      createdAt: _clock().toUtc(),
    );

    return _persistTrackAndAttachPlaylist(
      track: track,
      playlistId: playlistId,
      createdFiles: <File>[destinationFile],
    );
  }

  Future<Track> _importLocalVideoFile({
    required File sourceFile,
    required String format,
    String? playlistId,
    required String category,
    required String genre,
    String? taskId,
  }) async {
    await _pathResolver.ensureDirectories();
    final effectiveTaskId = _effectiveTaskId(taskId);
    final stagingDir = await _createStagingDir(effectiveTaskId);

    try {
      final dto = await _extractLocalVideoWithOptionalTaskId(
        inputPath: sourceFile.path,
        outputDir: stagingDir.path,
        format: SupportedMediaFormats.sanitizeOutputFormat(format),
        taskId: effectiveTaskId,
      );

      return await _ingestExtractedDto(
        dto: dto,
        fallbackSourceType: TrackSourceType.localVideo,
        playlistId: playlistId,
        category: category,
        genre: genre,
        fallbackFilenameTitle: p.basenameWithoutExtension(sourceFile.path),
      );
    } finally {
      await _deleteDirectoryQuietly(stagingDir);
    }
  }

  Future<Track> _ingestExtractedDto({
    required ExtractedTrackDto dto,
    required TrackSourceType fallbackSourceType,
    String? playlistId,
    required String category,
    required String genre,
    String? fallbackFilenameTitle,
  }) async {
    final extractedAudio = File(dto.filePath);
    if (!extractedAudio.existsSync()) {
      throw ImporterException(
        code: ImporterErrorCode.fileNotFound,
        message: 'Extracted audio file not found at ${dto.filePath}.',
      );
    }

    final trackId = _generateSafeId();
    final audioExt = SupportedMediaFormats.extensionOf(extractedAudio.path);
    final relativeAudioPath = _pathResolver.relativeAudioPath(
      trackId,
      audioExt.isEmpty ? 'm4a' : audioExt,
    );
    final destinationAudioFile = _pathResolver.resolveFile(relativeAudioPath);

    final createdFiles = <File>[];
    await _copyFileOffUiThread(extractedAudio.path, destinationAudioFile.path);
    createdFiles.add(destinationAudioFile);

    String? relativeArtworkPath;
    final rawArtworkPath = dto.artworkPath?.trim();
    if (rawArtworkPath != null && rawArtworkPath.isNotEmpty) {
      final artworkSource = File(rawArtworkPath);
      if (artworkSource.existsSync()) {
        final artworkExt = SupportedMediaFormats.extensionOf(artworkSource.path);
        relativeArtworkPath = _pathResolver.relativeArtworkPath(
          trackId,
          extension: artworkExt.isEmpty ? 'jpg' : artworkExt,
        );
        final destinationArtworkFile =
            _pathResolver.resolveFile(relativeArtworkPath);
        await _copyFileOffUiThread(
          artworkSource.path,
          destinationArtworkFile.path,
        );
        createdFiles.add(destinationArtworkFile);
      }
    }

    final resolvedTitle = dto.title.trim().isNotEmpty
        ? dto.title.trim()
        : _parseMetadataFromFilename(fallbackFilenameTitle ?? 'Untitled').title;

    final resolvedSourceType = switch (dto.sourcePlatform.trim()) {
      'youtube' => TrackSourceType.youtube,
      'tiktok' => TrackSourceType.tiktok,
      'local_video' => TrackSourceType.localVideo,
      'local_audio' => TrackSourceType.localAudio,
      _ => fallbackSourceType,
    };

    final track = Track(
      id: trackId,
      title: resolvedTitle,
      artist: dto.artist.trim(),
      genre: genre.trim(),
      category: category.trim(),
      durationMs: dto.durationMs < 0 ? 0 : dto.durationMs,
      relativeAudioPath: relativeAudioPath,
      relativeArtworkPath: relativeArtworkPath,
      sourceType: resolvedSourceType,
      createdAt: _clock().toUtc(),
    );

    return _persistTrackAndAttachPlaylist(
      track: track,
      playlistId: playlistId,
      createdFiles: createdFiles,
    );
  }

  Future<Track> _persistTrackAndAttachPlaylist({
    required Track track,
    required String? playlistId,
    required List<File> createdFiles,
  }) async {
    try {
      await _database.upsertTrack(track);

      final normalizedPlaylistId = playlistId?.trim();
      if (normalizedPlaylistId != null && normalizedPlaylistId.isNotEmpty) {
        final existingTracks =
            await _database.getTracksForPlaylist(normalizedPlaylistId);
        await _database.addTrackToPlaylist(
          playlistId: normalizedPlaylistId,
          trackId: track.id,
          position: existingTracks.length,
          addedAt: _clock().toUtc(),
        );
      }
      return track;
    } catch (_) {
      for (final file in createdFiles) {
        await _deleteFileQuietly(file);
      }
      rethrow;
    }
  }

  Future<ExtractedTrackDto> _extractUrlWithOptionalTaskId({
    required String url,
    required String outputDir,
    required String format,
    required String taskId,
  }) {
    final gateway = _extractorGateway;
    if (gateway is KotlinExtractorGateway) {
      return gateway.extractFromUrl(
        url: url,
        outputDir: outputDir,
        format: format,
        taskId: taskId,
      );
    }
    return gateway.extractFromUrl(
      url: url,
      outputDir: outputDir,
      format: format,
    );
  }

  Future<ExtractedTrackDto> _extractLocalVideoWithOptionalTaskId({
    required String inputPath,
    required String outputDir,
    required String format,
    required String taskId,
  }) {
    final gateway = _extractorGateway;
    if (gateway is KotlinExtractorGateway) {
      return gateway.extractFromLocalVideo(
        inputPath: inputPath,
        outputDir: outputDir,
        format: format,
        taskId: taskId,
      );
    }
    return gateway.extractFromLocalVideo(
      inputPath: inputPath,
      outputDir: outputDir,
      format: format,
    );
  }

  Future<Directory> _createStagingDir(String taskId) async {
    final safeSegment = taskId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final dir = Directory(
      p.join(_pathResolver.mediaRootDir.path, _stagingFolderName, safeSegment),
    );
    await dir.create(recursive: true);
    return dir;
  }

  String _effectiveTaskId(String? taskId) {
    final trimmed = taskId?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    return _generateSafeId();
  }

  String _generateSafeId() {
    final raw = _idGenerator().trim();
    return raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  }

  static Future<void> _copyFileOffUiThread(
    String sourcePath,
    String destinationPath,
  ) {
    return Isolate.run(() {
      final destination = File(destinationPath);
      destination.parent.createSync(recursive: true);
      File(sourcePath).copySync(destinationPath);
    });
  }

  static Future<void> _deleteDirectoryQuietly(Directory dir) async {
    try {
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {
      // Best-effort cleanup of staging artifacts.
    }
  }

  static Future<void> _deleteFileQuietly(File file) async {
    try {
      if (file.existsSync()) {
        await file.delete();
      }
    } catch (_) {
      // Best-effort rollback cleanup.
    }
  }

  static _ParsedFilenameMetadata _parseMetadataFromFilename(String rawName) {
    final cleaned = rawName
        .replaceAll('_', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (cleaned.isEmpty) {
      return const _ParsedFilenameMetadata(title: 'Untitled', artist: '');
    }

    final separatorIndex = cleaned.indexOf(' - ');
    if (separatorIndex > 0 && separatorIndex + 3 < cleaned.length) {
      final artist = cleaned.substring(0, separatorIndex).trim();
      final title = cleaned.substring(separatorIndex + 3).trim();
      if (artist.isNotEmpty && title.isNotEmpty) {
        return _ParsedFilenameMetadata(title: title, artist: artist);
      }
    }

    return _ParsedFilenameMetadata(title: cleaned, artist: '');
  }
}

class _ParsedFilenameMetadata {
  const _ParsedFilenameMetadata({
    required this.title,
    required this.artist,
  });

  final String title;
  final String artist;
}
