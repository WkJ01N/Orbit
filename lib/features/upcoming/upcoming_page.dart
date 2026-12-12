import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:orbit/core/formatters/date_time_formatters.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/features/reminder/strong_badge.dart';
import 'package:orbit/providers/course_color_providers.dart';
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
import 'package:orbit/core/widgets/empty_state.dart';
import 'package:orbit/core/widgets/error_state.dart';
import 'package:orbit/core/widgets/orbit_scroll_behavior.dart';
import 'package:orbit/core/widgets/section_header.dart';
import 'package:orbit/core/widgets/skeleton_box.dart';
import 'package:orbit/features/search/session_search_page.dart';
import 'package:orbit/features/deadline/deadline_ui.dart';
import 'package:orbit/features/deadline/moodle_deadline_notices.dart';
import 'package:orbit/features/deadline/moodle_sync_feedback.dart';
import 'package:orbit/features/session/session_action_menu.dart';
import 'package:orbit/features/session/session_add_action.dart';
import 'package:orbit/features/session/session_countdown.dart';
import 'package:orbit/features/session/session_detail_sheet.dart';
import 'package:orbit/features/session/wemust_active_checkin_banner.dart';
import 'package:orbit/features/session/wemust_attendance_widgets.dart';
import 'package:orbit/features/upcoming/upcoming_scroll_to_top.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/course_icon_catalog.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/deadline_text.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/wemust_attendance_providers.dart';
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
  Future<void>? _pullRefreshing;
  Timer? _entryRefresh;
  List<CourseSession>? _groupSource;
  List<_SessionGroup> _groups = const [];
  DateTime? _groupDay;

  @override
  void initState() {
    super.initState();
    // The empty agenda also supports pull refresh. Start both asynchronous
    // loads here, before a gesture can read the default refresh action.
    ref.read(wemustSyncProvider);
    ref.read(scheduleDisplaySettingsProvider);
  }

  @override
  void dispose() {
    _entryRefresh?.cancel();
    super.dispose();
  }

  List<_SessionGroup> _cachedGroups(
    List<CourseSession> sessions,
    DateTime now,
  ) {
    if (!identical(_groupSource, sessions) ||
        !DateUtils.isSameDay(_groupDay, now)) {
      final day = DateUtils.dateOnly(now);
      _groups = _groupSessions(sessions, day);
      _groupSource = sessions;
      _groupDay = day;
    }
    return _groups;
  }

  Future<void> _refresh() =>
      _refreshing ??= _refreshData().whenComplete(() => _refreshing = null);

  Future<void> _pullRefresh() => _pullRefreshing ??= _refreshFromGesture()
      .whenComplete(() => _pullRefreshing = null);

  Future<void> _refreshFromGesture() async {
    await Future.wait([_refreshAgenda(), _refreshAttendance()]);
  }

  Future<void> _refreshAttendance() async {
    if (!ref.read(wemustAttendanceProvider).isMonitoring) return;
    final monitor = ref.read(wemustAttendanceProvider.notifier);
    await monitor.refreshGlobal();
    // Reuse the live read and the TTL for classes that already ended.
    if (mounted) await monitor.refreshTodayAttendances();
  }

  Future<void> _refreshAgenda() async {
    await _refresh();
    if (!mounted) return;
    var action = ref
        .read(scheduleDisplaySettingsProvider)
        .upcomingPullRefreshAction;
    if (action == UpcomingPullRefreshAction.refreshOnly) return;

    final sync = ref.read(wemustSyncProvider).valueOrNull;
    if (sync == null || !sync.isSignedIn || !sync.settings.moodleSyncEnabled) {
      return;
    }
    if (action == UpcomingPullRefreshAction.ask) {
      final l10n = AppLocalizations.of(context)!;
      final selected = await showDialog<UpcomingPullRefreshAction>(
        context: context,
        animationStyle: MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : null,
        builder: (context) => SimpleDialog(
          title: Text(l10n.upcomingPullRefreshTitle),
          children: [
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.pop(context, UpcomingPullRefreshAction.refreshOnly),
              child: Text(l10n.upcomingPullRefreshOnly),
            ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(
                context,
                UpcomingPullRefreshAction.refreshAndSync,
              ),
              child: Text(l10n.upcomingPullRefreshAndSync),
            ),
          ],
        ),
      );
      if (!mounted || selected == null) return;
      action = selected;
      var saved = true;
      try {
        await ref
            .read(scheduleDisplaySettingsProvider.notifier)
            .setUpcomingPullRefreshAction(action);
      } catch (_) {
        saved = false;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(
          content: Text(
            saved
                ? l10n.upcomingPullRefreshSaved
                : l10n.upcomingPullRefreshSaveFailed,
          ),
        ),
        isError: !saved,
      );
    }
    if (action == UpcomingPullRefreshAction.refreshAndSync) {
      await _syncMoodle();
    }
  }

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
    if (before == null ||
        !before.isSignedIn ||
        !before.settings.moodleSyncEnabled ||
        before.isSyncing ||
        before.isMoodleSyncing) {
      return;
    }

    WemustAuthErrorCode? errorCode;
    try {
      await ref.read(wemustSyncProvider.notifier).syncMoodleOnly(manual: true);
    } on WemustClientException catch (error) {
      errorCode = error.code;
    } catch (_) {
      errorCode = WemustAuthErrorCode.unexpectedResponse;
    }
    if (!mounted) return;

    final after = ref.read(wemustSyncProvider).valueOrNull;
    if (after?.moodleBatch != null && errorCode == null) return;
    final failure = after?.moodleLastError;
    if (failure != null &&
        after?.moodleLastErrorWasManual == true &&
        !identical(failure, before.moodleLastError)) {
      errorCode = failure.code;
    }
    final summary = after?.settings.moodleLastSummary;
    final l10n = AppLocalizations.of(context)!;
    final String message;
    if (errorCode != null) {
      message = moodleSyncErrorMessage(l10n, errorCode);
    } else if (summary != null &&
        summary.hasChanges &&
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
    const actionWidth = 48.0;

    return Scaffold(
      appBar: BackgroundAppBar(
        child: AppBar(
          centerTitle: true,
          titleSpacing: 4,
          leadingWidth: actionWidth,
          leading: Align(
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(
              width: actionWidth,
              child: widget.showBackButton
                  ? const BackButton()
                  : ref.watch(
                      upcomingSessionsProvider.select(
                        (value) => value.hasValue,
                      ),
                    )
                  ? PageModule(
                      child: IconButton(
                        key: const Key('upcoming-add-session'),
                        icon: const Icon(Icons.add, size: 21),
                        tooltip: l10n.addSession,
                        onPressed: () => showSessionAddAction(context),
                      ),
                    )
                  : null,
            ),
          ),
          title: PageModule(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(l10n.upcomingTitle, maxLines: 1, softWrap: false),
            ),
          ),
          actions: [
            PageModule(
              child: IconButton(
                key: const Key('upcoming-search'),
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
        child: Consumer(builder: _buildBody),
      ),
    );
  }

  Widget _buildBody(BuildContext context, WidgetRef ref, Widget? child) {
    final upcoming = ref.watch(upcomingSessionsProvider);
    final deadlines = ref.watch(
      deadlinesProvider.select(
        (value) => value.hasError ? null : value.valueOrNull,
      ),
    );
    if (deadlines != null) _lastDeadlines = deadlines;
    if (upcoming.hasValue && !upcoming.hasError) {
      _lastSessions = upcoming.value!;
    }
    final sessions = _lastSessions;
    if (sessions == null && (!upcoming.hasError || upcoming.isLoading)) {
      return const _UpcomingSkeleton();
    }
    if (sessions == null || (sessions.isEmpty && _lastDeadlines.isEmpty)) {
      final l10n = AppLocalizations.of(context)!;
      return RefreshIndicator(
        onRefresh: _pullRefresh,
        child: CustomScrollView(
          physics: OrbitScrollBehavior.refreshPhysics(context),
          slivers: [
            const SliverToBoxAdapter(child: _UpcomingBanners()),
            SliverFillRemaining(
              hasScrollBody: false,
              child: sessions != null
                  ? const _EmptyState()
                  : PageModule(
                      child: ErrorState(
                        message: l10n.upcomingLoadFailed(
                          l10n.errorDetail(upcoming.error),
                        ),
                        retryLabel: l10n.actionRetry,
                        onRetry: () => ref.invalidate(upcomingSessionsProvider),
                      ),
                    ),
            ),
          ],
        ),
      );
    }
    final clock = ref.watch(currentTimeClockProvider);
    return _UpcomingList(
      scrollRequest: ref.watch(upcomingScrollRequestProvider),
      position: ref.watch(
        scheduleDisplaySettingsProvider.select(
          (value) => value.backToTopPosition,
        ),
      ),
      active:
          widget.showBackButton ||
          ref.watch(
            appNavIndexProvider.select(
              (index) => index == AppTab.upcoming.index,
            ),
          ),
      groups: _cachedGroups(sessions, clock()),
      deadlines: _lastDeadlines,
      clock: clock,
      onRefresh: _refresh,
      onPullRefresh: _pullRefresh,
    );
  }

  List<_SessionGroup> _groupSessions(
    List<CourseSession> sessions,
    DateTime today,
  ) {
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

sealed class _FlatItem {
  Key? get key => null;
}

class _HeaderItem extends _FlatItem {
  _HeaderItem(this.label);
  final String label;
}

class _WeekHeaderItem extends _FlatItem {
  _WeekHeaderItem(this.monday);
  final DateTime monday;
}

class _CompletedDeadlineGroup extends _FlatItem {
  _CompletedDeadlineGroup(this.deadlines);
  final List<Deadline> deadlines;

  @override
  Key get key => const ValueKey('upcoming-completed-deadlines-group');
}

// ---------------------------------------------------------------------------
// Lazy agenda with a per-minute time refresh
// ---------------------------------------------------------------------------

const _deadlineCollapseDuration = Duration(milliseconds: 260);
const _deadlineArrivalDuration = Duration(milliseconds: 180);

enum _DeadlineMotionPhase { ticking, collapsing, restoring, arriving }

typedef _SessionTimes = ({DateTime start, DateTime end});

// The minute label changes more often than the session's visual state.
// Cards subscribe to the latter, while countdowns consume every tick.
class _AgendaClock extends InheritedModel<_SessionTimes> {
  const _AgendaClock({required this.now, required super.child});

  final DateTime now;

  static DateTime of(BuildContext context, {_SessionTimes? times}) =>
      InheritedModel.inheritFrom<_AgendaClock>(context, aspect: times)!.now;

  static ({bool past, bool highlighted}) appearance(
    _SessionTimes times,
    DateTime now,
  ) => (
    past: isSessionPast(now, times.end),
    highlighted:
        isSessionOngoing(now, times.start, times.end) ||
        isSessionStartingSoon(now, times.start),
  );

  @override
  bool updateShouldNotify(_AgendaClock oldWidget) => oldWidget.now != now;

  @override
  bool updateShouldNotifyDependent(
    _AgendaClock oldWidget,
    Set<_SessionTimes> dependencies,
  ) => dependencies.any(
    (times) => appearance(times, oldWidget.now) != appearance(times, now),
  );
}

class _DeadlineCompletionMotion {
  _DeadlineCompletionMotion(this.clock);

  final AnimationController clock;
  _DeadlineMotionPhase phase = _DeadlineMotionPhase.ticking;

  bool get showsCheckPreview =>
      phase == _DeadlineMotionPhase.ticking ||
      phase == _DeadlineMotionPhase.collapsing;

  Animation<double> get visibility => switch (phase) {
    _DeadlineMotionPhase.ticking => kAlwaysCompleteAnimation,
    _DeadlineMotionPhase.collapsing || _DeadlineMotionPhase.restoring =>
      ReverseAnimation(clock.drive(CurveTween(curve: Curves.easeInOutCubic))),
    _DeadlineMotionPhase.arriving => clock.drive(
      CurveTween(curve: Curves.easeOutCubic),
    ),
  };
}

class _UpcomingBanners extends StatelessWidget {
  const _UpcomingBanners();

  @override
  Widget build(BuildContext context) => const Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [WemustActiveCheckInBanner(), NewMoodleDeadlinesBanner()],
  );
}

class _UpcomingList extends StatefulWidget {
  const _UpcomingList({
    required this.scrollRequest,
    required this.position,
    required this.active,
    required this.groups,
    required this.deadlines,
    required this.clock,
    required this.onRefresh,
    required this.onPullRefresh,
  });
  final Future<void> Function() onRefresh;
  final Future<void> Function() onPullRefresh;

  final BackToTopPosition position;
  final int scrollRequest;
  final bool active;
  final List<_SessionGroup> groups;
  final List<Deadline> deadlines;
  final DateTime Function() clock;

  @override
  State<_UpcomingList> createState() => _UpcomingListState();
}

class _UpcomingListState extends State<_UpcomingList>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  Timer? _timer;
  bool _foreground = true;
  late final ValueNotifier<DateTime> _now;
  List<_SessionGroup>? _flatGroups;
  List<Deadline>? _flatDeadlines;
  String? _flatLocale;
  Map<Key, int> _courseIndexes = const {};
  Map<Key, int> _deadlineIndexes = const {};
  List<_FlatItem> _courseItems = const [];
  List<_FlatItem> _deadlineItems = const [];
  late DateFormat _weekDateFormat;
  late DateFormat _courseDateFormat;
  bool _completedExpanded = false;
  final _completionMotions = <String, _DeadlineCompletionMotion>{};
  List<Deadline>? _lockedDeadlineOrder;

  Future<void> _animateDeadlineCompletion(
    Deadline deadline,
    Future<Deadline?> save,
  ) async {
    final id = deadline.id;
    final clock = AnimationController(
      vsync: this,
      duration: deadlineCompletionFeedbackDuration,
    );
    final motion = _DeadlineCompletionMotion(clock);
    setState(() {
      _lockedDeadlineOrder ??= List.of(widget.deadlines);
      _completionMotions[id] = motion;
    });

    try {
      Deadline? saved;
      var saveFinished = false;
      final persistence = save.then<void>((value) {
        saved = value;
        saveFinished = true;
      });
      await clock.forward().orCancel;
      if (!mounted ||
          _completionMotions[id] != motion ||
          (saveFinished && saved == null)) {
        return;
      }

      setState(() => motion.phase = _DeadlineMotionPhase.collapsing);
      clock.duration = _deadlineCollapseDuration;
      await clock.forward(from: 0).orCancel;
      await persistence;
      if (!mounted || _completionMotions[id] != motion) return;
      final updated = saved;
      if (updated == null) {
        setState(() => motion.phase = _DeadlineMotionPhase.restoring);
        await clock.reverse().orCancel;
        return;
      }

      setState(() {
        motion.phase = _DeadlineMotionPhase.arriving;
        final locked = _lockedDeadlineOrder!;
        final index = locked.indexWhere((value) => value.id == id);
        locked[index] = updated;
        _flatDeadlines = null;
      });
      clock.duration = _deadlineArrivalDuration;
      await clock.forward(from: 0).orCancel;
    } on TickerCanceled {
      // Changing the motion preference or closing the page settles the list.
    } finally {
      if (mounted && _completionMotions[id] == motion) {
        clock.dispose();
        setState(() {
          _completionMotions.remove(id);
          if (_completionMotions.isEmpty) _lockedDeadlineOrder = null;
          _flatDeadlines = null;
        });
      }
    }
  }

  void _clearDeadlineCompletionMotions() {
    for (final motion in _completionMotions.values) {
      motion.clock.dispose();
    }
    _completionMotions.clear();
    _lockedDeadlineOrder = null;
    _flatDeadlines = null;
  }

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    if (widget.active && _foreground) {
      final previous = _now.value;
      _now.value = widget.clock();
      if (!DateUtils.isSameDay(previous, _now.value)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.active && _foreground) {
            unawaited(widget.onRefresh());
          }
        });
      }
      _timer = Timer.periodic(const Duration(minutes: 1), (_) {
        if (!mounted) return;
        final previous = _now.value;
        _now.value = widget.clock();
        if (!DateUtils.isSameDay(previous, _now.value)) {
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
  }

  @override
  void didUpdateWidget(_UpcomingList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clock != widget.clock) _now.value = widget.clock();
    if (oldWidget.active != widget.active) _syncTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _clearDeadlineCompletionMotions();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _now = ValueNotifier(widget.clock());
    _syncTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _now.dispose();
    _clearDeadlineCompletionMotions();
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

    final localeChanged = _flatLocale != locale;
    if (localeChanged) {
      _flatLocale = locale;
      _weekDateFormat = DateFormat.yMd(locale);
      _courseDateFormat = DateFormat.Md(locale);
    }
    if (!identical(_flatGroups, widget.groups) || localeChanged) {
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
          items.add(_SessionCard(session, _courseDateFormat));
        }
      }

      _courseItems = items;
      _courseIndexes = {
        for (final (index, item) in items.indexed) ?item.key: index,
      };
      _flatGroups = widget.groups;
    }
    // Refreshes may move a saved deadline elsewhere in the database's
    // ordering. Keep the rows in their pre-tap positions until they settle.
    final deadlines = _lockedDeadlineOrder ?? widget.deadlines;
    if (!listEquals(_flatDeadlines, deadlines) || localeChanged) {
      final items = <_FlatItem>[];
      if (deadlines.isNotEmpty) {
        items.add(_HeaderItem(DeadlineText.of(context).ddl));
        final completed = <Deadline>[];
        for (final deadline in deadlines) {
          if (deadline.completed) {
            completed.add(deadline);
          } else {
            items.add(
              _UpcomingDeadlineCard(
                deadline: deadline,
                onCompletionStarted: _animateDeadlineCompletion,
              ),
            );
          }
        }
        if (completed.isNotEmpty) {
          items.add(_CompletedDeadlineGroup(completed));
        } else {
          _completedExpanded = false;
        }
      } else {
        _completedExpanded = false;
      }
      _deadlineItems = items;
      _deadlineIndexes = {
        for (final (index, item) in items.indexed) ?item.key: index,
      };
      _flatDeadlines = deadlines;
    }
    // Deadline completion changes only the prefix, never copy or re-index the
    // entire course list to move its start by a few rows.
    final prefix = _deadlineItems.length;
    return ValueListenableBuilder<DateTime>(
      valueListenable: _now,
      builder: (context, now, child) => _AgendaClock(now: now, child: child!),
      child: UpcomingScrollToTop(
        scrollRequest: widget.scrollRequest,
        position: widget.position,
        active: widget.active,
        onRefresh: widget.onPullRefresh,
        sliver: SliverList.builder(
          itemCount: 1 + prefix + _courseItems.length,
          findChildIndexCallback: (key) {
            final index = _courseIndexes[key];
            final row = index == null ? _deadlineIndexes[key] : prefix + index;
            return row == null ? null : row + 1;
          },
          itemBuilder: (context, row) {
            if (row == 0) return const _UpcomingBanners();
            final index = row - 1;
            final item = index < prefix
                ? _deadlineItems[index]
                : _courseItems[index - prefix];
            return switch (item) {
              _HeaderItem(:final label) => PageModule(
                child: SectionHeader(title: label),
              ),
              _WeekHeaderItem(:final monday) => _WeekMarker(
                monday: monday,
                label: l10n.upcomingWeekMonday(_weekDateFormat.format(monday)),
              ),
              _SessionCard() => item,
              _UpcomingDeadlineCard(:final deadline) => item.withMotion(
                _completionMotions[deadline.id],
              ),
              _CompletedDeadlineGroup(:final deadlines) => _CompletedDeadlines(
                key: item.key,
                deadlines: deadlines,
                expanded: _completedExpanded,
                completionMotions: _completionMotions,
                onCompletionStarted: _animateDeadlineCompletion,
                onToggle: () =>
                    setState(() => _completedExpanded = !_completedExpanded),
              ),
            };
          },
        ),
      ),
    );
  }
}

