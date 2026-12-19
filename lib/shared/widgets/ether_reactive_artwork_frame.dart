import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:darkether/core/theme/dark_ether_theme.dart';

/// Reactive, rhythm-aware luminous border and outer aura framing album artwork.
///
/// Operates with ZERO `RECORD_AUDIO` permission:
/// - Clips [child] directly with an anti-aliased concentric [ClipRRect] inside
///   `Padding(EdgeInsets.all(inset))` so zero dark artwork corners can ever
///   bleed outside the metallic violet stroke.
/// - Paints the soft breathing outer aura behind the artwork (`painter`) and
///   the crisp metallic border on top (`foregroundPainter`) using the exact
///   same `RRect` geometry.
/// - Applies frame-rate-independent exponential attack (`0.16`) / release
///   (`0.05`) energy smoothing, serene base rotation (`11s/rev` down to
///   `6.5s/rev` only on sustained high energy), and pauses completely when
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

  /// Maximum crisp border stroke width used to compute deterministic inset.
  static double maxBorderWidth({required bool compact}) => compact ? 1.9 : 2.8;

  /// Computes deterministic artwork inset from the border stroke width.
  static double computeInset(double borderWidth) =>
      (borderWidth * 0.65).clamp(1.0, 4.0);

  /// Computes concentric inner clip radius matching the artwork inset.
  static double computeInnerRadius(double borderRadius, double inset) =>
      (borderRadius - inset).clamp(0.0, borderRadius);

  /// Frame-rate-independent exponential attack/release smoother.
  ///
  /// Uses `attackFactor60Hz = 0.16` on rising edges and `releaseFactor60Hz = 0.05`
  /// on falling edges, normalized across 60Hz/120Hz displays.
  static double smoothEnergy({
    required double current,
    required double target,
    double dtSeconds = 1.0 / 60.0,
    double attackFactor60Hz = 0.16,
    double releaseFactor60Hz = 0.05,
  }) {
    final clampedDt = dtSeconds.clamp(0.0, 0.1);
    if (clampedDt <= 0.0) return current.clamp(0.0, 1.0);
    final frames = clampedDt * 60.0;
    final baseAlpha = target > current ? attackFactor60Hz : releaseFactor60Hz;
    final alpha = 1.0 - math.pow(1.0 - baseAlpha, frames).toDouble();
    return (current + ((target - current) * alpha)).clamp(0.0, 1.0);
  }

  /// Evaluates normalized `0.0..1.0` rhythmic target energy for [position]/[duration].
  ///
  /// - When [envelope] is populated, interpolates the real bass-weighted PCM
  ///   RMS curve smoothly without artificial high-frequency jitter.
  /// - When [envelope] is empty (loading or fallback), emits a serene slow
  ///   breathing curve (`0.14..0.34`) so slow songs never look sped up.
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
      final interpolated =
          envelope[lowIdx] + ((envelope[highIdx] - envelope[lowIdx]) * frac);
      return interpolated.clamp(0.0, 1.0);
    }

    // Serene, unhurried breathing fallback when PCM envelope is pending/unavailable.
    final sec = position.inMilliseconds / 1000.0;
    final slowBreath = 0.5 + 0.5 * math.sin(sec * 2.0 * math.pi * 0.22);
    final gentleSwell = 0.5 + 0.5 * math.sin((phase * 2.0 * math.pi) + 0.8);
    final serene = (slowBreath * 0.65) + (gentleSwell * 0.35);
    return (0.14 + serene * 0.20).clamp(0.14, 0.34);
  }

  /// Computes the SweepGradient rotation period in seconds.
  ///
  /// Stays calm (~11s/rev) during slow passages or while no envelope is ready,
  /// gliding smoothly down to ~6.5s/rev only under sustained high energy.
  static double rotationPeriodSeconds({
    required double sustainedEnergy,
    required bool hasEnvelope,
  }) {
    if (!hasEnvelope) return 11.0;
    final factor = math
        .pow(sustainedEnergy.clamp(0.0, 1.0), 1.4)
        .toDouble()
        .clamp(0.0, 1.0);
    return 11.0 - (4.5 * factor);
  }

  @override
  State<EtherReactiveArtworkFrame> createState() =>
      EtherReactiveArtworkFrameState();
}

