import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/backup/application/backup_providers.dart';
import 'package:darkether/features/backup/presentation/incoming_archive_import_sheet.dart';
import 'package:darkether/features/backup/presentation/playlist_export_sheet.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';
import 'package:darkether/features/playlists/presentation/playlist_detail_screen.dart';
import 'package:darkether/features/playlists/presentation/playlist_editor_sheet.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';
import 'package:darkether/shared/widgets/dark_ether_responsive.dart';

/// Playlists catalog screen featuring full CRUD, category/style filtering,
/// gallery cover persistence (relative paths), and Xiaomi multi-window
/// responsiveness.
class PlaylistsScreen extends ConsumerStatefulWidget {
  const PlaylistsScreen({super.key});

  @override
  ConsumerState<PlaylistsScreen> createState() => _PlaylistsScreenState();
}

class _PlaylistsScreenState extends ConsumerState<PlaylistsScreen> {
  String? _selectedCategory;
  String? _selectedStyle;

  Future<void> _confirmDelete(Playlist playlist) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminar playlist'),
        content: Text(
          '¿Eliminar "${playlist.name}"? Las pistas locales permanecerán en tu biblioteca.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(playlistsProvider.notifier).deletePlaylist(playlist.id);
  }

  Future<void> _importPlaylistArchive() async {
    final notifier = ref.read(backupControllerProvider.notifier);
    final picked = await notifier.pickAndInspectBackup();
    if (!mounted) return;
    if (picked == null) {
      final err = ref.read(backupControllerProvider).errorMessage;
      if (err != null && err.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(err)),
        );
      }
      return;
    }

    final imported = await IncomingArchiveImportSheet.show(
      context,
      archivePath: picked.archivePath,
      manifest: picked.manifest,
    );
    if (imported == true && mounted) {
      final msg = ref.read(backupControllerProvider).statusMessage;
      if (msg != null && msg.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg)),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final playlistsAsync = ref.watch(playlistsProvider);
    final countsAsync = ref.watch(playlistTrackCountsProvider);
    final trackCounts = countsAsync.asData?.value ?? const <String, int>{};

    final bottomInset = DarkEtherResponsive.bottomInsetOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final mode = DarkEtherResponsive.modeFor(
          constraints,
          bottomInset: bottomInset,
        );
        final compact = mode == DarkEtherLayoutMode.floatingCompact;
        final isLandscape = mode == DarkEtherLayoutMode.splitLandscape;

        return CustomScrollView(
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  compact ? 10 : 16,
                  compact ? 10 : 14,
                  compact ? 10 : 16,
                  8,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        DarkEtherSectionIcon(
                          icon: Icons.queue_music_rounded,
                          compact: compact,
                        ),
                        SizedBox(width: compact ? 10 : 12),
                        Expanded(
                          child: Text(
                            'Playlists',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: compact
                                ? textTheme.titleLarge
                                : textTheme.headlineMedium,
                          ),
                        ),
                        SizedBox(width: compact ? 6 : 8),
                        DarkEtherImportPlaylistButton(
                          compact: compact,
                          onPressed: _importPlaylistArchive,
                        ),
                        SizedBox(width: compact ? 6 : 8),
                        DarkEtherNewPlaylistButton(
                          compact: compact,
                          onPressed: () => PlaylistEditorSheet.show(context),
                        ),
                      ],
                    ),
                    if (!compact) ...<Widget>[
                      const SizedBox(height: 6),
                      Text(
                        'Colecciones offline por categoría y estilo',
                        maxLines: 2,
                        style: textTheme.bodySmall?.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            ...playlistsAsync.when(
              loading: () => const <Widget>[
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: CircularProgressIndicator()),
                ),
              ],
              error: (error, _) => <Widget>[
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        'Error al cargar playlists: $error',
                        style: textTheme.bodyMedium,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ),
              ],
              data: (playlists) {
                final categories = playlists
                    .map((p) => p.category.trim())
                    .where((c) => c.isNotEmpty)
                    .toSet()
                    .toList()
                  ..sort();
                final styles = playlists
                    .map((p) => p.styleTag.trim())
                    .where((s) => s.isNotEmpty)
                    .toSet()
                    .toList()
                  ..sort();

                final filtered = playlists.where((playlist) {
                  if (_selectedCategory != null &&
                      playlist.category.trim().toLowerCase() !=
                          _selectedCategory!.toLowerCase()) {
                    return false;
                  }
                  if (_selectedStyle != null &&
                      playlist.styleTag.trim().toLowerCase() !=
                          _selectedStyle!.toLowerCase()) {
                    return false;
                  }
                  return true;
                }).toList(growable: false);

                return <Widget>[
                  if (categories.isNotEmpty || styles.isNotEmpty)
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: 40,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 10 : 16,
                          ),
                          children: <Widget>[
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: FilterChip(
                                label: const Text('Todas'),
                                selected: _selectedCategory == null &&
                                    _selectedStyle == null,
                                onSelected: (_) {
                                  setState(() {
                                    _selectedCategory = null;
                                    _selectedStyle = null;
                                  });
                                },
                              ),
                            ),
                            for (final category in categories)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: FilterChip(
                                  label: Text(category),
                                  selected: _selectedCategory == category,
                                  onSelected: (selected) {
                                    setState(() {
                                      _selectedCategory =
                                          selected ? category : null;
                                    });
                                  },
                                ),
                              ),
                            for (final style in styles)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: FilterChip(
                                  avatar: Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 14,
                                    color: colors.etherGlow,
                                  ),
                                  label: Text(style),
                                  selected: _selectedStyle == style,
                                  onSelected: (selected) {
                                    setState(() {
                                      _selectedStyle = selected ? style : null;
                                    });
                                  },
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  if (filtered.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            20,
                            20,
                            20,
                            compact ? 20 : (isLandscape ? 24 : 120),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.queue_music_rounded,
                                size: compact ? 36 : 48,
                                color: colors.neonViolet,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                playlists.isEmpty
                                    ? 'Crea tu primera playlist'
                                    : 'Sin playlists con ese filtro',
                                style: textTheme.titleMedium,
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                playlists.isEmpty
                                    ? 'Organiza tus pistas por estado de ánimo, género o actividad.'
                                    : 'Limpia los filtros para ver todas tus playlists.',
                                style: textTheme.bodySmall,
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 14),
                              FilledButton.icon(
                                onPressed: () =>
                                    PlaylistEditorSheet.show(context),
                                icon: const Icon(Icons.add_rounded, size: 18),
                                label: const Text('Crear playlist'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else if (compact)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(10, 8, 10, 24),
                      sliver: SliverList.separated(
                        itemCount: filtered.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final playlist = filtered[index];
                          return _PlaylistListCard(
                            playlist: playlist,
                            trackCount: trackCounts[playlist.id] ?? 0,
                            compact: true,
                            onTap: () => _openDetail(playlist),
                            onShare: () => PlaylistExportSheet.show(
                              context,
                              playlist: playlist,
                              trackCount: trackCounts[playlist.id] ?? 0,
                            ),
                            onEdit: () => PlaylistEditorSheet.show(
                              context,
                              initialPlaylist: playlist,
                            ),
                            onDelete: () => _confirmDelete(playlist),
                          );
                        },
                      ),
                    )
                  else
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        16,
                        10,
                        16,
                        isLandscape ? 32 : 168,
                      ),
                      sliver: SliverGrid.builder(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: isLandscape ? 3 : 2,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: isLandscape ? 1.05 : 0.86,
                        ),
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final playlist = filtered[index];
                          return _PlaylistGridCard(
                            playlist: playlist,
                            trackCount: trackCounts[playlist.id] ?? 0,
                            onTap: () => _openDetail(playlist),
                            onShare: () => PlaylistExportSheet.show(
                              context,
                              playlist: playlist,
                              trackCount: trackCounts[playlist.id] ?? 0,
                            ),
                            onEdit: () => PlaylistEditorSheet.show(
                              context,
                              initialPlaylist: playlist,
                            ),
                            onDelete: () => _confirmDelete(playlist),
                          );
                        },
                      ),
                    ),
                ];
              },
            ),
          ],
        );
      },
    );
  }

  void _openDetail(Playlist playlist) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => PlaylistDetailScreen(playlist: playlist),
      ),
    );
  }
}

