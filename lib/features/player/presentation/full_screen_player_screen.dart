import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/library/application/library_providers.dart';
import 'package:darkether/features/library/presentation/track_editor_sheet.dart';
import 'package:darkether/features/player/application/player_providers.dart';
import 'package:darkether/features/player/presentation/player_queue_sheet.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';
import 'package:darkether/shared/widgets/dark_ether_responsive.dart';
import 'package:darkether/shared/widgets/ether_aura_background.dart';
import 'package:darkether/shared/widgets/ether_reactive_artwork_frame.dart';

/// Full-screen DarkEther player with:
/// - Controlled [EtherAuraBackground] (pauses on `!isPlaying` or background).
/// - Swipeable artwork [PageView] synced with the active queue.
/// - Interactive seek bar, >= 48x48dp touch targets (Shuffle, Prev, Play/Pause,
///   Next, Repeat `off/one/all`), Auto-Play toggle, and reorderable Queue.
/// - Extreme Xiaomi multi-window responsiveness via [LayoutBuilder]:
///   - `portraitStandard` (e.g. `393x873`)
///   - `floatingCompact` (e.g. `280x440`)
///   - `splitLandscape` (e.g. `640x360`)
class FullScreenPlayerScreen extends ConsumerStatefulWidget {
  const FullScreenPlayerScreen({super.key});

  /// Smooth slide-up + fade transition from the mini-player.
  static Future<void> open(BuildContext context) {
    return Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 300),
        reverseTransitionDuration: const Duration(milliseconds: 240),
        pageBuilder: (context, animation, secondaryAnimation) =>
            const FullScreenPlayerScreen(),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.12),
                end: Offset.zero,
              ).animate(curved),
              child: child,
            ),
          );
        },
      ),
    );
  }

  @override
  ConsumerState<FullScreenPlayerScreen> createState() =>
      _FullScreenPlayerScreenState();
}

