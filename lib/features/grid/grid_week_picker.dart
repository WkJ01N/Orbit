import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/features/grid/week_calendar_utils.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/grid_builder.dart';

class GridWeekPicker extends ConsumerStatefulWidget {
  const GridWeekPicker({
    super.key,
    required this.weekStart,
    required this.onChanged,
    this.labelOverride,
    this.labelBuilder,
  });

  final DateTime weekStart;
  final ValueChanged<DateTime> onChanged;
  final String? labelOverride;
  final Widget Function(BuildContext context, String label)? labelBuilder;

  @override
  ConsumerState<GridWeekPicker> createState() => _GridWeekPickerState();
}

class _GridWeekPickerState extends ConsumerState<GridWeekPicker> {
  final _gridBuilder = GridBuilder();
  bool _pickerOpen = false;

  Future<void> _openPicker() async {
    if (_pickerOpen) return;
    _pickerOpen = true;
    final firstWeekday = ref.read(weekStartDayProvider);
    final selected = weekStartFor(widget.weekStart, startWeekday: firstWeekday);
    final current = weekStartFor(
      ref.read(currentTimeProvider),
      startWeekday: firstWeekday,
    );
    final sessions = ref.read(sessionsProvider);
    final loadingSessions = ref.read(sessionsProvider.future);
    try {
      final result = await showAdaptiveBottomSheet<DateTime>(
        context: context,
        isScrollControlled: true,
        builder: (context) => FutureBuilder(
          future: loadingSessions,
          initialData: sessions.valueOrNull,
          builder: (context, snapshot) {
            final counts = <DateTime, int>{};
            for (final session in snapshot.data ?? const []) {
              if (!session.visible) continue;
              final start = weekStartFor(
                session.date,
                startWeekday: firstWeekday,
              );
              counts.update(start, (count) => count + 1, ifAbsent: () => 1);
            }
            return _WeekPickerPanel(
              firstWeekday: firstWeekday,
              selectedWeek: selected,
              currentWeek: current,
              counts: counts,
            );
          },
        ),
      );
      if (mounted && result != null) widget.onChanged(result);
    } finally {
      _pickerOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label =
        widget.labelOverride ?? _gridBuilder.formatWeekRange(widget.weekStart);

    return Semantics(
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: _openPicker,
          customBorder: const StadiumBorder(),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child:
                    widget.labelBuilder?.call(context, label) ??
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          label,
                          style: theme.textTheme.titleSmall,
                          maxLines: 1,
                        ),
                        Icon(
                          Icons.arrow_drop_down,
                          size: 20,
                          color: theme.colorScheme.onSurface,
                        ),
                      ],
                    ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WeekPickerPanel extends StatefulWidget {
  const _WeekPickerPanel({
    required this.firstWeekday,
    required this.selectedWeek,
    required this.currentWeek,
    required this.counts,
  });

  final int firstWeekday;
  final DateTime selectedWeek, currentWeek;
  final Map<DateTime, int> counts;

  @override
  State<_WeekPickerPanel> createState() => _WeekPickerPanelState();
}

class _WeekPickerPanelState extends State<_WeekPickerPanel> {
  static const _weekSlots = 6;

  late var _month = DateTime(
    widget.selectedWeek.year,
    widget.selectedWeek.month,
  );

  void _changeYear(int delta) => setState(() {
    _month = DateTime(_month.year + delta, _month.month);
  });

  void _changeMonth(int delta) => setState(() {
    _month = DateTime(_month.year, _month.month + delta);
  });

  static Widget _stackWeeks(Widget? current, List<Widget> outgoing) => Stack(
    fit: StackFit.expand,
    children: [
      for (final list in outgoing)
        IgnorePointer(
          child: ExcludeFocus(child: ExcludeSemantics(child: list)),
        ),
      ?current,
    ],
  );

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final material = MaterialLocalizations.of(context);
    final locale = Localizations.localeOf(context).toString();
    final dates = DateFormat.MMMd(locale);
    final weeks = weeksOverlappingMonth(
      _month.year,
      _month.month,
      startWeekday: widget.firstWeekday,
    );
    final rowExtent = _WeekPickerItem.extent(context);
    final list = ListView.builder(
      key: ValueKey(_month),
      primary: false,
      padding: EdgeInsets.zero,
      itemExtent: rowExtent,
      itemCount: weeks.length,
      itemBuilder: (context, index) {
        final week = weeks[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: _WeekPickerItem.gap),
          child: _WeekPickerItem(
            label: '${dates.format(week)} - ${dates.format(weekEndDate(week))}',
            count: widget.counts[week] ?? 0,
            isSelected: week == widget.selectedWeek,
            isCurrent: week == widget.currentWeek,
            onTap: () => Navigator.pop(context, week),
          ),
        );
      },
    );

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .85,
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          key: const Key('grid-week-picker-panel'),
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 44,
                child: Row(
                  children: [
                    Expanded(
                      child: _PeriodSwitcher(
                        label: material.formatYear(_month),
                        previousTooltip: strings.gridWeekPickerPreviousYear,
                        nextTooltip: strings.gridWeekPickerNextYear,
                        onPrevious: () => _changeYear(-1),
                        onNext: () => _changeYear(1),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _PeriodSwitcher(
                        label: DateFormat.MMM(locale).format(_month),
                        previousTooltip: material.previousMonthTooltip,
                        nextTooltip: material.nextMonthTooltip,
                        onPrevious: () => _changeMonth(-1),
                        onNext: () => _changeMonth(1),
                      ),
                    ),
                  ],
                ),
              ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                  key: const Key('grid-week-picker-this-week'),
                  onPressed: () => Navigator.pop(context, widget.currentWeek),
                  icon: const Icon(Icons.today_outlined),
                  label: Text(strings.gridBackToThisWeek),
                ),
              ),
              // The list reserves six rows even when a month has fewer.
              // Short windows scroll the rows while the month controls stay put.
              Flexible(
                child: SizedBox(
                  key: const Key('grid-week-picker-weeks'),
                  height: rowExtent * _weekSlots,
                  child: MediaQuery.disableAnimationsOf(context)
                      ? list
                      : AnimatedSwitcher(
                          duration: const Duration(milliseconds: 140),
                          switchInCurve: Curves.easeOutCubic,
                          layoutBuilder: _stackWeeks,
                          child: list,
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PeriodSwitcher extends StatelessWidget {
  const _PeriodSwitcher({
    required this.label,
    required this.previousTooltip,
    required this.nextTooltip,
    required this.onPrevious,
    required this.onNext,
  });

  final String label, previousTooltip, nextTooltip;
  final VoidCallback onPrevious, onNext;

  static const _buttonStyle = ButtonStyle(
    fixedSize: WidgetStatePropertyAll(Size.square(40)),
    minimumSize: WidgetStatePropertyAll(Size.square(40)),
    visualDensity: VisualDensity.standard,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      shape: const StadiumBorder(),
      child: Row(
        children: [
          IconButton(
            style: _buttonStyle,
            icon: const Icon(Icons.chevron_left_rounded),
            tooltip: previousTooltip,
            onPressed: onPrevious,
          ),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label, style: theme.textTheme.titleSmall),
            ),
          ),
          IconButton(
            style: _buttonStyle,
            icon: const Icon(Icons.chevron_right_rounded),
            tooltip: nextTooltip,
            onPressed: onNext,
          ),
        ],
      ),
    );
  }
}

