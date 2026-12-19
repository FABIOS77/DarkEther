import 'package:flutter/material.dart';

import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';
import 'package:darkether/shared/widgets/dark_ether_responsive.dart';
import 'package:darkether/shared/widgets/playing_equalizer_indicator.dart';

/// Shared list row for rendering a [Track] across Library, Playlists, and Queue.
class DarkEtherTrackTile extends StatelessWidget {
  const DarkEtherTrackTile({
    super.key,
    required this.track,
    this.pathResolver,
    this.isCurrentTrack = false,
    this.isPlaying = false,
    this.compact = false,
    this.onTap,
    this.onToggleFavorite,
    this.trailing,
  });

  final Track track;
  final MediaPathResolver? pathResolver;
  final bool isCurrentTrack;
  final bool isPlaying;
  final bool compact;
  final VoidCallback? onTap;
  final VoidCallback? onToggleFavorite;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final artworkSize = compact ? 42.0 : 50.0;

    final subtitleParts = <String>[
      if (track.artist.trim().isNotEmpty) track.artist.trim(),
      if (track.genre.trim().isNotEmpty) track.genre.trim(),
      if (track.category.trim().isNotEmpty) track.category.trim(),
    ];
    final subtitleText =
        subtitleParts.isEmpty ? 'Audio local' : subtitleParts.join(' · ');

    return Material(
      color: isCurrentTrack
          ? colors.deepViolet.withValues(alpha: 0.24)
          : colors.surfaceDark.withValues(alpha: 0.68),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isCurrentTrack
                  ? colors.primaryViolet.withValues(alpha: 0.72)
                  : colors.surfaceBorder.withValues(alpha: 0.7),
            ),
          ),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 8 : 12,
            vertical: compact ? 6 : 8,
          ),
          child: Row(
            children: <Widget>[
              Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  DarkEtherArtwork(
                    size: artworkSize,
                    relativePath: track.relativeArtworkPath,
                    pathResolver: pathResolver,
                    borderRadius: 10,
                    accentColor: isCurrentTrack ? colors.neonViolet : null,
                  ),
                  if (isCurrentTrack)
                    Container(
                      width: artworkSize,
                      height: artworkSize,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        color: colors.obsidianBg.withValues(alpha: 0.56),
                      ),
                      child: Center(
                        child: PlayingEqualizerIndicator(
                          isPlaying: isPlaying,
                          size: compact ? 16 : 18,
                          color: colors.etherGlow,
                        ),
                      ),
                    ),
                ],
              ),
              SizedBox(width: compact ? 8 : 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: (compact
                              ? textTheme.titleSmall
                              : textTheme.titleMedium)
                          ?.copyWith(
                        color: isCurrentTrack
                            ? colors.etherGlow
                            : colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitleText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (!compact && track.durationMs > 0) ...<Widget>[
                const SizedBox(width: 8),
                Text(
                  DarkEtherResponsive.formatDuration(track.duration),
                  style: textTheme.labelSmall?.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ],
              if (onToggleFavorite != null)
                IconButton(
                  tooltip: track.isFavorite
                      ? 'Quitar de favoritos'
                      : 'Agregar a favoritos',
                  onPressed: onToggleFavorite,
                  constraints: const BoxConstraints(
                    minWidth: 40,
                    minHeight: 40,
                  ),
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    track.isFavorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: compact ? 18 : 20,
                    color: track.isFavorite
                        ? colors.neonViolet
                        : colors.textSecondary,
                  ),
                ),
              if (trailing != null) trailing!,
            ],
          ),
        ),
      ),
    );
  }
}
