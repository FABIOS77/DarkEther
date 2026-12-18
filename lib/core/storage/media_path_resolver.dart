import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Resolves portable POSIX relative media paths against the device's runtime
/// `ApplicationSupportDirectory/darkether_media/` directory.
///
/// Guarantees 1:1 backup/restore portability across Android devices by never
/// permitting absolute filesystem paths or directory traversal segments.
class MediaPathResolver {
  MediaPathResolver._(this.mediaRootDir);

  /// Creates a resolver anchored inside `<rootDirectory>/darkether_media`.
  factory MediaPathResolver.fromRoot(Directory rootDirectory) {
    final mediaDir = Directory(p.join(rootDirectory.path, mediaFolderName));
    return MediaPathResolver._(mediaDir);
  }

  /// Creates a resolver anchored directly at [mediaDirectory].
  factory MediaPathResolver.fromMediaDirectory(Directory mediaDirectory) {
    return MediaPathResolver._(mediaDirectory);
  }

  /// Initializes the default runtime resolver using `ApplicationSupportDirectory`.
  static Future<MediaPathResolver> create() async {
    final supportDir = await getApplicationSupportDirectory();
    final resolver = MediaPathResolver.fromRoot(supportDir);
    await resolver.ensureDirectories();
    return resolver;
  }

  static const String mediaFolderName = 'darkether_media';
  static const String audioSubdir = 'audio';
  static const String artworkSubdir = 'artwork';

  static final RegExp _windowsDrivePattern = RegExp(r'^[A-Za-z]:');
  static final RegExp _uriSchemePattern = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*://');

  /// Root directory for all locally managed audio and artwork files.
  final Directory mediaRootDir;

  Directory get audioDir => Directory(p.join(mediaRootDir.path, audioSubdir));

  Directory get artworkDir =>
      Directory(p.join(mediaRootDir.path, artworkSubdir));

  /// Ensures `darkether_media/`, `audio/`, and `artwork/` exist on disk.
  Future<void> ensureDirectories() async {
    await audioDir.create(recursive: true);
    await artworkDir.create(recursive: true);
  }

  /// Builds a normalized relative audio path (`audio/<trackId>.<ext>`).
  String relativeAudioPath(String trackId, String extension) {
    final cleanId = _sanitizeSegment(trackId, fieldName: 'trackId');
    final cleanExt = _normalizeExtension(extension, fallback: 'm4a');
    return '$audioSubdir/$cleanId.$cleanExt';
  }

  /// Builds a normalized relative artwork path (`artwork/<id>.<ext>`).
  String relativeArtworkPath(String id, {String extension = 'jpg'}) {
    final cleanId = _sanitizeSegment(id, fieldName: 'id');
    final cleanExt = _normalizeExtension(extension, fallback: 'jpg');
    return '$artworkSubdir/$cleanId.$cleanExt';
  }

  /// Resolves a validated relative path into an absolute filesystem path.
  ///
  /// Throws [ArgumentError] if [relativePath] is absolute, empty, or contains
  /// traversal segments (`..`).
  String resolve(String relativePath) {
    final normalized = assertValidRelativePath(relativePath);
    final segments = normalized.split('/');
    return p.joinAll(<String>[mediaRootDir.path, ...segments]);
  }

  /// Resolves a validated relative path into a [File].
  File resolveFile(String relativePath) => File(resolve(relativePath));

  /// Converts an [absolutePath] located inside [mediaRootDir] into a normalized
  /// POSIX relative path (`audio/...` or `artwork/...`).
  ///
  /// Throws [ArgumentError] if [absolutePath] is outside [mediaRootDir].
  String toRelative(String absolutePath) {
    final canonicalRoot = p.normalize(mediaRootDir.absolute.path);
    final canonicalTarget = p.normalize(File(absolutePath).absolute.path);

    if (!p.isWithin(canonicalRoot, canonicalTarget)) {
      throw ArgumentError.value(
        absolutePath,
        'absolutePath',
        'Path must reside inside ${mediaRootDir.path}',
      );
    }

    final rel = p.relative(canonicalTarget, from: canonicalRoot);
    final posixRel = p.posix.joinAll(p.split(rel));
    return assertValidRelativePath(posixRel);
  }

  /// Returns `true` if [pathValue] is a valid relative media path suitable for SQLite.
  static bool isValidRelativePath(String pathValue) {
    final trimmed = pathValue.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed.startsWith('/') || trimmed.startsWith(r'\')) return false;
    if (_windowsDrivePattern.hasMatch(trimmed)) return false;
    if (_uriSchemePattern.hasMatch(trimmed)) return false;

    final normalized = trimmed.replaceAll(r'\', '/');
    final segments = normalized.split('/');
    for (final segment in segments) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        return false;
      }
    }
    return true;
  }

  /// Validates and normalizes [pathValue] to POSIX separators, throwing
  /// [ArgumentError] if it is absolute or unsafe.
  static String assertValidRelativePath(
    String pathValue, {
    String fieldName = 'relativePath',
  }) {
    if (!isValidRelativePath(pathValue)) {
      throw ArgumentError.value(
        pathValue,
        fieldName,
        'Absolute paths and traversal segments are forbidden; store relative paths only.',
      );
    }
    return pathValue.trim().replaceAll(r'\', '/');
  }

  static String _sanitizeSegment(String value, {required String fieldName}) {
    final trimmed = value.trim();
    if (trimmed.isEmpty ||
        trimmed.contains('/') ||
        trimmed.contains(r'\') ||
        trimmed.contains('..')) {
      throw ArgumentError.value(
        value,
        fieldName,
        'Identifier must be a single safe path segment.',
      );
    }
    return trimmed;
  }

  static String _normalizeExtension(String extension, {required String fallback}) {
    final cleaned = extension.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
    if (cleaned.isEmpty || cleaned.contains('/') || cleaned.contains(r'\')) {
      return fallback;
    }
    return cleaned;
  }
}
