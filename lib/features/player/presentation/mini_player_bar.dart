import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/player/application/player_providers.dart';
import 'package:darkether/features/player/presentation/full_screen_player_screen.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';
import 'package:darkether/shared/widgets/ether_reactive_artwork_frame.dart';
import 'package:darkether/shared/widgets/playing_equalizer_indicator.dart';

/// Persistent glassmorphic mini-player docked above bottom navigation.
///
/// Features:
/// - Horizontal swipe gesture to skip to next or previous track.
/// - Smooth transition to [FullScreenPlayerScreen] on tap (or custom [onExpand]).
/// - Subtle real-time playback progress bar tinted by [dominantArtworkColorProvider].
/// - Isolated in [RepaintBoundary] to keep frame times smooth on Xiaomi 60/120Hz.
class MiniPlayerBar extends ConsumerWidget {
  const MiniPlayerBar({
    super.key,
    this.onExpand,
  });

  final VoidCallback? onExpand;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentTrack = ref.watch(currentTrackProvider).asData?.value;
    if (currentTrack == null) {
      return const SizedBox.shrink();
    }

    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final pathResolver = ref.watch(mediaPathResolverProvider);

    final playbackState = ref.watch(playbackStateProvider).asData?.value ??
        DarkEtherPlaybackState.initial;
    final position =
        ref.watch(playbackPositionProvider).asData?.value ??
            playbackState.position;
    final dominantColor = ref.watch(dominantArtworkColorProvider).asData?.value ??
        colors.primaryViolet;
    final envelope = ref
            .watch(trackAudioEnvelopeProvider(currentTrack))
            .asData
            ?.value ??
        const <double>[];

    final resolvedDuration = playbackState.duration ?? currentTrack.duration;
    final durationMs = resolvedDuration.inMilliseconds;
    final progress = durationMs > 0
        ? (position.inMilliseconds / durationMs).clamp(0.0, 1.0)
        : 0.0;

    final controller = ref.read(audioEngineControllerProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 330;
        final artworkSize = compact ? 36.0 : 44.0;

        return RepaintBoundary(
          child: GestureDetector(
            key: const Key('mini_player_bar'),
            onTap: onExpand ?? () => FullScreenPlayerScreen.open(context),
            onHorizontalDragEnd: (details) {
              final velocity = details.primaryVelocity ?? 0;
              if (velocity < -180) {
                controller.skipNext();
              } else if (velocity > 180) {
                controller.skipPrevious();
              }
            },
            child: ClipRRect(
              borderRadius: BorderRadius.circular(compact ? 14 : 18),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: <Color>[
                        colors.surfaceElevated.withValues(alpha: 0.9),
                        Color.lerp(colors.surfaceDark, dominantColor, 0.16)!
                            .withValues(alpha: 0.92),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(compact ? 14 : 18),
                    border: Border.all(
                      color: dominantColor.withValues(alpha: 0.45),
                      width: 1,
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 8 : 10,
                          vertical: compact ? 6 : 8,
                        ),
                        child: Row(
                          children: <Widget>[
                            Hero(
                              tag: 'darkether_player_artwork_${currentTrack.id}',
                              child: EtherReactiveArtworkFrame(
                                isPlaying: playbackState.isPlaying,
                                dominantColor: dominantColor,
                                position: position,
                                duration: resolvedDuration,
                                envelope: envelope,
                                borderRadius: 10,
                                compact: true,
                                child: DarkEtherArtwork(
                                  size: artworkSize,
                                  relativePath:
                                      currentTrack.relativeArtworkPath,
                                  pathResolver: pathResolver,
                                  borderRadius: 0,
                                  showBorder: false,
                                  accentColor: dominantColor,
                                ),
                              ),
                            ),
                            SizedBox(width: compact ? 8 : 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Row(
                                    children: <Widget>[
                                      if (!compact) ...<Widget>[
                                        PlayingEqualizerIndicator(
                                          isPlaying: playbackState.isPlaying,
                                          size: 13,
                                          color: colors.etherGlow,
                                        ),
                                        const SizedBox(width: 6),
                                      ],
                                      Expanded(
                                        child: Text(
                                          currentTrack.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: (compact
                                                  ? textTheme.labelLarge
                                                  : textTheme.titleSmall)
                                              ?.copyWith(
                                            color: colors.textPrimary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    currentTrack.artist.isEmpty
                                        ? 'Desliza para cambiar de pista'
                                        : currentTrack.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.labelSmall?.copyWith(
                                      color: colors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              key: const Key('mini_player_play_pause_button'),
                              tooltip: playbackState.isPlaying
                                  ? 'Pausar'
                                  : 'Reproducir',
                              constraints: BoxConstraints(
                                minWidth: compact ? 40 : 48,
                                minHeight: compact ? 40 : 48,
                              ),
                              padding: EdgeInsets.zero,
                              onPressed: controller.togglePlayPause,
                              icon: Icon(
                                playbackState.isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: compact ? 24 : 28,
                                color: colors.textPrimary,
                              ),
                            ),
                            if (!compact)
                              IconButton(
                                key: const Key('mini_player_next_button'),
                                tooltip: 'Siguiente pista',
                                constraints: const BoxConstraints(
                                  minWidth: 44,
                                  minHeight: 44,
                                ),
                                padding: EdgeInsets.zero,
                                onPressed: controller.skipNext,
                                icon: Icon(
                                  Icons.skip_next_rounded,
                                  size: 24,
                                  color: colors.etherGlow,
                                ),
                              ),
                          ],
                        ),
                      ),
                      LinearProgressIndicator(
                        value: progress,
                        minHeight: 2.5,
                        backgroundColor:
                            colors.surfaceBorder.withValues(alpha: 0.55),
                        valueColor: AlwaysStoppedAnimation<Color>(
                          Color.lerp(colors.neonViolet, dominantColor, 0.4) ??
                              colors.neonViolet,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
