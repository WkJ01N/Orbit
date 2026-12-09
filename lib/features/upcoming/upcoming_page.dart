import 'package:flutter/foundation.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/features/reminder/strong_badge.dart';
import 'package:orbit/providers/course_color_providers.dart';
import 'dart:async';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/models/orbit_feature_text.dart';

import 'package:flutter/material.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/accent_card.dart';
import 'package:orbit/core/widgets/empty_state.dart';
import 'package:orbit/core/widgets/error_state.dart';
import 'package:orbit/core/widgets/section_header.dart';
import 'package:orbit/core/widgets/skeleton_box.dart';
import 'package:orbit/features/search/session_search_page.dart';
import 'package:orbit/features/deadline/deadline_ui.dart';
import 'package:orbit/features/deadline/moodle_sync_feedback.dart';
import 'package:orbit/features/session/session_action_menu.dart';
import 'package:orbit/features/session/session_add_action.dart';
import 'package:orbit/features/session/session_countdown.dart';
import 'package:orbit/features/session/session_countdown_label.dart';
import 'package:orbit/features/session/session_detail_sheet.dart';
import 'package:orbit/features/upcoming/upcoming_scroll_to_top.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/course_icon_catalog.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/deadline_text.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/course_color_utils.dart';
import 'package:orbit/services/wemust_timetable_client.dart';

enum SessionGroupKind { today, tomorrow, thisWeek, later }

class UpcomingPage extends ConsumerStatefulWidget {
  const UpcomingPage({super.key, this.showBackButton = false});
  final bool showBackButton;
  @override
  ConsumerState<UpcomingPage> createState() => _UpcomingPageState();
}

class _UpcomingPageState extends ConsumerState<UpcomingPage> {
  List<CourseSession>? _lastSessions;
  List<Deadline> _lastDeadlines = [];
  Future<void>? _refreshing;
  bool _syncingMoodle = false;
  Timer? _entryRefresh;
  List<CourseSession>? _groupSource;
  List<_SessionGroup> _groups = const [];
  DateTime? _groupDay;

  @override
  void dispose() {
    _entryRefresh?.cancel();
    super.dispose();
  }

  List<_SessionGroup> _cachedGroups(List<CourseSession> sessions) {
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    if (!identical(_groupSource, sessions) || _groupDay != day) {
      _groups = _groupSessions(sessions);
      _groupSource = sessions;
      _groupDay = day;
    }
    return _groups;
  }

