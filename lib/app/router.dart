import 'package:flutter/material.dart';

import 'package:darkether/core/theme/dark_ether_theme.dart';

/// Canonical named routes for DarkEther.
abstract final class DarkEtherRoutes {
  static const String home = '/';
  static const String library = '/library';
  static const String playlists = '/playlists';
  static const String importer = '/importer';
  static const String player = '/player';
  static const String backup = '/backup';
  static const String settings = '/settings';
}

/// Application route generator skeleton.
///
/// Wave 0 renders a minimal bootstrap placeholder using [DarkEtherTheme].
/// Feature screens will be wired in Wave 1B/Wave 2 (AGENT-4 / MERGE-GATE).
abstract final class DarkEtherRouter {
  static Route<dynamic> onGenerateRoute(RouteSettings settings) {
    final routeName = settings.name ?? DarkEtherRoutes.home;
    return MaterialPageRoute<void>(
      settings: settings,
      builder: (context) => _Wave0BootstrapScreen(routeName: routeName),
    );
  }
}

class _Wave0BootstrapScreen extends StatelessWidget {
  const _Wave0BootstrapScreen({required this.routeName});

  final String routeName;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      backgroundColor: colors.obsidianBg,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.graphic_eq_rounded,
                        size: 56,
                        color: colors.neonViolet,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'DarkEther',
                        style: textTheme.headlineMedium,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Wave 0 Core Foundation Ready',
                        style: textTheme.bodyMedium?.copyWith(
                          color: colors.etherGlow,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Route: $routeName',
                        style: textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
