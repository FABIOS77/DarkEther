import 'package:flutter/services.dart';

import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';

/// Reads and caches a bass-weighted normalized PCM RMS audio energy curve per
/// `trackId` from the native `MediaExtractor` + `MediaCodec` method
/// `analyzeAudioEnvelope` (`96..140` windows with fast packet-size fallback)
/// without requesting `RECORD_AUDIO`.
class AudioEnvelopeAnalyzer {
  AudioEnvelopeAnalyzer({
    required MediaPathResolver pathResolver,
    MethodChannel? methodChannel,
    this.defaultBuckets,
  })  : _pathResolver = pathResolver,
        _methodChannel =
            methodChannel ?? const MethodChannel(ExtractorChannels.methods);

  final MediaPathResolver _pathResolver;
  final MethodChannel _methodChannel;

  /// Optional explicit bucket override. When `null`, Kotlin automatically
  /// selects `96..140` evenly distributed windows (`< 400ms` typical).
  final int? defaultBuckets;

  final Map<String, List<double>> _cache = <String, List<double>>{};
  final Map<String, Future<List<double>>> _inFlight =
      <String, Future<List<double>>>{};

  /// Returns a cached envelope synchronously if already analyzed.
  List<double>? getCachedEnvelope(String trackId) => _cache[trackId];

  /// Analyzes (or returns cached) normalized `0.0..1.0` envelope values for [track].
  ///
  /// Returns an empty list on missing files, timeouts, or unsupported platforms
  /// so `EtherReactiveArtworkFrame` stays serene with its slow breathing curve.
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

        final args = <String, Object?>{
          'filePath': audioFile.path,
          if (defaultBuckets != null) 'buckets': defaultBuckets,
        };
        final raw = await _methodChannel.invokeListMethod<dynamic>(
          'analyzeAudioEnvelope',
          args,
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