class EtherReactiveArtworkFrameState extends State<EtherReactiveArtworkFrame>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;

  Duration? _lastTickElapsed;
  Duration _anchorPosition = Duration.zero;
  Duration? _anchorElapsed;

  double _smoothedEnergy = 0.0;
  double _sustainedEnergy = 0.0;
  double _rotationRadians = 0.0;

  /// Exposed for unit/widget tests verifying animation lifecycle suspension.
  @visibleForTesting
  bool get isAnimating => _controller.isAnimating;

  /// Exposed for unit/widget tests verifying smooth attack/release energy state.
  @visibleForTesting
  double get smoothedEnergy => _smoothedEnergy;

  /// Exposed for unit/widget tests verifying slow fluid gradient rotation.
  @visibleForTesting
  double get rotationRadians => _rotationRadians;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _anchorPosition = widget.position;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 11),
    )..addListener(_onFrameTick);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant EtherReactiveArtworkFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.position != widget.position) {
      _anchorPosition = widget.position;
      _anchorElapsed = _controller.lastElapsedDuration;
    }
    if (oldWidget.duration != widget.duration ||
        oldWidget.envelope != widget.envelope) {
      _anchorPosition = widget.position;
      _anchorElapsed = _controller.lastElapsedDuration;
    }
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
        _lastTickElapsed = null;
        _anchorPosition = widget.position;
        _anchorElapsed = null;
        _controller.repeat();
      }
    } else {
      _lastTickElapsed = null;
      _anchorElapsed = null;
      if (!widget.isPlaying) {
        _smoothedEnergy = 0.0;
        _sustainedEnergy = 0.0;
      }
      if (_controller.isAnimating) {
        _controller.stop();
      }
    }
  }

  void _onFrameTick() {
    final elapsed = _controller.lastElapsedDuration;
    if (elapsed == null) return;

    final previous = _lastTickElapsed;
    _lastTickElapsed = elapsed;
    if (previous == null || elapsed <= previous) {
      _anchorElapsed ??= elapsed;
      return;
    }

    final dtSec =
        ((elapsed - previous).inMicroseconds / 1_000_000.0).clamp(0.0, 0.05);
    if (dtSec <= 0.0) return;

    // Smoothly extrapolate live playback position between ~200ms positionStream ticks.
    var livePosition = _anchorPosition;
    final anchorElapsed = _anchorElapsed;
    if (widget.isPlaying && anchorElapsed != null && elapsed > anchorElapsed) {
      final extraMs = (elapsed - anchorElapsed).inMilliseconds.clamp(0, 260);
      livePosition = _anchorPosition + Duration(milliseconds: extraMs);
      if (widget.duration > Duration.zero && livePosition > widget.duration) {
        livePosition = widget.duration;
      }
    }

    final hasEnvelope =
        widget.envelope.isNotEmpty && widget.duration > Duration.zero;
    final targetEnergy = widget.isPlaying
        ? EtherReactiveArtworkFrame.computeEnergyAt(
            envelope: widget.envelope,
            position: livePosition,
            duration: widget.duration,
            phase: _controller.value,
          )
        : 0.0;

    // Organic attack (~0.16) / silky slow release (~0.05) per 60Hz frame.
    _smoothedEnergy = EtherReactiveArtworkFrame.smoothEnergy(
      current: _smoothedEnergy,
      target: targetEnergy,
      dtSeconds: dtSec,
      attackFactor60Hz: 0.16,
      releaseFactor60Hz: 0.05,
    );

    // Very slow sustained-energy tracker for imperceptible rotation speed modulation.
    _sustainedEnergy = EtherReactiveArtworkFrame.smoothEnergy(
      current: _sustainedEnergy,
      target: hasEnvelope ? _smoothedEnergy : 0.0,
      dtSeconds: dtSec,
      attackFactor60Hz: 0.025,
      releaseFactor60Hz: 0.015,
    );

    final periodSec = EtherReactiveArtworkFrame.rotationPeriodSeconds(
      sustainedEnergy: _sustainedEnergy,
      hasEnvelope: hasEnvelope,
    );
    _rotationRadians =
        (_rotationRadians + ((2.0 * math.pi * dtSec) / periodSec)) %
            (2.0 * math.pi);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller
      ..removeListener(_onFrameTick)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final nominalBorderWidth =
        EtherReactiveArtworkFrame.maxBorderWidth(compact: widget.compact);
    final inset = EtherReactiveArtworkFrame.computeInset(nominalBorderWidth);
    final innerRadius = EtherReactiveArtworkFrame.computeInnerRadius(
      widget.borderRadius,
      inset,
    );

    final clippedChild = Padding(
      key: const Key('ether_reactive_artwork_padding'),
      padding: EdgeInsets.all(inset),
      child: ClipRRect(
        key: const Key('ether_reactive_artwork_clip'),
        borderRadius: BorderRadius.circular(innerRadius),
        clipBehavior: Clip.antiAlias,
        child: widget.child,
      ),
    );

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        child: clippedChild,
        builder: (context, child) {
          final activeEnergy = widget.isPlaying ? _smoothedEnergy : 0.0;

          return CustomPaint(
            painter: _EtherReactiveHaloPainter(
              isPlaying: widget.isPlaying,
              rotationRadians: _rotationRadians,
              energy: activeEnergy,
              inset: inset,
              innerRadius: innerRadius,
              compact: widget.compact,
              primaryViolet: colors.primaryViolet,
              neonViolet: colors.neonViolet,
              etherGlow: colors.etherGlow,
              dominantColor: widget.dominantColor,
            ),
            foregroundPainter: _EtherReactiveBorderPainter(
              isPlaying: widget.isPlaying,
              rotationRadians: _rotationRadians,
              energy: activeEnergy,
              inset: inset,
              innerRadius: innerRadius,
              compact: widget.compact,
              primaryViolet: colors.primaryViolet,
              neonViolet: colors.neonViolet,
              etherGlow: colors.etherGlow,
              restingBorderColor: colors.surfaceBorder,
              dominantColor: widget.dominantColor,
            ),
            child: child,
          );
        },
      ),
    );
  }
}

