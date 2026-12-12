import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/features/grid/week_calendar_utils.dart' show weekStartFor;
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/providers/import_providers.dart';
import 'package:orbit/providers/reminder_providers.dart' show localeProvider;
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/must_cas_client.dart' show SchoolSyncRequest;
import 'package:orbit/services/exam_quiet_guard.dart';
import 'package:orbit/services/schedule_layout_engine.dart' show dateOnly;
import 'package:orbit/services/semester_service.dart';
import 'package:orbit/services/term_code.dart';
import 'package:orbit/services/wemust_attendance_cache.dart';
import 'package:orbit/services/wemust_attendance_service.dart';
import 'package:orbit/services/wemust_checkin_alert_policy.dart';
import 'package:orbit/services/wemust_checkin_alerts.dart';
import 'package:orbit/services/wemust_timetable_client.dart';

final wemustAttendanceServiceProvider = Provider<WemustAttendanceService>((
  ref,
) {
  final service = WemustAttendanceService(
    client: ref.watch(wemustTimetableClientProvider),
    credentialStore: ref.watch(wemustCredentialStoreProvider),
    now: ref.watch(wemustClockProvider),
  );
  ref.onDispose(service.clear);
  return service;
});

final wemustAttendanceProvider =
    NotifierProvider<WemustAttendanceNotifier, WemustAttendanceState>(
      WemustAttendanceNotifier.new,
      dependencies: [
        sessionsProvider,
        importConfigurationProvider,
        wemustSyncProvider,
        wemustAttendanceCacheProvider,
        wemustCheckInAlertsProvider,
        localeProvider,
        wemustAttendanceServiceProvider,
      ],
    );

/// Both overview pages share one read of today's started meetings. The global
/// endpoint alone cannot report a check-in completed before Orbit opened.
final wemustAttendanceOverviewProvider = Provider<void>((ref) {
  final day = ref.watch(
    wemustAttendanceProvider.select((state) {
      final sample = state.global?.attendance.updatedAt;
      if (!state.isMonitoring || sample == null) return null;
      return (sample.year, sample.month, sample.day);
    }),
  );
  if (day != null) {
    unawaited(
      ref.read(wemustAttendanceProvider.notifier).refreshTodayAttendances(),
    );
  }
}, dependencies: [wemustAttendanceProvider]);

class WemustAttendanceState {
  const WemustAttendanceState({
    this.global,
    this.batchProgress,
    this.bySession = const {},
    this.refreshingSessionIds = const {},
    this.failedSessionIds = const {},
    this.isMonitoring = false,
    this.isRefreshingGlobal = false,
    this.lastRefreshedAt,
    this.lastError,
    this.lastErrorWasManual = false,
  });

  final WemustActiveSignCheck? global;
  final WemustAttendanceBatchProgress? batchProgress;
  final Map<String, WemustSessionAttendance> bySession;
  final Set<String> refreshingSessionIds;
  final Set<String> failedSessionIds;
  final bool isMonitoring;
  final bool isRefreshingGlobal;
  final DateTime? lastRefreshedAt;
  final WemustClientException? lastError;
  final bool lastErrorWasManual;

  WemustSignRecord? get activeSign =>
      global?.attendance.kind == WemustAttendanceKind.active
      ? global?.attendance.record
      : null;
  CourseSession? get matchedSession =>
      activeSign == null ? null : global?.matchedSession;
  int get serverOffsetMs => global?.attendance.serverOffsetMs ?? 0;