class _WeekPickerItem extends StatelessWidget {
  const _WeekPickerItem({
    required this.label,
    required this.count,
    required this.isSelected,
    required this.isCurrent,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool isSelected, isCurrent;
  final VoidCallback onTap;

  static const _shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(12)),
  );
  static const gap = 4.0;
  static const _padding = EdgeInsets.symmetric(horizontal: 12, vertical: 8);
  static const _labelHeight = 1.35;
  static const _metadataHeight = 1.25;
  static const _metadataGap = 2.0;
  static const _badgePadding = EdgeInsets.symmetric(horizontal: 8, vertical: 2);
  static const _metadataRunSpacing = 4.0;

  static double extent(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    final label = scaler.scale(text.bodyMedium?.fontSize ?? 14) * _labelHeight;
    final metadata =
        math.max(
          scaler.scale(text.bodySmall?.fontSize ?? 12),
          scaler.scale(text.labelSmall?.fontSize ?? 11),
        ) *
        _metadataHeight;
    // Both badges can occupy their own lines at large text sizes.
    return (gap +
            _padding.vertical +
            label +
            _metadataGap +
            2 * metadata +
            _badgePadding.vertical +
            _metadataRunSpacing)
        .ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = AppLocalizations.of(context)!;
    final foreground = isSelected
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    final hasSessions = count > 0;

    return Semantics(
      button: true,
      selected: isSelected,
      child: Material(
        color: isSelected ? scheme.primaryContainer : Colors.transparent,
        shape: _shape,
        child: InkWell(
          customBorder: _shape,
          onTap: onTap,
          child: Padding(
            padding: _padding,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: foreground,
                          fontWeight: hasSessions ? FontWeight.w600 : null,
                          height: _labelHeight,
                        ),
                      ),
                      if (isCurrent || hasSessions)
                        Padding(
                          padding: const EdgeInsets.only(top: _metadataGap),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: _metadataRunSpacing,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (isCurrent)
                                DecoratedBox(
                                  decoration: ShapeDecoration(
                                    color: scheme.secondaryContainer,
                                    shape: const StadiumBorder(),
                                  ),
                                  child: Padding(
                                    padding: _badgePadding,
                                    child: Text(
                                      strings.gridThisWeek,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: scheme.onSecondaryContainer,
                                            height: _metadataHeight,
                                          ),
                                    ),
                                  ),
                                ),
                              if (hasSessions)
                                Text(
                                  strings.sessionCount(count),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: isSelected
                                        ? foreground
                                        : scheme.onSurfaceVariant,
                                    height: _metadataHeight,
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                if (isSelected) ...[
                  const SizedBox(width: 8),
                  Icon(Icons.check, size: 18, color: foreground),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
