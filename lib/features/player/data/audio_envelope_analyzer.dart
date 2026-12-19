import 'package:flutter/services.dart';

import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';

/// Reads and caches a 96-bucket normalized audio energy curve per `trackId`
/// from the native `MediaExtractor` method `analyzeAudioEnvelope` without
/// requesting `RECORD_AUDIO`.
class AudioEnvelopeAnalyzer {
  AudioEnvelopeAnalyzer({
    required MediaPathResolver pathResolver,
    MethodChannel? methodChannel,
    this.defaultBuckets = 96,
  })  : _pathResolver = pathResolver,
        _methodChannel =
            methodChannel ?? const MethodChannel(ExtractorChannels.methods);

  final MediaPathResolver _pathResolver;
  final MethodChannel _methodChannel;
  final int defaultBuckets;

  final Map<String, List<double>> _cache = <String, List<double>>{};
  final Map<String, Future<List<double>>> _inFlight =
      <String, Future<List<double>>>{};

  /// Returns a cached envelope synchronously if already analyzed.
  List<double>? getCachedEnvelope(String trackId) => _cache[trackId];

  /// Analyzes (or returns cached) normalized `0.0..1.0` envelope values for [track].
  ///
  /// Returns an empty list on CBR tracks, missing files, or unsupported platforms
  /// so `EtherReactiveArtworkFrame` falls back seamlessly to its harmonic rhythm curve.
  Future<List<double>> getEnvelope(Track track) {
    final cached = _cache[track.id];
    if (cached != null) return Future<List<double>>.value(cached);

    return _inFlight.putIfAbsent(track.id, () async {
      try {
        final audioFile = _pathResolver.resolveFile(track.relativeAudioPath);
        if (!audioFile.existsSync()) {
          _cache[track.id] = const <double>[];
          return const <double>[];
        }

        final raw = await _methodChannel.invokeListMethod<dynamic>(
          'analyzeAudioEnvelope',
          <String, Object?>{
            'filePath': audioFile.path,
            'buckets': defaultBuckets,
          },
        );

        if (raw == null || raw.isEmpty) {
          _cache[track.id] = const <double>[];
          return const <double>[];
        }

        final parsed = raw
            .whereType<num>()
            .map((value) => value.toDouble().clamp(0.0, 1.0))
            .toList(growable: false);

        final result = parsed.length >= 8
            ? List<double>.unmodifiable(parsed)
            : const <double>[];
        _cache[track.id] = result;
        return result;
      } catch (_) {
        _cache[track.id] = const <double>[];
        return const <double>[];
      } finally {
        _inFlight.remove(track.id);
      }
    });
  }

  /// Clears the in-memory envelope cache.
  void clearCache() {
    _cache.clear();
  }
}
