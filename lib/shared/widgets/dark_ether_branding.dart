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

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(
          color: colors.primaryViolet.withValues(alpha: 0.65),
          width: 1.2,
        ),
        color: colors.surfaceElevated,
        boxShadow: showGlow
            ? <BoxShadow>[
                BoxShadow(
                  color: colors.primaryViolet.withValues(alpha: 0.28),
                  blurRadius: 12,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
      clipBehavior: Clip.antiAlias,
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
