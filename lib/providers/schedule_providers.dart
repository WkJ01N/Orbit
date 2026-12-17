import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/data/repositories/schedule_repository.dart';
import 'package:orbit/features/grid/week_calendar_utils.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/grid_density.dart';
import 'package:orbit/models/grid_models.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/services/grid_builder.dart';
import 'package:orbit/services/schedule_layout_engine.dart' show dateOnly;
import 'package:orbit/services/xlsx_parser.dart';
import 'package:orbit/providers/launch_providers.dart';

final xlsxParserProvider = Provider<XlsxParser>((ref) => XlsxParser());

final gridBuilderProvider = Provider<GridBuilder>((ref) => GridBuilder());

final scheduleRepositoryProvider = Provider<ScheduleRepository>((ref) {
  return ScheduleRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(xlsxParserProvider),
  );
});

final sessionsProvider = FutureProvider<List<CourseSession>>((ref) async {
  ref.watch(scheduleRefreshProvider);
  return ref.read(scheduleRepositoryProvider).getAllSessions();
});

final upcomingSessionsProvider = FutureProvider<List<CourseSession>>((
  ref,
) async {
  ref.watch(scheduleRefreshProvider);
  return ref.read(scheduleRepositoryProvider).getUpcomingSessions();
});

final deadlinesProvider = FutureProvider<List<Deadline>>((ref) async {
  ref.watch(scheduleRefreshProvider);
  ref.watch(deadlinesRefreshProvider);
  return (await ref.read(appDatabaseProvider).getDeadlines())
      .where((d) => d.visible)
      .toList();
});

final scheduleRefreshProvider = StateProvider<int>((ref) => 0);

/// DDL-only mutations bump this instead of [scheduleRefreshProvider], so the
/// course sessions and week grid are not reloaded for a deadline edit.
final deadlinesRefreshProvider = StateProvider<int>((ref) => 0);

void refreshDeadlines(WidgetRef ref) {
  ref.read(deadlinesRefreshProvider.notifier).state++;
}

/// A presentation commit waits for both queries; refreshes never replace a
/// populated timetable with partial or empty loading values.
class ScheduleSnapshot {
  const ScheduleSnapshot(this.sessions, this.deadlines);
  final List<CourseSession> sessions;
  final List<Deadline> deadlines;
}

final schedulePresentationProvider =
    NotifierProvider<SchedulePresentation, ScheduleSnapshot?>(
      SchedulePresentation.new,
      dependencies: [sessionsProvider, deadlinesProvider],
    );

class SchedulePresentation extends Notifier<ScheduleSnapshot?> {
  ScheduleSnapshot? _last;
  @override
  ScheduleSnapshot? build() {
    final sessions = ref.watch(sessionsProvider);
    final deadlines = ref.watch(deadlinesProvider);
    if (!sessions.isLoading &&
        !deadlines.isLoading &&
        !sessions.hasError &&
        !deadlines.hasError &&
        sessions.hasValue &&
        deadlines.hasValue) {
      if (!identical(_last?.sessions, sessions.value) ||
          !identical(_last?.deadlines, deadlines.value)) {
        _last = ScheduleSnapshot(sessions.value!, deadlines.value!);
      }
    }
    return _last;
  }
}

final scheduleIdentityChangesProvider = StateProvider<Map<String, String>>(
  (ref) => const {},
);

void refreshSchedule(WidgetRef ref) {
  ref.read(scheduleRefreshProvider.notifier).state++;
}

void refreshScheduleContainer(ProviderContainer container) {
  container.read(scheduleRefreshProvider.notifier).state++;
}

final selectedWeekStartProvider = StateProvider<DateTime?>((ref) => null);

final selectedScheduleDateProvider = StateProvider<DateTime?>((ref) => null);

final scheduleDisplaySettingsProvider =
    NotifierProvider<ScheduleDisplaySettingsNotifier, ScheduleDisplaySettings>(
      ScheduleDisplaySettingsNotifier.new,
    );

final showGridAttendanceProvider = Provider<bool>(
  (ref) => ref.watch(scheduleDisplaySettingsProvider).showGridAttendance,
);

