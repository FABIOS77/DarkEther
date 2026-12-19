import 'package:flutter/foundation.dart';

/// Android / Xiaomi HyperOS intent reference constants for user-initiated
/// battery and notification guidance (policy-safe: no restricted permissions).
abstract final class XiaomiSettingsIntents {
  static const String appDetailsSettings =
      'android.settings.APPLICATION_DETAILS_SETTINGS';
  static const String miuiAutoStartAction =
      'miui.intent.action.OP_AUTO_START';
  static const String miuiPowerKeeperPackage = 'com.miui.powerkeeper';
  static const String miuiPowerKeeperActivity =
      'com.miui.powerkeeper.ui.HiddenAppsConfigActivity';
  static const String notificationSettingsAction =
      'android.settings.APP_NOTIFICATION_SETTINGS';
}

/// A single actionable step in the Xiaomi HyperOS background playback guide.
@immutable
class XiaomiBatteryGuideStep {
  const XiaomiBatteryGuideStep({
    required this.id,
    required this.title,
    required this.description,
    required this.settingsPath,
    this.isRequired = true,
  });

  final String id;
  final String title;
  final String description;
  final String settingsPath;
  final bool isRequired;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is XiaomiBatteryGuideStep &&
        other.id == id &&
        other.title == title &&
        other.description == description &&
        other.settingsPath == settingsPath &&
        other.isRequired == isRequired;
  }

  @override
  int get hashCode =>
      Object.hash(id, title, description, settingsPath, isRequired);
}

/// Snapshot of Xiaomi HyperOS battery & HyperIsland guidance state.
@immutable
class XiaomiBatteryGuideState {
  const XiaomiBatteryGuideState({
    required this.isAndroidPlatform,
    required this.isVerifiedByUser,
    required this.isDismissed,
    required this.steps,
  });

  final bool isAndroidPlatform;
  final bool isVerifiedByUser;
  final bool isDismissed;
  final List<XiaomiBatteryGuideStep> steps;

  /// Whether the UI should surface the non-intrusive HyperOS battery reminder.
  bool get shouldShowBanner =>
      isAndroidPlatform && !isVerifiedByUser && !isDismissed;

  XiaomiBatteryGuideState copyWith({
    bool? isAndroidPlatform,
    bool? isVerifiedByUser,
    bool? isDismissed,
    List<XiaomiBatteryGuideStep>? steps,
  }) {
    return XiaomiBatteryGuideState(
      isAndroidPlatform: isAndroidPlatform ?? this.isAndroidPlatform,
      isVerifiedByUser: isVerifiedByUser ?? this.isVerifiedByUser,
      isDismissed: isDismissed ?? this.isDismissed,
      steps: steps ?? this.steps,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is XiaomiBatteryGuideState &&
        other.isAndroidPlatform == isAndroidPlatform &&
        other.isVerifiedByUser == isVerifiedByUser &&
        other.isDismissed == isDismissed &&
        listEquals(other.steps, steps);
  }

  @override
  int get hashCode => Object.hash(
        isAndroidPlatform,
        isVerifiedByUser,
        isDismissed,
        Object.hashAll(steps),
      );
}