class _PlaylistGridCard extends ConsumerWidget {
  const _PlaylistGridCard({
    required this.playlist,
    required this.trackCount,
    required this.onTap,
    required this.onShare,
    required this.onEdit,
    required this.onDelete,
  });

  final Playlist playlist;
  final int trackCount;
  final VoidCallback onTap;
  final VoidCallback onShare;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final pathResolver = ref.watch(mediaPathResolverProvider);

    return Material(
      color: colors.surfaceElevated,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colors.surfaceBorder),
          ),
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final coverSize = box.biggest.shortestSide;
                    return Stack(
                      children: <Widget>[
                        Center(
                          child: DarkEtherArtwork(
                            size: coverSize,
                            relativePath: playlist.relativeCoverPath,
                            pathResolver: pathResolver,
                            borderRadius: 12,
                            accentColor: colors.primaryViolet,
                            showFallbackBadge: true,
                          ),
                        ),
                        Positioned(
                          top: 6,
                          right: 6,
                          child: _PlaylistMenuButton(
                            onShare: onShare,
                            onEdit: onEdit,
                            onDelete: onDelete,
                            elevatedBackdrop: true,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
              Text(
                playlist.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.titleSmall,
              ),
              const SizedBox(height: 2),
              Text(
                _subtitleFor(playlist, trackCount),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlaylistListCard extends ConsumerWidget {
  const _PlaylistListCard({
    required this.playlist,
    required this.trackCount,
    required this.compact,
    required this.onTap,
    required this.onShare,
    required this.onEdit,
    required this.onDelete,
  });

  final Playlist playlist;
  final int trackCount;
  final bool compact;
  final VoidCallback onTap;
  final VoidCallback onShare;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final pathResolver = ref.watch(mediaPathResolverProvider);

    return Material(
      color: colors.surfaceElevated,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.surfaceBorder),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: <Widget>[
              DarkEtherArtwork(
                size: compact ? 44 : 54,
                relativePath: playlist.relativeCoverPath,
                pathResolver: pathResolver,
                borderRadius: 10,
                accentColor: colors.primaryViolet,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _subtitleFor(playlist, trackCount),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              _PlaylistMenuButton(
                onShare: onShare,
                onEdit: onEdit,
                onDelete: onDelete,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlaylistMenuButton extends StatelessWidget {
  const _PlaylistMenuButton({
    required this.onShare,
    required this.onEdit,
    required this.onDelete,
    this.elevatedBackdrop = false,
  });

  final VoidCallback onShare;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final bool elevatedBackdrop;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    const menuItems = <PopupMenuEntry<String>>[
      PopupMenuItem<String>(
        value: 'share',
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.share_rounded, size: 18),
          title: Text('Compartir / Exportar'),
        ),
      ),
      PopupMenuItem<String>(
        value: 'edit',
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.edit_outlined, size: 18),
          title: Text('Editar'),
        ),
      ),
      PopupMenuItem<String>(
        value: 'delete',
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.delete_outline_rounded, size: 18),
          title: Text('Eliminar'),
        ),
      ),
    ];

    void handleSelected(String value) {
      if (value == 'share') onShare();
      if (value == 'edit') onEdit();
      if (value == 'delete') onDelete();
    }

    if (elevatedBackdrop) {
      return PopupMenuButton<String>(
        tooltip: 'Opciones de playlist',
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: const Size(34, 34),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: Container(
          key: const Key('playlist_card_menu_backdrop'),
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: colors.obsidianBg.withValues(alpha: 0.62),
            border: Border.all(
              color: colors.textPrimary.withValues(alpha: 0.18),
              width: 0.9,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: colors.obsidianBg.withValues(alpha: 0.38),
                blurRadius: 6,
              ),
            ],
          ),
          child: Icon(
            Icons.more_vert_rounded,
            size: 18,
            color: colors.textPrimary,
          ),
        ),
        onSelected: handleSelected,
        itemBuilder: (context) => menuItems,
      );
    }

    return PopupMenuButton<String>(
      icon: Icon(
        Icons.more_vert_rounded,
        size: 18,
        color: colors.textPrimary,
      ),
      onSelected: handleSelected,
      itemBuilder: (context) => menuItems,
    );
  }
}