class ScheduleDisplaySettingsNotifier
    extends Notifier<ScheduleDisplaySettings> {
  int _loadGeneration = 0;
  Future<void> _saveTail = Future.value();

  @override
  ScheduleDisplaySettings build() {
    ref.onDispose(() => _loadGeneration++);
    _load();
    return ref.read(launchSnapshotProvider)?.display ??
        const ScheduleDisplaySettings();
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final settings = await ref
        .read(settingsServiceProvider)
        .loadScheduleDisplaySettings();
    if (generation == _loadGeneration) {
      state = settings;
    }
  }

  Future<void> setPreferredMultiDayCount(int count) async {
    final next = state.copyWith(preferredMultiDayCount: count.clamp(1, 6));
    await _save(next);
  }

  Future<void> setNarrowLayout(NarrowScheduleLayout layout) async {
    final next = state.copyWith(narrowLayout: layout);
    await _save(next);
  }

  Future<void> setHideUpcomingPage(bool value) =>
      _save(state.copyWith(hideUpcomingPage: value));
  Future<void> setHideImportPage(bool value) =>
      _save(state.copyWith(hideImportPage: value));

  Future<void> setShowEmptyDays(bool value) async {
    final next = state.copyWith(showEmptyDays: value);
    await _save(next);
  }

  Future<void> setShowGridAttendance(bool value) =>
      _save(state.copyWith(showGridAttendance: value));

  Future<void> setShowUpcomingCourseDate(bool value) async {
    final next = state.copyWith(showUpcomingCourseDate: value);
    await _save(next);
  }

  Future<void> setBackToTopPosition(BackToTopPosition value) =>
      _save(state.copyWith(backToTopPosition: value));

  Future<void> setUpcomingDateDisplay(UpcomingDateDisplay value) async {
    final next = state.copyWith(upcomingDateDisplay: value);
    await _save(next);
  }

  Future<void> setUpcomingPullRefreshAction(UpcomingPullRefreshAction value) =>
      _save(state.copyWith(upcomingPullRefreshAction: value));

  Future<void> setNoticePullDistance(int value) =>
      _save(state.copyWith(noticePullDistance: value));

  Future<void> setStrongCardGradient(StrongCardGradient value) =>
      _save(state.copyWith(strongCardGradient: value));

  Future<void> setFitToPage(bool value) =>
      _save(state.copyWith(fitToPage: value));

  Future<void> resetVerticalScale() =>
      _save(state.copyWith(fitToPage: false, verticalScalePercent: 100));

  Future<void> setVerticalScalePercent(int value) =>
      _save(state.copyWith(verticalScalePercent: value));

  Future<void> _save(ScheduleDisplaySettings next) {
    // Publish immediately; serialize disk writes so rapid slider changes and
    // changes to neighboring settings cannot restore an older snapshot.
    _loadGeneration++;
    state = next;
    final service = ref.read(settingsServiceProvider);
    final save = _saveTail.then(
      (_) => service.saveScheduleDisplaySettings(next),
    );
    _saveTail = save.catchError((Object _) {});
    return save;
  }
}

final gridDefaultWeekModeProvider =
    NotifierProvider<GridDefaultWeekModeNotifier, GridDefaultWeekMode>(
      GridDefaultWeekModeNotifier.new,
    );

class GridDefaultWeekModeNotifier extends Notifier<GridDefaultWeekMode> {
  int _loadGeneration = 0;

  @override
  GridDefaultWeekMode build() {
    _load();
    return ref.read(launchSnapshotProvider)?.defaultWeek ??
        GridDefaultWeekMode.smart;
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final mode = await ref
        .read(settingsServiceProvider)
        .loadGridDefaultWeekMode();
    if (generation != _loadGeneration) {
      return;
    }
    state = mode;
  }

  Future<void> setMode(GridDefaultWeekMode mode) async {
    await ref.read(settingsServiceProvider).saveGridDefaultWeekMode(mode);
    state = mode;
  }
}

final weekStartDayProvider = NotifierProvider<WeekStartDayNotifier, int>(
  WeekStartDayNotifier.new,
);

class WeekStartDayNotifier extends Notifier<int> {
  int _loadGeneration = 0;

  @override
  int build() {
    _load();
    return ref.read(launchSnapshotProvider)?.weekStart ?? DateTime.monday;
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final day = await ref.read(settingsServiceProvider).loadWeekStartDay();
    if (generation != _loadGeneration) {
      return;
    }
    state = day;
  }

  Future<void> setWeekStartDay(int weekday) async {
    await ref.read(settingsServiceProvider).saveWeekStartDay(weekday);
    state = weekday;
    ref.read(selectedWeekStartProvider.notifier).state = null;
    ref.read(selectedScheduleDateProvider.notifier).state = null;
  }
}