  Future<void> _refresh() =>
      _refreshing ??= _refreshData().whenComplete(() => _refreshing = null);
  Future<void> _refreshData() async {
    try {
      await Future.wait([
        ref.refresh(upcomingSessionsProvider.future),
        ref.refresh(deadlinesProvider.future),
      ]);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(
            content: PageModule(
              child: Text(OrbitFeatureText.of(context).refreshFailed),
            ),
          ),
        );
      }
    }
  }

  Future<void> _syncMoodle() async {
    final before = ref.read(wemustSyncProvider).valueOrNull;
    if (_syncingMoodle ||
        before == null ||
        !before.isSignedIn ||
        !before.settings.moodleSyncEnabled ||
        before.isSyncing ||
        before.isMoodleSyncing) {
      return;
    }

    setState(() => _syncingMoodle = true);
    WemustAuthErrorCode? errorCode;
    try {
      await ref.read(wemustSyncProvider.notifier).syncMoodleOnly(manual: true);
    } on WemustClientException catch (error) {
      errorCode = error.code;
    } catch (_) {
      errorCode = WemustAuthErrorCode.unexpectedResponse;
    } finally {
      if (mounted) setState(() => _syncingMoodle = false);
    }
    if (!mounted) return;

    final after = ref.read(wemustSyncProvider).valueOrNull;
    final failure = after?.moodleLastError;
    if (failure != null && !identical(failure, before.moodleLastError)) {
      errorCode = failure.code;
    }
    final summary = after?.settings.moodleLastSummary;
    final l10n = AppLocalizations.of(context)!;
    final String message;
    if (errorCode != null) {
      message = moodleSyncErrorMessage(l10n, errorCode);
    } else if (summary != null &&
        !identical(summary, before.settings.moodleLastSummary)) {
      // The notifier refreshes deadlinesProvider before completing the sync.
      message = moodleSyncResultMessage(l10n, summary);
    } else {
      return;
    }
    ScaffoldMessenger.of(context).showAppSnackBar(
      SnackBar(content: PageModule(child: Text(message))),
      isError: errorCode != null,
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(appNavIndexProvider, (old, next) {
      _entryRefresh?.cancel();
      if (next == AppTab.upcoming.index && old != next) {
        // Keep database results and grouping out of the 260ms tab transition.
        _entryRefresh = Timer(const Duration(milliseconds: 280), () {
          if (mounted &&
              ref.read(appNavIndexProvider) == AppTab.upcoming.index) {
            unawaited(_refresh());
          }
        });
      }
    });
    final l10n = AppLocalizations.of(context)!;
    final upcomingAsync = ref.watch(upcomingSessionsProvider);
    final ddlAsync = ref.watch(deadlinesProvider);
    final moodleBusy = ref.watch(
      wemustSyncProvider.select((value) {
        final sync = value.valueOrNull;
        if (sync == null ||
            !sync.isSignedIn ||
            !sync.settings.moodleSyncEnabled) {
          return null;
        }
        return sync.isSyncing || sync.isMoodleSyncing;
      }),
    );
    final syncingMoodle = _syncingMoodle || moodleBusy == true;
    if (ddlAsync.hasValue && !ddlAsync.hasError) {
      _lastDeadlines = ddlAsync.value!;
    }
    final deadlines = _lastDeadlines;
    if (upcomingAsync.hasValue && !upcomingAsync.hasError) {
      _lastSessions = upcomingAsync.value!;
    }
    Widget list(List<CourseSession> sessions) {
      if (sessions.isEmpty && deadlines.isEmpty) {
        return RefreshIndicator(
          onRefresh: _refresh,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: const [
              SliverFillRemaining(hasScrollBody: false, child: _EmptyState()),
            ],
          ),
        );
      }
      return _UpcomingList(
        position: ref.watch(scheduleDisplaySettingsProvider).backToTopPosition,
        active:
            widget.showBackButton ||
            ref.watch(appNavIndexProvider) == AppTab.upcoming.index,
        groups: _cachedGroups(sessions),
        deadlines: deadlines,
        clock: ref.watch(currentTimeClockProvider),
        onRefresh: _refresh,
      );
    }

    return Scaffold(
      appBar: BackgroundAppBar(
        child: AppBar(
          leading: widget.showBackButton
              ? const BackButton()
              : upcomingAsync.hasValue
              ? PageModule(
                  child: IconButton(
                    key: const Key('upcoming-add-session'),
                    icon: const Icon(Icons.add, size: 21),
                    tooltip: l10n.addSession,
                    onPressed: () => showSessionAddAction(context),
                  ),
                )
              : null,
          title: PageModule(
            child: Text(
              l10n.upcomingTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          actions: [
            if (moodleBusy != null)
              PageModule(
                child: IconButton(
                  key: const Key('upcoming-moodle-sync'),
                  tooltip: syncingMoodle
                      ? l10n.moodleSyncInProgress
                      : l10n.moodleSyncTitle,
                  icon: syncingMoodle
                      ? ExcludeSemantics(
                          child: SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              value: MediaQuery.disableAnimationsOf(context)
                                  ? .7
                                  : null,
                            ),
                          ),
                        )
                      : const Icon(Icons.cloud_sync_outlined),
                  onPressed: syncingMoodle ? null : _syncMoodle,
                ),
              ),
            PageModule(
              child: IconButton(
                tooltip: OrbitFeatureText.of(context).refresh,
                icon: const Icon(Icons.refresh),
                onPressed: _refresh,
              ),
            ),
            PageModule(
              child: IconButton(
                icon: const Icon(Icons.search),
                tooltip: l10n.searchSessions,
                onPressed: () => SessionSearchPage.show(context),
              ),
            ),
          ],
        ),
      ),
      body: BackgroundRegion(
        region: BackgroundRegionId.content,
        child: _lastSessions != null
            ? list(_lastSessions!)
            : upcomingAsync.when(
                data: (sessions) {
                  return list(sessions);
                },
                loading: () => const _UpcomingSkeleton(),
                error: (error, _) => PageModule(
                  child: ErrorState(
                    message: l10n.upcomingLoadFailed('$error'),
                    retryLabel: l10n.actionRetry,
                    onRetry: () => ref.invalidate(upcomingSessionsProvider),
                  ),
                ),
              ),
      ),
    );
  }

  List<_SessionGroup> _groupSessions(List<CourseSession> sessions) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    final weekEnd = today.add(Duration(days: 7 - today.weekday));

    final dateKeys = <int, int>{};
    int dateKey(DateTime date) => dateKeys.putIfAbsent(
      date.millisecondsSinceEpoch,
      () => date.year * 10000 + date.month * 100 + date.day,
    );
    final todayKey = dateKey(today),
        tomorrowKey = dateKey(tomorrow),
        weekEndKey = dateKey(weekEnd);
    final groups = <SessionGroupKind, List<CourseSession>>{};
    final laterLabelDate = weekEnd.add(const Duration(days: 1));

    for (final session in sessions) {
      final sessionDate = dateKey(session.date);
      final SessionGroupKind kind;
      if (sessionDate == todayKey) {
        kind = SessionGroupKind.today;
      } else if (sessionDate == tomorrowKey) {
        kind = SessionGroupKind.tomorrow;
      } else if (sessionDate <= weekEndKey) {
        kind = SessionGroupKind.thisWeek;
      } else {
        kind = SessionGroupKind.later;
      }
      groups.putIfAbsent(kind, () => []).add(session);
    }

    const order = [
      SessionGroupKind.today,
      SessionGroupKind.tomorrow,
      SessionGroupKind.thisWeek,
      SessionGroupKind.later,
    ];
    final result = <_SessionGroup>[];
    for (final kind in order) {
      final list = groups[kind];
      if (list != null) {
        result.add(
          _SessionGroup(
            kind: kind,
            laterDate: kind == SessionGroupKind.later ? laterLabelDate : null,
            sessions: list,
          ),
        );
        groups.remove(kind);
      }
    }
    return result;
  }
}

