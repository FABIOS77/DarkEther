import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';

/// Device capabilities reported by native `com.darkether.app/hyperisland`.
@immutable
class HyperIslandDeviceInfo {
  const HyperIslandDeviceInfo({
    required this.isXiaomi,
    required this.isHyperOs,
    required this.isFocusSupported,
    this.manufacturer = '',
    this.brand = '',
    this.model = '',
    this.hyperOsVersion = '',
  });

  static const HyperIslandDeviceInfo unsupported = HyperIslandDeviceInfo(
    isXiaomi: false,
    isHyperOs: false,
    isFocusSupported: false,
  );

  final bool isXiaomi;
  final bool isHyperOs;
  final bool isFocusSupported;
  final String manufacturer;
  final String brand;
  final String model;
  final String hyperOsVersion;

  factory HyperIslandDeviceInfo.fromMap(Map<Object?, Object?> map) {
    return HyperIslandDeviceInfo(
      isXiaomi: map['isXiaomi'] == true,
      isHyperOs: map['isHyperOs'] == true,
      isFocusSupported: map['isFocusSupported'] == true,
      manufacturer: (map['manufacturer'] as String?) ?? '',
      brand: (map['brand'] as String?) ?? '',
      model: (map['model'] as String?) ?? '',
      hyperOsVersion: (map['hyperOsVersion'] as String?) ?? '',
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is HyperIslandDeviceInfo &&
        other.isXiaomi == isXiaomi &&
        other.isHyperOs == isHyperOs &&
        other.isFocusSupported == isFocusSupported &&
        other.manufacturer == manufacturer &&
        other.brand == brand &&
        other.model == model &&
        other.hyperOsVersion == hyperOsVersion;
  }

  @override
  int get hashCode => Object.hash(
        isXiaomi,
        isHyperOs,
        isFocusSupported,
        manufacturer,
        brand,
        model,
        hyperOsVersion,
      );
}

/// Platform-channel contract for Xiaomi HyperIsland Focus Notifications.
abstract interface class HyperIslandGateway {
  /// Inspects whether the host device runs Xiaomi/Redmi/POCO HyperOS.
  Future<HyperIslandDeviceInfo> detectDevice();

  /// Posts or updates the HyperIsland playback Focus Notification.
  Future<bool> updatePlaybackIsland({
    required String title,
    required String artist,
    required bool isPlaying,
    required int progressPercent,
    String? artworkPath,
    String? accentHex,
  });

  /// Dismisses any active HyperIsland playback notification.
  Future<void> dismissPlaybackIsland();
}

/// Production [HyperIslandGateway] backed by `MethodChannel("com.darkether.app/hyperisland")`.
///
/// Every call is fail-safe and swallows platform exceptions so playback is never
/// interrupted on devices that restrict Focus Notifications.
class MethodChannelHyperIslandGateway implements HyperIslandGateway {
  const MethodChannelHyperIslandGateway({
    MethodChannel? channel,
  }) : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.darkether.app/hyperisland';

  final MethodChannel _channel;

