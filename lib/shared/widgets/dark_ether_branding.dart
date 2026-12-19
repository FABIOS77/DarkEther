import 'dart:io';

import 'package:flutter/material.dart';

import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';

/// Canonical branding asset identifiers for DarkEther.
abstract final class DarkEtherBranding {
  /// Exact verified path of the DarkEther brand logo in `assets/branding/`.
  static const String logoAssetPath = 'assets/branding/darkether_logo.jpeg';
}

/// Stylized DarkEther brand emblem rendered from [DarkEtherBranding.logoAssetPath]
/// with metallic violet framing and subtle obsidian glow.
class DarkEtherBrandMark extends StatelessWidget {
  const DarkEtherBrandMark({
    super.key,
    this.size = 36,
    this.borderRadius = 10,
    this.showGlow = true,
  });

  final double size;
  final double borderRadius;
  final bool showGlow;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final clampedRadius = borderRadius.clamp(0.0, size / 2.0);
    final radius = BorderRadius.circular(clampedRadius);

    return Padding(
      padding: EdgeInsets.all(showGlow ? 3 : 0),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          color: colors.surfaceElevated,
          boxShadow: showGlow
              ? <BoxShadow>[
                  BoxShadow(
                    color: colors.primaryViolet.withValues(alpha: 0.3),
                    blurRadius: 10,
                    spreadRadius: 0,
                  ),
                ]
              : null,
        ),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: colors.neonViolet.withValues(alpha: 0.55),
              width: 1.2,
            ),
          ),
          child: ClipRRect(
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: size,
              height: size,
              child: Image.asset(
                DarkEtherBranding.logoAssetPath,
                width: size,
                height: size,
                fit: BoxFit.cover,
                errorBuilder: (context, error, stackTrace) {
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: <Color>[
                          colors.deepViolet,
                          colors.obsidianBg,
                        ],
                      ),
                    ),
                    child: Center(
                      child: Icon(
                        Icons.graphic_eq_rounded,
                        size: size * 0.56,
                        color: colors.etherGlow,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Subtle obsidian squircle badge with a metallic violet gradient border used
/// in editorial tab headers (Playlists, Importer, Settings) so the square brand
/// mark stays distinctive on Home and brand cards.
class DarkEtherSectionIcon extends StatelessWidget {
  const DarkEtherSectionIcon({
    super.key,
    required this.icon,
    this.compact = false,
  });

  final IconData icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final dimension = compact ? 34.0 : 42.0;
    final outerRadius = BorderRadius.circular(compact ? 11 : 13);
    final innerRadius = BorderRadius.circular(compact ? 10 : 12);

    return Container(
      width: dimension,
      height: dimension,
      decoration: BoxDecoration(
        borderRadius: outerRadius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            colors.primaryViolet.withValues(alpha: 0.68),
            colors.surfaceBorder,
            colors.neonViolet.withValues(alpha: 0.36),
          ],
        ),
        boxShadow: compact
            ? null
            : <BoxShadow>[
                BoxShadow(
                  color: colors.primaryViolet.withValues(alpha: 0.18),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
              ],
      ),
      padding: const EdgeInsets.all(1.1),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: innerRadius,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              colors.surfaceElevated,
              colors.surfaceDark,
            ],
          ),
        ),
        child: Center(
          child: Icon(
            icon,
            size: compact ? 18 : 21,
            color: colors.etherGlow,
          ),
        ),
      ),
    );
  }
}

/// Renders track or playlist artwork from a portable relative media path
/// resolved via [MediaPathResolver], falling back to a stylized DarkEther logo
/// surface when no artwork file is available.
class DarkEtherArtwork extends StatelessWidget {
  const DarkEtherArtwork({
    super.key,
    required this.size,
    this.relativePath,
    this.pathResolver,
    this.localOverrideFilePath,
    this.borderRadius = 12,
    this.accentColor,
    this.showBorder = true,
    this.showFallbackBadge = false,
  });

  final double size;
  final String? relativePath;
  final MediaPathResolver? pathResolver;
  final String? localOverrideFilePath;
  final double borderRadius;
  final Color? accentColor;
  final bool showBorder;
  final bool showFallbackBadge;

  File? _resolveExistingFile() {
    final overridePath = localOverrideFilePath?.trim();
    if (overridePath != null && overridePath.isNotEmpty) {
      final overrideFile = File(overridePath);
      if (overrideFile.existsSync()) {
        return overrideFile;
      }
    }

    final rel = relativePath?.trim();
    final resolver = pathResolver;
    if (rel == null || rel.isEmpty || resolver == null) {
      return null;
    }

    if (!MediaPathResolver.isValidRelativePath(rel)) {
      return null;
    }

    final file = resolver.resolveFile(rel);
    return file.existsSync() ? file : null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final resolvedFile = _resolveExistingFile();
    final borderAccent = accentColor ?? colors.surfaceBorder;
    final radius = borderRadius.clamp(0.0, size / 2.0);

    final artworkContent = resolvedFile != null
        ? Image.file(
            resolvedFile,
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (context, error, stackTrace) => _StylizedLogoFallback(
              size: size,
              accentColor: accentColor,
              showBadge: showFallbackBadge,
            ),
          )
        : _StylizedLogoFallback(
            size: size,
            accentColor: accentColor,
            showBadge: showFallbackBadge,
          );

    Widget content = SizedBox(
      width: size,
      height: size,
      child: artworkContent,
    );

    if (radius > 0) {
      content = ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: content,
      );
    }

    if (!showBorder) {
      return content;
    }

    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: borderAccent.withValues(alpha: 0.8),
          width: 1,
        ),
      ),
      child: content,
    );
  }
}

class _StylizedLogoFallback extends StatelessWidget {
  const _StylizedLogoFallback({
    required this.size,
    this.accentColor,
    this.showBadge = false,
  });

  final double size;
  final Color? accentColor;
  final bool showBadge;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final tint = accentColor ?? colors.primaryViolet;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Image.asset(
          DarkEtherBranding.logoAssetPath,
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) {
            return DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  colors: <Color>[
                    tint.withValues(alpha: 0.45),
                    colors.surfaceDark,
                  ],
                ),
              ),
              child: Center(
                child: Icon(
                  Icons.music_note_rounded,
                  size: (size * 0.42).clamp(16.0, 56.0),
                  color: colors.etherGlow,
                ),
              ),
            );
          },
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[
                tint.withValues(alpha: 0.16),
                colors.obsidianBg.withValues(alpha: 0.28),
              ],
            ),
          ),
        ),
        if (showBadge && size >= 88)
          Positioned(
            right: 8,
            bottom: 8,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.obsidianBg.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colors.neonViolet.withValues(alpha: 0.5),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                child: Icon(
                  Icons.graphic_eq_rounded,
                  size: 14,
                  color: colors.etherGlow,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
