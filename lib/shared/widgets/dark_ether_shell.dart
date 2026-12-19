import 'dart:ui';

import 'package:flutter/material.dart';

import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';
import 'package:darkether/shared/widgets/dark_ether_responsive.dart';

/// Canonical tabs hosted inside [DarkEtherShell].
enum DarkEtherTab {
  library('Biblioteca', Icons.library_music_outlined, Icons.library_music_rounded),
  playlists('Playlists', Icons.queue_music_outlined, Icons.queue_music_rounded),
  importer(
    'Importar',
    Icons.download_for_offline_outlined,
    Icons.download_for_offline_rounded,
  ),
  settings('Ajustes', Icons.tune_outlined, Icons.tune_rounded);

  const DarkEtherTab(this.label, this.icon, this.selectedIcon);

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

/// Adaptive top-level navigation shell for DarkEther.
///
/// Uses [LayoutBuilder] to switch between:
/// - [DarkEtherLayoutMode.splitLandscape]: left [NavigationRail] + main canvas.
/// - [DarkEtherLayoutMode.floatingCompact]: ultra-compact bottom bar tuned for
///   Xiaomi floating windows (`280x440`) with zero `RenderFlex` overflow.
/// - [DarkEtherLayoutMode.portraitStandard]: floating frosted-obsidian
///   glass navigation dock harmonizing with the persistent [miniPlayer].
class DarkEtherShell extends StatefulWidget {
  const DarkEtherShell({
    super.key,
    required this.libraryTab,
    required this.playlistsTab,
    required this.importerTab,
    required this.settingsTab,
    this.miniPlayer,
    this.initialIndex = 0,
    this.selectedIndex,
    this.onTabChanged,
  });

  final Widget libraryTab;
  final Widget playlistsTab;
  final Widget importerTab;
  final Widget settingsTab;

  /// Optional persistent mini-player slot rendered above navigation or at the
  /// bottom of the split-screen content column.
  final Widget? miniPlayer;

  final int initialIndex;

  /// Optional controlled active tab index. When provided, overrides internal
  /// tab state so child screens can programmatically switch tabs.
  final int? selectedIndex;

  final ValueChanged<int>? onTabChanged;

  @override
  State<DarkEtherShell> createState() => _DarkEtherShellState();
}

class _DarkEtherShellState extends State<DarkEtherShell> {
  final GlobalKey _contentKey = GlobalKey();
  late int _selectedIndex;

  int get _activeIndex => (widget.selectedIndex ?? _selectedIndex)
      .clamp(0, DarkEtherTab.values.length - 1);

  @override
  void initState() {
    super.initState();
    _selectedIndex = (widget.selectedIndex ?? widget.initialIndex)
        .clamp(0, DarkEtherTab.values.length - 1);
  }

  @override
  void didUpdateWidget(covariant DarkEtherShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedIndex != null &&
        widget.selectedIndex != oldWidget.selectedIndex) {
      _selectedIndex =
          widget.selectedIndex!.clamp(0, DarkEtherTab.values.length - 1);
    }
  }

