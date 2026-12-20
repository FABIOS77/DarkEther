import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/backup/application/backup_providers.dart';
import 'package:darkether/features/backup/domain/backup_models.dart';

/// Compact DarkEther bottom sheet for exporting a single [Playlist] as a
/// `.darkether` (`playlist_bundle`) archive and sharing it via WhatsApp/apps
/// or saving it to a device folder.
class PlaylistExportSheet extends ConsumerStatefulWidget {
  const PlaylistExportSheet({
    super.key,
    required this.playlist,
    this.trackCount,
  });

  final Playlist playlist;
  final int? trackCount;

  static Future<void> show(
    BuildContext context, {
    required Playlist playlist,
    int? trackCount,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => PlaylistExportSheet(
        playlist: playlist,
        trackCount: trackCount,
      ),
    );
  }

  @override
  ConsumerState<PlaylistExportSheet> createState() =>
      _PlaylistExportSheetState();
}

class _PlaylistExportSheetState extends ConsumerState<PlaylistExportSheet> {
  BackupExportResult? _exported;
  bool _isWorking = false;
  String? _statusMessage;
  String? _errorMessage;

  Future<BackupExportResult?> _ensureExported() async {
    if (_exported != null) return _exported;
    final notifier = ref.read(backupControllerProvider.notifier);
    final result = await notifier.exportPlaylistBundle(
      playlist: widget.playlist,
    );
    if (result != null) {
      _exported = result;
    }
    return result;
  }

  Future<void> _shareBundle() async {
    if (_isWorking) return;
    setState(() {
      _isWorking = true;
      _statusMessage = null;
      _errorMessage = null;
    });

    final result = await _ensureExported();
    if (!mounted) return;
    if (result == null) {
      final err = ref.read(backupControllerProvider).errorMessage;
      setState(() {
        _isWorking = false;
        _errorMessage = err ?? 'No se pudo exportar la playlist.';
      });
      return;
    }

    final notifier = ref.read(backupControllerProvider.notifier);
    await notifier.shareBackup(
      archivePath: result.archivePath,
      subject: 'Playlist DarkEther: ${widget.playlist.name}',
      text:
          'Playlist "${widget.playlist.name}" (${result.manifest.trackCount} pistas) — ábrela con DarkEther (.darkether)',
    );
    if (!mounted) return;
    final opState = ref.read(backupControllerProvider);
    setState(() {
      _isWorking = false;
      _statusMessage = opState.statusMessage;
      _errorMessage = opState.errorMessage;
    });
  }

  Future<void> _saveBundleToDevice() async {
    if (_isWorking) return;
    setState(() {
      _isWorking = true;
      _statusMessage = null;
      _errorMessage = null;
    });

    final result = await _ensureExported();
    if (!mounted) return;
    if (result == null) {
      final err = ref.read(backupControllerProvider).errorMessage;
      setState(() {
        _isWorking = false;
        _errorMessage = err ?? 'No se pudo exportar la playlist.';
      });
      return;
    }

    final notifier = ref.read(backupControllerProvider.notifier);
    final savedPath = await notifier.saveLastBackupToFolder(
      archivePath: result.archivePath,
    );
    if (!mounted) return;
    final opState = ref.read(backupControllerProvider);
    setState(() {
      _isWorking = false;
      _statusMessage = savedPath != null
          ? 'Guardado: ${p.basename(savedPath)} (${formatBackupBytes(result.sizeBytes)})'
          : opState.statusMessage;
      _errorMessage = opState.errorMessage;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final opState = ref.watch(backupControllerProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 340;
        final pad = compact ? 14.0 : 20.0;

        return SafeArea(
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
                  children: <Widget>[
                    Container(
                      width: 40,
                      height: 40,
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
                      ),
                      child: Icon(
                        Icons.share_rounded,
                        color: colors.etherGlow,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'Compartir / Exportar playlist',
                            style: textTheme.titleMedium,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.trackCount != null
                                ? '${widget.playlist.name} · ${widget.trackCount} pistas'
                                : widget.playlist.name,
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
                const SizedBox(height: 12),
                Text(
                  'Empaqueta únicamente esta playlist con sus canciones, carátulas y portada en un archivo .darkether portable.',
                  style: textTheme.bodySmall,
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  key: const Key('playlist_export_share_button'),
                  onPressed: _isWorking ? null : _shareBundle,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(double.infinity, 48),
                    backgroundColor: colors.primaryViolet,
                    foregroundColor: colors.textPrimary,
                  ),
                  icon: const Icon(Icons.share_rounded, size: 19),
                  label: const Text(
                    'Compartir (WhatsApp / apps)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  key: const Key('playlist_export_save_button'),
                  onPressed: _isWorking ? null : _saveBundleToDevice,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 48),
                    foregroundColor: colors.etherGlow,
                    side: BorderSide(
                      color: colors.neonViolet.withValues(alpha: 0.6),
                    ),
                  ),
                  icon: const Icon(Icons.folder_copy_outlined, size: 19),
                  label: const Text(
                    'Guardar en dispositivo',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (_isWorking && opState.progress != null) ...<Widget>[
                  const SizedBox(height: 14),
                  RepaintBoundary(
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: colors.obsidianBg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: colors.primaryViolet.withValues(alpha: 0.55),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  opState.progress!.message,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.bodySmall?.copyWith(
                                    color: colors.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${opState.progress!.percentage}%',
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
                              value: opState.progress!.clampedProgress,
                              minHeight: 6,
                              backgroundColor: colors.surfaceBorder,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                colors.neonViolet,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (!_isWorking &&
                    (_errorMessage != null || _statusMessage != null)) ...<Widget>[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _errorMessage != null
                          ? theme.colorScheme.errorContainer
                          : colors.deepViolet.withValues(alpha: 0.28),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: (_errorMessage != null
                                ? theme.colorScheme.error
                                : colors.neonViolet)
                            .withValues(alpha: 0.6),
                      ),
                    ),
                    child: Text(
                      _errorMessage ?? _statusMessage!,
                      style: textTheme.bodySmall?.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