// ---------------------------------------------------------------------------
// Data model
// ---------------------------------------------------------------------------

class _SessionGroup {
  const _SessionGroup({
    required this.kind,
    required this.sessions,
    this.laterDate,
  });

  final SessionGroupKind kind;
  final DateTime? laterDate;
  final List<CourseSession> sessions;
}

// ---------------------------------------------------------------------------
// Flat list items (header vs. session card)
// ---------------------------------------------------------------------------

sealed class _FlatItem {}

class _HeaderItem extends _FlatItem {
  _HeaderItem(this.label);
  final String label;
}

class _SessionItem extends _FlatItem {
  _SessionItem(this.session);
  final CourseSession session;
}

class _WeekHeaderItem extends _FlatItem {
  _WeekHeaderItem(this.monday);
  final DateTime monday;
}

class _DeadlineItem extends _FlatItem {
  _DeadlineItem(this.deadline);
  final Deadline deadline;
}

class _CompletedDeadlineGroup extends _FlatItem {
  _CompletedDeadlineGroup(this.deadlines);
  final List<Deadline> deadlines;
}

// ---------------------------------------------------------------------------
// Lazy agenda with a per-minute time refresh
// ---------------------------------------------------------------------------

class _UpcomingList extends StatefulWidget {
  const _UpcomingList({
    required this.position,
    required this.active,
    required this.groups,
    required this.deadlines,
    required this.clock,
    required this.onRefresh,
  });
  final Future<void> Function() onRefresh;

  final BackToTopPosition position;
  final bool active;
  final List<_SessionGroup> groups;
  final List<Deadline> deadlines;
  final DateTime Function() clock;

  @override
  State<_UpcomingList> createState() => _UpcomingListState();
}

