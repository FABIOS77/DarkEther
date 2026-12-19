import 'dart:collection';
import 'dart:io';

import 'package:flutter/material.dart';

import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';

/// Signature for deriving a Material 3 [ColorScheme] from an [ImageProvider].
typedef ColorSchemeFromImageLoader = Future<ColorScheme> Function(
  ImageProvider provider,
);

/// Extracts a reactive dominant accent color from local track artwork using
/// Flutter Material 3's native [ColorScheme.fromImageProvider].
///
/// Features:
/// - In-memory LRU-bounded cache keyed by `trackId` (auto-invalidated if
///   `relativeArtworkPath` changes) for zero UI lag during track transitions.
/// - In-flight request deduplication so rapid events never decode twice.
/// - Safe fallback to `DarkEtherPalette.primaryViolet` (`#8B3DFF` / etherViolet)
///   when artwork is absent, unreadable, or fails decoding.
class ArtworkColorExtractor {
  ArtworkColorExtractor({
    required MediaPathResolver pathResolver,
    this.fallbackColor = DarkEtherPalette.primaryViolet,
    this.maxCacheEntries = 256,
    this.sampleSizePx = 64,
    ColorSchemeFromImageLoader? colorSchemeLoader,
  })  : _pathResolver = pathResolver,
        _colorSchemeLoader = colorSchemeLoader ?? _defaultColorSchemeLoader;

  final MediaPathResolver _pathResolver;

  /// Fallback accent color (`#8B3DFF` — DarkEther `etherViolet` / `primaryViolet`).
  final Color fallbackColor;

  /// Maximum entries retained in the in-memory cache.
  final int maxCacheEntries;

  /// Target downscale dimensions passed to [ResizeImage] to keep decoding fast.
  final int sampleSizePx;

  final ColorSchemeFromImageLoader _colorSchemeLoader;

  final LinkedHashMap<String, _CachedArtworkColor> _cache =
      LinkedHashMap<String, _CachedArtworkColor>();
  final Map<String, Future<Color>> _inFlight = <String, Future<Color>>{};

  /// Returns the cached color for [trackId], or `null` if not cached yet.
  Color? getCachedColor(String trackId) => _cache[trackId]?.color;

  /// Number of entries currently held in memory.
  int get cacheSize => _cache.length;

  /// Extracts (or retrieves from cache) the dominant accent color for [track].
  Future<Color> extractDominantColor(Track track) {
    final relativePath = track.relativeArtworkPath?.trim();
    final cacheEntry = _cache[track.id];
    if (cacheEntry != null && cacheEntry.relativeArtworkPath == relativePath) {
      // Refresh recency in LinkedHashMap for LRU behavior.
      _cache.remove(track.id);
      _cache[track.id] = cacheEntry;
      return Future<Color>.value(cacheEntry.color);
    }

    if (relativePath == null || relativePath.isEmpty) {
      _putCache(track.id, relativePath, fallbackColor);
      return Future<Color>.value(fallbackColor);
    }

    final existingInFlight = _inFlight[track.id];
    if (existingInFlight != null) {
      return existingInFlight;
    }

    final future = _computeAndCache(track.id, relativePath);
    _inFlight[track.id] = future;
    return future.whenComplete(() {
      if (identical(_inFlight[track.id], future)) {
        _inFlight.remove(track.id);
      }
    });
  }

  /// Removes a single [trackId] from the in-memory cache.
  void evict(String trackId) {
    _cache.remove(trackId);
  }

  /// Clears all cached artwork colors.
  void clearCache() {
    _cache.clear();
  }

  Future<Color> _computeAndCache(String trackId, String relativePath) async {
    File artworkFile;
    try {
      artworkFile = _pathResolver.resolveFile(relativePath);
    } on ArgumentError {
      _putCache(trackId, relativePath, fallbackColor);
      return fallbackColor;
    }

    if (!artworkFile.existsSync()) {
      // Do not cache permanently if the artwork file might arrive shortly.
      return fallbackColor;
    }

    try {
      final provider = ResizeImage(
        FileImage(artworkFile),
        width: sampleSizePx,
        height: sampleSizePx,
      );
      final scheme = await _colorSchemeLoader(provider);
      final dominant = _selectAccentColor(scheme);
      _putCache(trackId, relativePath, dominant);
      return dominant;
    } catch (error, stackTrace) {
      debugPrint(
        'ArtworkColorExtractor: falling back to etherViolet for "$trackId": $error\n$stackTrace',
      );
      return fallbackColor;
    }
  }

  Color _selectAccentColor(ColorScheme scheme) {
    // Prefer the Material 3 primary accent; if it is overly muted or dark
    // against obsidian surfaces, check primaryContainer / secondary before
    // returning fallbackColor.
    final candidates = <Color>[
      scheme.primary,
      scheme.secondary,
      scheme.tertiary,
    ];
    for (final candidate in candidates) {
      final hsl = HSLColor.fromColor(candidate);
      if (hsl.lightness >= 0.22 && hsl.saturation >= 0.12) {
        return candidate;
      }
    }
    return scheme.primary;
  }

  void _putCache(String trackId, String? relativePath, Color color) {
    _cache.remove(trackId);
    _cache[trackId] = _CachedArtworkColor(
      relativeArtworkPath: relativePath,
      color: color,
    );
    while (_cache.length > maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  static Future<ColorScheme> _defaultColorSchemeLoader(ImageProvider provider) {
    return ColorScheme.fromImageProvider(
      provider: provider,
      brightness: Brightness.dark,
    );
  }
}

@immutable
class _CachedArtworkColor {
  const _CachedArtworkColor({
    required this.relativeArtworkPath,
    required this.color,
  });

  final String? relativeArtworkPath;
  final Color color;
}
