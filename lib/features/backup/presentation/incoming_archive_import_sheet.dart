import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/backup/application/backup_providers.dart';
import 'package:darkether/features/backup/domain/backup_models.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';

/// Unified DarkEther bottom sheet for importing `.darkether` archives opened
/// from WhatsApp, Telegram, file managers, Playlists, or Settings.
///
/// - For `playlist_bundle`: displays playlist metadata, offers merge strategy
///   selection when a playlist with the same name already exists, and triggers
///   non-destructive `mergePlaylistBundle`.
/// - For `full_backup`: lets the user pick between **Combinar con mi biblioteca
///   (recomendado)** (`mergeFullBackup`) and **Reemplazar todo 1:1**
///   (`importFullBackup`).
class IncomingArchiveImportSheet extends ConsumerStatefulWidget {
  const IncomingArchiveImportSheet({
    super.key,
    required this.archivePath,
    required this.manifest,
    this.beforeSwap,
    this.onAfterRestore,
  });

  final String archivePath;
  final BackupManifest manifest;
  final Future<void> Function()? beforeSwap;
  final Future<void> Function(BackupImportSummary summary)? onAfterRestore;

  static Future<bool?> show(
    BuildContext context, {
    required String archivePath,
    required BackupManifest manifest,
    Future<void> Function()? beforeSwap,
    Future<void> Function(BackupImportSummary summary)? onAfterRestore,
  }) {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      useSafeArea: true,
      builder: (context) => IncomingArchiveImportSheet(
        archivePath: archivePath,
        manifest: manifest,
        beforeSwap: beforeSwap,
        onAfterRestore: onAfterRestore,
      ),
    );
  }

  @override
  ConsumerState<IncomingArchiveImportSheet> createState() =>
      _IncomingArchiveImportSheetState();
}

