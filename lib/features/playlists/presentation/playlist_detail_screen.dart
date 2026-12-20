import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/backup/presentation/playlist_export_sheet.dart';
import 'package:darkether/features/library/presentation/track_editor_sheet.dart';
import 'package:darkether/features/player/application/player_providers.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';
import 'package:darkether/features/playlists/presentation/playlist_editor_sheet.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';
import 'package:darkether/shared/widgets/dark_ether_responsive.dart';
import 'package:darkether/shared/widgets/dark_ether_track_tile.dart';

/// Detail view for a single [Playlist] supporting playback, editing metadata,
/// adding/removing tracks, and drag-and-drop track reordering via
/// [ReorderableListView].
class PlaylistDetailScreen extends ConsumerWidget {
  const PlaylistDetailScreen({
    super.key,
    required this.playlist,
  });

  final Playlist playlist;

  Future<void> _openAddTracksSheet(
    BuildContext context,
    WidgetRef ref,
    List<Track> currentTracks,
  ) async {
    final existingIds = currentTracks.map((t) => t.id).toSet();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => _AddTracksToPlaylistSheet(
        playlistId: playlist.id,
        initialIncludedTrackIds: existingIds,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final pathResolver = ref.watch(mediaPathResolverProvider);
    final bottomInset = DarkEtherResponsive.bottomInsetOf(context);

    final playlistsAsync = ref.watch(playlistsProvider);
    final activePlaylist = playlistsAsync.asData?.value
            .where((item) => item.id == playlist.id)
            .firstOrNull ??
        playlist;

    final tracksAsync = ref.watch(playlistTracksProvider(activePlaylist.id));
    final currentTrack = ref.watch(currentTrackProvider).asData?.value;
    final isPlaying =
        ref.watch(playbackStateProvider).asData?.value.isPlaying ?? false;

    return Scaffold(
      backgroundColor: colors.obsidianBg,
      appBar: AppBar(
        title: Text(
          activePlaylist.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: <Widget>[
          IconButton(
            key: const Key('playlist_detail_share_button'),
            tooltip: 'Compartir / Exportar playlist',
            icon: const Icon(Icons.share_rounded),
            onPressed: () {
              final tracks = tracksAsync.asData?.value;
              PlaylistExportSheet.show(
                context,
                playlist: activePlaylist,
                trackCount: tracks?.length,
              );
            },
          ),
          IconButton(
            tooltip: 'Agregar pistas',
            icon: const Icon(Icons.playlist_add_rounded),
            onPressed: () {
              final tracks = tracksAsync.asData?.value ?? const <Track>[];
              _openAddTracksSheet(context, ref, tracks);
            },
          ),
          IconButton(
            tooltip: 'Editar playlist',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () => PlaylistEditorSheet.show(
              context,
              initialPlaylist: activePlaylist,
            ),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final mode = DarkEtherResponsive.modeFor(
            constraints,
            bottomInset: bottomInset,
          );
          final compact = mode == DarkEtherLayoutMode.floatingCompact;

          return tracksAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  'Error al cargar pistas: $error',
                  style: textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
            data: (tracks) {
              final header = _PlaylistHeader(
                playlist: activePlaylist,
                trackCount: tracks.length,
                compact: compact,
                onPlayAll: tracks.isEmpty
                    ? null
                    : () => ref
                        .read(audioEngineControllerProvider)
                        .playTrack(tracks.first, queue: tracks),
                onShufflePlay: tracks.isEmpty
                    ? null
                    : () {
                        final shuffled = <Track>[...tracks]
                          ..shuffle(math.Random());
                        ref
                            .read(audioEngineControllerProvider)
                            .playTrack(shuffled.first, queue: shuffled);
                      },
              );

              if (tracks.isEmpty) {
                return ListView(
                  padding: EdgeInsets.all(compact ? 10 : 16),
                  children: <Widget>[
                    header,
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: colors.surfaceDark,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: colors.surfaceBorder),
                      ),
                      child: Column(
                        children: <Widget>[
                          Icon(
                            Icons.queue_music_rounded,
                            size: 36,
                            color: colors.neonViolet,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Esta playlist aún no tiene pistas',
                            style: textTheme.titleMedium,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Agrega canciones de tu biblioteca local y arrástralas para definir el orden.',
                            style: textTheme.bodySmall,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 14),
                          FilledButton.icon(
                            onPressed: () =>
                                _openAddTracksSheet(context, ref, tracks),
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: const Text('Agregar pistas'),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              }

              return ReorderableListView.builder(
                padding: EdgeInsets.fromLTRB(
                  compact ? 8 : 14,
                  compact ? 8 : 12,
                  compact ? 8 : 14,
                  24,
                ),
                buildDefaultDragHandles: false,
                header: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: header,
                ),
                itemCount: tracks.length,
                onReorder: (oldIndex, newIndex) {
                  ref
                      .read(playlistTracksProvider(activePlaylist.id).notifier)
                      .reorderTracks(oldIndex, newIndex);
                },
                itemBuilder: (context, index) {
                  final track = tracks[index];
                  final isActive = currentTrack?.id == track.id;

                  return Padding(
                    key: ValueKey<String>(track.id),
                    padding: const EdgeInsets.only(bottom: 8),
                    child: DarkEtherTrackTile(
                      track: track,
                      pathResolver: pathResolver,
                      isCurrentTrack: isActive,
                      isPlaying: isActive && isPlaying,
                      compact: compact,
                      onTap: () => ref
                          .read(audioEngineControllerProvider)
                          .playTrack(track, queue: tracks),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          PopupMenuButton<String>(
                            icon: Icon(
                              Icons.more_vert_rounded,
                              size: 18,
                              color: colors.textSecondary,
                            ),
                            onSelected: (action) {
                              if (action == 'edit') {
                                TrackEditorSheet.show(context, track: track);
                              } else if (action == 'remove') {
                                ref
                                    .read(
                                      playlistTracksProvider(activePlaylist.id)
                                          .notifier,
                                    )
                                    .removeTrack(track.id);
                              }
                            },
                            itemBuilder: (context) =>
                                const <PopupMenuEntry<String>>[
                              PopupMenuItem<String>(
                                value: 'edit',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.edit_outlined, size: 18),
                                  title: Text('Editar pista y carátula'),
                                ),
                              ),
                              PopupMenuItem<String>(
                                value: 'remove',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    Icons.remove_circle_outline_rounded,
                                    size: 18,
                                  ),
                                  title: Text('Quitar de la playlist'),
                                ),
                              ),
                            ],
                          ),
                          ReorderableDragStartListener(
                            index: index,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 8,
                              ),
                              child: Icon(
                                Icons.drag_handle_rounded,
                                size: 20,
                                color: colors.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    );
  }
}

class _PlaylistHeader extends ConsumerWidget {
  const _PlaylistHeader({
    required this.playlist,
    required this.trackCount,
    required this.compact,
    required this.onPlayAll,
    required this.onShufflePlay,
  });

  final Playlist playlist;
  final int trackCount;
  final bool compact;
  final VoidCallback? onPlayAll;
  final VoidCallback? onShufflePlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final pathResolver = ref.watch(mediaPathResolverProvider);

    return Container(
      padding: EdgeInsets.all(compact ? 10 : 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            colors.deepViolet.withValues(alpha: 0.34),
            colors.surfaceElevated,
          ],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.surfaceBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              DarkEtherArtwork(
                size: compact ? 58 : 78,
                relativePath: playlist.relativeCoverPath,
                pathResolver: pathResolver,
                borderRadius: 14,
                accentColor: colors.primaryViolet,
              ),
              SizedBox(width: compact ? 10 : 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      playlist.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: compact
                          ? textTheme.titleMedium
                          : textTheme.headlineSmall,
                    ),
                    if (playlist.description.trim().isNotEmpty) ...<Widget>[
                      const SizedBox(height: 4),
                      Text(
                        playlist.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall,
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: <Widget>[
                        _MetaTag(label: '$trackCount pistas'),
                        if (playlist.category.trim().isNotEmpty)
                          _MetaTag(label: playlist.category.trim()),
                        if (playlist.styleTag.trim().isNotEmpty)
                          _MetaTag(
                            label: playlist.styleTag.trim(),
                            highlighted: true,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              Expanded(
                child: FilledButton.icon(
                  key: const Key('playlist_header_play_button'),
                  onPressed: onPlayAll,
                  style: FilledButton.styleFrom(
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? 8 : 14,
                      vertical: compact ? 10 : 12,
                    ),
                    minimumSize: const Size(0, 44),
                  ),
                  icon: Icon(
                    Icons.play_arrow_rounded,
                    size: compact ? 17 : 19,
                  ),
                  label: const Text(
                    'Reproducir',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              SizedBox(width: compact ? 8 : 12),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('playlist_header_shuffle_button'),
                  onPressed: onShufflePlay,
                  style: OutlinedButton.styleFrom(
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? 8 : 14,
                      vertical: compact ? 10 : 12,
                    ),
                    minimumSize: const Size(0, 44),
                    side: BorderSide(
                      color: colors.primaryViolet.withValues(alpha: 0.55),
                    ),
                  ),
                  icon: Icon(
                    Icons.shuffle_rounded,
                    size: compact ? 16 : 18,
                  ),
                  label: const Text(
                    'Aleatorio',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MetaTag extends StatelessWidget {
  const _MetaTag({
    required this.label,
    this.highlighted = false,
  });

  final String label;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: highlighted
            ? colors.primaryViolet.withValues(alpha: 0.24)
            : colors.surfaceDark.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: highlighted
              ? colors.neonViolet.withValues(alpha: 0.5)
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

class _AddTracksToPlaylistSheet extends ConsumerStatefulWidget {
  const _AddTracksToPlaylistSheet({
    required this.playlistId,
    required this.initialIncludedTrackIds,
  });

  final String playlistId;
  final Set<String> initialIncludedTrackIds;

  @override
  ConsumerState<_AddTracksToPlaylistSheet> createState() =>
      _AddTracksToPlaylistSheetState();
}

class _AddTracksToPlaylistSheetState
    extends ConsumerState<_AddTracksToPlaylistSheet> {
  final _searchController = TextEditingController();
  late final Set<String> _includedIds;

  @override
  void initState() {
    super.initState();
    _includedIds = <String>{...widget.initialIncludedTrackIds};
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final tracksAsync = ref.watch(playlistAvailableTracksProvider);
    final query = _searchController.text.trim().toLowerCase();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      builder: (context, scrollController) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.surfaceBorder,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text('Agregar pistas a la playlist', style: textTheme.titleLarge),
              const SizedBox(height: 10),
              TextField(
                controller: _searchController,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search_rounded),
                  hintText: 'Filtrar pistas locales...',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: tracksAsync.when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (error, _) => Center(
                    child: Text('Error al cargar biblioteca: $error'),
                  ),
                  data: (allTracks) {
                    final filtered = query.isEmpty
                        ? allTracks
                        : allTracks.where((track) {
                            return track.title.toLowerCase().contains(query) ||
                                track.artist.toLowerCase().contains(query) ||
                                track.genre.toLowerCase().contains(query);
                          }).toList(growable: false);

                    if (filtered.isEmpty) {
                      return Center(
                        child: Text(
                          'No se encontraron pistas en tu biblioteca.',
                          style: textTheme.bodyMedium,
                        ),
                      );
                    }

                    return ListView.separated(
                      controller: scrollController,
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 6),
                      itemBuilder: (context, index) {
                        final track = filtered[index];
                        final isAdded = _includedIds.contains(track.id);

                        return ListTile(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(color: colors.surfaceBorder),
                          ),
                          tileColor: colors.surfaceElevated,
                          title: Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            track.artist.isEmpty ? 'Audio local' : track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: IconButton(
                            tooltip: isAdded ? 'Quitar' : 'Agregar',
                            icon: Icon(
                              isAdded
                                  ? Icons.check_circle_rounded
                                  : Icons.add_circle_outline_rounded,
                              color: isAdded
                                  ? colors.neonViolet
                                  : colors.textSecondary,
                            ),
                            onPressed: () async {
                              final notifier = ref.read(
                                playlistTracksProvider(widget.playlistId)
                                    .notifier,
                              );
                              if (isAdded) {
                                await notifier.removeTrack(track.id);
                                if (mounted) {
                                  setState(() => _includedIds.remove(track.id));
                                }
                              } else {
                                await notifier.addTrack(track.id);
                                if (mounted) {
                                  setState(() => _includedIds.add(track.id));
                                }
                              }
                            },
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
}
