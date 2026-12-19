import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/player/application/player_providers.dart';
import 'package:darkether/shared/widgets/dark_ether_track_tile.dart';

/// Reusable reorderable playback queue list backed by
/// [audioEngineControllerProvider].
class PlayerQueuePanel extends ConsumerWidget {
  const PlayerQueuePanel({
    super.key,
    this.compact = false,
    this.showHeader = true,
  });

  final bool compact;
  final bool showHeader;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final pathResolver = ref.watch(mediaPathResolverProvider);

    final queue =
        ref.watch(playbackQueueProvider).asData?.value ?? const <Track>[];
    final currentTrack = ref.watch(currentTrackProvider).asData?.value;
    final isPlaying =
        ref.watch(playbackStateProvider).asData?.value.isPlaying ?? false;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (showHeader)
          Padding(
            padding: EdgeInsets.fromLTRB(
              compact ? 4 : 16,
              compact ? 2 : 8,
              compact ? 4 : 16,
              compact ? 6 : 10,
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.queue_music_rounded,
                  size: compact ? 16 : 20,
                  color: colors.neonViolet,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Cola de reproducción (${queue.length})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        compact ? textTheme.labelLarge : textTheme.titleMedium,
                  ),
                ),
                Text(
                  'Arrastra para ordenar',
                  style: textTheme.labelSmall?.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: queue.isEmpty
              ? Center(
                  child: Text(
                    'La cola está vacía',
                    style: textTheme.bodySmall,
                  ),
                )
              : ReorderableListView.builder(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 2 : 14,
                    vertical: compact ? 2 : 6,
                  ),
                  buildDefaultDragHandles: false,
                  itemCount: queue.length,
                  onReorder: (oldIndex, newIndex) {
                    var adjustedNewIndex = newIndex;
                    if (adjustedNewIndex > oldIndex) {
                      adjustedNewIndex -= 1;
                    }
                    ref
                        .read(audioEngineControllerProvider)
                        .reorderQueue(oldIndex, adjustedNewIndex);
                  },
                  itemBuilder: (context, index) {
                    final track = queue[index];
                    final isCurrent = currentTrack?.id == track.id;

                    return Padding(
                      key: ValueKey<String>('${track.id}_$index'),
                      padding: EdgeInsets.only(bottom: compact ? 4 : 8),
                      child: DarkEtherTrackTile(
                        track: track,
                        pathResolver: pathResolver,
                        isCurrentTrack: isCurrent,
                        isPlaying: isCurrent && isPlaying,
                        compact: compact,
                        onTap: () => ref
                            .read(audioEngineControllerProvider)
                            .playTrack(track, queue: queue),
                        trailing: ReorderableDragStartListener(
                          index: index,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 8,
                            ),
                            child: Icon(
                              Icons.drag_handle_rounded,
                              size: compact ? 18 : 20,
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

/// Modal bottom sheet wrapper displaying [PlayerQueuePanel].
class PlayerQueueSheet extends StatelessWidget {
  const PlayerQueueSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => const PlayerQueueSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.65,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      builder: (context, _) {
        return Column(
          children: <Widget>[
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: colors.surfaceBorder,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 8),
            const Expanded(
              child: PlayerQueuePanel(compact: false, showHeader: true),
            ),
          ],
        );
      },
    );
  }
}
