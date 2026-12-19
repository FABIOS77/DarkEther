import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/library/application/library_providers.dart';
import 'package:darkether/features/player/application/player_providers.dart';
import 'package:darkether/features/player/domain/xiaomi_battery_guidance.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';
import 'package:darkether/shared/widgets/dark_ether_responsive.dart';

/// Settings screen featuring:
/// - Modular [backupSection] slot for AGENT-5's `.darkether` Backup/Restore UI.
/// - Interactive Xiaomi HyperOS battery & HyperIsland optimization guide
///   consuming [xiaomiBatteryGuideProvider].
/// - Branded DarkEther version & Shorebird OTA status card.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({
    super.key,
    this.backupSection,
  });

  /// Optional widget injected by `MERGE-GATE` / AGENT-5 for `.darkether`
  /// export/import controls.
  final Widget? backupSection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final guideAsync = ref.watch(xiaomiBatteryGuideProvider);
    final hyperIslandAsync = ref.watch(hyperIslandSettingsProvider);
    final versionLabel = ref.watch(appVersionLabelProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        final mode = DarkEtherResponsive.modeFor(constraints);
        final compact = mode == DarkEtherLayoutMode.floatingCompact;
        final isLandscape = mode == DarkEtherLayoutMode.splitLandscape;
        final pad = compact ? 10.0 : 16.0;

        return ListView(
          padding: EdgeInsets.fromLTRB(
            pad,
            compact ? 10 : 14,
            pad,
            compact ? 28 : (isLandscape ? 32 : 168),
          ),
          children: <Widget>[
            Row(
              children: <Widget>[
                DarkEtherSectionIcon(
                  icon: Icons.settings_rounded,
                  compact: compact,
                ),
                SizedBox(width: compact ? 10 : 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Ajustes',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: compact
                            ? textTheme.titleLarge
                            : textTheme.headlineMedium,
                      ),
                      if (!compact) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(
                          'Respaldo .darkether, Xiaomi HyperOS y versión',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            SizedBox(height: compact ? 10 : 16),
            // Reserved Backup / Restore slot for AGENT-5
            backupSection ?? const _DefaultBackupPlaceholderCard(),
            SizedBox(height: compact ? 10 : 16),
            // Xiaomi HyperIsland Experimental Focus API Toggle
            hyperIslandAsync.when(
              loading: () => const SizedBox.shrink(),
              error: (_, _) => const SizedBox.shrink(),
              data: (islandState) => _HyperIslandFocusToggleCard(
                state: islandState,
                compact: compact,
                onChanged: (value) => ref
                    .read(hyperIslandSettingsProvider.notifier)
                    .setEnabled(value),
              ),
            ),
            SizedBox(height: compact ? 10 : 16),
            // Xiaomi HyperOS Battery & HyperIsland Optimization Guide
            guideAsync.when(
              loading: () => const Card(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
              error: (error, _) => Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'No se pudo cargar la guía HyperOS: $error',
                    style: textTheme.bodyMedium,
                  ),
                ),
              ),
              data: (guideState) => _XiaomiBatteryGuideCard(
                guideState: guideState,
                compact: compact,
                onMarkVerified: () => ref
                    .read(xiaomiBatteryGuideProvider.notifier)
                    .markVerified(),
                onDismiss: () => ref
                    .read(xiaomiBatteryGuideProvider.notifier)
                    .dismissBanner(),
                onReset: () => ref
                    .read(xiaomiBatteryGuideProvider.notifier)
                    .resetGuide(),
              ),
            ),
            SizedBox(height: compact ? 10 : 16),
            // Version & Shorebird OTA Info
            Card(
              child: Padding(
                padding: EdgeInsets.all(compact ? 12 : 16),
                child: Row(
                  children: <Widget>[
                    DarkEtherBrandMark(
                      size: compact ? 38 : 48,
                      borderRadius: 12,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text('DarkEther Audio', style: textTheme.titleMedium),
                          const SizedBox(height: 2),
                          Text(
                            versionLabel,
                            style: textTheme.bodySmall?.copyWith(
                              color: colors.etherGlow,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Almacenamiento 100% offline con rutas relativas portables y parches OTA Shorebird.',
                            style: textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _HyperIslandFocusToggleCard extends StatelessWidget {
  const _HyperIslandFocusToggleCard({
    required this.state,
    required this.compact,
    required this.onChanged,
  });

  final HyperIslandSettingsState state;
  final bool compact;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final device = state.deviceInfo;
    final badgeText = device.hyperOsVersion.isNotEmpty
        ? device.hyperOsVersion
        : (device.isXiaomi ? 'Xiaomi / HyperOS' : 'Focus API');

    return Card(
      child: Padding(
        padding: EdgeInsets.all(compact ? 10 : 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.blur_circular_rounded,
                  size: 20,
                  color: state.isEnabled
                      ? colors.neonViolet
                      : colors.textSecondary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Xiaomi HyperIsland experimental (Focus API)',
                    style: textTheme.titleSmall,
                  ),
                ),
                const SizedBox(width: 6),
                Switch.adaptive(
                  key: const Key('hyperisland_focus_toggle'),
                  value: state.isEnabled,
                  activeThumbColor: colors.etherGlow,
                  activeTrackColor: colors.primaryViolet.withValues(alpha: 0.55),
                  onChanged: onChanged,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Activa la isla nativa de Xiaomi HyperOS (param_v2) junto a la notificación MediaStyle estándar, actualizando solo al cambiar de pista o reproducir/pausar.',
              style: textTheme.bodySmall,
            ),
            if (!compact) ...<Widget>[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surfaceDark,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: state.isEnabled
                            ? colors.primaryViolet.withValues(alpha: 0.6)
                            : colors.surfaceBorder,
                      ),
                    ),
                    child: Text(
                      badgeText,
                      style: textTheme.labelSmall?.copyWith(
                        color: state.isEnabled
                            ? colors.etherGlow
                            : colors.textSecondary,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surfaceDark,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: colors.surfaceBorder),
                    ),
                    child: Text(
                      'MediaStyle Bluetooth activo',
                      style: textTheme.labelSmall,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DefaultBackupPlaceholderCard extends StatelessWidget {
  const _DefaultBackupPlaceholderCard();

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: <Widget>[
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: colors.deepViolet.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: colors.primaryViolet.withValues(alpha: 0.5),
                ),
              ),
              child: Icon(
                Icons.archive_rounded,
                color: colors.etherGlow,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Respaldo y Migración 1:1 (.darkether)',
                    style: textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Módulo de exportación e importación completa listo para conectarse vía backupSection.',
                    style: textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _XiaomiBatteryGuideCard extends StatelessWidget {
  const _XiaomiBatteryGuideCard({
    required this.guideState,
    required this.compact,
    required this.onMarkVerified,
    required this.onDismiss,
    required this.onReset,
  });

  final XiaomiBatteryGuideState guideState;
  final bool compact;
  final VoidCallback onMarkVerified;
  final VoidCallback onDismiss;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      child: Padding(
        padding: EdgeInsets.all(compact ? 12 : 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.bolt_rounded,
                  color: guideState.isVerifiedByUser
                      ? colors.etherGlow
                      : colors.neonViolet,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Guía Xiaomi HyperOS & HyperIsland',
                    style: textTheme.titleMedium,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: guideState.isVerifiedByUser
                        ? colors.primaryViolet.withValues(alpha: 0.25)
                        : colors.surfaceDark,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: guideState.isVerifiedByUser
                          ? colors.neonViolet
                          : colors.surfaceBorder,
                    ),
                  ),
                  child: Text(
                    guideState.isVerifiedByUser ? 'Verificado' : 'Pendiente',
                    style: textTheme.labelSmall?.copyWith(
                      color: guideState.isVerifiedByUser
                          ? colors.etherGlow
                          : colors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Asegura reproducción continua con pantalla apagada, controles Bluetooth AVRCP y píldora activa en HyperIsland.',
              style: textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            for (var i = 0; i < guideState.steps.length; i++)
              _BatteryGuideStepTile(
                index: i + 1,
                step: guideState.steps[i],
                verified: guideState.isVerifiedByUser,
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                if (!guideState.isVerifiedByUser)
                  FilledButton.icon(
                    onPressed: onMarkVerified,
                    icon: const Icon(Icons.verified_rounded, size: 18),
                    label: const Text('Marcar como configurado'),
                  ),
                if (!guideState.isVerifiedByUser && !guideState.isDismissed)
                  OutlinedButton(
                    onPressed: onDismiss,
                    child: const Text('Ocultar aviso'),
                  ),
                if (guideState.isVerifiedByUser || guideState.isDismissed)
                  OutlinedButton.icon(
                    onPressed: onReset,
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('Restablecer guía'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BatteryGuideStepTile extends StatelessWidget {
  const _BatteryGuideStepTile({
    required this.index,
    required this.step,
    required this.verified,
  });

  final int index;
  final XiaomiBatteryGuideStep step;
  final bool verified;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.surfaceDark,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.surfaceBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          CircleAvatar(
            radius: 12,
            backgroundColor: verified
                ? colors.primaryViolet.withValues(alpha: 0.35)
                : colors.surfaceElevated,
            child: verified
                ? Icon(Icons.check_rounded, size: 14, color: colors.etherGlow)
                : Text(
                    '$index',
                    style: textTheme.labelSmall?.copyWith(
                      color: colors.neonViolet,
                    ),
                  ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(step.title, style: textTheme.titleSmall),
                    ),
                    if (!step.isRequired)
                      Text(
                        'Opcional',
                        style: textTheme.labelSmall?.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(step.description, style: textTheme.bodySmall),
                const SizedBox(height: 5),
                Text(
                  step.settingsPath,
                  style: textTheme.labelSmall?.copyWith(
                    color: colors.etherGlow,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