String _subtitleFor(Playlist playlist, int trackCount) {
  final parts = <String>[
    '$trackCount pistas',
    if (playlist.category.trim().isNotEmpty) playlist.category.trim(),
    if (playlist.styleTag.trim().isNotEmpty) playlist.styleTag.trim(),
  ];
  return parts.join(' · ');
}

/// Compact obsidian icon CTA (`>= 48dp` touch target) for importing a
/// `.darkether` playlist bundle directly from device storage.
class DarkEtherImportPlaylistButton extends StatelessWidget {
  const DarkEtherImportPlaylistButton({
    super.key,
    required this.onPressed,
    this.compact = false,
  });

  final VoidCallback onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final radius = BorderRadius.circular(compact ? 14 : 16);

    return Tooltip(
      message: 'Importar playlist .darkether',
      child: Material(
        key: const Key('playlists_import_bundle_button'),
        color: colors.surfaceElevated,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          borderRadius: radius,
          splashColor: colors.neonViolet.withValues(alpha: 0.22),
          child: Container(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            decoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(
                color: colors.surfaceBorder,
                width: 1.1,
              ),
            ),
            child: Icon(
              Icons.unarchive_outlined,
              size: 20,
              color: colors.etherGlow,
            ),
          ),
        ),
      ),
    );
  }
}