class _EtherReactiveHaloPainter extends CustomPainter {
  const _EtherReactiveHaloPainter({
    required this.isPlaying,
    required this.rotationRadians,
    required this.energy,
    required this.inset,
    required this.innerRadius,
    required this.compact,
    required this.primaryViolet,
    required this.neonViolet,
    required this.etherGlow,
    required this.dominantColor,
  });

  final bool isPlaying;
  final double rotationRadians;
  final double energy;
  final double inset;
  final double innerRadius;
  final bool compact;
  final Color primaryViolet;
  final Color neonViolet;
  final Color etherGlow;
  final Color dominantColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (!isPlaying || size.isEmpty) return;

    final rect = Rect.fromLTWH(
      inset,
      inset,
      math.max(0.0, size.width - (inset * 2.0)),
      math.max(0.0, size.height - (inset * 2.0)),
    );
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(innerRadius),
    );

    final haloSigma = compact
        ? (2.2 + (energy * 3.2))
        : (5.5 + (energy * 10.5));
    final haloWidth = compact
        ? (1.8 + (energy * 1.6))
        : (3.2 + (energy * 4.6));
    final haloOpacity = compact
        ? (0.14 + (energy * 0.30)).clamp(0.0, 0.55)
        : (0.16 + (energy * 0.44)).clamp(0.0, 0.72);

    final sweepColors = <Color>[
      primaryViolet,
      dominantColor,
      neonViolet,
      etherGlow,
      dominantColor,
      primaryViolet,
    ]
        .map((c) => c.withValues(alpha: haloOpacity))
        .toList(growable: false);

    final haloPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = haloWidth
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, haloSigma)
      ..shader = SweepGradient(
        colors: sweepColors,
        stops: const <double>[0.0, 0.22, 0.45, 0.62, 0.82, 1.0],
        transform: GradientRotation(rotationRadians),
      ).createShader(rect);

    canvas.drawRRect(rrect, haloPaint);
  }

  @override
  bool shouldRepaint(covariant _EtherReactiveHaloPainter oldDelegate) {
    return oldDelegate.isPlaying != isPlaying ||
        (oldDelegate.rotationRadians - rotationRadians).abs() > 0.004 ||
        (oldDelegate.energy - energy).abs() > 0.004 ||
        oldDelegate.dominantColor != dominantColor ||
        oldDelegate.inset != inset ||
        oldDelegate.innerRadius != innerRadius ||
        oldDelegate.compact != compact;
  }
}