class _CompletedDeadlines extends StatelessWidget {
  const _CompletedDeadlines({
    super.key,
    required this.deadlines,
    required this.expanded,
    required this.onToggle,
    required this.completionMotions,
    required this.onCompletionStarted,
  });

  final List<Deadline> deadlines;
  final bool expanded;
  final VoidCallback onToggle;
  final Map<String, _DeadlineCompletionMotion> completionMotions;
  final Future<void> Function(Deadline deadline, Future<Deadline?> save)
  onCompletionStarted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200);
    final onlyMotion = deadlines.length == 1
        ? completionMotions[deadlines.single.id]
        : null;
    final headerVisibility = onlyMotion?.visibility ?? kAlwaysCompleteAnimation;
    final count = Text(
      DeadlineText.of(context).completedCount(deadlines.length),
      key: ValueKey(deadlines.length),
      style: theme.textTheme.titleSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    final body = expanded
        ? Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              children: [
                for (final deadline in deadlines)
                  _UpcomingDeadlineCard(
                    deadline: deadline,
                    motion: completionMotions[deadline.id],
                    onCompletionStarted: onCompletionStarted,
                  ),
              ],
            ),
          )
        : const SizedBox.shrink();
    return Column(
      children: [
        SizeTransition(
          sizeFactor: headerVisibility,
          alignment: Alignment.topCenter,
          child: FadeTransition(
            opacity: headerVisibility,
            child: Semantics(
              expanded: expanded,
              child: ListTile(
                key: const Key('upcoming-completed-deadlines'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                title: AnimatedSwitcher(
                  duration: duration,
                  layoutBuilder: (current, previous) => Stack(
                    alignment: AlignmentDirectional.centerStart,
                    children: [
                      for (final child in previous)
                        ExcludeSemantics(child: child),
                      ?current,
                    ],
                  ),
                  child: count,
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

Color _courseAccent(
  BuildContext context,
  WidgetRef ref,
  CourseSession session,
  String key,
) {
  final override = ref.watch(
    courseColorOverridesProvider.select((overrides) => overrides[key]),
  );
  if (override != null) return override;
  final colors = Theme.of(context).colorScheme;
  if (appThemeStyleOf(context) != AppThemeStyle.colorful) {
    return colors.secondary;
  }
  final idKey = automaticCourseColorKey(session);
  return automaticCourseColor(
    session,
    brightness: colors.brightness,
    colorId: ref.watch(
      resolvedAutomaticCourseColorIdsProvider.select((ids) => ids[idKey]),
    ),
    palette: ref.watch(
      multicolorSettingsProvider.select(
        (value) => value.enabled ? value.palette : const <PaletteColor>[],
      ),
    ),
  );
}

class _UpcomingDeadlineCard extends ConsumerWidget implements _FlatItem {
  _UpcomingDeadlineCard({
    required this.deadline,
    this.motion,
    required this.onCompletionStarted,
  }) : super(key: ValueKey('upcoming-deadline-${deadline.id}'));

  final Deadline deadline;
  final _DeadlineCompletionMotion? motion;
  final Future<void> Function(Deadline deadline, Future<Deadline?> save)
  onCompletionStarted;

  // A phase change must update its transitions, but the other rows retain
  // their widget identity throughout ticking and collapse.
  _UpcomingDeadlineCard withMotion(_DeadlineCompletionMotion? motion) =>
      motion == null
      ? this
      : _UpcomingDeadlineCard(
          deadline: deadline,
          motion: motion,
          onCompletionStarted: onCompletionStarted,
        );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = deadline.courseKey;
    final course = key == null
        ? null
        : ref.watch(
            deadlineCourseMapProvider.select((courses) => courses[key]),
          );
    final colorKey = course == null ? null : courseColorKey(course);
    final card = DeadlineCard(
      deadline: deadline,
      isNew:
          !deadline.completed &&
          ref.watch(
            unreadMoodleIdsProvider.select((ids) => ids.contains(deadline.id)),
          ),
      now: deadline.completed
          ? context.getInheritedWidgetOfExactType<_AgendaClock>()!.now
          : _AgendaClock.of(context),
      courseAccent: course == null
          ? null
          : _courseAccent(context, ref, course, colorKey!),
      completionLocked: motion != null,
      completionPreview: motion?.showsCheckPreview == true
          ? !deadline.completed
          : null,
      onCompletionStarted: (save) =>
          unawaited(onCompletionStarted(deadline, save)),
    );
    final visibility = motion?.visibility ?? kAlwaysCompleteAnimation;
    return SizeTransition(
      sizeFactor: visibility,
      alignment: Alignment.topCenter,
      child: FadeTransition(
        opacity: visibility,
        child: ScaleTransition(
          alignment: Alignment.topCenter,
          scale: visibility.drive(Tween(begin: .96, end: 1.0)),
          child: card,
        ),
      ),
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

class _SessionCard extends ConsumerWidget implements _FlatItem {
  _SessionCard(this.session, this.dateFormat)
    : super(key: ValueKey('upcoming-session-${session.id}'));

  final CourseSession session;
  final DateFormat dateFormat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final badge = session.isExam
        ? null
        : ref.watch(
            wemustAttendanceProvider.select(
              (state) => attendanceBadgeFor(state.bySession[session.id]),
            ),
          );
    final dateDisplay = ref.watch(
      scheduleDisplaySettingsProvider.select(
        (value) =>
            value.showUpcomingCourseDate ? value.upcomingDateDisplay : null,
      ),
    );
    final colorKey = courseColorKey(session);
    final accent = _courseAccent(context, ref, session, colorKey);
    final iconId = ref.watch(
      courseIconOverridesProvider.select((overrides) => overrides[colorKey]),
    );
    final icon = isKnownCourseIconId(iconId)
        ? courseIconDataForId(iconId)
        : session.isExam
        ? Icons.quiz_outlined
        : Icons.school_outlined;
    final times = (start: session.startAt, end: session.endAt);
    final (:past, :highlighted) = _AgendaClock.appearance(
      times,
      _AgendaClock.of(context, times: times),
    );

    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final accentSurface = Color.alphaBlend(
      accent.withValues(alpha: .18),
      colors.surfaceContainerHigh,
    );
    final details = Row(
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: accentSurface,
            borderRadius: const BorderRadius.all(Radius.circular(10)),
          ),
          child: SizedBox.square(
            dimension: 36,
            child: Icon(
              icon,
              key: Key('upcoming-course-icon-${session.id}'),
              color: Color.lerp(colors.onSurface, accent, .5),
              size: 20,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                session.displayName,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: past ? colors.onSurfaceVariant : null,
                  decoration: past ? TextDecoration.lineThrough : null,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              if (badge != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: AttendancePill.badge(
                    AppLocalizations.of(context)!,
                    badge,
                  ),
                ),
              if (dateDisplay != null)
                Text(
                  _upcomingDateLabel(context, session, dateDisplay, dateFormat),
                  key: Key('upcoming-course-date-${session.id}'),
                  style: secondary,
                ),
              if (session.room.isNotEmpty)
                Text(
                  session.room,
                  style: secondary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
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
          ),
        ),
      ],
    );
    final schedule = Column(
      key: Key('upcoming-course-time-${session.id}'),
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            StrongCourseBadge(
              session: session,
              layout: (icon, _) => Padding(
                padding: const EdgeInsetsDirectional.only(end: 4),
                child: Icon(
                  icon,
                  size: 14,
                  color: colors.primary,
                  applyTextScaling: false,
                ),
              ),
            ),
            Text(
              formatTimeHm(session.startAt),
              textAlign: TextAlign.end,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        Text(
          formatTimeHm(session.endAt),
          textAlign: TextAlign.end,
          style: secondary?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 6),
        DecoratedBox(
          decoration: BoxDecoration(
            color: highlighted ? accentSurface : colors.surfaceContainerHighest,
            borderRadius: const BorderRadius.all(Radius.circular(12)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Builder(
              builder: (context) => Text(
                _sessionStatus(context, times),
                textAlign: TextAlign.end,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: highlighted
                      ? colors.onSurface
                      : colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ],
    );
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final scheduleWidth = 108 * textScale;
    return PageModule(
      child: Card(
        color: BackgroundPageScope.surface(
          context,
          courseCardSurface(
            accent: accent,
            colorScheme: colors,
            themeStyle: appThemeStyleOf(context),
            highlighted: highlighted,
            isPast: past,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => SessionDetailSheet.show(context, session),
          onLongPress: () => SessionActionMenu.show(
            context: context,
            ref: ref,
            session: session,
          ),
          splashFactory: MediaQuery.disableAnimationsOf(context)
              ? NoSplash.splashFactory
              : null,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth <
                    160 * textScale + 12 + scheduleWidth) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [details, const SizedBox(height: 8), schedule],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: details),
                    const SizedBox(width: 12),
                    SizedBox(width: scheduleWidth, child: schedule),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

String _sessionStatus(BuildContext context, _SessionTimes times) {
  final l10n = AppLocalizations.of(context)!;
  final now = _AgendaClock.of(context);
  if (isSessionPast(now, times.end)) return l10n.upcomingSessionEnded;
  if (isSessionOngoing(now, times.start, times.end)) return l10n.inClass;
  final parts = computeCountdownParts(now, times.start);
  return parts.days == 0 && parts.hours == 0
      ? l10n.upcomingSessionStartsInMinutes(parts.minutes)
      : l10n.countdownStartsIn(parts.days, parts.hours, parts.minutes);
}

String _upcomingDateLabel(
  BuildContext context,
  CourseSession session,
  UpcomingDateDisplay display,
  DateFormat dateFormat,
) {
  final l10n = AppLocalizations.of(context)!;
  return switch (display) {
    UpcomingDateDisplay.dateAndWeekday =>
      '${dateFormat.format(session.date)} ${weekdayLabel(l10n, session.date.weekday)}',
    UpcomingDateDisplay.dateOnly => dateFormat.format(session.date),
    UpcomingDateDisplay.weekdayOnly => weekdayLabel(l10n, session.date.weekday),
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
        scrollable: false,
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
                    SkeletonBox(width: 36, height: 36, radius: 10),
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
