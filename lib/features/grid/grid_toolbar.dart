part of 'grid_week_view.dart';

class _ScheduleToolbar extends ConsumerWidget {
  const _ScheduleToolbar({
    required this.anchor,
    required this.mode,
    required this.visibleDates,
    required this.reduceMotion,
    required this.onPrevious,
    required this.onNext,
    required this.onToday,
    required this.onSelectWeek,
  });

  final DateTime anchor;
  final ScheduleViewportMode mode;
  final List<DateTime> visibleDates;
  final bool reduceMotion;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onToday;
  final ValueChanged<DateTime> onSelectWeek;

  static const _height = 48.0;

  static Widget _switchStack(
    Widget? currentChild,
    List<Widget> previousChildren,
  ) => Stack(
    alignment: Alignment.center,
    children: [
      for (final child in previousChildren)
        IgnorePointer(
          child: ExcludeFocus(child: ExcludeSemantics(child: child)),
        ),
      ?currentChild,
    ],
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final today = ref.watch(currentTimeProvider.select(dateOnly));
    final weekStartDay = ref.watch(weekStartDayProvider);
    final weekStart = weekStartFor(anchor, startWeekday: weekStartDay);
    final showsWeek =
        mode == ScheduleViewportMode.compactWeek ||
        mode == ScheduleViewportMode.fullWeek;
    final first = visibleDates.isEmpty
        ? (showsWeek ? weekStart : dateOnly(anchor))
        : visibleDates.first;
    final last = visibleDates.isEmpty
        ? (showsWeek ? weekEndDate(weekStart) : first)
        : visibleDates.last;
    final isCurrentPeriod = showsWeek
        ? weekStart == weekStartFor(today, startWeekday: weekStartDay)
        : !today.isBefore(first) && !today.isAfter(last);
    final format = DateFormat.MMMd(Localizations.localeOf(context).toString());
    final range = isSameScheduleDate(first, last)
        ? format.format(first)
        : '${format.format(first)} - ${format.format(last)}';
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 150);
    final capsule = ShapeDecoration(
      color: isCurrentPeriod
          ? colors.primaryContainer.withValues(alpha: 0.45)
          : colors.surfaceContainerHighest.withValues(alpha: 0.40),
      shape: StadiumBorder(
        side: BorderSide(
          color: isCurrentPeriod
              ? colors.primary.withValues(alpha: 0.45)
              : Colors.transparent,
        ),
      ),
    );

    return BackgroundRegion(
      region: BackgroundRegionId.week,
      child: Container(
        key: const Key('grid-date-toolbar'),
        height: _height,
        color: BackgroundPageScope.color(
          context,
          BackgroundRegionId.week,
          colors.surfaceContainerLow,
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Align(
              alignment: Alignment.bottomCenter,
              child: LaunchReveal(
                startMs: 425,
                child: SizedBox(
                  width: double.infinity,
                  height: 1,
                  child: ColoredBox(
                    color: colors.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
              ),
            ),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      LaunchReveal(
                        startMs: 400,
                        child: SizedBox.square(
                          dimension: _height,
                          child: IconButton(
                            key: const Key('grid-previous-period'),
                            icon: const Icon(Icons.chevron_left_rounded),
                            tooltip: l10n.gridPrevWeek,
                            onPressed: onPrevious,
                          ),
                        ),
                      ),
                      Expanded(
                        child: LaunchReveal(
                          startMs: 420,
                          child: Center(
                            child: Semantics(
                              label: isCurrentPeriod ? l10n.gridThisWeek : null,
                              child: AnimatedContainer(
                                key: const Key('grid-date-capsule'),
                                duration: duration,
                                curve: Curves.easeOutCubic,
                                decoration: capsule,
                                child: GridWeekPicker(
                                  weekStart: weekStart,
                                  onChanged: onSelectWeek,
                                  labelOverride: range,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      LaunchReveal(
                        startMs: 440,
                        child: SizedBox.square(
                          dimension: _height,
                          child: IconButton(
                            key: const Key('grid-next-period'),
                            icon: const Icon(Icons.chevron_right_rounded),
                            tooltip: l10n.gridNextWeek,
                            onPressed: onNext,
                          ),
                        ),
                      ),
                      LaunchReveal(
                        startMs: 460,
                        child: SizedBox.square(
                          dimension: _height,
                          child: AnimatedSwitcher(
                            duration: duration,
                            switchInCurve: Curves.easeOutCubic,
                            layoutBuilder: _switchStack,
                            child: isCurrentPeriod
                                ? const SizedBox.shrink()
                                : IconButton.filledTonal(
                                    key: const Key('grid-today-period'),
                                    icon: const Icon(Icons.today_outlined),
                                    tooltip: l10n.gridBackToThisWeek,
                                    onPressed: onToday,
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
