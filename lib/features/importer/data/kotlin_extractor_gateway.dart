import 'dart:async';

import 'package:flutter/services.dart';

import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/features/importer/domain/import_models.dart';

/// Platform-channel implementation of [ExtractorGateway] communicating with
/// Android's `DarkEtherExtractorEngine` (`yt-dlp` + bundled FFmpeg).
class KotlinExtractorGateway implements ExtractorGateway {
  KotlinExtractorGateway({
    MethodChannel? methodChannel,
    EventChannel? progressChannel,
  })  : _methodChannel =
            methodChannel ?? const MethodChannel(ExtractorChannels.methods),
        _progressChannel =
            progressChannel ?? const EventChannel(ExtractorChannels.progress);

  final MethodChannel _methodChannel;
  final EventChannel _progressChannel;

  Stream<ExtractionProgress>? _cachedProgressStream;

  @override
  Stream<ExtractionProgress> get progressStream {
    return _cachedProgressStream ??= _progressChannel
        .receiveBroadcastStream()
        .where((Object? event) => event is Map<Object?, Object?>)
        .map(
          (Object? event) =>
              ExtractionProgress.fromMap(event! as Map<Object?, Object?>),
        )
        .asBroadcastStream();
  }

  @override
  Future<bool> initEngine() async {
    try {
      final initialized =
          await _methodChannel.invokeMethod<bool>('initEngine');
      return initialized ?? false;
    } on PlatformException catch (error) {
      throw _mapPlatformException(error, fallbackCode: ImporterErrorCode.initFailed);
    }
  }

  @override
  Future<String> updateYtDlp() async {
    try {
      final status = await _methodChannel.invokeMethod<String>('updateYtDlp');
      return switch (status) {
        YtDlpUpdateResult.updated => YtDlpUpdateResult.updated,
        YtDlpUpdateResult.alreadyUpToDate => YtDlpUpdateResult.alreadyUpToDate,
        _ => YtDlpUpdateResult.error,
      };
    } on PlatformException {
      return YtDlpUpdateResult.error;
    }
  }

  /// Reads the currently installed `yt-dlp` binary version (e.g. `2026.xx.xx`),
  /// or returns `null` if unavailable.
  Future<String?> getYtDlpVersion() async {
    try {
      final version =
          await _methodChannel.invokeMethod<String>('getYtDlpVersion');
      final trimmed = version?.trim();
      return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<ExtractedTrackDto> extractFromUrl({
    required String url,
    required String outputDir,
    String format = 'm4a',
    String? taskId,
  }) async {
    final trimmedUrl = url.trim();
    final trimmedOutputDir = outputDir.trim();

    if (trimmedUrl.isEmpty || trimmedOutputDir.isEmpty) {
      throw const ImporterException(
        code: ImporterErrorCode.invalidArguments,
        message: 'Both url and outputDir are required for URL extraction.',
      );
    }

    if (!SupportedMediaFormats.isValidRemoteUrl(trimmedUrl)) {
      throw ImporterException(
        code: ImporterErrorCode.invalidUrl,
        message: 'Only valid YouTube and TikTok URLs are supported: $trimmedUrl',
      );
    }

    final normalizedFormat = SupportedMediaFormats.sanitizeOutputFormat(format);

    try {
      final rawResult = await _methodChannel.invokeMapMethod<Object?, Object?>(
        'extractFromUrl',
        <String, Object?>{
          'url': trimmedUrl,
          'outputDir': trimmedOutputDir,
          'format': normalizedFormat,
          if (taskId != null && taskId.trim().isNotEmpty)
            'taskId': taskId.trim(),
        },
      );

      if (rawResult == null) {
        throw const ImporterException(
          code: ImporterErrorCode.extractionFailed,
          message: 'Native extractor returned an empty payload.',
        );
      }

      final dto = ExtractedTrackDto.fromMap(rawResult);
      if (dto.filePath.trim().isEmpty) {
        throw const ImporterException(
          code: ImporterErrorCode.extractionFailed,
          message: 'Native extractor did not return an audio file path.',
        );
      }
      return dto;
    } on PlatformException catch (error) {
      throw _mapPlatformException(error);
    }
  }

  @override
  Future<ExtractedTrackDto> extractFromLocalVideo({
    required String inputPath,
    required String outputDir,
    String format = 'm4a',
    String? taskId,
  }) async {
    final trimmedInputPath = inputPath.trim();
    final trimmedOutputDir = outputDir.trim();

    if (trimmedInputPath.isEmpty || trimmedOutputDir.isEmpty) {
      throw const ImporterException(
        code: ImporterErrorCode.invalidArguments,
        message:
            'Both inputPath and outputDir are required for local video extraction.',
      );
    }

    final normalizedFormat = SupportedMediaFormats.sanitizeOutputFormat(format);

    try {
      final rawResult = await _methodChannel.invokeMapMethod<Object?, Object?>(
        'extractFromLocalVideo',
        <String, Object?>{
          'inputPath': trimmedInputPath,
          'outputDir': trimmedOutputDir,
          'format': normalizedFormat,
          if (taskId != null && taskId.trim().isNotEmpty)
            'taskId': taskId.trim(),
        },
      );

      if (rawResult == null) {
        throw const ImporterException(
          code: ImporterErrorCode.extractionFailed,
          message: 'Native FFmpeg extractor returned an empty payload.',
        );
      }

      final dto = ExtractedTrackDto.fromMap(rawResult);
      if (dto.filePath.trim().isEmpty) {
        throw const ImporterException(
          code: ImporterErrorCode.extractionFailed,
          message: 'Native FFmpeg extractor did not return an audio file path.',
        );
      }
      return dto;
    } on PlatformException catch (error) {
      throw _mapPlatformException(error);
    }
  }

  @override
  Future<bool> cancelTask({required String taskId}) async {
    final trimmedTaskId = taskId.trim();
    if (trimmedTaskId.isEmpty) return false;

    try {
      final cancelled = await _methodChannel.invokeMethod<bool>(
        'cancelTask',
        <String, Object?>{'taskId': trimmedTaskId},
      );
      return cancelled ?? false;
    } on PlatformException catch (error) {
      throw _mapPlatformException(error);
    }
  }

  ImporterException _mapPlatformException(
    PlatformException error, {
    String fallbackCode = ImporterErrorCode.extractionFailed,
  }) {
    final normalizedCode = error.code.trim().isEmpty ? fallbackCode : error.code;
    return ImporterException(
      code: normalizedCode,
      message: error.message ?? 'Native extractor platform error.',
      details: error.details,
    );
  }
}
