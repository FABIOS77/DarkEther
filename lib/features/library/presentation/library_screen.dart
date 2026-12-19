import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/library/application/library_providers.dart';
import 'package:darkether/features/library/domain/library_filter.dart';
import 'package:darkether/features/player/application/player_providers.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';
import 'package:darkether/shared/widgets/dark_ether_responsive.dart';
import 'package:darkether/shared/widgets/dark_ether_track_tile.dart';

/// Main Home / Library screen featuring instant local search, category and
/// style/genre filter chips, quick-access shortcuts (Favoritos, Recientes,
/// Más escuchadas), and active-track wave indicator.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({
    super.key,
    this.onOpenSettings,
    this.onOpenImporter,
  });

  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenImporter;

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  late final TextEditingController _searchController;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(
      text: ref.read(libraryFilterProvider).searchQuery,
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _showAddToPlaylistSheet(Track track) async {
    final playlists =
        ref.read(playlistsProvider).asData?.value ?? const [];

    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (context) {
        final colors = context.darkEtherColors;
        final textTheme = Theme.of(context).textTheme;

        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                'Agregar "${track.title}" a playlist',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              if (playlists.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    'Aún no tienes playlists. Crea una en la pestaña Playlists.',
                    style: textTheme.bodyMedium,
                    textAlign: TextAlign.center,
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: playlists.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final playlist = playlists[index];
                      return ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(color: colors.surfaceBorder),
                        ),
                        tileColor: colors.surfaceElevated,
                        leading: Icon(
                          Icons.queue_music_rounded,
                          color: colors.neonViolet,
                        ),
                        title: Text(
                          playlist.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: playlist.category.isNotEmpty ||
                                playlist.styleTag.isNotEmpty
                            ? Text(
                                <String>[
                                  if (playlist.category.isNotEmpty)
                                    playlist.category,
                                  if (playlist.styleTag.isNotEmpty)
                                    playlist.styleTag,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              )
                            : null,
                        onTap: () async {
                          await ref
                              .read(
                                playlistTracksProvider(playlist.id).notifier,
                              )
                              .addTrack(track.id);
                          if (!context.mounted) return;
                          Navigator.of(context).pop();
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Agregada a "${playlist.name}"',
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showEditTagsDialog(Track track) async {
    final categoryController = TextEditingController(text: track.category);
    final genreController = TextEditingController(text: track.genre);

    try {
      final saved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Etiquetas de pista'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                TextField(
                  controller: categoryController,
                  decoration: const InputDecoration(
                    labelText: 'Categoría',
                    hintText: 'Ej. Gym, Focus, Noche',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: genreController,
                  decoration: const InputDecoration(
                    labelText: 'Estilo / Género',
                    hintText: 'Ej. Synthwave, Phonk, Lo-Fi',
                  ),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Guardar'),
            ),
          ],
        ),
      );

      if (saved == true) {
        await ref.read(libraryTracksProvider.notifier).updateTrack(
              track.copyWith(
                category: categoryController.text.trim(),
                genre: genreController.text.trim(),
              ),
            );
      }
    } finally {
      categoryController.dispose();
      genreController.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final pathResolver = ref.watch(mediaPathResolverProvider);

    final filter = ref.watch(libraryFilterProvider);
    final categories = ref.watch(libraryCategoriesProvider);
    final genres = ref.watch(libraryGenresProvider);
    final allTracks =
        ref.watch(libraryTracksProvider).asData?.value ?? const <Track>[];
    final filteredTracksAsync = ref.watch(filteredLibraryTracksProvider);

    final currentTrack = ref.watch(currentTrackProvider).asData?.value;
    final isPlaying =
        ref.watch(playbackStateProvider).asData?.value.isPlaying ?? false;
    final batteryGuide = ref.watch(xiaomiBatteryGuideProvider).asData?.value;

    return LayoutBuilder(
      builder: (context, constraints) {
        final mode = DarkEtherResponsive.modeFor(constraints);
        final compact = mode == DarkEtherLayoutMode.floatingCompact;
        final horizontalPadding = compact ? 10.0 : 16.0;

        return CustomScrollView(
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  compact ? 8 : 14,
                  horizontalPadding,
                  compact ? 6 : 10,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        DarkEtherBrandMark(
                          size: compact ? 28 : 38,
                          borderRadius: 10,
                          showGlow: !compact,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                'DarkEther',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: compact
                                    ? textTheme.titleLarge
                                    : textTheme.headlineMedium,
                              ),
                              if (!compact)
                                Text(
                                  '${allTracks.length} pistas locales offline',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.bodySmall,
                                ),
                            ],
                          ),
                        ),
                        if (filter.hasActiveFilters)
                          TextButton(
                            onPressed: () {
                              _searchController.clear();
                              ref
                                  .read(libraryFilterProvider.notifier)
                                  .clearAll();
                            },
                            child: Text(
                              'Limpiar',
                              style: TextStyle(color: colors.neonViolet),
                            ),
                          ),
                      ],
                    ),
                    SizedBox(height: compact ? 8 : 12),
                    TextField(
                      controller: _searchController,
                      onChanged: (value) => ref
                          .read(libraryFilterProvider.notifier)
                          .setSearchQuery(value),
                      decoration: InputDecoration(
                        isDense: compact,
                        hintText: compact
                            ? 'Buscar pistas...'
                            : 'Buscar título, artista, género o categoría...',
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                        suffixIcon: filter.searchQuery.isNotEmpty
                            ? IconButton(
                                tooltip: 'Borrar búsqueda',
                                icon: const Icon(Icons.close_rounded, size: 18),
                                onPressed: () {
                                  _searchController.clear();
                                  ref
                                      .read(libraryFilterProvider.notifier)
                                      .setSearchQuery('');
                                },
                              )
                            : null,
                      ),
                    ),
                    if (!compact &&
                        batteryGuide != null &&
                        batteryGuide.shouldShowBanner) ...<Widget>[
                      const SizedBox(height: 10),
                      _HyperOsBatteryBanner(
                        onConfigure: widget.onOpenSettings,
                        onDismiss: () => ref
                            .read(xiaomiBatteryGuideProvider.notifier)
                            .dismissBanner(),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: _QuickAccessStrip(
                selected: filter.quickFilter,
                compact: compact,
                horizontalPadding: horizontalPadding,
                favoritesCount:
                    allTracks.where((track) => track.isFavorite).length,
                onSelected: (quickFilter) => ref
                    .read(libraryFilterProvider.notifier)
                    .setQuickFilter(quickFilter),
              ),
            ),
            if (categories.isNotEmpty || genres.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(top: compact ? 6 : 10),
                  child: SizedBox(
                    height: 38,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: EdgeInsets.symmetric(
                        horizontal: horizontalPadding,
                      ),
                      children: <Widget>[
                        for (final category in categories)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: FilterChip(
                              visualDensity: VisualDensity.compact,
                              label: Text(category),
                              selected: filter.selectedCategory == category,
                              onSelected: (_) => ref
                                  .read(libraryFilterProvider.notifier)
                                  .toggleCategory(category),
                            ),
                          ),
                        for (final genre in genres)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: FilterChip(
                              visualDensity: VisualDensity.compact,
                              avatar: Icon(
                                Icons.music_note_rounded,
                                size: 14,
                                color: colors.etherGlow,
                              ),
                              label: Text(genre),
                              selected: filter.selectedGenre == genre,
                              onSelected: (_) => ref
                                  .read(libraryFilterProvider.notifier)
                                  .toggleGenre(genre),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ...filteredTracksAsync.when(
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
                        'Error al cargar la biblioteca: $error',
                        style: textTheme.bodyMedium,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ),
              ],
              data: (tracks) {
                if (tracks.isEmpty) {
                  return <Widget>[
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              DarkEtherBrandMark(
                                size: compact ? 42 : 56,
                                borderRadius: 14,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                allTracks.isEmpty
                                    ? 'Tu biblioteca está vacía'
                                    : 'No hay coincidencias',
                                style: textTheme.titleMedium,
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                allTracks.isEmpty
                                    ? 'Importa audios locales o extrae desde YouTube y TikTok para empezar.'
                                    : 'Prueba con otro término de búsqueda o limpia los filtros activos.',
                                style: textTheme.bodySmall,
                                textAlign: TextAlign.center,
                              ),
                              if (allTracks.isEmpty &&
                                  widget.onOpenImporter != null) ...<Widget>[
                                const SizedBox(height: 14),
                                FilledButton.icon(
                                  onPressed: widget.onOpenImporter,
                                  icon: const Icon(
                                    Icons.download_for_offline_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('Ir a Importar'),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ];
                }

                return <Widget>[
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPadding,
                      compact ? 8 : 12,
                      horizontalPadding,
                      20,
                    ),
                    sliver: SliverList.separated(
                      itemCount: tracks.length,
                      separatorBuilder: (_, _) =>
                          SizedBox(height: compact ? 6 : 8),
                      itemBuilder: (context, index) {
                        final track = tracks[index];
                        final isCurrent = currentTrack?.id == track.id;

                        return DarkEtherTrackTile(
                          track: track,
                          pathResolver: pathResolver,
                          isCurrentTrack: isCurrent,
                          isPlaying: isCurrent && isPlaying,
                          compact: compact,
                          onTap: () => ref
                              .read(audioEngineControllerProvider)
                              .playTrack(track, queue: tracks),
                          onToggleFavorite: () => ref
                              .read(libraryTracksProvider.notifier)
                              .toggleFavorite(track),
                          trailing: PopupMenuButton<String>(
                            icon: Icon(
                              Icons.more_vert_rounded,
                              size: 18,
                              color: colors.textSecondary,
                            ),
                            onSelected: (action) {
                              if (action == 'playlist') {
                                _showAddToPlaylistSheet(track);
                              } else if (action == 'tags') {
                                _showEditTagsDialog(track);
                              } else if (action == 'delete') {
                                ref
                                    .read(libraryTracksProvider.notifier)
                                    .deleteTrack(track.id);
                              }
                            },
                            itemBuilder: (context) =>
                                const <PopupMenuEntry<String>>[
                              PopupMenuItem<String>(
                                value: 'playlist',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    Icons.playlist_add_rounded,
                                    size: 18,
                                  ),
                                  title: Text('Agregar a playlist'),
                                ),
                              ),
                              PopupMenuItem<String>(
                                value: 'tags',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.label_outline, size: 18),
                                  title: Text('Editar categoría/estilo'),
                                ),
                              ),
                              PopupMenuItem<String>(
                                value: 'delete',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 18,
                                  ),
                                  title: Text('Eliminar de biblioteca'),
                                ),
                              ),
                            ],
                          ),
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
}

class _QuickAccessStrip extends StatelessWidget {
  const _QuickAccessStrip({
    required this.selected,
    required this.compact,
    required this.horizontalPadding,
    required this.favoritesCount,
    required this.onSelected,
  });

  final LibraryQuickFilter selected;
  final bool compact;
  final double horizontalPadding;
  final int favoritesCount;
  final ValueChanged<LibraryQuickFilter> onSelected;

  IconData _iconFor(LibraryQuickFilter filter) {
    return switch (filter) {
      LibraryQuickFilter.all => Icons.library_music_rounded,
      LibraryQuickFilter.favorites => Icons.favorite_rounded,
      LibraryQuickFilter.recent => Icons.schedule_rounded,
      LibraryQuickFilter.mostPlayed => Icons.local_fire_department_rounded,
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return SizedBox(
      height: compact ? 38 : 46,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        itemCount: LibraryQuickFilter.values.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final item = LibraryQuickFilter.values[index];
          final isSelected = item == selected;
          final badge = item == LibraryQuickFilter.favorites &&
                  favoritesCount > 0 &&
                  !compact
              ? ' ($favoritesCount)'
              : '';

          return Material(
            color: isSelected
                ? colors.primaryViolet.withValues(alpha: 0.28)
                : colors.surfaceElevated,
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => onSelected(item),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 10 : 12,
                  vertical: compact ? 6 : 8,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: isSelected
                        ? colors.neonViolet.withValues(alpha: 0.85)
                        : colors.surfaceBorder,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      _iconFor(item),
                      size: compact ? 15 : 17,
                      color: isSelected
                          ? colors.etherGlow
                          : colors.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${item.label}$badge',
                      style: (compact
                              ? textTheme.labelSmall
                              : textTheme.labelMedium)
                          ?.copyWith(
                        color: isSelected
                            ? colors.textPrimary
                            : colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _HyperOsBatteryBanner extends StatelessWidget {
  const _HyperOsBatteryBanner({
    required this.onConfigure,
    required this.onDismiss,
  });

  final VoidCallback? onConfigure;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.deepViolet.withValues(alpha: 0.24),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: colors.primaryViolet.withValues(alpha: 0.55),
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.battery_saver_rounded,
            size: 20,
            color: colors.etherGlow,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Optimiza HyperOS para reproducción sin cortes con pantalla apagada.',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodySmall?.copyWith(color: colors.textPrimary),
            ),
          ),
          if (onConfigure != null)
            TextButton(
              onPressed: onConfigure,
              child: Text(
                'Ver guía',
                style: TextStyle(color: colors.etherGlow),
              ),
            ),
          IconButton(
            tooltip: 'Ocultar',
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: colors.textSecondary,
            ),
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}