class _FullScreenPlayerScreenState
    extends ConsumerState<FullScreenPlayerScreen> {
  final GlobalKey _artworkPagerKey = GlobalKey();
  PageController? _pageController;
  DarkEtherLayoutMode? _lastLayoutMode;
  int _syncedQueueIndex = 0;
  bool _isSyncingPage = false;
  double? _draggingSliderMs;

  @override
  void dispose() {
    _pageController?.dispose();
    super.dispose();
  }

  PageController _ensurePageController(
    int activeIndex,
    DarkEtherLayoutMode mode,
  ) {
    if (_pageController == null) {
      _syncedQueueIndex = activeIndex;
      _lastLayoutMode = mode;
      _pageController = PageController(initialPage: activeIndex);
      return _pageController!;
    }

    final controller = _pageController!;
    final indexChanged = _syncedQueueIndex != activeIndex;
    final modeChanged = _lastLayoutMode != mode;
    final isUserScrolling = controller.hasClients &&
        controller.positions.length == 1 &&
        controller.position.isScrollingNotifier.value;
    final pageDesynced = controller.hasClients &&
        controller.positions.length == 1 &&
        !isUserScrolling &&
        controller.page?.round() != activeIndex;

    _syncedQueueIndex = activeIndex;
    _lastLayoutMode = mode;

    if (indexChanged || modeChanged || pageDesynced) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final activeController = _pageController;
        if (!mounted ||
            activeController == null ||
            !activeController.hasClients ||
            activeController.positions.length != 1) {
          return;
        }
        final targetIndex = _syncedQueueIndex;
        final currentPage = activeController.page;
        if (currentPage != null && (currentPage - targetIndex).abs() < 0.01) {
          return;
        }
        _isSyncingPage = true;
        try {
          activeController.jumpToPage(targetIndex);
        } finally {
          _isSyncingPage = false;
        }
      });
    }
    return controller;
  }

  void _handlePageChanged(
    int newIndex,
    List<Track> queue,
  ) {
    if (_isSyncingPage || queue.isEmpty) return;
    final currentIndex = _syncedQueueIndex;
    if (newIndex == currentIndex) return;

    final audio = ref.read(audioEngineControllerProvider);
    if (newIndex == currentIndex + 1) {
      audio.skipNext();
    } else if (newIndex == currentIndex - 1) {
      audio.skipPrevious();
    } else if (newIndex >= 0 && newIndex < queue.length) {
      audio.playTrack(queue[newIndex], queue: queue);
    }
  }

  DarkEtherRepeatMode _nextRepeatMode(DarkEtherRepeatMode current) {
    return switch (current) {
      DarkEtherRepeatMode.off => DarkEtherRepeatMode.all,
      DarkEtherRepeatMode.all => DarkEtherRepeatMode.one,
      DarkEtherRepeatMode.one => DarkEtherRepeatMode.off,
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final pathResolver = ref.watch(mediaPathResolverProvider);

    final playbackState = ref.watch(playbackStateProvider).asData?.value ??
        DarkEtherPlaybackState.initial;
    final currentTrack = ref.watch(currentTrackProvider).asData?.value;
    final queue =
        ref.watch(playbackQueueProvider).asData?.value ?? const <Track>[];
    final position =
        ref.watch(playbackPositionProvider).asData?.value ??
            playbackState.position;
    final repeatMode = ref.watch(repeatModeProvider).asData?.value ??
        DarkEtherRepeatMode.off;
    final shuffleEnabled =
        ref.watch(shuffleEnabledProvider).asData?.value ?? false;
    final autoPlayEnabled =
        ref.watch(autoPlayEnabledProvider).asData?.value ?? true;
    final dominantColor = ref.watch(dominantArtworkColorProvider).asData?.value ??
        colors.primaryViolet;

    final effectiveQueue = queue.isNotEmpty
        ? queue
        : (currentTrack != null ? <Track>[currentTrack] : const <Track>[]);

    var activeIndex = 0;
    if (currentTrack != null && effectiveQueue.isNotEmpty) {
      final found = effectiveQueue.indexWhere((t) => t.id == currentTrack.id);
      if (found >= 0) {
        activeIndex = found;
      } else if (playbackState.queueIndex != null) {
        activeIndex =
            playbackState.queueIndex!.clamp(0, effectiveQueue.length - 1);
      }
    }

    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final totalDuration = playbackState.duration ??
        currentTrack?.duration ??
        Duration.zero;
    final maxMs = math.max(totalDuration.inMilliseconds.toDouble(), 1.0);
    final displayPositionMs = (_draggingSliderMs ??
            position.inMilliseconds.toDouble())
        .clamp(0.0, maxMs);
    final envelope = ref
            .watch(trackAudioEnvelopeProvider(currentTrack))
            .asData
            ?.value ??
        const <double>[];

    final controller = ref.read(audioEngineControllerProvider);

    return Scaffold(
      backgroundColor: colors.obsidianBg,
      resizeToAvoidBottomInset: false,
      body: EtherAuraBackground(
        isPlaying: playbackState.isPlaying,
        dominantColor: dominantColor,
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final mode = DarkEtherResponsive.modeFor(
                constraints,
                bottomInset: bottomInset,
              );

              if (currentTrack == null) {
                return _EmptyPlayerView(
                  onClose: () => Navigator.of(context).maybePop(),
                );
              }

              final pageController = _ensurePageController(activeIndex, mode);

              final artworkPager = _SwipeableArtworkPager(
                key: _artworkPagerKey,
                controller: pageController,
                queue: effectiveQueue,
                activeIndex: activeIndex,
                pathResolver: pathResolver,
                dominantColor: dominantColor,
                isPlaying: playbackState.isPlaying,
                position: Duration(milliseconds: displayPositionMs.round()),
                duration: totalDuration,
                envelope: envelope,
                compact: mode == DarkEtherLayoutMode.floatingCompact,
                onPageChanged: (index) =>
                    _handlePageChanged(index, effectiveQueue),
              );

              final seekBar = _InteractiveSeekBar(
                positionMs: displayPositionMs,
                maxMs: maxMs,
                totalDuration: totalDuration,
                dominantColor: dominantColor,
                compact: mode != DarkEtherLayoutMode.portraitStandard,
                onChanged: (value) =>
                    setState(() => _draggingSliderMs = value),
                onChangeEnd: (value) {
                  setState(() => _draggingSliderMs = null);
                  controller.seek(Duration(milliseconds: value.round()));
                },
              );

              final transportBar = _TransportControlsRow(
                isPlaying: playbackState.isPlaying,
                shuffleEnabled: shuffleEnabled,
                repeatMode: repeatMode,
                dominantColor: dominantColor,
                compact: mode == DarkEtherLayoutMode.floatingCompact,
                onShuffle: controller.toggleShuffle,
                onPrevious: controller.skipPrevious,
                onPlayPause: controller.togglePlayPause,
                onNext: controller.skipNext,
                onRepeat: () =>
                    controller.setRepeatMode(_nextRepeatMode(repeatMode)),
              );

              void onToggleFavorite() {
                ref
                    .read(libraryTracksProvider.notifier)
                    .toggleFavorite(currentTrack);
              }

              void onEditTrack() {
                TrackEditorSheet.show(context, track: currentTrack);
              }

              return switch (mode) {
                DarkEtherLayoutMode.floatingCompact =>
                  _FloatingCompactPlayerLayout(
                    constraints: constraints,
                    track: currentTrack,
                    artworkPager: artworkPager,
                    seekBar: seekBar,
                    transportBar: transportBar,
                    autoPlayEnabled: autoPlayEnabled,
                    queueLength: effectiveQueue.length,
                    onClose: () => Navigator.of(context).maybePop(),
                    onEditTrack: onEditTrack,
                    onToggleFavorite: onToggleFavorite,
                    onToggleAutoPlay: controller.toggleAutoPlay,
                    onOpenQueue: () => PlayerQueueSheet.show(context),
                  ),
                DarkEtherLayoutMode.splitLandscape =>
                  _SplitLandscapePlayerLayout(
                    constraints: constraints,
                    track: currentTrack,
                    artworkPager: artworkPager,
                    seekBar: seekBar,
                    transportBar: transportBar,
                    autoPlayEnabled: autoPlayEnabled,
                    onClose: () => Navigator.of(context).maybePop(),
                    onEditTrack: onEditTrack,
                    onToggleFavorite: onToggleFavorite,
                    onToggleAutoPlay: controller.toggleAutoPlay,
                  ),
                DarkEtherLayoutMode.portraitStandard =>
                  _PortraitStandardPlayerLayout(
                    constraints: constraints,
                    track: currentTrack,
                    artworkPager: artworkPager,
                    seekBar: seekBar,
                    transportBar: transportBar,
                    autoPlayEnabled: autoPlayEnabled,
                    queueLength: effectiveQueue.length,
                    onClose: () => Navigator.of(context).maybePop(),
                    onEditTrack: onEditTrack,
                    onToggleFavorite: onToggleFavorite,
                    onToggleAutoPlay: controller.toggleAutoPlay,
                    onOpenQueue: () => PlayerQueueSheet.show(context),
                  ),
              };
            },
          ),
        ),
      ),
    );
  }
}