/// Branded obsidian capsule CTA with a metallic violet gradient border and
/// tactile press scale feedback (`>= 48dp` touch target across all viewports).
class DarkEtherNewPlaylistButton extends StatefulWidget {
  const DarkEtherNewPlaylistButton({
    super.key,
    required this.onPressed,
    this.compact = false,
  });

  final VoidCallback onPressed;
  final bool compact;

  @override
  State<DarkEtherNewPlaylistButton> createState() =>
      _DarkEtherNewPlaylistButtonState();
}

class _DarkEtherNewPlaylistButtonState
    extends State<DarkEtherNewPlaylistButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final radius = BorderRadius.circular(widget.compact ? 14 : 24);

    return Tooltip(
      message: 'Nueva playlist',
      child: AnimatedScale(
        scale: _pressed ? 0.95 : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
        child: Container(
          key: const Key('darkether_new_playlist_button'),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[
                colors.primaryViolet,
                colors.neonViolet,
                colors.etherGlow,
              ],
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: colors.primaryViolet.withValues(alpha: 0.28),
                blurRadius: 12,
                spreadRadius: 0.5,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          padding: const EdgeInsets.all(1.4),
          child: Material(
            color: Colors.transparent,
            borderRadius: radius,
            child: Ink(
              decoration: BoxDecoration(
                borderRadius: radius,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[
                    colors.surfaceElevated,
                    colors.surfaceDark,
                  ],
                ),
              ),
              child: InkWell(
                borderRadius: radius,
                splashColor: colors.neonViolet.withValues(alpha: 0.24),
                highlightColor: colors.primaryViolet.withValues(alpha: 0.16),
                onHighlightChanged: (highlighted) {
                  if (_pressed != highlighted) {
                    setState(() => _pressed = highlighted);
                  }
                },
                onTap: widget.onPressed,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: widget.compact ? 12 : 15,
                    vertical: 10,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Icon(
                        Icons.add_rounded,
                        size: 20,
                        color: colors.etherGlow,
                      ),
                      if (!widget.compact) ...<Widget>[
                        const SizedBox(width: 6),
                        Text(
                          'Nueva',
                          style: textTheme.labelLarge?.copyWith(
                            color: colors.textPrimary,
                            letterSpacing: 0.25,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
