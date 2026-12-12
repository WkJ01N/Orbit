import 'package:orbit/core/motion/page_entrance.dart';
import 'package:orbit/providers/launch_providers.dart';
import 'package:orbit/core/motion/retained_page_switcher.dart';
import 'package:orbit/features/deadline/deadline_strong_host.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/features/grid/grid_page.dart';
import 'package:orbit/features/grid/grid_selection.dart';
import 'package:orbit/features/import/import_page.dart';
import 'package:orbit/features/settings/settings_page.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/core/theme/layout_breakpoints.dart';
import 'package:orbit/core/widgets/reminder_resync_banner.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/launch_settings.dart';
import 'package:orbit/providers/background_providers.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/core/motion/launch_motion.dart';

class _NavItem {
  const _NavItem({
    required this.tab,
    required this.icon,
    required this.selectedIcon,
    required this.label,
  });

  final AppTab tab;
  final IconData icon;
  final IconData selectedIcon;
  final String label;
}

class AppShell extends ConsumerWidget {
  const AppShell({super.key});

  static const _pages = [
    GridPage(),
    UpcomingPage(),
    ImportPage(),
    SettingsPage(),
  ];

  static const _settingsIndex = 3;

  List<_NavItem> _navItems(
    AppLocalizations l10n, {
    required bool hideUpcoming,
    required bool hideImport,
  }) {
    return [
      _NavItem(
        tab: AppTab.grid,
        icon: Icons.grid_view_outlined,
        selectedIcon: Icons.grid_view,
        label: l10n.navGrid,
      ),
      if (!hideUpcoming)
        _NavItem(
          tab: AppTab.upcoming,
          icon: Icons.schedule_outlined,
          selectedIcon: Icons.schedule,
          label: l10n.navUpcoming,
        ),
      if (!hideImport)
        _NavItem(
          tab: AppTab.import,
          icon: Icons.upload_file_outlined,
          selectedIcon: Icons.upload_file,
          label: l10n.navImport,
        ),
      _NavItem(
        tab: AppTab.settings,
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings,
        label: l10n.navSettings,
      ),
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final (hideUpcoming, hideImport) = ref.watch(
      scheduleDisplaySettingsProvider.select(
        (s) => (s.hideUpcomingPage, s.hideImportPage),
      ),
    );
    final items = _navItems(
      l10n,
      hideUpcoming: hideUpcoming,
      hideImport: hideImport,
    );
    final requestedIndex = ref.watch(appNavIndexProvider);
    // The grid is always the first visible destination.
    final position = items.indexWhere(
      (item) => item.tab.index == requestedIndex,
    );
    final navigationIndex = position < 0 ? 0 : position;
    final selectedIndex = items[navigationIndex].tab.index;
    if (requestedIndex != selectedIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted &&
            ref.read(appNavIndexProvider) == requestedIndex) {
          ref.read(appNavIndexProvider.notifier).state = selectedIndex;
        }
      });
    }
    final colorScheme = Theme.of(context).colorScheme;
    final animateNavigation =
        !MediaQuery.disableAnimationsOf(context) &&
        !ref.watch(pageTransitionSuppressedProvider) &&
        ref.watch(
          launchSettingsProvider.select(
            (s) => s.pageTransitionStyle != PageTransitionStyle.none,
          ),
        );
    Widget wrapNavigation(Widget Function(bool revealNavigation) build) =>
        _DestinationTheme(
          owner: BackgroundPage.values[selectedIndex],
          child: BackgroundRegion(
            region: BackgroundRegionId.navigation,
            child: Builder(
              builder: (context) => build(
                BackgroundPageScope.enabled(
                  context,
                  BackgroundRegionId.navigation,
                ),
              ),
            ),
          ),
        );

    Future<void> onDestinationSelected(int index) async {
      LaunchMotionScope.maybeOf(context)?.finish();
      final target = items[index].tab.index;
      if (target == selectedIndex) return;
      if (!await cancelGridSelection(context, ref) || !context.mounted) return;
      ref.read(appNavIndexProvider.notifier).state = target;
    }

    Widget wrapWithBanner(Widget content) => Column(
      children: [
        const DeadlineStrongBanner(),
        // Settings owns its banner. All other tabs share this independent slot.
        if (selectedIndex != _settingsIndex) const _RescheduleBanner(),
        Expanded(child: content),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final useRail = constraints.maxWidth >= kNavigationRailBreakpoint;

        if (useRail) {
          return Scaffold(
            backgroundColor: Colors.transparent,
            body: Row(
              children: [
                wrapNavigation(
                  (revealNavigation) => NavigationRail(
                    // The rail has no duration override for its selected label.
                    key: animateNavigation ? null : ValueKey(navigationIndex),
                    useIndicator: false,
                    backgroundColor: revealNavigation
                        ? Colors.transparent
                        : null,
                    selectedIndex: navigationIndex,
                    onDestinationSelected: onDestinationSelected,
                    labelType: NavigationRailLabelType.selected,
                    leading: LaunchReveal(
                      startMs: 380,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 12, bottom: 8),
                        child: CircleAvatar(
                          radius: 20,
                          backgroundColor: colorScheme.primaryContainer,
                          child: Icon(
                            Icons.calendar_month,
                            color: colorScheme.onPrimaryContainer,
                            size: 22,
                          ),
                        ),
                      ),
                    ),
                    destinations: [
                      for (var index = 0; index < items.length; index++)
                        NavigationRailDestination(
                          icon: LaunchReveal(
                            key: ValueKey(items[index].tab),
                            startMs: 480 + index * 35,
                            durationMs: 350,
                            offset: const Offset(-24, 0),
                            spring: true,
                            child: _AnimatedNavigationIcon(
                              item: items[index],
                              selected: index == navigationIndex,
                              animate: animateNavigation,
                              rail: true,
                            ),
                          ),
                          label: LaunchReveal(
                            startMs: 480 + index * 35,
                            durationMs: 350,
                            offset: const Offset(-24, 0),
                            spring: true,
                            child: Text(items[index].label),
                          ),
                        ),
                    ],
                  ),
                ),
                VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: colorScheme.outlineVariant,
                ),
                Expanded(
                  child: wrapWithBanner(
                    _AnimatedIndexedStack(
                      index: selectedIndex,
                      children: _pages,
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        return Scaffold(
          backgroundColor: Colors.transparent,
          body: wrapWithBanner(
            _AnimatedIndexedStack(index: selectedIndex, children: _pages),
          ),
          bottomNavigationBar: wrapNavigation(
            (revealNavigation) => NavigationBar(
              animationDuration: Duration.zero,
              indicatorColor: Colors.transparent,
              backgroundColor: revealNavigation ? Colors.transparent : null,
              surfaceTintColor: revealNavigation ? Colors.transparent : null,
              selectedIndex: navigationIndex,
              onDestinationSelected: onDestinationSelected,
              destinations: [
                for (var index = 0; index < items.length; index++)
                  LaunchReveal(
                    key: ValueKey(items[index].tab),
                    startMs: 480 + index * 35,
                    durationMs: 350,
                    offset: const Offset(0, 24),
                    spring: true,
                    child: NavigationDestination(
                      icon: _AnimatedNavigationIcon(
                        item: items[index],
                        selected: index == navigationIndex,
                        animate: animateNavigation,
                      ),
                      label: items[index].label,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RescheduleBanner extends ConsumerWidget {
  const _RescheduleBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final error = ref.watch(lastRescheduleErrorProvider);
    if (error == null) return const SizedBox.shrink();
    return ReminderResyncBanner(
      error: error,
      onDismiss: () =>
          ref.read(lastRescheduleErrorProvider.notifier).state = null,
      onResync: () =>
          ref.read(reminderSettingsProvider.notifier).resyncReminders(),
    );
  }
}

/// Keep asynchronous wallpaper updates local to their themed regions.
class _DestinationTheme extends ConsumerWidget {
  const _DestinationTheme({required this.owner, required this.child});

  final BackgroundPage owner;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => BackgroundPageTheme(
    settings:
        ref.watch(backgroundSettingsProvider.select((s) => s.valueOrNull)) ??
        const BackgroundSettings(),
    owner: owner,
    child: child,
  );
}

/// Shares an animation for the indicator and both icons while the Material
/// destination continues to own layout, semantics, focus and tap handling.
class _AnimatedNavigationIcon extends StatelessWidget {
  const _AnimatedNavigationIcon({
    required this.item,
    required this.selected,
    required this.animate,
    this.rail = false,
  });

  final _NavItem item;
  final bool selected;
  final bool animate;
  final bool rail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final barTheme = NavigationBarTheme.of(context);
    final railTheme = NavigationRailTheme.of(context);
    final width = rail ? 56.0 : 64.0;
    final indicatorColor = rail
        ? colors.secondaryContainer
        : barTheme.indicatorColor ?? colors.secondaryContainer;
    final indicatorShape = rail
        ? railTheme.indicatorShape
        : barTheme.indicatorShape;
    final normalTheme = rail
        ? railTheme.unselectedIconTheme
        : barTheme.iconTheme?.resolve(const {});
    final selectedTheme = rail
        ? railTheme.selectedIconTheme
        : barTheme.iconTheme?.resolve(const {WidgetState.selected});

    late final normalIcon = Icon(
      item.icon,
      size: normalTheme?.size ?? 24,
      color: normalTheme?.color ?? colors.onSurfaceVariant,
    );
    late final selectedIcon = Icon(
      item.selectedIcon,
      size: selectedTheme?.size ?? 24,
      color: selectedTheme?.color ?? colors.onSecondaryContainer,
    );

    Widget buildFrame(double progress) {
      return SizedBox(
        width: width,
        height: 32,
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (progress > 0)
              SizedBox(
                width: width * progress,
                height: 32,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: indicatorColor.withValues(
                      alpha: indicatorColor.a * progress,
                    ),
                    shape: indicatorShape ?? const StadiumBorder(),
                  ),
                ),
              ),
            if (progress < 1)
              Opacity(
                opacity: 1 - progress,
                child: Transform.scale(
                  scale: 1 - .08 * progress,
                  child: normalIcon,
                ),
              ),
            if (progress > 0)
              Opacity(
                opacity: progress,
                child: Transform.scale(
                  scale: .92 + .08 * progress,
                  child: selectedIcon,
                ),
              ),
          ],
        ),
      );
    }

    final target = selected ? 1.0 : 0.0;
    if (!animate) return buildFrame(target);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: target),
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      builder: (context, progress, child) => buildFrame(progress),
    );
  }
}

/// Builds destinations on their first visit and retains visited page state.
/// The previous and next pages share a short transition.
class _AnimatedIndexedStack extends ConsumerStatefulWidget {
  const _AnimatedIndexedStack({required this.index, required this.children});

  final int index;
  final List<Widget> children;

  @override
  ConsumerState<_AnimatedIndexedStack> createState() =>
      _AnimatedIndexedStackState();
}

class _AnimatedIndexedStackState extends ConsumerState<_AnimatedIndexedStack> {
  final _destinations = <int, Widget>{};
  @override
  Widget build(BuildContext context) {
    final (style, duration) = ref.watch(
      launchSettingsProvider.select(
        (s) => (s.pageTransitionStyle, s.transitionDurationFor(widget.index)),
      ),
    );
    return RetainedPageSwitcher(
      immediate: ref.watch(pageTransitionSuppressedProvider),
      index: widget.index,
      itemCount: widget.children.length,
      keyPrefix: 'app-destination',
      style: style,
      duration: duration,
      builder: (context, index, _) => _destinations.putIfAbsent(
        index,
        () => _DestinationTheme(
          owner: BackgroundPage.values[index],
          child: Builder(
            builder: (context) {
              final transition = PageTransitionScope.of(context);
              return PageEntranceHost(
                index: index,
                active: transition.active,
                startup: transition.epoch == 0,
                animateNavigationModules: false,
                child: widget.children[index],
              );
            },
          ),
        ),
      ),
    );
  }
}