class _UpcomingListState extends State<_UpcomingList>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _foreground = true;
  late DateTime _now;
  List<_SessionGroup>? _flatGroups;
  List<Deadline>? _flatDeadlines;
  String? _flatLocale;
  List<_FlatItem> _items = const [];
  List<_FlatItem> _courseItems = const [];
  List<_FlatItem> _deadlineItems = const [];
  bool _completedExpanded = false;

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    if (widget.active && _foreground) {
      final previous = _now;
      _now = widget.clock();
      if (previous.year != _now.year ||
          previous.month != _now.month ||
          previous.day != _now.day) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.active && _foreground) {
            unawaited(widget.onRefresh());
          }
        });
      }
      _timer = Timer.periodic(const Duration(minutes: 1), (_) {
        if (!mounted) return;
        final previous = _now;
        setState(() => _now = widget.clock());
        if (previous.year != _now.year ||
            previous.month != _now.month ||
            previous.day != _now.day) {
          unawaited(widget.onRefresh());
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground == foreground) return;
    _foreground = foreground;
    _syncTimer();
    if (foreground && widget.active && mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_UpcomingList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clock != widget.clock) _now = widget.clock();
    if (oldWidget.active != widget.active) _syncTimer();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _now = widget.clock();
    _syncTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  String _groupLabel(AppLocalizations l10n, _SessionGroup group) {
    switch (group.kind) {
      case SessionGroupKind.today:
        return l10n.groupToday;
      case SessionGroupKind.tomorrow:
        return l10n.groupTomorrow;
      case SessionGroupKind.thisWeek:
        return l10n.groupThisWeek;
      case SessionGroupKind.later:
        final date = group.laterDate ?? DateTime.now();
        return l10n.groupLater(DateFormat('M/d').format(date));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final locale = Localizations.localeOf(context).toString();

    final courseChanged =
        !identical(_flatGroups, widget.groups) || _flatLocale != locale;
    final deadlineChanged =
        !listEquals(_flatDeadlines, widget.deadlines) || _flatLocale != locale;
    if (courseChanged) {
      final items = <_FlatItem>[];
      final seenWeeks = <int>{};
      final weeksByDate = <int, ({int key, DateTime monday})>{};
      for (final group in widget.groups) {
        items.add(_HeaderItem(_groupLabel(l10n, group)));
        for (final session in group.sessions) {
          final date = session.date;
          final week = weeksByDate.putIfAbsent(date.millisecondsSinceEpoch, () {
            final mondayDay = date.day - (date.weekday - 1);
            return (
              key: DateTime.utc(
                date.year,
                date.month,
                mondayDay,
              ).millisecondsSinceEpoch,
              monday: DateTime(date.year, date.month, mondayDay),
            );
          });
          if (seenWeeks.add(week.key)) items.add(_WeekHeaderItem(week.monday));
          items.add(_SessionItem(session));
        }
      }

      _courseItems = items;
    }
    if (deadlineChanged) {
      final items = <_FlatItem>[];
      if (widget.deadlines.isNotEmpty) {
        items.add(_HeaderItem(DeadlineText.of(context).ddl));
        for (final deadline in widget.deadlines.where((d) => !d.completed)) {
          items.add(_DeadlineItem(deadline));
        }
        final completed = widget.deadlines.where((d) => d.completed).toList();
        if (completed.isNotEmpty) {
          items.add(_CompletedDeadlineGroup(completed));
        } else {
          _completedExpanded = false;
        }
      } else {
        _completedExpanded = false;
      }
      _deadlineItems = items;
    }
    if (courseChanged || deadlineChanged) {
      _items = [..._deadlineItems, ..._courseItems];
      _flatGroups = widget.groups;
      _flatDeadlines = widget.deadlines;
      _flatLocale = locale;
    }
    final items = _items;

    return UpcomingScrollToTop(
      position: widget.position,
      active: widget.active,
      onRefresh: widget.onRefresh,
      sliver: SliverList.builder(
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          return switch (item) {
            _HeaderItem(:final label) => PageModule(
              child: SectionHeader(title: label),
            ),
            _WeekHeaderItem(:final monday) => _WeekMarker(
              monday: monday,
              label: l10n.upcomingWeekMonday(
                DateFormat.yMd(locale).format(monday),
              ),
            ),
            _SessionItem(:final session) => _SessionCard(
              key: ValueKey('upcoming-session-${session.id}'),
              session: session,
              now: _now,
            ),
            _DeadlineItem(:final deadline) => _UpcomingDeadlineCard(
              key: ValueKey('upcoming-deadline-${deadline.id}'),
              deadline: deadline,
              now: _now,
            ),
            _CompletedDeadlineGroup(:final deadlines) => _CompletedDeadlines(
              deadlines: deadlines,
              now: _now,
              expanded: _completedExpanded,
              onToggle: () =>
                  setState(() => _completedExpanded = !_completedExpanded),
            ),
          };
        },
      ),
    );
  }
}

class _CompletedDeadlines extends StatelessWidget {
  const _CompletedDeadlines({
    required this.deadlines,
    required this.now,
    required this.expanded,
    required this.onToggle,
  });

  final List<Deadline> deadlines;
  final DateTime now;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200);
    final body = expanded
        ? Column(
            children: [
              for (final deadline in deadlines)
                _UpcomingDeadlineCard(
                  key: ValueKey('upcoming-deadline-${deadline.id}'),
                  deadline: deadline,
                  now: now,
                ),
            ],
          )
        : const SizedBox.shrink();
    return Column(
      children: [
        Semantics(
          expanded: expanded,
          child: ListTile(
            key: const Key('upcoming-completed-deadlines'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            title: Text(
              DeadlineText.of(context).completedCount(deadlines.length),
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            trailing: AnimatedRotation(
              turns: expanded ? .5 : 0,
              duration: duration,
              curve: Curves.easeOutCubic,
              child: const Icon(Icons.keyboard_arrow_down_rounded),
            ),
            onTap: onToggle,
          ),
        ),
        if (duration == Duration.zero)
          body
        else
          AnimatedSize(
            alignment: Alignment.topCenter,
            duration: duration,
            curve: Curves.easeOutCubic,
            child: body,
          ),
      ],
    );
  }
}

final _deadlineCoursesProvider = Provider<Map<String, CourseSession>>((ref) {
  final sessions = ref.watch(sessionsProvider).valueOrNull ?? const [];
  final courses = <String, CourseSession>{};
  for (final session in sessions) {
    if (session.isExam || session.deletedAt != null) continue;
    final key = deadlineCourseKey(session);
    final previous = courses[key];
    if (previous == null || session.startAt.isAfter(previous.startAt)) {
      courses[key] = session;
    }
  }
  return courses;
});

Color _courseAccent(
  BuildContext context,
  WidgetRef ref,
  CourseSession session,
) {
  final themeStyle = appThemeStyleOf(context);
  final multi = ref.watch(multicolorSettingsProvider);
  final key = courseColorKey(session);
  return resolvedCourseColor(
    palette: multi.enabled ? multi.palette : const [],
    session: session,
    automaticColorId: themeStyle == AppThemeStyle.colorful
        ? ref.watch(
            resolvedAutomaticCourseColorIdsProvider,
          )[automaticCourseColorKey(session)]
        : null,
    colorScheme: Theme.of(context).colorScheme,
    themeStyle: themeStyle,
    override: ref.watch(
      courseColorOverridesProvider.select((overrides) => overrides[key]),
    ),
  );
}

class _UpcomingDeadlineCard extends ConsumerWidget {
  const _UpcomingDeadlineCard({
    super.key,
    required this.deadline,
    required this.now,
  });

  final Deadline deadline;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = deadline.courseKey;
    final course = key == null
        ? null
        : ref.watch(_deadlineCoursesProvider)[key];
    return DeadlineCard(
      deadline: deadline,
      now: now,
      courseAccent: course == null ? null : _courseAccent(context, ref, course),
    );
  }
}

