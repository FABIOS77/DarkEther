import 'package:flutter/material.dart';

/// Raw compile-time palette constants for DarkEther.
///
/// Feature screens should read tokens from `context.darkEtherColors`
/// (`Theme.of(context).extension<DarkEtherColors>()!`).
abstract final class DarkEtherPalette {
  static const Color obsidianBg = Color(0xFF0B0A0F);
  static const Color surfaceDark = Color(0xFF14121B);
  static const Color surfaceElevated = Color(0xFF1E1A29);
  static const Color surfaceBorder = Color(0xFF2E2640);
  static const Color primaryViolet = Color(0xFF8B3DFF);
  static const Color deepViolet = Color(0xFF5B1FA6);
  static const Color neonViolet = Color(0xFFC77DFF);
  static const Color etherGlow = Color(0xFFE0AAFF);
  static const Color textPrimary = Color(0xFFF4F1FA);
  static const Color textSecondary = Color(0xFFA59BB8);
}

/// Design tokens for the DarkEther obsidian and metallic violet palette.
///
/// Exposed via [ThemeExtension] so feature modules never hardcode hex values.
@immutable
class DarkEtherColors extends ThemeExtension<DarkEtherColors> {
  const DarkEtherColors({
    required this.obsidianBg,
    required this.surfaceDark,
    required this.surfaceElevated,
    required this.surfaceBorder,
    required this.primaryViolet,
    required this.deepViolet,
    required this.neonViolet,
    required this.etherGlow,
    required this.textPrimary,
    required this.textSecondary,
  });

  /// Deepest obsidian background (`#0B0A0F`).
  final Color obsidianBg;

  /// Primary dark surface (`#14121B`).
  final Color surfaceDark;

  /// Elevated card / sheet surface (`#1E1A29`).
  final Color surfaceElevated;

  /// Subtle metallic violet border / divider (`#2E2640`).
  final Color surfaceBorder;

  /// Primary electric violet accent (`#8B3DFF`).
  final Color primaryViolet;

  /// Deep violet container / shadow accent (`#5B1FA6`).
  final Color deepViolet;

  /// Bright neon violet highlight (`#C77DFF`).
  final Color neonViolet;

  /// Soft ether glow highlight (`#E0AAFF`).
  final Color etherGlow;

  /// Primary high-contrast foreground text (`#F4F1FA`).
  final Color textPrimary;

  /// Secondary muted lavender-gray text (`#A59BB8`).
  final Color textSecondary;

  /// Canonical DarkEther dark palette.
  static const DarkEtherColors dark = DarkEtherColors(
    obsidianBg: DarkEtherPalette.obsidianBg,
    surfaceDark: DarkEtherPalette.surfaceDark,
    surfaceElevated: DarkEtherPalette.surfaceElevated,
    surfaceBorder: DarkEtherPalette.surfaceBorder,
    primaryViolet: DarkEtherPalette.primaryViolet,
    deepViolet: DarkEtherPalette.deepViolet,
    neonViolet: DarkEtherPalette.neonViolet,
    etherGlow: DarkEtherPalette.etherGlow,
    textPrimary: DarkEtherPalette.textPrimary,
    textSecondary: DarkEtherPalette.textSecondary,
  );

  @override
  DarkEtherColors copyWith({
    Color? obsidianBg,
    Color? surfaceDark,
    Color? surfaceElevated,
    Color? surfaceBorder,
    Color? primaryViolet,
    Color? deepViolet,
    Color? neonViolet,
    Color? etherGlow,
    Color? textPrimary,
    Color? textSecondary,
  }) {
    return DarkEtherColors(
      obsidianBg: obsidianBg ?? this.obsidianBg,
      surfaceDark: surfaceDark ?? this.surfaceDark,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceBorder: surfaceBorder ?? this.surfaceBorder,
      primaryViolet: primaryViolet ?? this.primaryViolet,
      deepViolet: deepViolet ?? this.deepViolet,
      neonViolet: neonViolet ?? this.neonViolet,
      etherGlow: etherGlow ?? this.etherGlow,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
    );
  }

  @override
  DarkEtherColors lerp(covariant ThemeExtension<DarkEtherColors>? other, double t) {
    if (other is! DarkEtherColors) {
      return this;
    }
    return DarkEtherColors(
      obsidianBg: Color.lerp(obsidianBg, other.obsidianBg, t) ?? obsidianBg,
      surfaceDark: Color.lerp(surfaceDark, other.surfaceDark, t) ?? surfaceDark,
      surfaceElevated:
          Color.lerp(surfaceElevated, other.surfaceElevated, t) ?? surfaceElevated,
      surfaceBorder:
          Color.lerp(surfaceBorder, other.surfaceBorder, t) ?? surfaceBorder,
      primaryViolet:
          Color.lerp(primaryViolet, other.primaryViolet, t) ?? primaryViolet,
      deepViolet: Color.lerp(deepViolet, other.deepViolet, t) ?? deepViolet,
      neonViolet: Color.lerp(neonViolet, other.neonViolet, t) ?? neonViolet,
      etherGlow: Color.lerp(etherGlow, other.etherGlow, t) ?? etherGlow,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t) ?? textPrimary,
      textSecondary:
          Color.lerp(textSecondary, other.textSecondary, t) ?? textSecondary,
    );
  }
}

/// Convenience accessor for [DarkEtherColors] from a [BuildContext].
extension DarkEtherThemeContext on BuildContext {
  DarkEtherColors get darkEtherColors =>
      Theme.of(this).extension<DarkEtherColors>() ?? DarkEtherColors.dark;
}

