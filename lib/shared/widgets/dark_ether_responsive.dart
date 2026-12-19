import 'package:flutter/widgets.dart';

/// Responsive layout modes tailored for Xiaomi / HyperOS displays,
/// including standard portrait phones, split-screen landscape, and
/// floating windows.
enum DarkEtherLayoutMode {
  /// Standard vertical mobile layout (e.g. Xiaomi 393x873).
  portraitStandard,

  /// Compact / floating window layout (`maxHeight < 520` or `maxWidth < 340`,
  /// e.g. Xiaomi floating window 280x440).
  floatingCompact,

  /// Split-screen / landscape layout (`maxWidth >= 600` and
  /// `maxWidth / maxHeight > 1.1`, e.g. 640x360).
  splitLandscape,
}

/// Evaluates Xiaomi / HyperOS responsive layout modes from [BoxConstraints].
///
/// Always prefers [LayoutBuilder] constraints rather than fixed `MediaQuery`
/// sizes so floating windows and split-screen panes adapt reliably with zero
/// `RenderFlex` overflow.
abstract final class DarkEtherResponsive {
  static const double compactHeightThreshold = 520;
  static const double compactWidthThreshold = 340;
  static const double landscapeWidthThreshold = 600;
  static const double landscapeAspectRatioThreshold = 1.1;

  /// Determines the active [DarkEtherLayoutMode] from [constraints].
  ///
  /// Split-screen / landscape is evaluated first so wide short split panes
  /// (such as `640 x 360`) enter split-view with `NavigationRail` rather than
  /// collapsing into narrow floating-window mode.
  static DarkEtherLayoutMode modeFor(BoxConstraints constraints) {
    final width = constraints.maxWidth.isFinite ? constraints.maxWidth : 393.0;
    final height = constraints.maxHeight.isFinite ? constraints.maxHeight : 873.0;
    final safeHeight = height <= 0 ? 1.0 : height;
    final aspectRatio = width / safeHeight;

    if (width >= landscapeWidthThreshold &&
        aspectRatio > landscapeAspectRatioThreshold) {
      return DarkEtherLayoutMode.splitLandscape;
    }

    if (height < compactHeightThreshold || width < compactWidthThreshold) {
      return DarkEtherLayoutMode.floatingCompact;
    }

    return DarkEtherLayoutMode.portraitStandard;
  }

  /// Whether vertical space is tight enough to tighten paddings and labels.
  static bool isShortHeight(BoxConstraints constraints) {
    final height = constraints.maxHeight.isFinite ? constraints.maxHeight : 873.0;
    return height < 440;
  }

  /// Formats a [Duration] as `mm:ss` or `hh:mm:ss` when >= 1 hour.
  static String formatDuration(Duration duration) {
    final totalSeconds = duration.inSeconds < 0 ? 0 : duration.inSeconds;
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;

    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:$mm:$ss';
    }
    return '$mm:$ss';
  }
}
