import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:darkether/core/theme/dark_ether_theme.dart';

/// Reactive, rhythm-aware luminous border and outer halo framing album artwork.
///
/// Operates with ZERO `RECORD_AUDIO` permission:
/// - When [envelope] contains normalized `0.0..1.0` packet energy buckets from
///   `MediaExtractor`, interpolates live energy at `position / duration`.
/// - When [envelope] is empty (CBR tracks or fallback), generates a smooth
///   multi-harmonic rhythmic energy curve synchronized with [position].
/// - Isolated in a [RepaintBoundary] and pauses its [AnimationController] when
///   [isPlaying] is `false` or when [AppLifecycleState] leaves `resumed`.
class EtherReactiveArtworkFrame extends StatefulWidget {
  const EtherReactiveArtworkFrame({
    super.key,
    required this.child,
    required this.isPlaying,
    required this.dominantColor,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.envelope = const <double>[],
    this.borderRadius = 20.0,
    this.compact = false,
  });

  final Widget child;
  final bool isPlaying;
  final Color dominantColor;
  final Duration position;
  final Duration duration;
  final List<double> envelope;
  final double borderRadius;

  /// Enables a tighter, subtle halo tailored for `MiniPlayerBar` thumbnails.
  final bool compact;

  /// Evaluates normalized `0.0..1.0` rhythmic energy for [position]/[duration].
  static double computeEnergyAt({
    required List<double> envelope,
    required Duration position,
    required Duration duration,
    required double phase,
  }) {
    if (envelope.isNotEmpty && duration > Duration.zero) {
      final progress =
          (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
      final scaled = progress * (envelope.length - 1);
      final lowIdx = scaled.floor().clamp(0, envelope.length - 1);
      final highIdx = scaled.ceil().clamp(0, envelope.length - 1);
      final frac = scaled - lowIdx;
      final base =
          envelope[lowIdx] + ((envelope[highIdx] - envelope[lowIdx]) * frac);
      final microBreath = math.sin(phase * math.pi * 6) * 0.06;
      return (base + microBreath).clamp(0.10, 1.0);
    }

    // Rhythmic harmonic curve synchronized with playback position (CBR fallback).
    final sec = position.inMilliseconds / 1000.0;
    final beatPrimary = 0.5 + 0.5 * math.sin((sec * 2.0 * math.pi * 1.95));
    final beatAccent = math.pow(beatPrimary, 1.8).toDouble();
    final phraseSwell = 0.5 + 0.5 * math.sin((sec * 2.0 * math.pi * 0.42) + 0.6);
    final shimmer = 0.5 + 0.5 * math.sin((phase * 2.0 * math.pi * 2.0));
    final blended =
        (beatAccent * 0.56) + (phraseSwell * 0.28) + (shimmer * 0.16);
    return (0.18 + blended * 0.82).clamp(0.18, 1.0);
  }

  @override
  State<EtherReactiveArtworkFrame> createState() =>
      EtherReactiveArtworkFrameState();
}

class EtherReactiveArtworkFrameState extends State<EtherReactiveArtworkFrame>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;

  /// Exposed for unit/widget tests verifying animation lifecycle suspension.
  @visibleForTesting
  bool get isAnimating => _controller.isAnimating;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 5200),
    );
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant EtherReactiveArtworkFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying) {
      _syncAnimation();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    _syncAnimation();
  }

  void _syncAnimation() {
    final shouldRun =
        widget.isPlaying && _lifecycleState == AppLifecycleState.resumed;
    if (shouldRun) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop();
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
    final framePadding = widget.compact ? 2.0 : 4.5;

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        child: widget.child,
        builder: (context, child) {
          final phase = _controller.value;
          final energy = widget.isPlaying
              ? EtherReactiveArtworkFrame.computeEnergyAt(
                  envelope: widget.envelope,
                  position: widget.position,
                  duration: widget.duration,
                  phase: phase,
                )
              : 0.0;

          final pulseScale = widget.isPlaying
              ? 1.0 + (energy * (widget.compact ? 0.014 : 0.018))
              : 1.0;

          return Transform.scale(
            scale: pulseScale,
            child: CustomPaint(
              foregroundPainter: _EtherReactiveBorderPainter(
                isPlaying: widget.isPlaying,
                phase: phase,
                energy: energy,
                borderRadius: widget.borderRadius,
                compact: widget.compact,
                primaryViolet: colors.primaryViolet,
                neonViolet: colors.neonViolet,
                etherGlow: colors.etherGlow,
                restingBorderColor: colors.surfaceBorder,
                dominantColor: widget.dominantColor,
              ),
              child: Padding(
                padding: EdgeInsets.all(framePadding),
                child: child,
              ),
            ),
          );
        },
      ),
    );
  }
}

