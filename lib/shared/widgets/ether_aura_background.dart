import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:darkether/core/theme/dark_ether_theme.dart';

/// Controlled ambient aura background featuring three softly blurred radial
/// violet orbs interpolated with the active track's [dominantColor].
///
/// Performance & battery guarantees:
/// - Wrapped in [RepaintBoundary] to isolate background repaints from controls.
/// - Automatically pauses its [AnimationController] whenever [isPlaying] is
///   `false` OR `AppLifecycleState != AppLifecycleState.resumed`.
class EtherAuraBackground extends StatefulWidget {
  const EtherAuraBackground({
    super.key,
    required this.isPlaying,
    this.dominantColor,
    this.intensity = 1.0,
    this.child,
  });

  final bool isPlaying;
  final Color? dominantColor;
  final double intensity;
  final Widget? child;

  @override
  State<EtherAuraBackground> createState() => EtherAuraBackgroundState();
}

@visibleForTesting
class EtherAuraBackgroundState extends State<EtherAuraBackground>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;

  /// Exposed for unit/widget tests to verify lifecycle and playback gating.
  bool get isAnimating => _controller.isAnimating;

  /// Exposed for tests to verify observed lifecycle state.
  AppLifecycleState get lifecycleState => _lifecycleState;

  bool get _shouldAnimate =>
      widget.isPlaying && _lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 14),
    );
    _syncAnimationState();
  }

  @override
  void didUpdateWidget(covariant EtherAuraBackground oldWidget) {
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
    final dominant = widget.dominantColor ?? colors.primaryViolet;
    final clampedIntensity = widget.intensity.clamp(0.2, 1.0);

    final primaryOrbColor =
        Color.lerp(colors.primaryViolet, dominant, 0.55) ?? colors.primaryViolet;
    final deepOrbColor =
        Color.lerp(colors.deepViolet, dominant, 0.35) ?? colors.deepViolet;
    final glowOrbColor =
        Color.lerp(colors.neonViolet, dominant, 0.4) ?? colors.neonViolet;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        RepaintBoundary(
          child: ColoredBox(
            color: colors.obsidianBg,
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                final angle = _controller.value * 2 * math.pi;
                return CustomPaint(
                  painter: _EtherAuraPainter(
                    phase: angle,
                    primaryOrbColor: primaryOrbColor,
                    deepOrbColor: deepOrbColor,
                    glowOrbColor: glowOrbColor,
                    obsidianBg: colors.obsidianBg,
                    intensity: clampedIntensity,
                  ),
                  size: Size.infinite,
                );
              },
            ),
          ),
        ),
        if (widget.child != null) widget.child!,
      ],
    );
  }
}

class _EtherAuraPainter extends CustomPainter {
  const _EtherAuraPainter({
    required this.phase,
    required this.primaryOrbColor,
    required this.deepOrbColor,
    required this.glowOrbColor,
    required this.obsidianBg,
    required this.intensity,
  });

  final double phase;
  final Color primaryOrbColor;
  final Color deepOrbColor;
  final Color glowOrbColor;
  final Color obsidianBg;
  final double intensity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final shortestSide = math.min(size.width, size.height);
    final baseRadius = math.max(shortestSide * 0.62, 140.0);

    final orb1Center = Offset(
      size.width * (0.24 + 0.08 * math.sin(phase)),
      size.height * (0.22 + 0.06 * math.cos(phase)),
    );
    final orb2Center = Offset(
      size.width * (0.78 + 0.07 * math.cos(phase + 1.4)),
      size.height * (0.48 + 0.08 * math.sin(phase + 1.4)),
    );
    final orb3Center = Offset(
      size.width * (0.42 + 0.09 * math.sin(phase + 3.1)),
      size.height * (0.82 + 0.06 * math.cos(phase + 2.4)),
    );

    _paintOrb(
      canvas,
      center: orb1Center,
      radius: baseRadius * 0.95,
      color: primaryOrbColor.withValues(alpha: 0.34 * intensity),
    );
    _paintOrb(
      canvas,
      center: orb2Center,
      radius: baseRadius * 0.85,
      color: deepOrbColor.withValues(alpha: 0.42 * intensity),
    );
    _paintOrb(
      canvas,
      center: orb3Center,
      radius: baseRadius * 0.78,
      color: glowOrbColor.withValues(alpha: 0.22 * intensity),
    );

    // Subtle vertical vignette to preserve text legibility over the aura.
    final vignetteRect = Offset.zero & size;
    final vignettePaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[
          obsidianBg.withValues(alpha: 0.22),
          obsidianBg.withValues(alpha: 0.48),
          obsidianBg.withValues(alpha: 0.88),
        ],
      ).createShader(vignetteRect);
    canvas.drawRect(vignetteRect, vignettePaint);
  }

  void _paintOrb(
    Canvas canvas, {
    required Offset center,
    required double radius,
    required Color color,
  }) {
    final rect = Rect.fromCircle(center: center, radius: radius);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: <Color>[
          color,
          color.withValues(alpha: color.a * 0.38),
          color.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.48, 1.0],
      ).createShader(rect);
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(covariant _EtherAuraPainter oldDelegate) {
    return oldDelegate.phase != phase ||
        oldDelegate.primaryOrbColor != primaryOrbColor ||
        oldDelegate.deepOrbColor != deepOrbColor ||
        oldDelegate.glowOrbColor != glowOrbColor ||
        oldDelegate.obsidianBg != obsidianBg ||
        oldDelegate.intensity != intensity;
  }
}