/// Material 3 dark theme factory for DarkEther.
abstract final class DarkEtherTheme {
  /// Builds the canonical DarkEther Material 3 dark theme.
  static ThemeData dark() {
    const colorScheme = ColorScheme(
      brightness: Brightness.dark,
      primary: DarkEtherPalette.primaryViolet,
      onPrimary: DarkEtherPalette.textPrimary,
      primaryContainer: DarkEtherPalette.deepViolet,
      onPrimaryContainer: DarkEtherPalette.textPrimary,
      secondary: DarkEtherPalette.neonViolet,
      onSecondary: DarkEtherPalette.obsidianBg,
      secondaryContainer: DarkEtherPalette.surfaceElevated,
      onSecondaryContainer: DarkEtherPalette.etherGlow,
      tertiary: DarkEtherPalette.etherGlow,
      onTertiary: DarkEtherPalette.obsidianBg,
      tertiaryContainer: DarkEtherPalette.deepViolet,
      onTertiaryContainer: DarkEtherPalette.textPrimary,
      error: Color(0xFFFF5C8A),
      onError: DarkEtherPalette.obsidianBg,
      errorContainer: Color(0xFF4A1828),
      onErrorContainer: Color(0xFFFFD9E3),
      surface: DarkEtherPalette.surfaceDark,
      onSurface: DarkEtherPalette.textPrimary,
      surfaceContainerLowest: DarkEtherPalette.obsidianBg,
      surfaceContainerLow: DarkEtherPalette.surfaceDark,
      surfaceContainer: DarkEtherPalette.surfaceElevated,
      surfaceContainerHigh: DarkEtherPalette.surfaceElevated,
      surfaceContainerHighest: DarkEtherPalette.surfaceBorder,
      onSurfaceVariant: DarkEtherPalette.textSecondary,
      outline: DarkEtherPalette.surfaceBorder,
      outlineVariant: DarkEtherPalette.surfaceElevated,
      shadow: Colors.black,
      scrim: Colors.black,
      inverseSurface: DarkEtherPalette.textPrimary,
      onInverseSurface: DarkEtherPalette.obsidianBg,
      inversePrimary: DarkEtherPalette.deepViolet,
    );

    const textTheme = TextTheme(
      displaySmall: TextStyle(
        fontSize: 32,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.6,
        color: DarkEtherPalette.textPrimary,
      ),
      headlineMedium: TextStyle(
        fontSize: 24,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
        color: DarkEtherPalette.textPrimary,
      ),
      headlineSmall: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: DarkEtherPalette.textPrimary,
      ),
      titleLarge: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
        color: DarkEtherPalette.textPrimary,
      ),
      titleMedium: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: DarkEtherPalette.textPrimary,
      ),
      titleSmall: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: DarkEtherPalette.textPrimary,
      ),
      bodyLarge: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w400,
        height: 1.4,
        color: DarkEtherPalette.textPrimary,
      ),
      bodyMedium: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w400,
        height: 1.35,
        color: DarkEtherPalette.textSecondary,
      ),
      bodySmall: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w400,
        height: 1.3,
        color: DarkEtherPalette.textSecondary,
      ),
      labelLarge: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
        color: DarkEtherPalette.textPrimary,
      ),
      labelMedium: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.3,
        color: DarkEtherPalette.textSecondary,
      ),
      labelSmall: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.4,
        color: DarkEtherPalette.textSecondary,
      ),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: DarkEtherPalette.obsidianBg,
      canvasColor: DarkEtherPalette.obsidianBg,
      textTheme: textTheme,
      appBarTheme: const AppBarTheme(
        backgroundColor: DarkEtherPalette.obsidianBg,
        foregroundColor: DarkEtherPalette.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: DarkEtherPalette.surfaceElevated,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: DarkEtherPalette.surfaceBorder),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: DarkEtherPalette.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: DarkEtherPalette.surfaceBorder),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: DarkEtherPalette.surfaceDark,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: DarkEtherPalette.surfaceDark,
        surfaceTintColor: Colors.transparent,
        indicatorColor: DarkEtherPalette.primaryViolet.withValues(alpha: 0.24),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return const IconThemeData(color: DarkEtherPalette.neonViolet);
          }
          return const IconThemeData(color: DarkEtherPalette.textSecondary);
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: DarkEtherPalette.textPrimary,
            );
          }
          return const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: DarkEtherPalette.textSecondary,
          );
        }),
      ),
      dividerTheme: const DividerThemeData(
        color: DarkEtherPalette.surfaceBorder,
        thickness: 1,
        space: 1,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: DarkEtherPalette.surfaceElevated,
        hintStyle: const TextStyle(color: DarkEtherPalette.textSecondary),
        labelStyle: const TextStyle(color: DarkEtherPalette.textSecondary),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: DarkEtherPalette.surfaceBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: DarkEtherPalette.surfaceBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(
            color: DarkEtherPalette.primaryViolet,
            width: 1.5,
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: DarkEtherPalette.surfaceElevated,
        selectedColor: DarkEtherPalette.deepViolet,
        disabledColor: DarkEtherPalette.surfaceDark,
        labelStyle: const TextStyle(color: DarkEtherPalette.textPrimary),
        secondaryLabelStyle: const TextStyle(color: DarkEtherPalette.etherGlow),
        side: const BorderSide(color: DarkEtherPalette.surfaceBorder),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: DarkEtherPalette.primaryViolet,
        inactiveTrackColor: DarkEtherPalette.surfaceBorder,
        thumbColor: DarkEtherPalette.etherGlow,
        overlayColor: DarkEtherPalette.neonViolet.withValues(alpha: 0.2),
        trackHeight: 3,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: DarkEtherPalette.primaryViolet,
          foregroundColor: DarkEtherPalette.textPrimary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: DarkEtherPalette.textPrimary,
        ),
      ),
      extensions: const <ThemeExtension<dynamic>>[
        DarkEtherColors.dark,
      ],
    );
  }
}
