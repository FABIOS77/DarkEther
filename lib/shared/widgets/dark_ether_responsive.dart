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

/// Propagates the window's bottom keyboard inset past [Scaffold] (which strips
/// `MediaQuery.viewInsets.bottom` from its `body`) so inner tab screens keep
/// their responsive layout mode stable while the soft keyboard is open.
class DarkEtherKeyboardInsetScope extends InheritedWidget {
  const DarkEtherKeyboardInsetScope({
    super.key,
    required this.bottomInset,
    required super.child,
  });

  final double bottomInset;

  static double? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<DarkEtherKeyboardInsetScope>()
        ?.bottomInset;
  }

  @override
  bool updateShouldNotify(DarkEtherKeyboardInsetScope oldWidget) {
    return oldWidget.bottomInset != bottomInset;
  }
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

  /// Reads the active soft-keyboard bottom inset from [MediaQuery] or an
  /// enclosing [DarkEtherKeyboardInsetScope] (needed inside [Scaffold.body],
  /// where [Scaffold] consumes `MediaQuery.viewInsets.bottom`).
  static double bottomInsetOf(BuildContext context) {
    final mediaInset = MediaQuery.viewInsetsOf(context).bottom;
    if (mediaInset > 0) {
      return mediaInset;
    }
    return DarkEtherKeyboardInsetScope.maybeOf(context) ?? 0.0;
  }

  /// Determines the active [DarkEtherLayoutMode] from [constraints].
  ///
  /// Pass [bottomInset] (`MediaQuery.viewInsetsOf(context).bottom` or
  /// [bottomInsetOf]) so opening the soft keyboard does not shrink
  /// [effectiveHeight] below [compactHeightThreshold] and falsely switch layout
  /// modes.
  ///
  /// Split-screen / landscape is evaluated first so wide short split panes
  /// (such as `640 x 360`) enter split-view with `NavigationRail` rather than
  /// collapsing into narrow floating-window mode.
  static DarkEtherLayoutMode modeFor(
    BoxConstraints constraints, {
    double bottomInset = 0,
  }) {
    final width = constraints.maxWidth.isFinite ? constraints.maxWidth : 393.0;
    final height = constraints.maxHeight.isFinite ? constraints.maxHeight : 873.0;
    final effectiveHeight = height + (bottomInset > 0 ? bottomInset : 0.0);
    final safeHeight = effectiveHeight <= 0 ? 1.0 : effectiveHeight;
    final aspectRatio = width / safeHeight;

    if (width >= landscapeWidthThreshold &&
        aspectRatio > landscapeAspectRatioThreshold) {
      return DarkEtherLayoutMode.splitLandscape;
    }

    if (effectiveHeight < compactHeightThreshold ||
        width < compactWidthThreshold) {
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