  @override
  Future<HyperIslandDeviceInfo> detectDevice() async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'isXiaomiHyperOs',
      );
      if (raw == null) return HyperIslandDeviceInfo.unsupported;
      return HyperIslandDeviceInfo.fromMap(raw);
    } on MissingPluginException {
      return HyperIslandDeviceInfo.unsupported;
    } on PlatformException {
      return HyperIslandDeviceInfo.unsupported;
    } catch (_) {
      return HyperIslandDeviceInfo.unsupported;
    }
  }

  @override
  Future<bool> updatePlaybackIsland({
    required String title,
    required String artist,
    required bool isPlaying,
    required int progressPercent,
    String? artworkPath,
    String? accentHex,
  }) async {
    try {
      final result = await _channel.invokeMethod<bool>(
        'updatePlaybackIsland',
        <String, Object?>{
          'title': title,
          'artist': artist,
          'isPlaying': isPlaying,
          'progressPercent': progressPercent.clamp(0, 100),
          'artworkPath': artworkPath,
          'accentHex': accentHex,
        },
      );
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> dismissPlaybackIsland() async {
    try {
      await _channel.invokeMethod<bool>('dismissPlaybackIsland');
    } catch (_) {
      // Never propagate notification errors to playback lifecycle.
    }
  }
}

/// Synchronizes playback state from [DarkEtherAudioHandler] to Xiaomi HyperIsland
/// with rate-limiting and user toggle persistence in [SharedPreferences].
class HyperIslandPlaybackSync {
  HyperIslandPlaybackSync({
    required HyperIslandGateway gateway,
    required MediaPathResolver pathResolver,
    Future<SharedPreferences> Function()? prefsLoader,
    DateTime Function()? clock,
  })  : _gateway = gateway,
        _pathResolver = pathResolver,
        _prefsLoader = prefsLoader ?? SharedPreferences.getInstance,
        _clock = clock ?? DateTime.now;

  static const String enabledPrefKey = 'darkether_hyperisland_focus_enabled';
  static const Duration _progressUpdateInterval = Duration(milliseconds: 900);

  final HyperIslandGateway _gateway;
  final MediaPathResolver _pathResolver;
  final Future<SharedPreferences> Function() _prefsLoader;
  final DateTime Function() _clock;

  HyperIslandDeviceInfo _deviceInfo = HyperIslandDeviceInfo.unsupported;
  bool _enabled = false;
  bool _initialized = false;

  String? _lastTrackId;
  bool? _lastIsPlaying;
  int? _lastProgressPercent;
  String? _lastAccentHex;
  DateTime? _lastEmitTime;

  Track? _cachedTrack;
  bool _cachedIsPlaying = false;
  int _cachedProgressPercent = 0;
  Color _cachedAccentColor = DarkEtherPalette.primaryViolet;

  HyperIslandDeviceInfo get deviceInfo => _deviceInfo;
  bool get isEnabled => _enabled;

  /// Detects device support and loads the user's Focus API preference.
  ///
  /// Defaults to `true` on Xiaomi/Redmi/POCO devices and `false` elsewhere.
  Future<void> initialize() async {
    if (_initialized) return;
    try {
      _deviceInfo = await _gateway.detectDevice();
      final prefs = await _prefsLoader();
      final stored = prefs.getBool(enabledPrefKey);
      _enabled = stored ?? _deviceInfo.isXiaomi;
    } catch (_) {
      _enabled = false;
    } finally {
      _initialized = true;
    }
  }

  /// Updates the user toggle in-memory and immediately dismisses or refreshes the island.
  Future<void> setEnabled(bool enabled) async {
    _enabled = enabled;
    if (!enabled) {
      _resetLastSentState();
      await _gateway.dismissPlaybackIsland();
      return;
    }

    final track = _cachedTrack;
    if (track != null) {
      await _pushNow(
        track: track,
        isPlaying: _cachedIsPlaying,
        progressPercent: _cachedProgressPercent,
        accentColor: _cachedAccentColor,
      );
    }
  }

  /// Pushes a playback update to HyperIsland when enabled, throttling frequent
  /// position ticks while forwarding state/track transitions immediately.
  void onPlaybackUpdated({
    required Track? track,
    required bool isPlaying,
    required Duration position,
    required Duration? duration,
    required Color accentColor,
  }) {
    if (track == null) {
      _cachedTrack = null;
      unawaited(dismiss());
      return;
    }

    final totalMs = (duration != null && duration > Duration.zero)
        ? duration.inMilliseconds
        : track.durationMs;
    final progressPercent = totalMs > 0
        ? ((position.inMilliseconds / totalMs) * 100).round().clamp(0, 100)
        : 0;

    _cachedTrack = track;
    _cachedIsPlaying = isPlaying;
    _cachedProgressPercent = progressPercent;
    _cachedAccentColor = accentColor;

    if (!_enabled) return;

    final accentHex = colorToHex(accentColor);
    final importantChange = _lastTrackId != track.id ||
        _lastIsPlaying != isPlaying ||
        _lastAccentHex != accentHex;

    if (!importantChange) {
      if (_lastProgressPercent == progressPercent) return;
      final lastEmit = _lastEmitTime;
      if (lastEmit != null &&
          _clock().difference(lastEmit) < _progressUpdateInterval) {
        return;
      }
    }

    unawaited(
      _pushNow(
        track: track,
        isPlaying: isPlaying,
        progressPercent: progressPercent,
        accentColor: accentColor,
      ),
    );
  }

  /// Dismisses any active HyperIsland notification and clears cached emission state.
  Future<void> dismiss() async {
    _resetLastSentState();
    await _gateway.dismissPlaybackIsland();
  }

  Future<void> _pushNow({
    required Track track,
    required bool isPlaying,
    required int progressPercent,
    required Color accentColor,
  }) async {
    final accentHex = colorToHex(accentColor);
    _lastTrackId = track.id;
    _lastIsPlaying = isPlaying;
    _lastProgressPercent = progressPercent;
    _lastAccentHex = accentHex;
    _lastEmitTime = _clock();

    String? resolvedArtworkPath;
    final relArt = track.relativeArtworkPath?.trim();
    if (relArt != null && relArt.isNotEmpty) {
      try {
        final File artFile = _pathResolver.resolveFile(relArt);
        if (artFile.existsSync()) {
          resolvedArtworkPath = artFile.path;
        }
      } on ArgumentError {
        resolvedArtworkPath = null;
      }
    }

    await _gateway.updatePlaybackIsland(
      title: track.title,
      artist: track.artist.isNotEmpty ? track.artist : 'DarkEther Audio',
      isPlaying: isPlaying,
      progressPercent: progressPercent,
      artworkPath: resolvedArtworkPath,
      accentHex: accentHex,
    );
  }

  void _resetLastSentState() {
    _lastTrackId = null;
    _lastIsPlaying = null;
    _lastProgressPercent = null;
    _lastAccentHex = null;
    _lastEmitTime = null;
  }

  /// Formats a [Color] into an uppercase `#RRGGBB` string.
  static String colorToHex(Color color) {
    final r = (color.r * 255.0).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    final g = (color.g * 255.0).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    final b = (color.b * 255.0).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    return '#$r$g$b'.toUpperCase();
  }
}
