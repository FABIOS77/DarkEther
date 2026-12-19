import 'package:audio_service/audio_service.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';

/// Canonical `audio_service` notification and HyperIsland configuration for DarkEther.
abstract final class DarkEtherAudioServiceConfig {
  /// Stable Android notification channel ID for DarkEther playback controls.
  static const String channelId = 'com.darkether.app.channel.audio';

  /// User-visible Android notification channel name.
  static const String channelName = 'DarkEther Playback';

  /// User-visible channel description in Android / HyperOS notification settings.
  static const String channelDescription =
      'Controles de reproducción offline, pantalla de bloqueo y HyperIsland de DarkEther.';

  /// Monochrome notification small icon resource (`android/app/src/main/res/drawable/ic_stat_darkether.xml`).
  static const String notificationIcon = 'drawable/ic_stat_darkether';

  /// Notification accent color (`0xFF5B1FA6` — `amethystCore` / `DarkEtherPalette.deepViolet`).
  static const int notificationColorValue = 0xFF5B1FA6;

  /// Artwork downscale size (px) to keep MediaMetadata Binder payloads crisp and
  /// safe for Xiaomi HyperIsland and Android lockscreen rendering.
  static const int artworkDownscalePx = 512;

  /// Builds an [AudioServiceConfig] tailored for Xiaomi HyperOS, HyperIsland,
  /// lockscreen controls, and Bluetooth AVRCP.
  ///
  /// Note on `audio_service` invariant:
  /// `AudioServiceConfig` asserts `!androidNotificationOngoing || androidStopForegroundOnPause`.
  /// When [androidStopForegroundOnPause] is `false`, Android keeps the foreground
  /// service active on pause (which automatically makes the notification ongoing),
  /// so `androidNotificationOngoing` is normalized to `false` to prevent debug
  /// assertion failures while still preserving foreground lockscreen persistence.
  /// When [androidStopForegroundOnPause] is `true`, [androidNotificationOngoing]
  /// defaults to `true`.
  static AudioServiceConfig build({
    bool androidStopForegroundOnPause = false,
    bool? androidNotificationOngoing,
  }) {
    final effectiveOngoing = androidStopForegroundOnPause
        ? (androidNotificationOngoing ?? true)
        : false;

    return AudioServiceConfig(
      androidNotificationChannelId: channelId,
      androidNotificationChannelName: channelName,
      androidNotificationChannelDescription: channelDescription,
      notificationColor: DarkEtherPalette.deepViolet,
      androidNotificationIcon: notificationIcon,
      androidNotificationOngoing: effectiveOngoing,
      androidStopForegroundOnPause: androidStopForegroundOnPause,
      androidShowNotificationBadge: false,
      androidNotificationClickStartsActivity: true,
      androidResumeOnClick: true,
      artDownscaleWidth: artworkDownscalePx,
      artDownscaleHeight: artworkDownscalePx,
    );
  }
}
