part of 'grid_week_view.dart';

const _sessionChipRadius = BorderRadius.all(Radius.circular(8));
const _compactSessionChipRadius = BorderRadius.all(Radius.circular(6));
const _sessionChipPadding = EdgeInsets.fromLTRB(6, 5, 6, 5);
const _compactSessionChipPadding = EdgeInsets.fromLTRB(3, 3, 4, 3);

class GridSessionChip extends ConsumerWidget {
  const GridSessionChip({
    super.key,
    required this.session,
    required this.colorScheme,
    required this.l10n,
    required this.isSelected,
    this.compact = false,
    this.previewOnly = false,
    required this.onTap,
    required this.onMenu,
  });
  final CourseSession session;
  final ColorScheme colorScheme;
  final AppLocalizations l10n;
  final bool isSelected;
  final bool compact;
  final bool previewOnly;
  final VoidCallback onTap;
  final void Function(Offset? position) onMenu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:isPast, :isOngoing, :isSoon) = ref.watch(
      currentTimeProvider.select((now) {
        final isPast = isSessionPast(now, session.endAt);
        return (
          isPast: isPast,
          isOngoing: isSessionOngoing(now, session.startAt, session.endAt),
          isSoon: !isPast && isSessionStartingSoon(now, session.startAt),
        );
      }),
    );
    final themeStyle = appThemeStyleOf(context);
    final accent = _gridCourseAccent(context, ref, session);
    final time = '${_time(session.startAt)} - ${_time(session.endAt)}';
    final teachers = session.teachers.join(
      localeListSeparator(Localizations.localeOf(context)),
    );
    final strong = ref.watch(
      strongCourseIdsProvider.select(
        (ids) => ids.valueOrNull?.contains(session.id) ?? false,
      ),
    );
    final (:selectionActive, :selected) = ref.watch(
      gridSelectionProvider.select(
        (selection) => (
          selectionActive: selection.active,
          selected: selection.active
              ? selection.ids.contains(session.id)
              : isSelected,
        ),
      ),
    );
    final framed = selected || (isOngoing && !selectionActive);
    final surface = courseCardSurface(
      accent: accent,
      colorScheme: colorScheme,
      themeStyle: themeStyle,
      highlighted: isOngoing || isSoon,
      isPast: isPast,
    );
    final foreground = isPast
        ? colorScheme.onSurfaceVariant
        : colorScheme.onSurface;
    final radius = compact ? _compactSessionChipRadius : _sessionChipRadius;
    final content = InkWell(
      onTap: onTap,
      borderRadius: radius,
      highlightColor: foreground.withValues(alpha: .10),
      splashFactory: MediaQuery.disableAnimationsOf(context)
          ? NoSplash.splashFactory
          : null,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: compact ? 2 : 4,
            child: ColoredBox(color: isPast ? accent.withAlpha(100) : accent),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) => compact
                  ? _CompactSessionChipContent(
                      session: session,
                      time: time,
                      teachers: teachers,
                      foreground: foreground,
                      availableHeight: constraints.maxHeight,
                      availableWidth: constraints.maxWidth,
                    )
                  : _SessionChipContent(
                      session: session,
                      time: time,
                      teachers: teachers,
                      foreground: foreground,
                      availableHeight: constraints.maxHeight,
                      availableWidth: constraints.maxWidth,
                    ),
            ),
          ),
        ],
      ),
    );
    final hasSecondaryMenu = !selectionActive && !previewOnly;
    final card = GestureDetector(
      onSecondaryTapUp: hasSecondaryMenu
          ? (details) => onMenu(details.globalPosition)
          : null,
      child: Material(
        color: BackgroundPageScope.surface(context, surface),
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: framed ? colorScheme.primary : colorScheme.outlineVariant,
            width: framed ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: strong
            ? Ink(
                decoration: BoxDecoration(
                  gradient: strongGridBackground(
                    accent: accent,
                    surface: surface,
                    extent: ref.watch(
                      scheduleDisplaySettingsProvider.select(
                        (settings) => settings.strongCardGradient,
                      ),
                    ),
                  ),
                ),
                child: content,
              )
            : content,
      ),
    );
    return Semantics(
      button: true,
      selected: selectionActive ? selected : null,
      label:
          '${session.displayName}, $time, ${session.room}, $teachers'
          '${strong ? ', ${WakeText.of(context).strong}' : ''}'
          '${selectionActive && selected ? ', ${GridActionText.of(context).selectedHint}' : ''}',
      child: DesktopSecondaryClickOptOut(
        enabled: hasSecondaryMenu,
        child: previewOnly
            ? card
            : CourseQuickActionGesture(
                session: session,
                enabled: !selectionActive,
                onFallback: () => onMenu(null),
                child: card,
              ),
      ),
    );
  }
}

TextStyle _compactCourseNameStyle(Color? color, bool narrow) => TextStyle(
  color: color,
  fontSize: narrow ? 8.5 : 9.5,
  fontWeight: FontWeight.w700,
  height: 1.12,
);

class _CompactSessionChipContent extends StatelessWidget {
  const _CompactSessionChipContent({
    required this.session,
    required this.time,
    required this.teachers,
    required this.foreground,
    required this.availableHeight,
    required this.availableWidth,
  });