class _EtherReactiveBorderPainter extends CustomPainter {
  const _EtherReactiveBorderPainter({
    required this.isPlaying,
    required this.phase,
    required this.energy,
    required this.borderRadius,
    required this.compact,
    required this.primaryViolet,
    required this.neonViolet,
    required this.etherGlow,
    required this.restingBorderColor,
    required this.dominantColor,
  });

  final bool isPlaying;
  final double phase;
  final double energy;
  final double borderRadius;
  final bool compact;
  final Color primaryViolet;
  final Color neonViolet;
  final Color etherGlow;
  final Color restingBorderColor;
  final Color dominantColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final inset = compact ? 1.5 : 3.0;
    final rect = Rect.fromLTWH(
      inset,
      inset,
      math.max(0.0, size.width - inset * 2),
      math.max(0.0, size.height - inset * 2),
    );
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(borderRadius),
    );

    if (!isPlaying) {
      final restingPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = compact ? 1.1 : 1.5
        ..color = Color.lerp(restingBorderColor, dominantColor, 0.25) ??
            restingBorderColor;
      canvas.drawRRect(rrect, restingPaint);
      return;
    }

    final rotation = phase * 2.0 * math.pi;
    final sweepColors = <Color>[
      primaryViolet,
      dominantColor,
      neonViolet,
      etherGlow,
      dominantColor,
      primaryViolet,
    ];

    final sweepGradient = SweepGradient(
      colors: sweepColors,
      stops: const <double>[0.0, 0.22, 0.45, 0.62, 0.82, 1.0],
      transform: GradientRotation(rotation),
    );

    // Layer 1: Diffused rhythmic outer glow halo
    final haloSigma = compact
        ? (2.5 + energy * 3.5)
        : (6.0 + energy * 9.5);
    final haloWidth = compact
        ? (2.2 + energy * 1.6)
        : (4.0 + energy * 4.5);
    final haloOpacity = (compact ? 0.28 : 0.24) + (energy * 0.44);

    final haloPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = haloWidth
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, haloSigma)
      ..shader = SweepGradient(
        colors: sweepColors
            .map((c) => c.withValues(alpha: haloOpacity.clamp(0.0, 0.85)))
            .toList(growable: false),
        stops: const <double>[0.0, 0.22, 0.45, 0.62, 0.82, 1.0],
        transform: GradientRotation(rotation),
      ).createShader(rect);

    canvas.drawRRect(rrect, haloPaint);

    // Layer 2: Crisp rotating metallic violet border
    final borderWidth = compact
        ? (1.35 + energy * 0.85)
        : (2.0 + energy * 1.6);
    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = borderWidth
      ..shader = sweepGradient.createShader(rect);

    canvas.drawRRect(rrect, borderPaint);
  }

  @override
  bool shouldRepaint(covariant _EtherReactiveBorderPainter oldDelegate) {
    return oldDelegate.isPlaying != isPlaying ||
        (oldDelegate.phase - phase).abs() > 0.002 ||
        (oldDelegate.energy - energy).abs() > 0.005 ||
        oldDelegate.dominantColor != dominantColor ||
        oldDelegate.borderRadius != borderRadius ||
        oldDelegate.compact != compact;
  }
}