class _IncomingArchiveImportSheetState
    extends ConsumerState<IncomingArchiveImportSheet> {
  PlaylistMergeStrategy _playlistStrategy =
      PlaylistMergeStrategy.createIfNameExists;
  BackupImportMode _fullBackupMode = BackupImportMode.merge;
  bool _isExecuting = false;
  String? _localError;

  Future<void> _executeImport() async {
    if (_isExecuting) return;
    setState(() {
      _isExecuting = true;
      _localError = null;
    });

    final notifier = ref.read(backupControllerProvider.notifier);
    bool succeeded = false;

    if (widget.manifest.isPlaylistBundle) {
      final merge = await notifier.mergePlaylistBundle(
        archivePath: widget.archivePath,
        strategy: _playlistStrategy,
        onAfterRestore: widget.onAfterRestore,
      );
      succeeded = merge != null;
    } else if (_fullBackupMode == BackupImportMode.merge) {
      final merge = await notifier.mergeFullBackup(
        archivePath: widget.archivePath,
        onAfterRestore: widget.onAfterRestore,
      );
      succeeded = merge != null;
    } else {
      final restored = await notifier.importFullBackup(
        archivePath: widget.archivePath,
        beforeSwap: widget.beforeSwap,
        onAfterRestore: widget.onAfterRestore,
      );
      succeeded = restored != null;
    }

    if (!mounted) return;
    if (succeeded) {
      Navigator.of(context).pop(true);
      return;
    }

    final opState = ref.read(backupControllerProvider);
    setState(() {
      _isExecuting = false;
      _localError = opState.errorMessage ??
          'No se pudo importar el archivo .darkether.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final opState = ref.watch(backupControllerProvider);
    final playlists = _readPlaylistsSafely(ref);

    final manifest = widget.manifest;
    final isPlaylist = manifest.isPlaylistBundle;
    final incomingName = manifest.playlistName ?? 'Playlist compartida';
    final hasNameCollision = isPlaylist &&
        playlists.any(
          (pl) => pl.name.trim().toLowerCase() == incomingName.toLowerCase(),
        );

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 340;
        final pad = compact ? 14.0 : 20.0;

        return PopScope(
          canPop: !_isExecuting,
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(pad, 12, pad, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: colors.surfaceBorder,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      Container(
                        width: compact ? 38 : 44,
                        height: compact ? 38 : 44,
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
                            color: colors.neonViolet.withValues(alpha: 0.5),
                          ),
                        ),
                        child: Icon(
                          isPlaylist
                              ? Icons.queue_music_rounded
                              : Icons.inventory_2_outlined,
                          color: colors.etherGlow,
                          size: compact ? 20 : 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              isPlaylist
                                  ? 'Importar playlist .darkether'
                                  : 'Importar respaldo .darkether',
                              style: compact
                                  ? textTheme.titleMedium
                                  : textTheme.titleLarge,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              p.basename(widget.archivePath),
                              style: textTheme.bodySmall?.copyWith(
                                color: colors.etherGlow,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: EdgeInsets.all(compact ? 10 : 12),
                    decoration: BoxDecoration(
                      color: colors.surfaceElevated,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: colors.surfaceBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        if (isPlaylist) ...<Widget>[
                          Text(
                            incomingName,
                            style: textTheme.titleMedium?.copyWith(
                              color: colors.textPrimary,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: <Widget>[
                              _ArchivePill(
                                label: '${manifest.trackCount} pistas',
                                highlighted: true,
                              ),
                              if (manifest.playlistCategory != null)
                                _ArchivePill(label: manifest.playlistCategory!),
                              if (manifest.playlistStyle != null)
                                _ArchivePill(label: manifest.playlistStyle!),
                            ],
                          ),
                        ] else ...<Widget>[
                          Text(
                            'Pistas: ${manifest.trackCount}  •  Playlists: ${manifest.playlistCount}',
                            style: textTheme.titleSmall?.copyWith(
                              color: colors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Exportado: ${_formatDate(manifest.exportedAt)}  •  App ${manifest.appVersion}',
                            style: textTheme.bodySmall,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (isPlaylist) ...<Widget>[
                    Text(
                      'Tus playlists y canciones actuales se conservan intactas. '
                      'Las pistas repetidas se detectan automáticamente sin duplicar archivos.',
                      style: textTheme.bodySmall,
                    ),
                    if (hasNameCollision) ...<Widget>[
                      const SizedBox(height: 12),
                      Text(
                        'Ya tienes una playlist llamada "$incomingName":',
                        style: textTheme.labelLarge,
                      ),
                      const SizedBox(height: 8),
                      _SelectableOptionCard(
                        key: const Key('playlist_strategy_create_copy'),
                        selected: _playlistStrategy ==
                            PlaylistMergeStrategy.createIfNameExists,
                        enabled: !_isExecuting,
                        icon: Icons.playlist_add_rounded,
                        title: 'Crear copia ("$incomingName (Importada)")',
                        subtitle:
                            'Mantiene tu playlist actual intacta y crea una nueva.',
                        onTap: () => setState(
                          () => _playlistStrategy =
                              PlaylistMergeStrategy.createIfNameExists,
                        ),
                      ),
                      const SizedBox(height: 8),
                      _SelectableOptionCard(
                        key: const Key('playlist_strategy_append_existing'),
                        selected: _playlistStrategy ==
                            PlaylistMergeStrategy.appendToExisting,
                        enabled: !_isExecuting,
                        icon: Icons.add_circle_outline_rounded,
                        title: 'Agregar pistas faltantes a la existente',
                        subtitle:
                            'Añade al final solo las canciones que todavía no estén.',
                        onTap: () => setState(
                          () => _playlistStrategy =
                              PlaylistMergeStrategy.appendToExisting,
                        ),
                      ),
                    ],
                  ] else ...<Widget>[
                    Text(
                      'Elige cómo integrar este respaldo:',
                      style: textTheme.labelLarge,
                    ),
                    const SizedBox(height: 8),
                    _SelectableOptionCard(
                      key: const Key('full_backup_mode_merge'),
                      selected: _fullBackupMode == BackupImportMode.merge,
                      enabled: !_isExecuting,
                      icon: Icons.library_music_rounded,
                      title: 'Combinar con mi biblioteca (recomendado)',
                      subtitle:
                          'Conserva tus pistas y playlists actuales y suma solo las faltantes sin duplicar archivos.',
                      onTap: () => setState(
                        () => _fullBackupMode = BackupImportMode.merge,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _SelectableOptionCard(
                      key: const Key('full_backup_mode_replace'),
                      selected: _fullBackupMode == BackupImportMode.replaceAll,
                      enabled: !_isExecuting,
                      icon: Icons.warning_amber_rounded,
                      isDestructive: true,
                      title: 'Reemplazar todo 1:1',
                      subtitle:
                          'Sustituye de forma atómica tu biblioteca, playlists y preferencias por las del respaldo (con rollback automático).',
                      onTap: () => setState(
                        () => _fullBackupMode = BackupImportMode.replaceAll,
                      ),
                    ),
                  ],
                  if (_isExecuting && opState.progress != null) ...<Widget>[
                    const SizedBox(height: 14),
                    RepaintBoundary(
                      child: _SheetProgressBox(progress: opState.progress!),
                    ),
                  ],
                  if (!_isExecuting && _localError != null) ...<Widget>[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.errorContainer,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: theme.colorScheme.error.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            Icons.error_outline_rounded,
                            size: 18,
                            color: theme.colorScheme.error,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _localError!,
                              style: textTheme.bodySmall?.copyWith(
                                color: colors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: OutlinedButton(
                          key: const Key('incoming_import_cancel_button'),
                          onPressed: _isExecuting
                              ? null
                              : () => Navigator.of(context).pop(false),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            foregroundColor: colors.textSecondary,
                            side: BorderSide(color: colors.surfaceBorder),
                          ),
                          child: const Text(
                            'Cancelar',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: compact ? 1 : 2,
                        child: FilledButton(
                          key: const Key('incoming_import_confirm_button'),
                          onPressed: _isExecuting ? null : _executeImport,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            backgroundColor: (!isPlaylist &&
                                    _fullBackupMode ==
                                        BackupImportMode.replaceAll)
                                ? theme.colorScheme.error
                                : colors.primaryViolet,
                            foregroundColor: colors.textPrimary,
                          ),
                          child: Text(
                            _confirmButtonLabel(isPlaylist),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String _confirmButtonLabel(bool isPlaylist) {
    if (_isExecuting) return 'Procesando...';
    if (isPlaylist) return 'Integrar playlist';
    return _fullBackupMode == BackupImportMode.merge
        ? 'Combinar biblioteca'
        : 'Reemplazar todo 1:1';
  }

  List<Playlist> _readPlaylistsSafely(WidgetRef ref) {
    try {
      return ref.watch(playlistsProvider).asData?.value ?? const <Playlist>[];
    } catch (_) {
      return const <Playlist>[];
    }
  }

  static String _formatDate(DateTime utcTimestamp) {
    final local = utcTimestamp.toLocal();
    String pad2(int value) => value.toString().padLeft(2, '0');
    return '${local.year}-${pad2(local.month)}-${pad2(local.day)} '
        '${pad2(local.hour)}:${pad2(local.minute)}';
  }
}

class _ArchivePill extends StatelessWidget {
  const _ArchivePill({
    required this.label,
    this.highlighted = false,
  });

  final String label;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: highlighted
            ? colors.primaryViolet.withValues(alpha: 0.25)
            : colors.surfaceDark,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: highlighted
              ? colors.neonViolet.withValues(alpha: 0.55)
              : colors.surfaceBorder,
        ),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: highlighted ? colors.etherGlow : colors.textSecondary,
            ),
      ),
    );
  }
}

class _SelectableOptionCard extends StatelessWidget {
  const _SelectableOptionCard({
    super.key,
    required this.selected,
    required this.enabled,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.isDestructive = false,
  });

  final bool selected;
  final bool enabled;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final theme = Theme.of(context);
    final accent = isDestructive ? theme.colorScheme.error : colors.neonViolet;

    return Material(
      color: selected
          ? accent.withValues(alpha: 0.14)
          : colors.surfaceElevated,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? accent : colors.surfaceBorder,
              width: selected ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                selected ? Icons.check_circle_rounded : icon,
                size: 20,
                color: selected ? accent : colors.textSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SheetProgressBox extends StatelessWidget {
  const _SheetProgressBox({required this.progress});

  final BackupProgress progress;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.obsidianBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.primaryViolet.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  progress.message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${progress.percentage}%',
                style: textTheme.labelMedium?.copyWith(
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