  WemustAttendanceState _copyWith({
    WemustActiveSignCheck? global,
    WemustAttendanceBatchProgress? batchProgress,
    Map<String, WemustSessionAttendance>? bySession,
    Set<String>? refreshingSessionIds,
    Set<String>? failedSessionIds,
    bool? isMonitoring,
    bool? isRefreshingGlobal,
    DateTime? lastRefreshedAt,
    WemustClientException? error,
    bool manual = false,
  }) => WemustAttendanceState(
    global: global ?? this.global,
    batchProgress: batchProgress ?? this.batchProgress,
    bySession: bySession == null ? this.bySession : Map.unmodifiable(bySession),
    refreshingSessionIds: refreshingSessionIds == null
        ? this.refreshingSessionIds
        : Set.unmodifiable(refreshingSessionIds),
    failedSessionIds: failedSessionIds == null
        ? this.failedSessionIds
        : Set.unmodifiable(failedSessionIds),
    isMonitoring: isMonitoring ?? this.isMonitoring,
    isRefreshingGlobal: isRefreshingGlobal ?? this.isRefreshingGlobal,
    lastRefreshedAt: lastRefreshedAt ?? this.lastRefreshedAt,
    lastError: error ?? (lastRefreshedAt == null ? lastError : null),
    lastErrorWasManual: error != null
        ? manual
        : lastRefreshedAt == null && lastErrorWasManual,
  );
}