class _WeekMarker extends StatelessWidget {
  const _WeekMarker({required this.label, required this.monday});

  final String label;
  final DateTime monday;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PageModule(
      child: Padding(
        key: Key(
          'upcoming-week-marker-${monday.year}-${monday.month}-${monday.day}',
        ),
        padding: const EdgeInsets.fromLTRB(20, 8, 16, 2),
        child: Row(
          children: [
            Icon(
              Icons.calendar_view_week_outlined,
              size: 16,
              color: colors.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Session card — no IntrinsicHeight; left colour bar has a fixed height
// ---------------------------------------------------------------------------

class _SessionCard extends ConsumerWidget {
  const _SessionCard({super.key, required this.session, required this.now});

  final CourseSession session;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final displaySettings = ref.watch(scheduleDisplaySettingsProvider);
    final accent = _courseAccent(context, ref, session);
    final iconId = ref.watch(
      courseIconOverridesProvider.select(
        (overrides) => overrides[courseColorKey(session)],
      ),
    );
    final icon = isKnownCourseIconId(iconId)
        ? courseIconDataForId(iconId)
        : session.isExam
        ? Icons.quiz_outlined
        : Icons.school_outlined;
    final isPast = isSessionPast(now, session.endAt);
    final startLabel = session.startAt;
    final endLabel = session.endAt;
    final time =
        '${startLabel.hour.toString().padLeft(2, '0')}:${startLabel.minute.toString().padLeft(2, '0')}'
        ' – ${endLabel.hour.toString().padLeft(2, '0')}:${endLabel.minute.toString().padLeft(2, '0')}';
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final dateLabel = displaySettings.showUpcomingCourseDate
        ? Text(
            _upcomingDateLabel(
              context,
              session,
              displaySettings.upcomingDateDisplay,
            ),
            key: Key('upcoming-course-date-${session.id}'),
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          )
        : null;
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          session.displayName,
          style: theme.textTheme.titleSmall?.copyWith(
            color: isPast ? colors.onSurfaceVariant : null,
            decoration: isPast ? TextDecoration.lineThrough : null,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 4),
        Text(
          session.room.isEmpty ? time : '$time · ${session.room}',
          style: secondary,
        ),
        StrongCourseBadge(session: session),
        if (session.teachers.isNotEmpty)
          Text(
            session.teachers.join(
              localeListSeparator(Localizations.localeOf(context)),
            ),
            style: secondary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
      ],
    );

    return AccentCard(
      accent: isPast ? colors.outlineVariant : accent,
      surface: courseCardSurface(
        accent: accent,
        colorScheme: colors,
        themeStyle: appThemeStyleOf(context),
        highlighted: shouldHighlightUpcomingCard(now, session),
        isPast: isPast,
      ),
      onLongPress: () =>
          SessionActionMenu.show(context: context, ref: ref, session: session),
      onSecondaryTapDown: (details) => SessionActionMenu.show(
        context: context,
        ref: ref,
        session: session,
        position: details.globalPosition,
      ),
      onTap: () => SessionDetailSheet.show(context, session),
      child: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: Color.alphaBlend(
                accent.withValues(alpha: .16),
                colors.surfaceContainerHigh,
              ),
              borderRadius: const BorderRadius.all(Radius.circular(10)),
            ),
            child: SizedBox.square(
              dimension: 34,
              child: Icon(
                icon,
                key: Key('upcoming-course-icon-${session.id}'),
                color: colors.onSurface,
                size: 20,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final countdown = SessionCountdownLabel(
                  session: session,
                  now: now,
                  centered: true,
                );
                if (constraints.maxWidth < 260) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      details,
                      if (dateLabel != null || !isPast) ...[
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [?dateLabel, if (!isPast) countdown],
                        ),
                      ],
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: details),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 112,
                      child: Column(
                        children: [
                          ?dateLabel,
                          if (dateLabel != null && !isPast)
                            const SizedBox(height: 4),
                          countdown,
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

String _upcomingDateLabel(
  BuildContext context,
  CourseSession session,
  UpcomingDateDisplay display,
) {
  final l10n = AppLocalizations.of(context)!;
  final locale = Localizations.localeOf(context).toString();
  final date = DateFormat.Md(locale).format(session.date);
  final weekday = weekdayLabel(l10n, session.date.weekday);
  return switch (display) {
    UpcomingDateDisplay.dateAndWeekday => '$date $weekday',
    UpcomingDateDisplay.dateOnly => date,
    UpcomingDateDisplay.weekdayOnly => weekday,
  };
}

// ---------------------------------------------------------------------------
// Empty state
// ---------------------------------------------------------------------------

class _EmptyState extends ConsumerWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return PageModule(
      child: EmptyState(
        icon: Icons.check_circle_outline,
        title: l10n.upcomingEmptyTitle,
        subtitle: l10n.upcomingEmptySubtitle,
        action: OutlinedButton(
          onPressed: () => navigateToAppTab(ref, AppTab.grid, context: context),
          child: Text(l10n.upcomingGoToGrid),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Skeleton loading screen
// ---------------------------------------------------------------------------

class _UpcomingSkeleton extends StatelessWidget {
  const _UpcomingSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      physics: const NeverScrollableScrollPhysics(),
      children: [
        _SkeletonSection(cardCount: 3),
        _SkeletonSection(cardCount: 2),
      ],
    );
  }
}

class _SkeletonSection extends StatelessWidget {
  const _SkeletonSection({required this.cardCount});

  final int cardCount;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: SkeletonBox(height: 14, width: 80, radius: 4),
        ),
        for (var i = 0; i < cardCount; i++)
          PageModule(
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    SkeletonBox(width: 4, height: 52, radius: 2),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SkeletonBox(height: 14, radius: 4),
                          const SizedBox(height: 8),
                          SkeletonBox(height: 12, width: 160, radius: 4),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    SkeletonBox(width: 60, height: 32, radius: 8),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