  final CourseSession session;
  final String time;
  final String teachers;
  final Color foreground;
  final double availableHeight;
  final double availableWidth;

  @override
  Widget build(BuildContext context) {
    final narrow = availableWidth < 32;
    final nameStyle = _compactCourseNameStyle(foreground, narrow);
    final detailStyle = TextStyle(
      color: foreground,
      fontSize: narrow ? 7.5 : 8,
      height: 1.08,
    );
    const padding = _compactSessionChipPadding;
    final width = math.max(1.0, availableWidth - padding.horizontal);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    double measure(String text, TextStyle style, int lines) =>
        _textHeight(text, style, width, scaler, direction, maxLines: lines);

    final nameHeight = measure(session.displayName, nameStyle, 1);
    final textHeight = availableHeight - padding.vertical;
    if (textHeight < nameHeight) {
      return const SizedBox.shrink();
    }
    final roomStyle = detailStyle.copyWith(fontWeight: FontWeight.w600);
    final hasRoom = session.room.trim().isNotEmpty;
    final roomHeight = hasRoom ? measure(session.room, roomStyle, 2) : 0.0;
    var remaining = textHeight - nameHeight;
    final showRoom = hasRoom && remaining >= roomHeight;
    if (showRoom) remaining -= roomHeight;
    final timeHeight = narrow ? 0.0 : measure(time, detailStyle, 2);
    final showTime = !narrow && remaining >= timeHeight;
    if (showTime) remaining -= timeHeight;
    final showTeacher =
        !narrow &&
        teachers.isNotEmpty &&
        remaining >= measure(teachers, detailStyle, 1);
    return ClipRect(
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.topLeft,
                child: Text(
                  session.displayName,
                  maxLines: 3,
                  overflow: TextOverflow.fade,
                  softWrap: true,
                  style: nameStyle,
                ),
              ),
            ),
            if (showTime)
              Text(
                time,
                maxLines: 2,
                overflow: TextOverflow.fade,
                style: detailStyle,
              ),
            if (showTeacher)
              Text(
                teachers,
                maxLines: 1,
                overflow: TextOverflow.fade,
                style: detailStyle,
              ),
            if (showRoom)
              Text(
                session.room,
                maxLines: 2,
                overflow: TextOverflow.fade,
                softWrap: true,
                style: roomStyle,
              ),
          ],
        ),
      ),
    );
  }
}

class _SessionChipContent extends StatelessWidget {
  const _SessionChipContent({
    required this.session,
    required this.time,
    required this.teachers,
    required this.foreground,
    required this.availableHeight,
    required this.availableWidth,
  });

  final CourseSession session;
  final String time;
  final String teachers;
  final Color foreground;
  final double availableHeight;
  final double availableWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final nameStyle = theme.textTheme.labelMedium?.copyWith(
      color: foreground,
      fontWeight: FontWeight.w700,
      height: 1.15,
    );
    final detailStyle = theme.textTheme.labelSmall?.copyWith(
      color: foreground,
      height: 1.1,
    );
    const padding = _sessionChipPadding;
    final width = math.max(1.0, availableWidth - padding.horizontal);
    final textHeight = availableHeight - padding.vertical;
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    double measure(String text, TextStyle? style, {int? maxLines}) =>
        _textHeight(text, style, width, scaler, direction, maxLines: maxLines);
    final oneLineHeight = measure(session.displayName, nameStyle, maxLines: 1);
    if (textHeight < oneLineHeight) return const SizedBox.shrink();
    final nameHeight = measure(session.displayName, nameStyle);
    final timeHeight = measure(time, detailStyle);
    var showTeacher = teachers.isNotEmpty;
    var showTime = true;
    var showRoom = session.room.trim().isNotEmpty;
    final roomHeight = showRoom ? measure(session.room, detailStyle) : 0.0;
    final teacherHeight = showTeacher ? measure(teachers, detailStyle) : 0.0;

    double requiredHeight() {
      var height = nameHeight;
      if (showTime) height += 3 + timeHeight;
      if (showRoom) height += 2 + roomHeight;
      if (showTeacher) height += 2 + teacherHeight;
      return height;
    }

    if (requiredHeight() > textHeight) showTeacher = false;
    if (requiredHeight() > textHeight) showTime = false;
    if (requiredHeight() > textHeight) showRoom = false;

    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            session.displayName,
            style: nameStyle,
            maxLines: nameHeight <= textHeight
                ? null
                : math.max(1, (textHeight / oneLineHeight).floor()),
            overflow: nameHeight <= textHeight
                ? TextOverflow.clip
                : TextOverflow.ellipsis,
          ),
          if (showTime) ...[
            const SizedBox(height: 3),
            Text(time, style: detailStyle),
          ],
          if (showRoom) ...[
            const SizedBox(height: 2),
            Text(session.room, style: detailStyle),
          ],
          if (showTeacher) ...[
            const SizedBox(height: 2),
            Text(teachers, style: detailStyle),
          ],
        ],
      ),
    );
  }
}

String _time(DateTime value) =>
    '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