class _EtherReactiveBorderPainter extends CustomPainter {
  const _EtherReactiveBorderPainter({
    required this.isPlaying,
    required this.rotationRadians,
    required this.energy,
    required this.inset,
    required this.innerRadius,
    required this.compact,
    required this.primaryViolet,
    required this.neonViolet,
    required this.etherGlow,
    required this.restingBorderColor,
    required this.dominantColor,
  });

  final bool isPlaying;
  final double rotationRadians;
  final double energy;
  final double inset;
  final double innerRadius;
  final bool compact;
  final Color primaryViolet;
  final Color neonViolet;
  final Color etherGlow;
  final Color restingBorderColor;
  final Color dominantColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    // Exact same RRect centerline as the clipped artwork inside Padding(inset)
    // so the inner half of the border cleanly seals anti-aliased rounded corners.
    final rect = Rect.fromLTWH(
      inset,
      inset,
      math.max(0.0, size.width - (inset * 2.0)),
      math.max(0.0, size.height - (inset * 2.0)),
    );
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(innerRadius),
    );

    if (!isPlaying) {
      final restingPaint = Paint()
        ..isAntiAlias = true
        ..style = PaintingStyle.stroke
        ..strokeWidth = compact ? 1.15 : 1.6
        ..color = Color.lerp(restingBorderColor, dominantColor, 0.25) ??
            restingBorderColor;
      canvas.drawRRect(rrect, restingPaint);
      return;
    }

    // Subtle metallic brightness lift on rhythmic hits without harsh flashes.
    final brightnessLift = (energy * 0.28).clamp(0.0, 0.28);
    final highlightPrimary =
        Color.lerp(primaryViolet, neonViolet, brightnessLift) ?? primaryViolet;
    final highlightAccent =
        Color.lerp(dominantColor, etherGlow, brightnessLift * 0.85) ??
            dominantColor;
    final highlightOrchid =
        Color.lerp(neonViolet, etherGlow, brightnessLift) ?? neonViolet;

    final sweepColors = <Color>[
      highlightPrimary,
      highlightAccent,
      highlightOrchid,
      etherGlow,
      highlightAccent,
      highlightPrimary,
    ];

    final sweepGradient = SweepGradient(
      colors: sweepColors,
      stops: const <double>[0.0, 0.22, 0.45, 0.62, 0.82, 1.0],
      transform: GradientRotation(rotationRadians),
    );

    // 1.6px in calm passages up to 2.8px on strong rhythmic hits (1.2..1.9px compact).
    final borderWidth = compact
        ? (1.2 + (energy * 0.7))
        : (1.6 + (energy * 1.2));

    final borderPaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = borderWidth
      ..shader = sweepGradient.createShader(rect);

    canvas.drawRRect(rrect, borderPaint);
  }

  @override
  bool shouldRepaint(covariant _EtherReactiveBorderPainter oldDelegate) {
    return oldDelegate.isPlaying != isPlaying ||
        (oldDelegate.rotationRadians - rotationRadians).abs() > 0.004 ||
        (oldDelegate.energy - energy).abs() > 0.004 ||
        oldDelegate.dominantColor != dominantColor ||
        oldDelegate.inset != inset ||
        oldDelegate.innerRadius != innerRadius ||
        oldDelegate.compact != compact;
  }
}