final gridDensityProvider = NotifierProvider<GridDensityNotifier, GridDensity>(
  GridDensityNotifier.new,
);

class GridDensityNotifier extends Notifier<GridDensity> {
  int _loadGeneration = 0;

  @override
  GridDensity build() {
    _load();
    return ref.read(launchSnapshotProvider)?.density ?? GridDensity.standard;
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final density = await ref.read(settingsServiceProvider).loadGridDensity();
    if (generation != _loadGeneration) {
      return;
    }
    state = density;
  }

  Future<void> setDensity(GridDensity density) async {
    await ref.read(settingsServiceProvider).saveGridDensity(density);
    state = density;
  }
}

final gridDensityMetricsProvider = Provider<GridDensityMetrics>((ref) {
  return GridDensityMetrics.forDensity(ref.watch(gridDensityProvider));
});

/// Shared by week selection and the adjacent day/week previews. Query results
/// are snapshots: a deadline-only commit keeps the same course list and index.
class ScheduleSessionIndex {
  ScheduleSessionIndex(this.sessions) {
    for (final session in sessions) {
      if (!session.visible) continue;
      visibleSessions.add(session);
      final day = dateOnly(session.date);
      (byDate[day] ??= []).add(session);
    }
  }

  final List<CourseSession> sessions;
  final visibleSessions = <CourseSession>[];
  final byDate = <DateTime, List<CourseSession>>{};
  late final courseDates = byDate.keys.toList()..sort();
}

final scheduleSessionIndexProvider = Provider<ScheduleSessionIndex?>((ref) {
  final sessions = ref.watch(
    schedulePresentationProvider.select((snapshot) => snapshot?.sessions),
  );
  return sessions == null ? null : ScheduleSessionIndex(sessions);
}, dependencies: [schedulePresentationProvider]);

/// Keep only the most recent three weeks. Both the index and its grids are
/// discarded together when a new course snapshot becomes visible.
class _WeekGrids {
  _WeekGrids(this.index, this.builder);
  final ScheduleSessionIndex index;
  final GridBuilder builder;
  final _recent = <DateTime, WeekGrid>{};

  WeekGrid at(DateTime start) {
    final grid =
        _recent.remove(start) ??
        builder.buildWeekGrid(
          weekStart: start,
          // Match GridBuilder's local calendar days, including month/year changes.
          sessions: [
            for (var i = 0; i < 7; i++)
              ...?index.byDate[DateTime(
                start.year,
                start.month,
                start.day + i,
              )],
          ],
        );
    _recent[start] = grid;
    if (_recent.length > 3) _recent.remove(_recent.keys.first);
    return grid;
  }
}

final _weekGridsProvider = Provider<_WeekGrids?>((ref) {
  final index = ref.watch(scheduleSessionIndexProvider);
  return index == null
      ? null
      : _WeekGrids(index, ref.watch(gridBuilderProvider));
}, dependencies: [scheduleSessionIndexProvider, gridBuilderProvider]);

final weekGridProvider = Provider<WeekGrid?>(
  (ref) {
    final grids = ref.watch(_weekGridsProvider);
    if (grids == null) return null;
    final sessions = grids.index.visibleSessions;
    // Deadlines only choose the initial anchor when there are no courses.
    // Refreshing unchanged DDL data must not regenerate every course grid.
    final firstDeadline = sessions.isEmpty
        ? ref.watch(
            schedulePresentationProvider.select(
              (value) => value?.deadlines
                  .where((d) => !d.completed || d.archived)
                  .firstOrNull
                  ?.dueAt,
            ),
          )
        : null;
    if (sessions.isEmpty && firstDeadline == null) return null;

    final startWeekday = ref.watch(weekStartDayProvider);
    var weekStart = ref.watch(selectedWeekStartProvider);
    weekStart ??= sessions.isEmpty
        ? weekStartFor(firstDeadline!, startWeekday: startWeekday)
        : resolveDefaultWeekStart(
            sessions,
            ref.watch(gridDefaultWeekModeProvider),
            startWeekday: startWeekday,
          );
    if (weekStart == null) return null;

    return grids.at(weekStartFor(weekStart, startWeekday: startWeekday));
  },
  dependencies: [
    _weekGridsProvider,
    schedulePresentationProvider,
    selectedWeekStartProvider,
    gridDefaultWeekModeProvider,
    weekStartDayProvider,
  ],
);
