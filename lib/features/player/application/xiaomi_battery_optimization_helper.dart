import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:darkether/features/player/domain/xiaomi_battery_guidance.dart';

/// Policy-safe helper that manages Xiaomi HyperOS / MIUI background playback
/// battery optimization guidance and user verification status without requiring
/// restricted native permissions or extra plugins.
class XiaomiBatteryOptimizationHelper {
  XiaomiBatteryOptimizationHelper({
    Future<SharedPreferences> Function()? prefsLoader,
    bool? isAndroidOverride,
  })  : _prefsLoader = prefsLoader ?? SharedPreferences.getInstance,
        _isAndroidOverride = isAndroidOverride;

  static const String verifiedPrefKey = 'darkether_hyperos_battery_verified';
  static const String dismissedPrefKey = 'darkether_hyperos_battery_dismissed';

  final Future<SharedPreferences> Function() _prefsLoader;
  final bool? _isAndroidOverride;

  /// Canonical step-by-step instructions for Xiaomi HyperOS background resilience.
  static const List<XiaomiBatteryGuideStep> defaultHyperOsSteps =
      <XiaomiBatteryGuideStep>[
    XiaomiBatteryGuideStep(
      id: 'battery_no_restrictions',
      title: 'Ahorro de batería: Sin restricciones',
      description:
          'Evita que HyperOS pause o cierre el motor de audio cuando la pantalla está apagada.',
      settingsPath:
          'Ajustes > Aplicaciones > Administrar aplicaciones > DarkEther > Ahorro de batería > Sin restricciones',
      isRequired: true,
    ),
    XiaomiBatteryGuideStep(
      id: 'background_autostart',
      title: 'Permitir inicio automático en segundo plano',
      description:
          'Mantiene activo el servicio de medios y los botones AVRCP de audífonos Bluetooth.',
      settingsPath:
          'Ajustes > Aplicaciones > Administrar aplicaciones > DarkEther > Inicio automático en segundo plano',
      isRequired: true,
    ),
    XiaomiBatteryGuideStep(
      id: 'hyperisland_notifications',
      title: 'Notificaciones de DarkEther Playback y HyperIsland',
      description:
          'Permite mostrar controles en pantalla de bloqueo, barra de estado y Xiaomi HyperIsland.',
      settingsPath:
          'Ajustes > Notificaciones y barra de estado > DarkEther > DarkEther Playback (Permitir)',
      isRequired: true,
    ),
    XiaomiBatteryGuideStep(
      id: 'lock_in_recents',
      title: 'Bloquear DarkEther en Recientes (opcional)',
      description:
          'Reduce cierres agresivos de memoria durante sesiones largas en segundo plano.',
      settingsPath:
          'Apps recientes > Mantén presionada DarkEther > Toca el ícono de candado',
      isRequired: false,
    ),
  ];

  /// Returns whether the host platform is Android (injectable for unit tests).
  bool get isAndroidPlatform =>
      _isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);

  /// Loads the persisted Xiaomi HyperOS battery optimization state.
  Future<XiaomiBatteryGuideState> loadState() async {
    final prefs = await _prefsLoader();
    final isVerified = prefs.getBool(verifiedPrefKey) ?? false;
    final isDismissed = prefs.getBool(dismissedPrefKey) ?? false;

    return XiaomiBatteryGuideState(
      isAndroidPlatform: isAndroidPlatform,
      isVerifiedByUser: isVerified,
      isDismissed: isDismissed,
      steps: defaultHyperOsSteps,
    );
  }

  /// Marks that the user confirmed HyperOS battery settings are unrestricted.
  Future<XiaomiBatteryGuideState> markVerified() async {
    final prefs = await _prefsLoader();
    await prefs.setBool(verifiedPrefKey, true);
    await prefs.setBool(dismissedPrefKey, false);
    return loadState();
  }

  /// Dismisses the non-intrusive reminder banner without marking as verified.
  Future<XiaomiBatteryGuideState> dismissBanner() async {
    final prefs = await _prefsLoader();
    await prefs.setBool(dismissedPrefKey, true);
    return loadState();
  }

  /// Resets verification and dismissal flags so the user can review the guide again.
  Future<XiaomiBatteryGuideState> resetGuide() async {
    final prefs = await _prefsLoader();
    await prefs.remove(verifiedPrefKey);
    await prefs.remove(dismissedPrefKey);
    return loadState();
  }
}

/// Manual Riverpod 3 [AsyncNotifier] exposing Xiaomi HyperOS battery guidance state.
class XiaomiBatteryGuideNotifier extends AsyncNotifier<XiaomiBatteryGuideState> {
  @override
  FutureOr<XiaomiBatteryGuideState> build() {
    final helper = ref.watch(xiaomiBatteryHelperProvider);
    return helper.loadState();
  }

  /// Records that the user completed the HyperOS battery optimization checklist.
  Future<void> markVerified() async {
    final helper = ref.read(xiaomiBatteryHelperProvider);
    state = AsyncData<XiaomiBatteryGuideState>(await helper.markVerified());
  }

  /// Hides the HyperOS battery reminder banner.
  Future<void> dismissBanner() async {
    final helper = ref.read(xiaomiBatteryHelperProvider);
    state = AsyncData<XiaomiBatteryGuideState>(await helper.dismissBanner());
  }

  /// Re-enables the HyperOS battery checklist.
  Future<void> resetGuide() async {
    final helper = ref.read(xiaomiBatteryHelperProvider);
    state = AsyncData<XiaomiBatteryGuideState>(await helper.resetGuide());
  }
}

/// Manual Riverpod 3 provider for [XiaomiBatteryOptimizationHelper].
final xiaomiBatteryHelperProvider = Provider<XiaomiBatteryOptimizationHelper>(
  (ref) => XiaomiBatteryOptimizationHelper(),
);

/// Manual Riverpod 3 [AsyncNotifierProvider] for Xiaomi HyperOS battery guidance.
final xiaomiBatteryGuideProvider =
    AsyncNotifierProvider<XiaomiBatteryGuideNotifier, XiaomiBatteryGuideState>(
  XiaomiBatteryGuideNotifier.new,
);
