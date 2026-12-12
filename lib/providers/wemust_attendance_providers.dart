import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/wemust_attendance_service.dart';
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
        wemustSyncProvider,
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
  int _generation = 0;
  bool _enabled = false;
  bool _resumed = false;
  DateTime? _lastCheck;
  Future<void>? _globalRefresh;
  bool _manual = false;
  WemustAttendanceService? _service;

  @override
  WemustAttendanceState build() {
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    _resumed = binding.lifecycleState == AppLifecycleState.resumed;
    ref.onDispose(() {
      binding.removeObserver(this);
      _stop();
    });

    final account = wemustSyncProvider.select((value) {
      final sync = value.valueOrNull;
      if (sync == null ||
          !sync.isSignedIn ||
          !sync.settings.attendanceMonitoringEnabled) {
        return null;
      }
      return (student: sync.settings.studentNo);
    });
    ref.listen(account, (_, next) {
      clear();
      _enabled = next != null;
      if (_enabled && _resumed) _start();
    });
    ref.listen(sessionsProvider, (_, next) {
      if (next.hasValue && state.isMonitoring) _schedule();
    });

    _enabled = ref.read(account) != null;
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (_resumed == resumed) return;
    _resumed = resumed;
    if (!_enabled) return;
    if (resumed) {
      _start();
    } else {
      _stop();
      this.state = this.state._copyWith(
        isMonitoring: false,
        isRefreshingGlobal: false,
        refreshingSessionIds: {},
      );
    }
  }

  void _stop() {
    _generation++;
    _timer?.cancel();
    _expiry?.cancel();
    _timer = null;
    _lastCheck = null;
    _globalRefresh = null;
    _service?.clear();
    _service = null;
  }

  void clear() {
    _stop();
    state = const WemustAttendanceState();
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
      if (session != null) unawaited(refreshSession(session));
    });
  }

  void _schedule() {
    _timer?.cancel();
    if (!state.isMonitoring || state.isRefreshingGlobal) return;
    final now = _now();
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
        sessions: sessions,
        refreshMappings: _manual,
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
      _scheduleExpiry();
      // The global endpoint stops reporting a roll call once it is closed.
      // Reconcile the last matched meeting once to pick up the final result.
      if (closed) {
        await _refresh([previous], true, manual: _manual);
      }
    } catch (error) {
      if (_generation == generation) _failed(error, _manual);
    }
  }

  Future<void> refreshTodayAttendances({bool force = false}) async {
    if (!state.isMonitoring) return;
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
      final match =
          state.matchedSession ??
          pending.where((session) {
            final result = results[session.id];
            return result?.kind == WemustAttendanceKind.active &&
                (state.activeSign == null ||
                    state.activeSign?.lessonId == result?.lessonId);
          }).singleOrNull;
      final current = results[match?.id];
      state = state._copyWith(
        bySession: {...state.bySession, ...results},
        failedSessionIds: state.failedSessionIds.difference(ids),
        global: current == null
            ? null
            : (attendance: current, matchedSession: match),
        lastRefreshedAt: _now(),
      );
      if (current != null) _scheduleExpiry();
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