class _PortraitStandardPlayerLayout extends StatelessWidget {
  const _PortraitStandardPlayerLayout({
    required this.constraints,
    required this.track,
    required this.artworkPager,
    required this.seekBar,
    required this.transportBar,
    required this.autoPlayEnabled,
    required this.queueLength,
    required this.onClose,
    required this.onEditTrack,
    required this.onToggleFavorite,
    required this.onToggleAutoPlay,
    required this.onOpenQueue,
  });

  final BoxConstraints constraints;
  final Track track;
  final Widget artworkPager;
  final Widget seekBar;
  final Widget transportBar;
  final bool autoPlayEnabled;
  final int queueLength;
  final VoidCallback onClose;
  final VoidCallback onEditTrack;
  final VoidCallback onToggleFavorite;
  final VoidCallback onToggleAutoPlay;
  final VoidCallback onOpenQueue;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final artMaxSide =
        math.min(constraints.maxWidth - 48, constraints.maxHeight * 0.42).clamp(
              140.0,
              340.0,
            );

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Column(
        children: <Widget>[
          _PlayerTopBar(
            subtitle: _sourceLabel(track.sourceType),
            compact: false,
            onClose: onClose,
            onEditTrack: onEditTrack,
            onOpenQueue: onOpenQueue,
          ),
          const Spacer(),
          RepaintBoundary(
            child: SizedBox(
              width: artMaxSide,
              height: artMaxSide,
              child: artworkPager,
            ),
          ),
          const Spacer(),
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      track.artist.isEmpty ? 'DarkEther Offline' : track.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodyMedium?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: track.isFavorite
                    ? 'Quitar de favoritos'
                    : 'Agregar a favoritos',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: onToggleFavorite,
                icon: Icon(
                  track.isFavorite
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  color: track.isFavorite
                      ? colors.neonViolet
                      : colors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          seekBar,
          const SizedBox(height: 12),
          transportBar,
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              Flexible(
                child: _AutoPlayChip(
                  enabled: autoPlayEnabled,
                  compact: false,
                  onTap: onToggleAutoPlay,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: onOpenQueue,
                    icon: Icon(
                      Icons.queue_music_rounded,
                      size: 18,
                      color: colors.etherGlow,
                    ),
                    label: Text(
                      'Cola ($queueLength)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colors.textPrimary),
                    ),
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

class _FloatingCompactPlayerLayout extends StatelessWidget {
  const _FloatingCompactPlayerLayout({
    required this.constraints,
    required this.track,
    required this.artworkPager,
    required this.seekBar,
    required this.transportBar,
    required this.autoPlayEnabled,
    required this.queueLength,
    required this.onClose,
    required this.onEditTrack,
    required this.onToggleFavorite,
    required this.onToggleAutoPlay,
    required this.onOpenQueue,
  });

  final BoxConstraints constraints;
  final Track track;
  final Widget artworkPager;
  final Widget seekBar;
  final Widget transportBar;
  final bool autoPlayEnabled;
  final int queueLength;
  final VoidCallback onClose;
  final VoidCallback onEditTrack;
  final VoidCallback onToggleFavorite;
  final VoidCallback onToggleAutoPlay;
  final VoidCallback onOpenQueue;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final artworkSide = math
        .min(constraints.maxWidth * 0.34, constraints.maxHeight * 0.25)
        .clamp(68.0, 108.0);

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
      child: Column(
        children: <Widget>[
          _PlayerTopBar(
            subtitle: 'Modo compacto',
            compact: true,
            onClose: onClose,
            onEditTrack: onEditTrack,
            onOpenQueue: onOpenQueue,
          ),
          const Spacer(),
          Row(
            children: <Widget>[
              RepaintBoundary(
                child: SizedBox(
                  width: artworkSide,
                  height: artworkSide,
                  child: artworkPager,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      track.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      track.artist.isEmpty ? 'DarkEther' : track.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: <Widget>[
                        IconButton(
                          tooltip: 'Favorito',
                          constraints: const BoxConstraints(
                            minWidth: 36,
                            minHeight: 36,
                          ),
                          padding: EdgeInsets.zero,
                          onPressed: onToggleFavorite,
                          icon: Icon(
                            track.isFavorite
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            size: 18,
                            color: track.isFavorite
                                ? colors.neonViolet
                                : colors.textSecondary,
                          ),
                        ),
                        if (track.genre.trim().isNotEmpty)
                          Flexible(
                            child: Text(
                              track.genre.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.labelSmall?.copyWith(
                                color: colors.etherGlow,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Spacer(),
          seekBar,
          const SizedBox(height: 6),
          transportBar,
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              Flexible(
                child: _AutoPlayChip(
                  enabled: autoPlayEnabled,
                  compact: true,
                  onTap: onToggleAutoPlay,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: const Size(44, 36),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: onOpenQueue,
                    icon: Icon(
                      Icons.queue_music_rounded,
                      size: 16,
                      color: colors.etherGlow,
                    ),
                    label: Text(
                      'Cola ($queueLength)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.labelMedium?.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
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

class _SplitLandscapePlayerLayout extends StatelessWidget {
  const _SplitLandscapePlayerLayout({
    required this.constraints,
    required this.track,
    required this.artworkPager,
    required this.seekBar,
    required this.transportBar,
    required this.autoPlayEnabled,
    required this.onClose,
    required this.onEditTrack,
    required this.onToggleFavorite,
    required this.onToggleAutoPlay,
  });

  final BoxConstraints constraints;
  final Track track;
  final Widget artworkPager;
  final Widget seekBar;
  final Widget transportBar;
  final bool autoPlayEnabled;
  final VoidCallback onClose;
  final VoidCallback onEditTrack;
  final VoidCallback onToggleFavorite;
  final VoidCallback onToggleAutoPlay;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final isShort = DarkEtherResponsive.isShortHeight(constraints);

    return Padding(
      padding: EdgeInsets.fromLTRB(14, isShort ? 4 : 8, 14, isShort ? 6 : 12),
      child: Column(
        children: <Widget>[
          _PlayerTopBar(
            subtitle: _sourceLabel(track.sourceType),
            compact: isShort,
            onClose: onClose,
            onEditTrack: onEditTrack,
            trailing: _AutoPlayChip(
              enabled: autoPlayEnabled,
              compact: true,
              onTap: onToggleAutoPlay,
            ),
          ),
          SizedBox(height: isShort ? 4 : 8),
          Expanded(
            child: Row(
              children: <Widget>[
                // Left pane: Artwork + Aura + Track identity
                Expanded(
                  flex: 4,
                  child: LayoutBuilder(
                    builder: (context, leftBox) {
                      final artSide = math
                          .min(leftBox.maxWidth - 16, leftBox.maxHeight - 74)
                          .clamp(76.0, 220.0);
                      return Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          RepaintBoundary(
                            child: SizedBox(
                              width: artSide,
                              height: artSide,
                              child: artworkPager,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: <Widget>[
                              Flexible(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      track.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.titleMedium,
                                    ),
                                    Text(
                                      track.artist.isEmpty
                                          ? 'DarkEther Offline'
                                          : track.artist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.bodySmall,
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: 'Favorito',
                                constraints: const BoxConstraints(
                                  minWidth: 40,
                                  minHeight: 40,
                                ),
                                onPressed: onToggleFavorite,
                                icon: Icon(
                                  track.isFavorite
                                      ? Icons.favorite_rounded
                                      : Icons.favorite_border_rounded,
                                  size: 20,
                                  color: track.isFavorite
                                      ? colors.neonViolet
                                      : colors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(width: 14),
                // Right pane: Controls + Reorderable Queue
                Expanded(
                  flex: 6,
                  child: Column(
                    children: <Widget>[
                      seekBar,
                      SizedBox(height: isShort ? 4 : 8),
                      transportBar,
                      SizedBox(height: isShort ? 6 : 10),
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: colors.surfaceDark.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: colors.surfaceBorder.withValues(alpha: 0.8),
                            ),
                          ),
                          child: const PlayerQueuePanel(
                            compact: true,
                            showHeader: true,
                          ),
                        ),
                      ),
                    ],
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

class _SwipeableArtworkPager extends StatelessWidget {
  const _SwipeableArtworkPager({
    super.key,
    required this.controller,
    required this.queue,
    required this.activeIndex,
    required this.pathResolver,
    required this.dominantColor,
    required this.isPlaying,
    required this.position,
    required this.duration,
    required this.envelope,
    required this.compact,
    required this.onPageChanged,
  });

  final PageController controller;
  final List<Track> queue;
  final int activeIndex;
  final MediaPathResolver pathResolver;
  final Color dominantColor;
  final bool isPlaying;
  final Duration position;
  final Duration duration;
  final List<double> envelope;
  final bool compact;
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;

    return PageView.builder(
      controller: controller,
      itemCount: math.max(queue.length, 1),
      onPageChanged: onPageChanged,
      itemBuilder: (context, index) {
        final track = queue.isNotEmpty ? queue[index] : null;
        final isActive = index == activeIndex;
        return LayoutBuilder(
          builder: (context, box) {
            final maxSide = box.biggest.shortestSide;
            final haloMargin = compact ? 10.0 : 22.0;
            final artworkSide = math.max(44.0, maxSide - haloMargin);
            final radius = compact ? 14.0 : 20.0;

            final rawArtwork = DarkEtherArtwork(
              size: artworkSide,
              relativePath: track?.relativeArtworkPath,
              pathResolver: pathResolver,
              borderRadius: 0,
              showBorder: false,
              accentColor: isActive ? colors.neonViolet : colors.surfaceBorder,
              showFallbackBadge: true,
            );

            final framedArtwork = EtherReactiveArtworkFrame(
              isPlaying: isActive && isPlaying,
              dominantColor: dominantColor,
              position: position,
              duration: duration,
              envelope: isActive ? envelope : const <double>[],
              borderRadius: radius,
              compact: compact,
              child: rawArtwork,
            );

            if (track != null && isActive) {
              return Center(
                child: Hero(
                  tag: 'darkether_player_artwork_${track.id}',
                  child: framedArtwork,
                ),
              );
            }
            return Center(child: framedArtwork);
          },
        );
      },
    );
  }
}

class _InteractiveSeekBar extends StatelessWidget {
  const _InteractiveSeekBar({
    required this.positionMs,
    required this.maxMs,
    required this.totalDuration,
    required this.dominantColor,
    required this.compact,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final double positionMs;
  final double maxMs;
  final Duration totalDuration;
  final Color dominantColor;
  final bool compact;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final accent =
        Color.lerp(colors.primaryViolet, dominantColor, 0.35) ??
            colors.primaryViolet;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: accent,
            thumbColor: colors.etherGlow,
            overlayShape: RoundSliderOverlayShape(
              overlayRadius: compact ? 14 : 18,
            ),
            thumbShape: RoundSliderThumbShape(
              enabledThumbRadius: compact ? 6 : 7,
            ),
          ),
          child: SizedBox(
            height: compact ? 28 : 34,
            child: Slider(
              value: positionMs.clamp(0.0, maxMs),
              min: 0.0,
              max: maxMs,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Text(
                DarkEtherResponsive.formatDuration(
                  Duration(milliseconds: positionMs.round()),
                ),
                style: textTheme.labelSmall,
              ),
              Text(
                DarkEtherResponsive.formatDuration(totalDuration),
                style: textTheme.labelSmall,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TransportControlsRow extends StatelessWidget {
  const _TransportControlsRow({
    required this.isPlaying,
    required this.shuffleEnabled,
    required this.repeatMode,
    required this.dominantColor,
    required this.compact,
    required this.onShuffle,
    required this.onPrevious,
    required this.onPlayPause,
    required this.onNext,
    required this.onRepeat,
  });

  final bool isPlaying;
  final bool shuffleEnabled;
  final DarkEtherRepeatMode repeatMode;
  final Color dominantColor;
  final bool compact;
  final VoidCallback onShuffle;
  final VoidCallback onPrevious;
  final VoidCallback onPlayPause;
  final VoidCallback onNext;
  final VoidCallback onRepeat;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final repeatIcon = switch (repeatMode) {
      DarkEtherRepeatMode.off => Icons.repeat_rounded,
      DarkEtherRepeatMode.all => Icons.repeat_on_rounded,
      DarkEtherRepeatMode.one => Icons.repeat_one_on_rounded,
    };
    final repeatActive = repeatMode != DarkEtherRepeatMode.off;

    final playButtonSize = compact ? 50.0 : 62.0;

    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          IconButton(
            key: const Key('player_shuffle_button'),
            tooltip: shuffleEnabled
                ? 'Desactivar aleatorio'
                : 'Activar aleatorio',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: onShuffle,
            icon: Icon(
              Icons.shuffle_rounded,
              size: compact ? 20 : 22,
              color: shuffleEnabled ? colors.etherGlow : colors.textSecondary,
            ),
          ),
          IconButton(
            key: const Key('player_prev_button'),
            tooltip: 'Pista anterior',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: onPrevious,
            icon: Icon(
              Icons.skip_previous_rounded,
              size: compact ? 28 : 34,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(width: 4),
          SizedBox(
            width: playButtonSize,
            height: playButtonSize,
            child: Material(
              color: colors.primaryViolet,
              shape: const CircleBorder(),
              elevation: 4,
              shadowColor: dominantColor.withValues(alpha: 0.6),
              child: InkWell(
                key: const Key('player_play_pause_button'),
                customBorder: const CircleBorder(),
                onTap: onPlayPause,
                child: Icon(
                  isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  size: compact ? 30 : 36,
                  color: colors.textPrimary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            key: const Key('player_next_button'),
            tooltip: 'Siguiente pista',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: onNext,
            icon: Icon(
              Icons.skip_next_rounded,
              size: compact ? 28 : 34,
              color: colors.textPrimary,
            ),
          ),
          IconButton(
            key: const Key('player_repeat_button'),
            tooltip: 'Modo repetición: ${repeatMode.name}',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: onRepeat,
            icon: Icon(
              repeatIcon,
              size: compact ? 20 : 22,
              color: repeatActive ? colors.etherGlow : colors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _PlayerTopBar extends StatelessWidget {
  const _PlayerTopBar({
    required this.subtitle,
    required this.compact,
    required this.onClose,
    this.onEditTrack,
    this.onOpenQueue,
    this.trailing,
  });

  final String subtitle;
  final bool compact;
  final VoidCallback onClose;
  final VoidCallback? onEditTrack;
  final VoidCallback? onOpenQueue;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return SizedBox(
      height: compact ? 40 : 48,
      child: Row(
        children: <Widget>[
          IconButton(
            tooltip: 'Minimizar reproductor',
            constraints: BoxConstraints(
              minWidth: compact ? 40 : 48,
              minHeight: compact ? 40 : 48,
            ),
            onPressed: onClose,
            icon: Icon(
              Icons.keyboard_arrow_down_rounded,
              size: compact ? 24 : 28,
              color: colors.textPrimary,
            ),
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Text(
                  'DarkEther',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelMedium?.copyWith(
                    color: colors.etherGlow,
                  ),
                ),
                if (!compact)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall,
                  ),
              ],
            ),
          ),
          if (onEditTrack != null)
            IconButton(
              key: const Key('player_edit_track_button'),
              tooltip: 'Editar pista y carátula',
              constraints: BoxConstraints(
                minWidth: compact ? 36 : 48,
                minHeight: compact ? 36 : 48,
              ),
              padding: EdgeInsets.zero,
              onPressed: onEditTrack,
              icon: Icon(
                Icons.edit_outlined,
                size: compact ? 18 : 20,
                color: colors.textSecondary,
              ),
            ),
          if (trailing != null)
            trailing!
          else if (onOpenQueue != null)
            IconButton(
              tooltip: 'Abrir cola',
              constraints: BoxConstraints(
                minWidth: compact ? 36 : 48,
                minHeight: compact ? 36 : 48,
              ),
              padding: EdgeInsets.zero,
              onPressed: onOpenQueue,
              icon: Icon(
                Icons.queue_music_rounded,
                size: compact ? 20 : 22,
                color: colors.textPrimary,
              ),
            )
          else if (onEditTrack == null)
            SizedBox(width: compact ? 40 : 48),
        ],
      ),
    );
  }
}

class _AutoPlayChip extends StatelessWidget {
  const _AutoPlayChip({
    required this.enabled,
    required this.compact,
    required this.onTap,
  });

  final bool enabled;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Material(
      color: enabled
          ? colors.primaryViolet.withValues(alpha: 0.28)
          : colors.surfaceElevated.withValues(alpha: 0.72),
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const Key('player_autoplay_toggle'),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 36),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 12,
            vertical: compact ? 5 : 7,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: enabled ? colors.neonViolet : colors.surfaceBorder,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.auto_awesome_rounded,
                size: compact ? 14 : 16,
                color: enabled ? colors.etherGlow : colors.textSecondary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  enabled ? 'Auto-Play ON' : 'Auto-Play OFF',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: (compact ? textTheme.labelSmall : textTheme.labelMedium)
                      ?.copyWith(
                    color: enabled ? colors.textPrimary : colors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyPlayerView extends StatelessWidget {
  const _EmptyPlayerView({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Column(
      children: <Widget>[
        _PlayerTopBar(
          subtitle: 'Sin reproducción',
          compact: false,
          onClose: onClose,
        ),
        Expanded(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const DarkEtherBrandMark(size: 64, borderRadius: 16),
                  const SizedBox(height: 14),
                  Text(
                    'Selecciona una pista en tu biblioteca',
                    style: textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

String _sourceLabel(TrackSourceType sourceType) {
  return switch (sourceType) {
    TrackSourceType.youtube => 'Extraído de YouTube',
    TrackSourceType.tiktok => 'Extraído de TikTok',
    TrackSourceType.localVideo => 'Audio de video local',
    TrackSourceType.localAudio => 'Audio local offline',
  };
}
