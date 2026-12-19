import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:darkether/core/theme/dark_ether_theme.dart';

/// Reactive, rhythm-aware luminous border and outward aura framing album artwork.
///
/// Operates with ZERO `RECORD_AUDIO` permission:
/// - Reserves internal [outerGlowSpace] (`8.0` full-screen / `3.0` compact) so
///   the outward `BlurStyle.outer` aura is never clipped by `PageView` or
///   `RepaintBoundary`.
/// - Clips [child] directly with an anti-aliased concentric [ClipRRect] inside
///   `Padding(EdgeInsets.all(inset))` so zero dark artwork corners ever bleed
///   outside the metallic violet stroke.
/// - Paints a high-contrast `SweepGradient` alternating obsidian-violet valleys
///   (35% opacity) with 2 moving luminous crests (`neonViolet`, `etherGlow`,
///   `dominantColor`), driven by frame-rate-independent attack (`0.24`) /
///   release (`0.08`) smoothing and fluid rotation (`7.2s/rev` calm to
///   `3.6s/rev` under sustained high energy).
/// - Pauses strictly when [isPlaying] is `false` or when [AppLifecycleState]
///   leaves `resumed`.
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

  /// Safe internal margin reserved around the border so `BlurStyle.outer` glow
  /// radiates freely without being clipped by parent `PageView`/`RepaintBoundary`.
  static double outerGlowSpaceFor({required bool compact}) =>
      compact ? 3.0 : 8.0;

  /// Maximum crisp border stroke width used to compute deterministic inset.
  static double maxBorderWidth({required bool compact}) => compact ? 2.6 : 3.8;

  /// Computes deterministic artwork inset from the border stroke width.
  static double computeInset(double borderWidth) =>
      (borderWidth * 0.65).clamp(1.0, 4.0);

  /// Computes concentric inner clip radius matching the artwork inset.
  static double computeInnerRadius(double borderRadius, double inset) =>
      (borderRadius - inset).clamp(0.0, borderRadius);

  /// Frame-rate-independent exponential attack/release smoother.
  ///
  /// Uses `attackFactor60Hz = 0.24` on rising edges and `releaseFactor60Hz = 0.08`
  /// on falling edges, normalized across 60Hz/120Hz displays for musical punch
  /// without flicker.
  static double smoothEnergy({
    required double current,
    required double target,
    double dtSeconds = 1.0 / 60.0,
    double attackFactor60Hz = 0.24,
    double releaseFactor60Hz = 0.08,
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
  ///   RMS curve smoothly.
  /// - When [envelope] is empty (loading or fallback), emits a gentle living
  ///   breathing swell (`0.22..0.52`) without frantic oscillation.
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

    // Gentle living breathing swell when PCM envelope is pending/unavailable.
    final sec = position.inMilliseconds / 1000.0;
    final primaryBreath = 0.5 + 0.5 * math.sin(sec * 2.0 * math.pi * 0.34);
    final phraseSwell = 0.5 + 0.5 * math.sin((phase * 2.0 * math.pi) + 0.7);
    final blended = (primaryBreath * 0.62) + (phraseSwell * 0.38);
    return (0.22 + (blended * 0.30)).clamp(0.22, 0.52);
  }

  /// Computes the SweepGradient rotation period in seconds.
  ///
  /// Smoothly rotates at `7.2s/rev` in calm/slow passages or while no envelope
  /// is ready, gliding down to `3.6s/rev` under sustained high energy.
  static double rotationPeriodSeconds({
    required double sustainedEnergy,
    required bool hasEnvelope,
  }) {
    if (!hasEnvelope) return 7.2;
    final factor = math
        .pow(sustainedEnergy.clamp(0.0, 1.0), 1.25)
        .toDouble()
        .clamp(0.0, 1.0);
    return 7.2 - (3.6 * factor);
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

  /// Exposed for unit/widget tests verifying fluid gradient rotation.
  @visibleForTesting
  double get rotationRadians => _rotationRadians;

  /// Exposed for tests verifying `BlurStyle.outer` halo rendering mode.
  @visibleForTesting
  static const BlurStyle haloBlurStyle = BlurStyle.outer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _anchorPosition = widget.position;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 7200),
    )..addListener(_onFrameTick);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant EtherReactiveArtworkFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.position != widget.position ||
        oldWidget.duration != widget.duration ||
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

    // Musical attack (0.24) / smooth release (0.08) per 60Hz frame.
    _smoothedEnergy = EtherReactiveArtworkFrame.smoothEnergy(
      current: _smoothedEnergy,
      target: targetEnergy,
      dtSeconds: dtSec,
      attackFactor60Hz: 0.24,
      releaseFactor60Hz: 0.08,
    );

    // Sustained-energy tracker modulating rotation fluidity smoothly.
    _sustainedEnergy = EtherReactiveArtworkFrame.smoothEnergy(
      current: _sustainedEnergy,
      target: hasEnvelope ? _smoothedEnergy : 0.0,
      dtSeconds: dtSec,
      attackFactor60Hz: 0.04,
      releaseFactor60Hz: 0.02,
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
    final outerGlowSpace =
        EtherReactiveArtworkFrame.outerGlowSpaceFor(compact: widget.compact);
    final nominalBorderWidth =
        EtherReactiveArtworkFrame.maxBorderWidth(compact: widget.compact);
    final inset = EtherReactiveArtworkFrame.computeInset(nominalBorderWidth);
    final innerRadius = EtherReactiveArtworkFrame.computeInnerRadius(
      widget.borderRadius,
      inset,
    );

    final clippedChild = Padding(
      key: const Key('ether_reactive_artwork_glow_space'),
      padding: EdgeInsets.all(outerGlowSpace),
      child: Padding(
        key: const Key('ether_reactive_artwork_padding'),
        padding: EdgeInsets.all(inset),
        child: ClipRRect(
          key: const Key('ether_reactive_artwork_clip'),
          borderRadius: BorderRadius.circular(innerRadius),
          clipBehavior: Clip.antiAlias,
          child: widget.child,
        ),
      ),
    );

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        child: clippedChild,
        builder: (context, child) {
          final activeEnergy = widget.isPlaying ? _smoothedEnergy : 0.0;

          return CustomPaint(
            key: const Key('ether_reactive_artwork_paint'),
            painter: _EtherReactiveHaloPainter(
              isPlaying: widget.isPlaying,
              rotationRadians: _rotationRadians,
              energy: activeEnergy,
              outerGlowSpace: outerGlowSpace,
              inset: inset,
              innerRadius: innerRadius,
              compact: widget.compact,
              deepViolet: colors.deepViolet,
              neonViolet: colors.neonViolet,
              etherGlow: colors.etherGlow,
              surfaceBorder: colors.surfaceBorder,
              dominantColor: widget.dominantColor,
            ),
            foregroundPainter: _EtherReactiveBorderPainter(
              isPlaying: widget.isPlaying,
              rotationRadians: _rotationRadians,
              energy: activeEnergy,
              outerGlowSpace: outerGlowSpace,
              inset: inset,
              innerRadius: innerRadius,
              compact: widget.compact,
              deepViolet: colors.deepViolet,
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

List<Color> _buildContrastedSweepColors({
  required Color valleyBase,
  required Color neonViolet,
  required Color etherGlow,
  required Color dominantColor,
  required double energy,
  required double valleyAlpha,
  required double crestAlpha,
}) {
  final lift = (energy * 0.25).clamp(0.0, 0.25);
  final valley = valleyBase.withValues(alpha: valleyAlpha.clamp(0.0, 1.0));
  final orchid = (Color.lerp(neonViolet, etherGlow, lift) ?? neonViolet)
      .withValues(alpha: crestAlpha.clamp(0.0, 1.0));
  final lavender = etherGlow.withValues(alpha: crestAlpha.clamp(0.0, 1.0));
  final accent = (Color.lerp(dominantColor, etherGlow, lift * 0.8) ??
          dominantColor)
      .withValues(alpha: crestAlpha.clamp(0.0, 1.0));

  // Two distinct luminous crests separated by deep obsidian-violet valleys.
  return <Color>[
    valley,
    orchid,
    lavender,
    accent,
    valley,
    accent,
    lavender,
    orchid,
    valley,
  ];
}

const List<double> _contrastedSweepStops = <double>[
  0.0,
  0.14,
  0.24,
  0.34,
  0.50,
  0.64,
  0.74,
  0.84,
  1.0,
];

class _EtherReactiveHaloPainter extends CustomPainter {
  const _EtherReactiveHaloPainter({
    required this.isPlaying,
    required this.rotationRadians,
    required this.energy,
    required this.outerGlowSpace,
    required this.inset,
    required this.innerRadius,
    required this.compact,
    required this.deepViolet,
    required this.neonViolet,
    required this.etherGlow,
    required this.surfaceBorder,
    required this.dominantColor,
  });

  final bool isPlaying;
  final double rotationRadians;
  final double energy;
  final double outerGlowSpace;
  final double inset;
  final double innerRadius;
  final bool compact;
  final Color deepViolet;
  final Color neonViolet;
  final Color etherGlow;
  final Color surfaceBorder;
  final Color dominantColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (!isPlaying || size.isEmpty) return;

    final frameOffset = outerGlowSpace + inset;
    final rect = Rect.fromLTWH(
      frameOffset,
      frameOffset,
      math.max(0.0, size.width - (frameOffset * 2.0)),
      math.max(0.0, size.height - (frameOffset * 2.0)),
    );
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(innerRadius),
    );

    final haloSigma = compact
        ? (3.0 + (energy * 4.0)) // 3.0 -> 7.0
        : (7.0 + (energy * 13.0)); // 7.0 -> 20.0
    final haloWidth = compact
        ? (2.0 + (energy * 2.2)) // 2.0 -> 4.2
        : (3.5 + (energy * 6.0)); // 3.5 -> 9.5
    final haloOpacity = compact
        ? (0.26 + (energy * 0.46)).clamp(0.26, 0.72) // 0.26 -> 0.72
        : (0.28 + (energy * 0.57)).clamp(0.28, 0.85); // 0.28 -> 0.85

    final valleyBase = Color.lerp(surfaceBorder, deepViolet, 0.55) ?? deepViolet;
    final sweepColors = _buildContrastedSweepColors(
      valleyBase: valleyBase,
      neonViolet: neonViolet,
      etherGlow: etherGlow,
      dominantColor: dominantColor,
      energy: energy,
      valleyAlpha: (haloOpacity * 0.35).clamp(0.08, 0.35),
      crestAlpha: haloOpacity,
    );

    // BlurStyle.outer guarantees 100% of the halo radiates outward around artwork.
    final haloPaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = haloWidth
      ..maskFilter = MaskFilter.blur(
        EtherReactiveArtworkFrameState.haloBlurStyle,
        haloSigma,
      )
      ..shader = SweepGradient(
        colors: sweepColors,
        stops: _contrastedSweepStops,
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
        oldDelegate.outerGlowSpace != outerGlowSpace ||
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
    required this.outerGlowSpace,
    required this.inset,
    required this.innerRadius,
    required this.compact,
    required this.deepViolet,
    required this.neonViolet,
    required this.etherGlow,
    required this.restingBorderColor,
    required this.dominantColor,
  });

  final bool isPlaying;
  final double rotationRadians;
  final double energy;
  final double outerGlowSpace;
  final double inset;
  final double innerRadius;
  final bool compact;
  final Color deepViolet;
  final Color neonViolet;
  final Color etherGlow;
  final Color restingBorderColor;
  final Color dominantColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    // Exact same RRect centerline as the clipped artwork inside outerGlowSpace + inset
    // so the inner half of the stroke cleanly seals anti-aliased rounded corners.
    final frameOffset = outerGlowSpace + inset;
    final rect = Rect.fromLTWH(
      frameOffset,
      frameOffset,
      math.max(0.0, size.width - (frameOffset * 2.0)),
      math.max(0.0, size.height - (frameOffset * 2.0)),
    );
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(innerRadius),
    );

    if (!isPlaying) {
      final restingPaint = Paint()
        ..isAntiAlias = true
        ..style = PaintingStyle.stroke
        ..strokeWidth = compact ? 1.2 : 1.8
        ..color = Color.lerp(restingBorderColor, dominantColor, 0.25) ??
            restingBorderColor;
      canvas.drawRRect(rrect, restingPaint);
      return;
    }

    final valleyBase =
        Color.lerp(restingBorderColor, deepViolet, 0.55) ?? deepViolet;
    final sweepColors = _buildContrastedSweepColors(
      valleyBase: valleyBase,
      neonViolet: neonViolet,
      etherGlow: etherGlow,
      dominantColor: dominantColor,
      energy: energy,
      valleyAlpha: 0.35,
      crestAlpha: 0.98,
    );

    final sweepGradient = SweepGradient(
      colors: sweepColors,
      stops: _contrastedSweepStops,
      transform: GradientRotation(rotationRadians),
    );

    // 1.8px calm -> 3.8px strong beats (full-screen); 1.4px -> 2.6px (compact).
    final borderWidth = compact
        ? (1.4 + (energy * 1.2))
        : (1.8 + (energy * 2.0));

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
        oldDelegate.outerGlowSpace != outerGlowSpace ||
        oldDelegate.inset != inset ||
        oldDelegate.innerRadius != innerRadius ||
        oldDelegate.compact != compact;
  }
}
