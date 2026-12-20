import 'package:flutter/material.dart';

import 'package:darkether/features/backup/application/incoming_archive_listener.dart';
import 'package:darkether/features/backup/presentation/backup_section.dart';
import 'package:darkether/features/importer/presentation/importer_screen.dart';
import 'package:darkether/features/library/presentation/library_screen.dart';
import 'package:darkether/features/library/presentation/settings_screen.dart';
import 'package:darkether/features/player/presentation/full_screen_player_screen.dart';
import 'package:darkether/features/player/presentation/mini_player_bar.dart';
import 'package:darkether/features/playlists/presentation/playlists_screen.dart';
import 'package:darkether/shared/widgets/dark_ether_shell.dart';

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

/// Application route generator connecting [DarkEtherShell] and feature screens.
abstract final class DarkEtherRouter {
  static Route<dynamic> onGenerateRoute(RouteSettings settings) {
    final routeName = settings.name ?? DarkEtherRoutes.home;

    return switch (routeName) {
      DarkEtherRoutes.player => PageRouteBuilder<void>(
          settings: settings,
          transitionDuration: const Duration(milliseconds: 300),
          reverseTransitionDuration: const Duration(milliseconds: 240),
          pageBuilder: (context, animation, secondaryAnimation) =>
              const FullScreenPlayerScreen(),
          transitionsBuilder:
              (context, animation, secondaryAnimation, child) {
            final curved = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeInCubic,
            );
            return FadeTransition(
              opacity: curved,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 0.12),
                  end: Offset.zero,
                ).animate(curved),
                child: child,
              ),
            );
          },
        ),
      DarkEtherRoutes.playlists => MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => const DarkEtherHomeShell(
            initialTab: DarkEtherTab.playlists,
          ),
        ),
      DarkEtherRoutes.importer => MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => const DarkEtherHomeShell(
            initialTab: DarkEtherTab.importer,
          ),
        ),
      DarkEtherRoutes.settings || DarkEtherRoutes.backup =>
        MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => const DarkEtherHomeShell(
            initialTab: DarkEtherTab.settings,
          ),
        ),
      DarkEtherRoutes.home || DarkEtherRoutes.library || _ =>
        MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => const DarkEtherHomeShell(
            initialTab: DarkEtherTab.library,
          ),
        ),
    };
  }
}

/// Stateful host connecting [DarkEtherShell] tabs, cross-tab shortcuts from
/// [LibraryScreen], the modular [BackupSection], and persistent [MiniPlayerBar].
class DarkEtherHomeShell extends StatefulWidget {
  const DarkEtherHomeShell({
    super.key,
    this.initialTab = DarkEtherTab.library,
  });

  final DarkEtherTab initialTab;

  @override
  State<DarkEtherHomeShell> createState() => _DarkEtherHomeShellState();
}

class _DarkEtherHomeShellState extends State<DarkEtherHomeShell> {
  late int _selectedTabIndex;

  @override
  void initState() {
    super.initState();
    _selectedTabIndex = widget.initialTab.index;
  }

  void _selectTab(int index) {
    if (index == _selectedTabIndex) return;
    setState(() {
      _selectedTabIndex = index;
    });
  }

  @override
  Widget build(BuildContext context) {
    return IncomingArchiveListener(
      child: DarkEtherShell(
        initialIndex: widget.initialTab.index,
        selectedIndex: _selectedTabIndex,
        onTabChanged: _selectTab,
        libraryTab: LibraryScreen(
          onOpenImporter: () => _selectTab(DarkEtherTab.importer.index),
          onOpenSettings: () => _selectTab(DarkEtherTab.settings.index),
        ),
        playlistsTab: const PlaylistsScreen(),
        importerTab: const ImporterScreen(),
        settingsTab: const SettingsScreen(
          backupSection: BackupSection(),
        ),
        miniPlayer: const MiniPlayerBar(),
      ),
    );
  }
}