class WemustAttendanceNotifier extends Notifier<WemustAttendanceState>
    with WidgetsBindingObserver {
  Timer? _timer;
  Timer? _expiry;
  Timer? _boundary;
  late WemustCheckInAlerts _alerts;
  int _planRevision = 0;
  bool _disposed = false;
  Future<void>? _planReady;
  AttendanceWindow? _window;
  int _tokenRevision = 0;
  int _generation = 0;
  bool _enabled = false;
  bool _resumed = false;
  DateTime? _lastCheck;
  Future<void>? _globalRefresh;
  bool _manual = false;
  WemustAttendanceService? _service;
  SchoolSyncRequest? _batch;
  late WemustAttendanceCache _cache;
  String? _owner;
  Timer? _saveTimer;
  Map<String, WemustSessionAttendance>? _pendingSave;
  Future<Map<String, WemustSessionAttendance>>? _loadingCache;
  int _cacheGeneration = 0;

  WemustAttendanceBatchProgress? get batchProgress => state.batchProgress;

  @override
  WemustAttendanceState build() {
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    _resumed = binding.lifecycleState == AppLifecycleState.resumed;
    _cache = ref.read(wemustAttendanceCacheProvider);
    _disposed = false;
    _alerts = ref.read(wemustCheckInAlertsProvider);
    ref.onDispose(() {
      _disposed = true;
      _planRevision++;
      _boundary?.cancel();
      binding.removeObserver(this);
      _stop();
      _loadingCache = null;
    });

    final account = wemustSyncProvider.select((value) {
      final sync = value.valueOrNull;
      if (sync == null || !sync.isSignedIn) return null;
      return (
        student: sync.settings.studentNo?.trim(),
        enabled: sync.settings.attendanceMonitoringEnabled,
      );
    });
    ref.listen(account, (previous, next) {
      if (previous != null &&
          (next == null || previous.student != next.student)) {
        // Invalidate delayed writes before queuing the next account's load.
        _discardCache();
        unawaited(_cache.clear().catchError((Object _) {}));
        unawaited(_alerts.clear(logout: true).catchError((Object _) {}));
      }
      _stop();
      state = const WemustAttendanceState();
      _owner = next?.student;
      _enabled = next?.enabled == true;
      _loadingCache = null;
      if (_enabled) _hydrate();
      if (_enabled && _resumed) _start();
    });
    ref.listen(sessionsProvider, (_, next) {
      if (next.hasValue && state.isMonitoring) _schedule();
      if (next.hasValue) _planAlerts();
    });
    ref.listen(localeProvider, (_, _) => _planAlerts());
    ref.listen(
      wemustSyncProvider.select((value) {
        final sync = value.valueOrNull;
        final settings = sync?.settings;
        return (
          sync?.isSignedIn,
          settings?.studentNo,
          settings?.attendanceMonitoringEnabled,
          settings?.backgroundCheckInAlertEnabled,
          settings?.strongAlertFirstCheckIn,
          settings?.strongAlertSubsequentCheckIn,
          settings?.lastCheckedAt,
          sync?.isSyncing,
        );
      }),
      (_, _) => _planAlerts(),
    );
    scheduleMicrotask(() {
      if (!_disposed) _planAlerts();
    });

    final current = ref.read(account);
    _owner = current?.student;
    _enabled = current?.enabled == true;
    if (_enabled) _hydrate();
    final generation = _generation;
    if (_enabled && _resumed) {
      _service = ref.read(wemustAttendanceServiceProvider);
      scheduleMicrotask(() {
        if (generation == _generation && _lastCheck == null) {
          unawaited(refreshGlobal());
        }
      });
      return const WemustAttendanceState(isMonitoring: true);
    }
    return const WemustAttendanceState();
  }

  // Only a one-shot boundary timer is armed while Windows is hidden between
  // classes. Android owns its alarms independently of the Flutter engine.
  void _planAlerts() {
    if (_disposed) return;
    final sync = ref.read(wemustSyncProvider).valueOrNull;
    if (sync == null) return;
    final settings = sync.settings;
    final owner = settings.studentNo?.trim();
    final now = _now();
    final enabled =
        sync.isSignedIn &&
        settings.checkInAlertsEnabled &&
        owner != null &&
        owner.isNotEmpty;
    final sessions = ref.read(sessionsProvider).valueOrNull;
    if (enabled && sessions == null) return;
    final windows = enabled
        ? attendanceWindows(sessions!, now: now)
        : const <AttendanceWindow>[];
    final next = windows.firstOrNull;
    final previous = _window;
    _window = next != null && next.contains(now) ? next : null;
    _boundary?.cancel();
    if (next != null && (_alerts.windows || (_alerts.native && _resumed))) {
      final warm = next.start.subtract(const Duration(minutes: 10));
      final at = _window != null
          ? next.end
          : _alerts.native && warm.isAfter(now)
          ? warm
          : next.start;
      _boundary = Timer(at.difference(now), _planAlerts);
    }
    if (_alerts.windows && !_resumed) {
      if (_window != null && !state.isMonitoring) {
        _start();
      } else if (_window == null && state.isMonitoring) {
        _pause();
      }
    }
    final revision = ++_planRevision;
    final labels = lookupAppLocalizations(ref.read(localeProvider));
    final service = _service;
    Future<void> publish() async {
      if (!enabled || next == null) {
        await _alerts.clear(logout: !sync.isSignedIn);
        return;
      }
      if (_alerts.windows && previous != null && _window == null) {
        await _alerts.dismiss();
      }
      final tag = await _cache.ownerTag(owner);
      if (_planRevision != revision) return;
      String? token;
      if (_alerts.native) {
        final monitor =
            service ??
            ref.read<WemustAttendanceService>(wemustAttendanceServiceProvider);
        token = await monitor.monitorToken(
          renewIfOld:
              _resumed &&
              !sync.isSyncing &&
              next.start.difference(now) <= const Duration(minutes: 10),
        );
        if (_planRevision != revision) return;
        _tokenRevision = monitor.tokenRevision;
      }
      await _alerts.configure(
        owner: tag,
        token: token,
        settings: settings,
        windows: windows,
        labels: labels,
      );
    }

    _planReady = publish().catchError((Object _) {
      // Secure storage/channel errors must never expose credentials or
      // interrupt foreground attendance.
    });
    if (_alerts.windows &&
        _resumed &&
        previous == null &&
        _window != null &&
        state.isMonitoring &&
        _lastCheck != null &&
        _globalRefresh == null) {
      unawaited(refreshGlobal());
    }
  }

  Future<void> _observeAlert(
    WemustSessionAttendance attendance,
    int generation,
  ) async {
    if (_alerts.native && _tokenRevision != _service?.tokenRevision) {
      // A foreground read can refresh a rejected token before the next class.
      _planAlerts();
    }
    if (_window == null) return;
    await _planReady;
    if (generation != _generation) return;
    final window = _window;
    final sync = ref.read(wemustSyncProvider).valueOrNull;
    if (window == null || sync == null || !sync.isSignedIn) return;
    await _alerts
        .observe(
          attendance: attendance,
          window: window,
          examWindows: examQuietWindows(
            ref.read(sessionsProvider).valueOrNull ?? const [],
          ),
          now: _now(),
          settings: sync.settings,
          labels: lookupAppLocalizations(ref.read(localeProvider)),
        )
        .catchError((Object _) {});
  }

  void _hydrate() {
    final owner = _owner;
    if (owner == null || owner.isEmpty) return;
    final load = _loadingCache = _cache
        .load(owner)
        .onError((_, _) => const <String, WemustSessionAttendance>{});
    unawaited(
      load.then((rows) {
        if (_loadingCache != load) return;
        _loadingCache = null;
        if (rows.isEmpty) return;
        // Today's first live read can win the race with disk I/O.
        state = state._copyWith(bySession: {...rows, ...state.bySession});
        if (_pendingSave != null) _pendingSave = state.bySession;
      }),
    );
  }

  void _queueSave() {
    if (_owner?.isNotEmpty != true) return;
    _pendingSave = state.bySession;
    _saveTimer?.cancel();
    if (_batch != null) return;
    _saveTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_flushCache());
    });
  }

  Future<bool> _flushCache() async {
    _saveTimer?.cancel();
    final snapshot = _pendingSave;
    final owner = _owner;
    if (snapshot == null || owner == null) return true;
    _pendingSave = null;
    final generation = _cacheGeneration;
    final load = _loadingCache;
    final previous = load == null ? null : await load;
    if (_cacheGeneration != generation) return false;
    try {
      await _cache.save(
        owner,
        previous == null ? snapshot : {...previous, ...snapshot},
      );
      return true;
    } catch (_) {
      // Disk or secure storage may be unavailable. Keep the in-memory results.
      return false;
    }
  }

  void _discardCache() {
    _cacheGeneration++;
    _loadingCache = null;
    _saveTimer?.cancel();
    _pendingSave = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      _resumed = false;
      _planRevision++;
      _boundary?.cancel();
      _pause();
      return;
    }
    final resumed = state == AppLifecycleState.resumed;
    if (_resumed == resumed) return;
    _resumed = resumed;
    if (!_enabled) return;
    if (resumed) {
      if (_alerts.windows) {
        unawaited(_alerts.dismiss().catchError((Object _) {}));
      }
      _start();
    } else if (!_alerts.windows || _window?.contains(_now()) != true) {
      _pause();
    }
    _planAlerts();
  }

  void _pause() {
    _stop();
    state = state._copyWith(
      batchProgress: batchProgress?.running == true
          ? batchProgress!.finish(cancelled: true)
          : null,
      isMonitoring: false,
      isRefreshingGlobal: false,
      refreshingSessionIds: {},
    );
  }

  void _stop() {
    _generation++;
    cancelBatchCheck();
    _batch = null;
    unawaited(_flushCache());
    _timer?.cancel();
    _expiry?.cancel();
    _timer = null;
    _lastCheck = null;
    _globalRefresh = null;
    _service?.clear();
    _service = null;
  }

  void clear() {
    _boundary?.cancel();
    _planRevision++;
    _discardCache();
    _stop();
    state = const WemustAttendanceState();
    unawaited(_cache.clear().catchError((Object _) {}));
  }

  Future<void> clearCache() async {
    _discardCache();
    _stop();
    state = WemustAttendanceState(isMonitoring: _enabled && _resumed);
    if (state.isMonitoring) {
      _service = ref.read(wemustAttendanceServiceProvider);
      _schedule();
    }
    await _cache.clear();
  }

  void _start() {
    _service = ref.read(wemustAttendanceServiceProvider);
    state = state._copyWith(isMonitoring: true);
    _scheduleExpiry();
    unawaited(refreshGlobal());
  }

  DateTime _now() => ref.read(wemustClockProvider)();

  WemustSessionAttendance _historyOnly(WemustSessionAttendance live) =>
      resolveWemustAttendance(
        nowMillis: _now().millisecondsSinceEpoch,
        summary: live.summary,
      );

  // The next poll may arrive after the deadline or fail offline. Retire the
  // live action at the server boundary, retaining any earlier completions.
  void _scheduleExpiry() {
    _expiry?.cancel();
    final check = state.global;
    if (check == null || (state.activeSign?.signEndTimestamp ?? 0) <= 0) return;
    _expiry = Timer(check.attendance.remainingDuration(_now()), () {
      final now = _now();
      if (check.attendance.remainingDuration(now) > Duration.zero) {
        _scheduleExpiry();
        return;
      }
      final session = check.matchedSession;
      final closed = _historyOnly(check.attendance);
      state = state._copyWith(
        global: (attendance: closed, matchedSession: null),
        bySession: session == null
            ? null
            : {...state.bySession, session.id: closed},
      );
      if (session != null) {
        _queueSave();
        if (_resumed) unawaited(refreshSession(session));
      }
    });
  }

  void _schedule() {
    _timer?.cancel();
    if (!state.isMonitoring || state.isRefreshingGlobal) return;
    final now = _now();
    if (_alerts.windows && _window?.contains(now) == true) {
      final next = (_lastCheck ?? now).add(const Duration(seconds: 25));
      _timer = Timer(next.difference(now), () => unawaited(refreshGlobal()));
      return;
    }
    if (!_resumed) return;
    final sessions = ref.read(sessionsProvider).valueOrNull ?? const [];
    final today = wemustDaySessions(now, sessions);
    DateTime? start;
    DateTime? end;
    for (final session in today) {
      if (start == null || session.startAt.isBefore(start)) {
        start = session.startAt;
      }
      if (end == null || session.endAt.isAfter(end)) end = session.endAt;
    }
    final opens = start?.subtract(const Duration(minutes: 30));
    final closes = end?.add(const Duration(minutes: 15));
    final lastCheck = _lastCheck ?? now;
    final fastCheck = lastCheck.add(const Duration(seconds: 30));
    final inWindow =
        opens != null &&
        closes != null &&
        !now.isBefore(opens) &&
        !now.isAfter(closes) &&
        !fastCheck.isAfter(closes);
    final active =
        state.activeSign?.isActiveAt(
          now.millisecondsSinceEpoch + state.serverOffsetMs,
        ) ??
        false;
    var next = active || inWindow
        ? fastCheck
        : lastCheck.add(const Duration(minutes: 5));
    // A five-minute idle interval must not skip the start of the window.
    if (opens != null && opens.isAfter(now) && opens.isBefore(next)) {
      next = opens;
    }
    _timer = Timer(next.difference(now), () => unawaited(refreshGlobal()));
  }

  Future<void> refreshGlobal({bool manual = false}) {
    if (!state.isMonitoring) return Future.value();
    if (!_resumed && _window?.contains(_now()) != true) return Future.value();
    if (_globalRefresh != null) {
      _manual |= manual;
      return _globalRefresh!;
    }
    _manual = manual;
    final generation = _generation;
    _timer?.cancel();
    _lastCheck = _now();
    return _globalRefresh = _refreshGlobal(generation).whenComplete(() {
      if (_generation != generation) return;
      _globalRefresh = null;
      state = state._copyWith(isRefreshingGlobal: false);
      _schedule();
    });
  }

  Future<void> _refreshGlobal(int generation) async {
    state = state._copyWith(isRefreshingGlobal: true);
    try {
      // A local schedule failure only prevents matching, not the global read.
      final sessions = await ref
          .read(sessionsProvider.future)
          .onError((_, _) => const <CourseSession>[]);
      if (_generation != generation) return;
      final check = await _service!.checkActiveSign(
        sessions: _resumed ? sessions : const [],
        refreshMappings: _manual,
        reuseHistory: !_resumed && !_manual,
      );
      if (_generation != generation) return;
      final previous = state.matchedSession;
      final match = check.matchedSession;
      final closed = previous != null && previous.id != match?.id;
      state = state._copyWith(
        global: check,
        // Retire the old action even if the follow-up history read fails.
        bySession: match == null && !closed
            ? null
            : {
                ...state.bySession,
                if (closed) previous.id: _historyOnly(state.global!.attendance),
                if (match != null) match.id: check.attendance,
              },
        failedSessionIds: match == null
            ? null
            : state.failedSessionIds.difference({match.id}),
        lastRefreshedAt: _now(),
      );
      if (closed || match != null) _queueSave();
      _scheduleExpiry();
      unawaited(_observeAlert(check.attendance, generation));
      // The global endpoint stops reporting a roll call once it is closed.
      // Reconcile the last matched meeting once to pick up the final result.
      if (closed && _resumed) {
        await _refresh([previous], true, manual: _manual);
      }
    } catch (error) {
      if (_generation == generation) _failed(error, _manual);
    }
  }

  Future<void> refreshTodayAttendances({bool force = false}) async {
    if (!state.isMonitoring || !_resumed) return;
    final generation = _generation;
    try {
      if (_globalRefresh != null) await _globalRefresh;
      if (generation != _generation) return;
      final sessions = await ref.read(sessionsProvider.future);
      if (generation != _generation) return;
      final now = _now();
      await _refresh(
        wemustDaySessions(now, sessions, startedBy: now),
        force,
        day: now,
      );
    } catch (error) {
      if (generation == _generation) _failed(error, force);
    }
  }

  Future<void> refreshSession(CourseSession session, {bool force = false}) =>
      _refresh([session], force);

  Future<void> _refresh(
    List<CourseSession> sessions,
    bool force, {
    DateTime? day,
    bool? manual,
  }) async {
    if (!state.isMonitoring) return;
    final pending = sessions
        .where((s) => !state.refreshingSessionIds.contains(s.id))
        .toList();
    if (pending.isEmpty) return;
    final generation = _generation;
    final ids = pending.map((s) => s.id).toSet();
    state = state._copyWith(
      refreshingSessionIds: {...state.refreshingSessionIds, ...ids},
    );
    try {
      final results = day == null
          ? {
              pending.single.id: await _service!.fetchSessionAttendance(
                pending.single,
                forceRefresh: force,
              ),
            }
          : await _service!.fetchDayAttendances(
              day,
              pending,
              forceRefresh: force,
            );
      if (generation != _generation) return;
      _merge(pending, results);
    } catch (error) {
      if (generation == _generation) _failed(error, manual ?? force, ids);
    } finally {
      if (generation == _generation) {
        state = state._copyWith(
          refreshingSessionIds: state.refreshingSessionIds.difference(ids),
        );
        _schedule();
      }
    }
  }

  void _merge(
    List<CourseSession> sessions,
    Map<String, WemustSessionAttendance> results,
  ) {
    if (results.isEmpty) return;
    final match =
        state.matchedSession ??
        sessions.where((session) {
          final result = results[session.id];
          return result?.kind == WemustAttendanceKind.active &&
              (state.activeSign == null ||
                  state.activeSign?.lessonId == result?.lessonId);
        }).singleOrNull;
    final current = results[match?.id];
    state = state._copyWith(
      bySession: {...state.bySession, ...results},
      failedSessionIds: state.failedSessionIds.difference(results.keys.toSet()),
      global: current == null
          ? null
          : (attendance: current, matchedSession: match),
      lastRefreshedAt: _now(),
    );
    _queueSave();
    if (current != null) {
      _scheduleExpiry();
      if (current.record != null) {
        unawaited(_observeAlert(current, _generation));
      }
    }
  }

  void cancelBatchCheck() => _batch?.cancel();

  Future<String?> batchTermName() async => (await _batchTerm()).name;

  Future<({String? name, Iterable<CourseSession> sessions})> _batchTerm({
    String? termCode,
  }) async {
    final settings = ref.read(wemustSyncProvider).valueOrNull?.settings;
    final selected = [termCode, settings?.selectedTerm].nonNulls
        .map((code) => code.trim())
        .where((code) => code.isNotEmpty)
        .firstOrNull;
    final now = _now();
    final sessions = await ref.read(sessionsProvider.future);
    if (selected != null) {
      return (
        name: selected,
        sessions: sessions.where(
          (s) =>
              (wemustSourceTerm(s.sourceFile) ?? s.semester.trim()) == selected,
        ),
      );
    }
    if (_disposed) return (name: null, sessions: const <CourseSession>[]);
    final config = await ref.read(importConfigurationProvider.future);
    final service = SemesterService(
      plans: config.semesters,
      sessions: sessions,
    );
    final current = service.current(now);
    final name = current.id.startsWith('calendar|')
        ? pickCurrentTermCode(settings?.availableTerms ?? const [], now)
        : current.name;
    final coded = name != null && termCodeRange(name) != null;
    return (
      name: name,
      sessions: sessions.where((session) {
        final source = wemustSourceTerm(session.sourceFile);
        if (source != null && coded) return source == name;
        final resolved = service.resolve(
          name: session.semester.trim().isEmpty
              ? source ?? ''
              : session.semester,
          id: session.semesterId,
          at: session.startAt,
        );
        return resolved?.id == current.id;
      }),
    );
  }

  Future<WemustAttendanceBatchProgress?> runBatchCheck({
    required WemustAttendanceBatchScope scope,
    DateTime? displayedWeekStart,
    String? termCode,
  }) async {
    if (!state.isMonitoring || batchProgress?.running == true) return null;
    final generation = _generation;
    final token = _batch = SchoolSyncRequest();
    var progress = WemustAttendanceBatchProgress(scope: scope, total: 0);
    state = state._copyWith(batchProgress: progress);
    try {
      final sessions = scope == WemustAttendanceBatchScope.term
          ? (await token.waitFor(_batchTerm(termCode: termCode))).sessions
          : await token.waitFor(ref.read(sessionsProvider.future));
      if (generation != _generation) return null;
      Iterable<CourseSession> targets = sessions;
      if (scope == WemustAttendanceBatchScope.week) {
        final start = displayedWeekStart == null
            ? weekStartFor(_now(), startWeekday: ref.read(weekStartDayProvider))
            : dateOnly(displayedWeekStart);
        final end = DateTime(start.year, start.month, start.day + 7);
        targets = sessions.where(
          (session) =>
              !session.date.isBefore(start) && session.date.isBefore(end),
        );
      }
      await _service!.checkSessionsAttendanceBatch(
        targets.toList(),
        scope: scope,
        cancelToken: token,
        onResult: (session, attendance) {
          if (generation != _generation || token.isCancelled) return;
          if (attendance == null) {
            state = state._copyWith(
              failedSessionIds: {...state.failedSessionIds, session.id},
            );
          } else {
            _merge([session], {session.id: attendance});
          }
        },
        onProgress: (value) {
          progress = value;
          if (generation == _generation && value.running) {
            state = state._copyWith(batchProgress: value);
          }
        },
      );
    } catch (error) {
      if (generation != _generation) return null;
      if (!token.isCancelled) {
        _failed(error, true);
        rethrow;
      }
    } finally {
      if (generation == _generation) {
        _batch = null;
        final cancelled = token.isCancelled;
        final wrote = await _flushCache();
        if (generation == _generation) {
          progress = progress.finish(
            cancelled: cancelled,
            cacheSaved:
                wrote &&
                (_owner?.isNotEmpty == true ||
                    progress.processed == progress.failedCount),
          );
          state = state._copyWith(batchProgress: progress);
        }
      }
    }
    return generation == _generation ? progress : null;
  }

  void _failed(Object error, bool manual, [Set<String>? ids]) {
    state = state._copyWith(
      failedSessionIds: ids == null
          ? null
          : {...state.failedSessionIds, ...ids},
      error: error is WemustClientException
          ? error
          : const WemustClientException(
              WemustAuthErrorCode.unexpectedResponse,
              '无法刷新 WeMUST 考勤。',
            ),
      manual: manual,
    );
  }
}