  void _selectTab(int index) {
    if (index == _activeIndex) return;
    if (widget.selectedIndex == null) {
      setState(() {
        _selectedIndex = index;
      });
    }
    widget.onTabChanged?.call(index);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final isKeyboardOpen = bottomInset > 0;
    final pages = <Widget>[
      widget.libraryTab,
      widget.playlistsTab,
      widget.importerTab,
      widget.settingsTab,
    ];

    return Scaffold(
      backgroundColor: colors.obsidianBg,
      body: DarkEtherKeyboardInsetScope(
        bottomInset: bottomInset,
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final mode = DarkEtherResponsive.modeFor(
                constraints,
                bottomInset: bottomInset,
              );
              final isShort = DarkEtherResponsive.isShortHeight(constraints);

              final activeContent = IndexedStack(
                key: _contentKey,
                index: _activeIndex,
                children: pages,
              );

              if (mode == DarkEtherLayoutMode.splitLandscape) {
                return Row(
                  children: <Widget>[
                    _LandscapeNavigationRail(
                      selectedIndex: _activeIndex,
                      isShortHeight: isShort,
                      onDestinationSelected: _selectTab,
                    ),
                    VerticalDivider(
                      width: 1,
                      thickness: 1,
                      color: colors.surfaceBorder,
                    ),
                    Expanded(
                      child: Column(
                        children: <Widget>[
                          Expanded(child: activeContent),
                          if (!isKeyboardOpen && widget.miniPlayer != null)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
                              child: widget.miniPlayer!,
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              }

              if (mode == DarkEtherLayoutMode.floatingCompact) {
                return Column(
                  children: <Widget>[
                    Expanded(child: activeContent),
                    if (!isKeyboardOpen && widget.miniPlayer != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 2, 6, 4),
                        child: widget.miniPlayer!,
                      ),
                    if (!isKeyboardOpen)
                      _FloatingCompactNavBar(
                        selectedIndex: _activeIndex,
                        onDestinationSelected: _selectTab,
                      ),
                  ],
                );
              }

              return Stack(
                children: <Widget>[
                  Positioned.fill(child: activeContent),
                  if (!isKeyboardOpen)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: <Color>[
                              colors.obsidianBg.withValues(alpha: 0.0),
                              colors.obsidianBg.withValues(alpha: 0.72),
                              colors.obsidianBg.withValues(alpha: 0.94),
                            ],
                            stops: const <double>[0.0, 0.45, 1.0],
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            if (widget.miniPlayer != null)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                                child: widget.miniPlayer!,
                              ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                              child: _DarkEtherGlassNavDock(
                                selectedIndex: _activeIndex,
                                onDestinationSelected: _selectTab,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _DarkEtherGlassNavDock extends StatelessWidget {
  const _DarkEtherGlassNavDock({
    required this.selectedIndex,
    required this.onDestinationSelected,
  });

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    const dockRadius = BorderRadius.all(Radius.circular(22));

    return RepaintBoundary(
      key: const Key('darkether_bottom_dock'),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: dockRadius,
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: colors.obsidianBg.withValues(alpha: 0.68),
              blurRadius: 20,
              offset: const Offset(0, 8),
            ),
            BoxShadow(
              color: colors.primaryViolet.withValues(alpha: 0.14),
              blurRadius: 16,
              spreadRadius: -2,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: dockRadius,
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Container(
              height: 66,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    colors.surfaceElevated.withValues(alpha: 0.9),
                    colors.surfaceDark.withValues(alpha: 0.95),
                  ],
                ),
                borderRadius: dockRadius,
                border: Border.all(
                  color: colors.surfaceBorder.withValues(alpha: 0.95),
                  width: 1,
                ),
              ),
              child: Row(
                children: List<Widget>.generate(
                  DarkEtherTab.values.length,
                  (index) {
                    final tab = DarkEtherTab.values[index];
                    final isSelected = index == selectedIndex;

                    return Expanded(
                      child: Semantics(
                        selected: isSelected,
                        button: true,
                        label: tab.label,
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            key: Key('darkether_dock_item_${tab.name}'),
                            borderRadius: BorderRadius.circular(16),
                            splashColor:
                                colors.neonViolet.withValues(alpha: 0.18),
                            highlightColor:
                                colors.primaryViolet.withValues(alpha: 0.12),
                            onTap: () => onDestinationSelected(index),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: 48,
                                minHeight: 54,
                              ),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 220),
                                curve: Curves.easeOutCubic,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(16),
                                  gradient: isSelected
                                      ? LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: <Color>[
                                            colors.primaryViolet
                                                .withValues(alpha: 0.24),
                                            colors.deepViolet
                                                .withValues(alpha: 0.1),
                                          ],
                                        )
                                      : null,
                                  border: Border.all(
                                    color: isSelected
                                        ? colors.neonViolet
                                            .withValues(alpha: 0.34)
                                        : Colors.transparent,
                                    width: 0.9,
                                  ),
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 220),
                                      curve: Curves.easeOutCubic,
                                      width: isSelected ? 22 : 0,
                                      height: 2.5,
                                      margin: const EdgeInsets.only(bottom: 4),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(2),
                                        gradient: LinearGradient(
                                          colors: <Color>[
                                            colors.primaryViolet,
                                            colors.neonViolet,
                                            colors.etherGlow,
                                          ],
                                        ),
                                        boxShadow: isSelected
                                            ? <BoxShadow>[
                                                BoxShadow(
                                                  color: colors.neonViolet
                                                      .withValues(alpha: 0.72),
                                                  blurRadius: 6,
                                                  spreadRadius: 0.4,
                                                ),
                                              ]
                                            : null,
                                      ),
                                    ),
                                    Icon(
                                      isSelected ? tab.selectedIcon : tab.icon,
                                      size: 21,
                                      color: isSelected
                                          ? colors.etherGlow
                                          : colors.textSecondary,
                                    ),
                                    const SizedBox(height: 2),
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        tab.label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          height: 1.15,
                                          fontWeight: isSelected
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                          letterSpacing:
                                              isSelected ? 0.15 : 0.1,
                                          color: isSelected
                                              ? colors.textPrimary
                                              : colors.textSecondary
                                                  .withValues(alpha: 0.88),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LandscapeNavigationRail extends StatelessWidget {
  const _LandscapeNavigationRail({
    required this.selectedIndex,
    required this.isShortHeight,
    required this.onDestinationSelected,
  });

  final int selectedIndex;
  final bool isShortHeight;
  final ValueChanged<int> onDestinationSelected;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;

    return Container(
      width: isShortHeight ? 64 : 76,
      color: colors.surfaceDark,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: IntrinsicHeight(
                child: NavigationRail(
                  selectedIndex: selectedIndex,
                  onDestinationSelected: onDestinationSelected,
                  backgroundColor: colors.surfaceDark,
                  minWidth: isShortHeight ? 60 : 72,
                  groupAlignment: -0.6,
                  labelType: isShortHeight
                      ? NavigationRailLabelType.none
                      : NavigationRailLabelType.selected,
                  indicatorColor: colors.primaryViolet.withValues(alpha: 0.26),
                  selectedIconTheme: IconThemeData(color: colors.neonViolet),
                  unselectedIconTheme: IconThemeData(
                    color: colors.textSecondary,
                  ),
                  selectedLabelTextStyle: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                  leading: Padding(
                    padding: EdgeInsets.only(
                      top: isShortHeight ? 8 : 12,
                      bottom: isShortHeight ? 4 : 10,
                    ),
                    child: DarkEtherBrandMark(
                      size: isShortHeight ? 30 : 36,
                      borderRadius: 9,
                      showGlow: !isShortHeight,
                    ),
                  ),
                  destinations: DarkEtherTab.values
                      .map(
                        (tab) => NavigationRailDestination(
                          icon: Tooltip(
                            message: tab.label,
                            child: Icon(tab.icon),
                          ),
                          selectedIcon: Tooltip(
                            message: tab.label,
                            child: Icon(tab.selectedIcon),
                          ),
                          label: Text(tab.label),
                        ),
                      )
                      .toList(growable: false),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _FloatingCompactNavBar extends StatelessWidget {
  const _FloatingCompactNavBar({
    required this.selectedIndex,
    required this.onDestinationSelected,
  });

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;

    return Container(
      height: 48,
      decoration: BoxDecoration(
        color: colors.surfaceDark,
        border: Border(
          top: BorderSide(color: colors.surfaceBorder),
        ),
      ),
      child: Row(
        children: List<Widget>.generate(DarkEtherTab.values.length, (index) {
          final tab = DarkEtherTab.values[index];
          final isSelected = index == selectedIndex;

          return Expanded(
            child: Tooltip(
              message: tab.label,
              child: InkWell(
                onTap: () => onDestinationSelected(index),
                child: SizedBox(
                  height: 48,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Icon(
                        isSelected ? tab.selectedIcon : tab.icon,
                        size: 20,
                        color: isSelected
                            ? colors.neonViolet
                            : colors.textSecondary,
                      ),
                      const SizedBox(height: 2),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: isSelected ? 16 : 0,
                        height: 2.5,
                        decoration: BoxDecoration(
                          color: colors.primaryViolet,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }
}
