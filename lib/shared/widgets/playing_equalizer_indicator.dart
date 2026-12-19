import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:darkether/core/theme/dark_ether_theme.dart';

/// Subtle 3-bar equalizer wave indicator rendered on the active track inside
/// library, playlist, and queue lists.
///
/// Wrapped in [RepaintBoundary] and automatically pauses its
/// [AnimationController] when [isPlaying] is `false` or when the app leaves
/// [AppLifecycleState.resumed].
class PlayingEqualizerIndicator extends StatefulWidget {
  const PlayingEqualizerIndicator({
    super.key,
    required this.isPlaying,
    this.size = 18,
    this.color,
  });

  final bool isPlaying;
  final double size;
  final Color? color;

  @override
  State<PlayingEqualizerIndicator> createState() =>
      PlayingEqualizerIndicatorState();
}

@visibleForTesting
class PlayingEqualizerIndicatorState extends State<PlayingEqualizerIndicator>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;

  bool get isAnimating => _controller.isAnimating;

  bool get _shouldAnimate =>
      widget.isPlaying && _lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _syncAnimationState();
  }

  @override
  void didUpdateWidget(covariant PlayingEqualizerIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying) {
      _syncAnimationState();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    _syncAnimationState();
  }

  void _syncAnimationState() {
    if (_shouldAnimate) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop(canceled: false);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final barColor = widget.color ?? colors.neonViolet;

    return RepaintBoundary(
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final t = _controller.value * 2 * math.pi;
            final heights = widget.isPlaying
                ? <double>[
                    0.35 + 0.55 * (0.5 + 0.5 * math.sin(t)),
                    0.35 + 0.65 * (0.5 + 0.5 * math.sin(t + 2.0)),
                    0.35 + 0.50 * (0.5 + 0.5 * math.sin(t + 4.1)),
                  ]
                : const <double>[0.32, 0.54, 0.28];

            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: List<Widget>.generate(3, (index) {
                return Container(
                  width: widget.size * 0.22,
                  height: widget.size * heights[index],
                  decoration: BoxDecoration(
                    color: barColor,
                    borderRadius: BorderRadius.circular(widget.size * 0.12),
                  ),
                );
              }),
            );
          },
        ),
      ),
    );
  }
}
