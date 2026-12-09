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
  static const _buttonSize = 38.0;
  static const _buttonStyle = ButtonStyle(
    fixedSize: WidgetStatePropertyAll(Size.square(_buttonSize)),
    minimumSize: WidgetStatePropertyAll(Size.square(_buttonSize)),
    padding: WidgetStatePropertyAll(EdgeInsets.zero),
    shape: WidgetStatePropertyAll(CircleBorder()),
    visualDensity: VisualDensity.compact,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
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
    final returnColor = isCurrentPeriod
        ? colors.onSurfaceVariant.withValues(alpha: 0.35)
        : colors.primary;

    return BackgroundRegion(
      region: BackgroundRegionId.week,
      child: ClipRect(
        child: Container(
          key: const Key('grid-date-toolbar'),
          height: _height,
          color: BackgroundPageScope.color(
            context,
            BackgroundRegionId.week,
            colors.surface,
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
                        // Balance the trailing Today control without adding
                        // another focus stop or moving the centered label.
                        const SizedBox(width: _buttonSize),
                        LaunchReveal(
                          startMs: 400,
                          child: _button(
                            key: const Key('grid-previous-period'),
                            icon: Icons.chevron_left_rounded,
                            tooltip: l10n.gridPrevWeek,
                            onPressed: onPrevious,
                          ),
                        ),
                        Expanded(
                          child: LaunchReveal(
                            startMs: 420,
                            child: Center(
                              child: Semantics(
                                label: isCurrentPeriod
                                    ? l10n.gridThisWeek
                                    : null,
                                child: GridWeekPicker(
                                  weekStart: weekStart,
                                  labelOverride: range,
                                  onChanged: onSelectWeek,
                                  labelBuilder: (context, label) => Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _ScheduleDateLabel(
                                        firstDate: first,
                                        label: label,
                                        current: isCurrentPeriod,
                                        reduceMotion: reduceMotion,
                                      ),
                                      Icon(
                                        Icons.arrow_drop_down,
                                        size: 20,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        LaunchReveal(
                          startMs: 440,
                          child: _button(
                            key: const Key('grid-next-period'),
                            icon: Icons.chevron_right_rounded,
                            tooltip: l10n.gridNextWeek,
                            onPressed: onNext,
                          ),
                        ),
                        LaunchReveal(
                          startMs: 460,
                          child: TweenAnimationBuilder<Color?>(
                            tween: ColorTween(end: returnColor),
                            duration: reduceMotion
                                ? Duration.zero
                                : const Duration(milliseconds: 160),
                            curve: Curves.easeOutCubic,
                            builder: (context, color, _) => _button(
                              key: const Key('grid-today-period'),
                              icon: Icons.today_outlined,
                              color: color,
                              tooltip: isCurrentPeriod
                                  ? l10n.gridThisWeek
                                  : l10n.gridBackToThisWeek,
                              onPressed: isCurrentPeriod ? null : onToday,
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
      ),
    );
  }

  Widget _button({
    required Key key,
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    Color? color,
  }) => IconButton(
    key: key,
    icon: Icon(icon, color: color),
    tooltip: tooltip,
    onPressed: onPressed,
    padding: EdgeInsets.zero,
    splashRadius: 17,
    style: reduceMotion
        ? _buttonStyle.copyWith(splashFactory: NoSplash.splashFactory)
        : _buttonStyle,
  );
}

class _ScheduleDateLabel extends StatefulWidget {
  const _ScheduleDateLabel({
    required this.firstDate,
    required this.label,
    required this.current,
    required this.reduceMotion,
  });

  final DateTime firstDate;
  final String label;
  final bool current;
  final bool reduceMotion;

  @override
  State<_ScheduleDateLabel> createState() => _ScheduleDateLabelState();
}

class _ScheduleDateLabelState extends State<_ScheduleDateLabel> {
  double _direction = 1;

  @override
  void didUpdateWidget(_ScheduleDateLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.firstDate != oldWidget.firstDate) {
      _direction = widget.firstDate.isBefore(oldWidget.firstDate) ? -1 : 1;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final key = ValueKey((widget.firstDate, widget.label));
    final text = Text(
      widget.label,
      key: key,
      maxLines: 1,
      style: theme.textTheme.titleSmall?.copyWith(
        color: widget.current
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurface,
        fontWeight: widget.current ? FontWeight.w600 : FontWeight.normal,
      ),
    );
    if (widget.reduceMotion) return text;
    return AnimatedSwitcher(
      key: const Key('grid-date-label-switcher'),
      duration: const Duration(milliseconds: 160),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeOutCubic,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.center,
        children: [
          for (final child in previous) ExcludeSemantics(child: child),
          ?current,
        ],
      ),
      transitionBuilder: (child, animation) {
        final offset = child.key == key ? _direction * .08 : -_direction * .08;
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            textDirection: Directionality.of(context),
            position: animation.drive(
              Tween(begin: Offset(offset, 0), end: Offset.zero),
            ),
            child: child,
          ),
        );
      },
      child: text,
    );
  }
}
