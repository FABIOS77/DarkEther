import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/backup/application/backup_providers.dart';
import 'package:darkether/features/backup/domain/backup_models.dart';

/// Modular, multi-window-responsive backup & restore section for DarkEther.
///
/// Consumes all colors strictly from [DarkEtherColors] and [ThemeData] tokens
/// (zero hardcoded hex colors) and adapts via [LayoutBuilder] for Xiaomi
/// HyperOS floating windows and split-screen layouts.
class BackupSection extends ConsumerWidget {
  const BackupSection({
    super.key,
    this.beforeSwap,
    this.onAfterRestore,
    this.padding = const EdgeInsets.all(16),
  });

  /// Optional per-screen override invoked before replacing live files on import.
  final Future<void> Function()? beforeSwap;

  /// Optional callback invoked after a successful 1:1 restore to trigger UI reloads.
  final Future<void> Function(BackupImportSummary summary)? onAfterRestore;

  /// Outer padding around the section container.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.darkEtherColors;
    final theme = Theme.of(context);
    final opState = ref.watch(backupControllerProvider);
    final metricsAsync = ref.watch(backupStorageMetricsProvider);

    return Padding(
      padding: padding,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompact = constraints.maxWidth < 360;
          final isWide = constraints.maxWidth >= 600;

          final metricsCard = _StorageMetricsCard(
            metricsAsync: metricsAsync,
            isCompact: isCompact,
            onRefresh: () => ref.invalidate(backupStorageMetricsProvider),
          );

          final actionsCard = _BackupActionsCard(
            state: opState,
            isCompact: isCompact,
            onExport: () =>
                ref.read(backupControllerProvider.notifier).exportFullBackup(),
            onShare: () =>
                ref.read(backupControllerProvider.notifier).shareBackup(),
            onSaveToFolder: () => ref
                .read(backupControllerProvider.notifier)
                .saveLastBackupToFolder(),
            onImport: () => _handleImportFlow(context, ref),
            onPurgeOrphans: () => ref
                .read(backupControllerProvider.notifier)
                .purgeOrphanedMediaFiles(),
            onDismissFeedback: () =>
                ref.read(backupControllerProvider.notifier).clearFeedback(),
          );

          return DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceDark,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: colors.surfaceBorder),
            ),
            child: Padding(
              padding: EdgeInsets.all(isCompact ? 12 : 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  _BackupHeader(isCompact: isCompact),
                  SizedBox(height: isCompact ? 12 : 16),
                  if (isWide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Expanded(child: metricsCard),
                        const SizedBox(width: 16),
                        Expanded(child: actionsCard),
                      ],
                    )
                  else ...<Widget>[
                    metricsCard,
                    SizedBox(height: isCompact ? 12 : 14),
                    actionsCard,
                  ],
                  if (opState.isBusy && opState.progress != null) ...<Widget>[
                    const SizedBox(height: 14),
                    RepaintBoundary(
                      child: _BackupProgressBanner(
                        progress: opState.progress!,
                      ),
                    ),
                  ],
                  if (!opState.isBusy &&
                      (opState.errorMessage != null ||
                          opState.statusMessage != null)) ...<Widget>[
                    const SizedBox(height: 12),
                    _BackupFeedbackBanner(
                      message: opState.errorMessage ?? opState.statusMessage!,
                      isError: opState.errorMessage != null,
                      onDismiss: () => ref
                          .read(backupControllerProvider.notifier)
                          .clearFeedback(),
                      theme: theme,
                      colors: colors,
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _handleImportFlow(BuildContext context, WidgetRef ref) async {
    final notifier = ref.read(backupControllerProvider.notifier);
    final picked = await notifier.pickAndInspectBackup();
    if (picked == null || !context.mounted) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _ImportConfirmationDialog(
        archivePath: picked.archivePath,
        manifest: picked.manifest,
      ),
    );

    if (confirmed != true || !context.mounted) {
      return;
    }

    await notifier.importFullBackup(
      archivePath: picked.archivePath,
      beforeSwap: beforeSwap,
      onAfterRestore: onAfterRestore,
    );
  }
}

class _BackupHeader extends StatelessWidget {
  const _BackupHeader({required this.isCompact});

  final bool isCompact;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        RepaintBoundary(
          child: Container(
            width: isCompact ? 40 : 44,
            height: isCompact ? 40 : 44,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  colors.primaryViolet,
                  colors.deepViolet,
                ],
              ),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: colors.neonViolet.withValues(alpha: 0.45),
              ),
            ),
            child: Icon(
              Icons.inventory_2_outlined,
              color: colors.etherGlow,
              size: isCompact ? 20 : 22,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                'Respaldo Portable 1:1',
                style: isCompact ? textTheme.titleMedium : textTheme.titleLarge,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 2),
              Text(
                'Exporta o restaura tu biblioteca completa en formato .darkether',
                style: textTheme.bodySmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StorageMetricsCard extends StatelessWidget {
  const _StorageMetricsCard({
    required this.metricsAsync,
    required this.isCompact,
    required this.onRefresh,
  });

  final AsyncValue<BackupStorageMetrics> metricsAsync;
  final bool isCompact;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      padding: EdgeInsets.all(isCompact ? 12 : 14),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.surfaceBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.storage_rounded,
                size: 18,
                color: colors.neonViolet,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Almacenamiento ocupado',
                  style: textTheme.titleSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                onPressed: onRefresh,
                tooltip: 'Actualizar métricas',
                constraints: const BoxConstraints(
                  minWidth: 48,
                  minHeight: 48,
                ),
                icon: Icon(
                  Icons.refresh_rounded,
                  size: 18,
                  color: colors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          metricsAsync.when(
            loading: () => Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.neonViolet,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Calculando espacio ocupado...',
                      style: textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
            error: (error, _) => Text(
              'No se pudieron calcular las métricas: $error',
              style: textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
            data: (metrics) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      formatBackupBytes(metrics.totalBytes),
                      style: textTheme.headlineSmall?.copyWith(
                        color: colors.etherGlow,
                      ),
                    ),
                    _MetricPill(
                      label: '${metrics.trackCount} pistas',
                    ),
                    _MetricPill(
                      label: '${metrics.playlistCount} playlists',
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    _BreakdownChip(
                      icon: Icons.music_note_rounded,
                      label: 'Audio: ${formatBackupBytes(metrics.audioBytes)}',
                    ),
                    _BreakdownChip(
                      icon: Icons.image_outlined,
                      label:
                          'Carátulas: ${formatBackupBytes(metrics.artworkBytes)}',
                    ),
                    _BreakdownChip(
                      icon: Icons.dataset_outlined,
                      label: 'DB: ${formatBackupBytes(metrics.databaseBytes)}',
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Divider(color: colors.surfaceBorder, height: 1),
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.history_rounded,
                      size: 16,
                      color: colors.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            'Último respaldo',
                            style: textTheme.labelMedium,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _formatLastBackupSummary(metrics),
                            style: textTheme.bodySmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _formatLastBackupSummary(BackupStorageMetrics metrics) {
    final lastAt = metrics.lastBackupAt;
    if (lastAt == null) {
      return 'Aún no has creado un respaldo .darkether.';
    }
    final formattedDate = _formatTimestamp(lastAt);
    final sizeText = metrics.lastBackupSizeBytes != null
        ? ' • ${formatBackupBytes(metrics.lastBackupSizeBytes!)}'
        : '';
    return '$formattedDate$sizeText';
  }
}

class _BackupActionsCard extends StatelessWidget {
  const _BackupActionsCard({
    required this.state,
    required this.isCompact,
    required this.onExport,
    required this.onShare,
    required this.onSaveToFolder,
    required this.onImport,
    required this.onPurgeOrphans,
    required this.onDismissFeedback,
  });

  final BackupOperationState state;
  final bool isCompact;
  final VoidCallback onExport;
  final VoidCallback onShare;
  final VoidCallback onSaveToFolder;
  final VoidCallback onImport;
  final VoidCallback onPurgeOrphans;
  final VoidCallback onDismissFeedback;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final isBusy = state.isBusy;
    final lastExport = state.lastExport;

    return Container(
      padding: EdgeInsets.all(isCompact ? 12 : 14),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.surfaceBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.swap_horiz_rounded,
                size: 18,
                color: colors.neonViolet,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Acciones de migración',
                  style: textTheme.titleSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: isBusy ? null : onExport,
            style: FilledButton.styleFrom(
              minimumSize: const Size(double.infinity, 48),
              padding: EdgeInsets.symmetric(
                horizontal: isCompact ? 12 : 18,
                vertical: 12,
              ),
              backgroundColor: colors.primaryViolet,
              foregroundColor: colors.textPrimary,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                const Icon(Icons.archive_outlined, size: 20),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    state.status == BackupOperationStatus.exporting
                        ? 'Exportando respaldo...'
                        : 'Exportar respaldo .darkether',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: isBusy ? null : onImport,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 48),
              padding: EdgeInsets.symmetric(
                horizontal: isCompact ? 12 : 18,
                vertical: 12,
              ),
              foregroundColor: colors.etherGlow,
              side: BorderSide(color: colors.neonViolet.withValues(alpha: 0.65)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                const Icon(Icons.unarchive_outlined, size: 20),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    state.status == BackupOperationStatus.importing
                        ? 'Restaurando biblioteca...'
                        : 'Importar respaldo .darkether',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            key: const Key('backup_purge_orphans_button'),
            onPressed: isBusy ? null : onPurgeOrphans,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 48),
              padding: EdgeInsets.symmetric(
                horizontal: isCompact ? 12 : 18,
                vertical: 12,
              ),
              foregroundColor: colors.textSecondary,
              side: BorderSide(color: colors.surfaceBorder),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                const Icon(Icons.cleaning_services_outlined, size: 19),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    state.status == BackupOperationStatus.cleaning
                        ? 'Limpiando archivos residuales...'
                        : 'Limpiar archivos residuales',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          if (lastExport != null) ...<Widget>[
            const SizedBox(height: 12),
            Divider(color: colors.surfaceBorder, height: 1),
            const SizedBox(height: 10),
            Text(
              'Archivo listo: ${p.basename(lastExport.archivePath)}',
              style: textTheme.labelMedium?.copyWith(color: colors.textPrimary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: isBusy ? null : onShare,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    foregroundColor: colors.textPrimary,
                    side: BorderSide(color: colors.surfaceBorder),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(Icons.share_rounded, size: 18),
                  label: const Text('Compartir'),
                ),
                OutlinedButton.icon(
                  onPressed: isBusy ? null : onSaveToFolder,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    foregroundColor: colors.textPrimary,
                    side: BorderSide(color: colors.surfaceBorder),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(Icons.folder_copy_outlined, size: 18),
                  label: const Text('Guardar en carpeta'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _BackupProgressBanner extends StatelessWidget {
  const _BackupProgressBanner({required this.progress});

  final BackupProgress progress;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.obsidianBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: colors.primaryViolet.withValues(alpha: 0.6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  progress.message,
                  style: textTheme.bodySmall?.copyWith(
                    color: colors.textPrimary,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${progress.percentage}%',
                style: textTheme.labelLarge?.copyWith(
                  color: colors.neonViolet,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: progress.clampedProgress,
              minHeight: 6,
              backgroundColor: colors.surfaceBorder,
              valueColor: AlwaysStoppedAnimation<Color>(colors.neonViolet),
            ),
          ),
        ],
      ),
    );
  }
}

class _BackupFeedbackBanner extends StatelessWidget {
  const _BackupFeedbackBanner({
    required this.message,
    required this.isError,
    required this.onDismiss,
    required this.theme,
    required this.colors,
  });

  final String message;
  final bool isError;
  final VoidCallback onDismiss;
  final ThemeData theme;
  final DarkEtherColors colors;

  @override
  Widget build(BuildContext context) {
    final accentColor = isError ? theme.colorScheme.error : colors.neonViolet;
    final bgColor = isError
        ? theme.colorScheme.errorContainer
        : colors.deepViolet.withValues(alpha: 0.28);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accentColor.withValues(alpha: 0.6)),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            isError ? Icons.error_outline_rounded : Icons.check_circle_outline,
            color: accentColor,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.textPrimary,
              ),
            ),
          ),
          IconButton(
            onPressed: onDismiss,
            tooltip: 'Cerrar aviso',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: colors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _ImportConfirmationDialog extends StatelessWidget {
  const _ImportConfirmationDialog({
    required this.archivePath,
    required this.manifest,
  });

  final String archivePath;
  final BackupManifest manifest;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final theme = Theme.of(context);

    return AlertDialog(
      title: Row(
        children: <Widget>[
          Icon(
            Icons.warning_amber_rounded,
            color: theme.colorScheme.error,
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text('¿Reemplazar biblioteca actual?'),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              'Al restaurar este archivo .darkether se reemplazarán tus pistas, '
              'playlists, portadas y preferencias actuales de forma atómica. '
              'Si el respaldo presenta fallos, se hará rollback automático.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.surfaceDark,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.surfaceBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    p.basename(archivePath),
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colors.etherGlow,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Pistas: ${manifest.trackCount}  •  Playlists: ${manifest.playlistCount}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Exportado: ${_formatTimestamp(manifest.exportedAt)}',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Esquema v${manifest.schemaVersion}  •  App ${manifest.appVersion}',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            foregroundColor: colors.textSecondary,
          ),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          style: FilledButton.styleFrom(
            minimumSize: const Size(48, 48),
            backgroundColor: colors.primaryViolet,
            foregroundColor: colors.textPrimary,
          ),
          child: const Text('Reemplazar y restaurar'),
        ),
      ],
    );
  }
}

class _MetricPill extends StatelessWidget {
  const _MetricPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: colors.deepViolet.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.primaryViolet.withValues(alpha: 0.45)),
      ),
      child: Text(
        label,
        style: textTheme.labelMedium?.copyWith(color: colors.etherGlow),
      ),
    );
  }
}

class _BreakdownChip extends StatelessWidget {
  const _BreakdownChip({
    required this.icon,
    required this.label,
  });

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: colors.surfaceDark,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.surfaceBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 14, color: colors.textSecondary),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              style: textTheme.labelSmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

String _formatTimestamp(DateTime utcTimestamp) {
  final local = utcTimestamp.toLocal();
  String pad2(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${pad2(local.month)}-${pad2(local.day)} '
      '${pad2(local.hour)}:${pad2(local.minute)}';
}
