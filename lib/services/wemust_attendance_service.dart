import '../models/course_session.dart';
import '../models/wemust_attendance.dart';
import 'must_cas_client.dart' show SchoolSyncRequest;
import 'schedule_layout_engine.dart' show dateOnly, isSameScheduleDate;
import 'term_code.dart';
import 'wemust_credential_store.dart';
import 'wemust_timetable_client.dart';

bool _sameLabel(String a, String b) =>
    a.trim().isNotEmpty && a.trim().toLowerCase() == b.trim().toLowerCase();

/// All candidates are considered before accepting a weaker match. A shared
/// classroom alone cannot disambiguate two simultaneous sections.
WemustLesson? matchWemustLesson(
  CourseSession session,
  Iterable<WemustLesson> lessons,
) {
  if (session.isExam || session.deletedAt != null) return null;
  final key = session.computeId();
  final term = wemustSourceTerm(session.sourceFile) ?? session.semester.trim();
  final coded = termCodeRange(term) != null;
  final exact = <int, WemustLesson>{};
  final fallback = <int, WemustLesson>{};
  for (final lesson in lessons) {
    final remoteTerm = lesson.session.semester.trim();
    if (coded && remoteTerm.isNotEmpty && remoteTerm != term) continue;
    if (lesson.session.computeId() == key) {
      exact[lesson.id] = lesson;
    } else if (isSameScheduleDate(session.date, lesson.lessonDate) &&
        session.startAt.hour == lesson.lessonStartTime.hour &&
        session.startAt.minute == lesson.lessonStartTime.minute &&
        (_sameLabel(session.courseName, lesson.courseName) ||
            _sameLabel(session.courseName, lesson.courseEnName) ||
            _sameLabel(session.room, lesson.classroomCode))) {
      fallback[lesson.id] = lesson;
    }
  }
  return (exact.isEmpty ? fallback : exact).values.singleOrNull;
}

CourseSession? _matchSession(
  int lessonId,
  List<CourseSession> sessions,
  List<WemustLesson> lessons,
) {
  final exact = <CourseSession>[];
  final fallback = <CourseSession>[];
  for (final session in sessions) {
    final lesson = matchWemustLesson(session, lessons);
    if (lesson == null || lesson.id != lessonId) continue;
    if (session.computeId() == lesson.session.computeId()) {
      exact.add(session);
    } else {
      fallback.add(session);
    }
  }
  return (exact.isEmpty ? fallback : exact).singleOrNull;
}

List<CourseSession> wemustDaySessions(
  DateTime day,
  Iterable<CourseSession> sessions, {
  DateTime? startedBy,
}) => [
  for (final session in sessions)
    if (!session.isExam &&
        session.deletedAt == null &&
        isSameScheduleDate(session.date, day) &&
        (startedBy == null || !session.startAt.isAfter(startedBy)))
      session,
];

typedef WemustActiveSignCheck = ({
  WemustSessionAttendance attendance,
  CourseSession? matchedSession,
});

typedef _LessonKey = (DateTime, int);
typedef _DayLessons = ({List<WemustLesson> lessons, DateTime fetchedAt});

class WemustAttendanceService {
  WemustAttendanceService({
    required this._client,
    required WemustCredentialStore credentialStore,
    DateTime Function()? now,
  }) : _store = credentialStore,
       _now = now ?? DateTime.now;

  final WemustTimetableClient _client;
  final WemustCredentialStore _store;
  final DateTime Function() _now;

  final _days = <DateTime, _DayLessons>{};
  final _loading = <(DateTime, DateTime), Future<void>>{};
  final _results = <_LessonKey, WemustSessionAttendance>{};
  final _refreshing = <_LessonKey, Future<WemustSessionAttendance>>{};
  SchoolSyncRequest _scope = SchoolSyncRequest();
  Future<String>? _login;
  String? _historySign;
  WemustLessonAttendanceSummary? _signSummary;
  int _tokenRevision = 0;
  int get tokenRevision => _tokenRevision;

  void clear() {
    _scope.cancel();
    _scope = SchoolSyncRequest();
    _login = null;
    _historySign = null;
    _signSummary = null;
    _days.clear();
    _loading.clear();
    _results.clear();
    _refreshing.clear();
  }

  /// Only the foreground can pre-warm a short-lived token for the native monitor.
  Future<String?> monitorToken({required bool renewIfOld}) async {
    final scope = _scope;
    final token = await _store.readCachedToken();
    scope.checkActive();
    if (!renewIfOld) return token;
    if (token != null &&
        await _store.readCachedToken(ttl: const Duration(minutes: 15)) !=
            null) {
      scope.checkActive();
      return token;
    }
    return _renew(scope, token);
  }

  Future<String> _renew(SchoolSyncRequest scope, String? rejected) {
    scope.checkActive();
    return _login ??= _loginAndSave(scope, rejected).whenComplete(() {
      if (!scope.isCancelled) _login = null;
    });
  }

  Future<String> _loginAndSave(
    SchoolSyncRequest scope,
    String? rejected,
  ) async {
    // Another request may already have refreshed a token that failed late.
    final current = await _store.readCachedToken();
    scope.checkActive();
    if (current != null && current != rejected) return current;
    final credentials = await _store.readCredentials();
    scope.checkActive();
    if (credentials == null) {
      throw const WemustClientException(
        WemustAuthErrorCode.missingCredentials,
        '请先登录 WeMUST。',
      );
    }
    final token = await _client.loginAndFetchToken(
      username: credentials.username,
      password: credentials.password,
    );
    scope.checkActive();
    if (await _store.readCredentials() != credentials) {
      throw const WemustClientException(
        WemustAuthErrorCode.missingCredentials,
        'WeMUST 账号已变更。',
      );
    }
    scope.checkActive();
    await _store.saveToken(token);
    scope.checkActive();
    _tokenRevision++;
    return token;
  }

  Future<T> _withToken<T>(
    SchoolSyncRequest scope,
    Future<T> Function(String) read, {
    SchoolSyncRequest? batch,
  }) async {
    void checkActive() {
      scope.checkActive();
      batch?.checkActive();
    }

    checkActive();
    final cached = await _store.readCachedToken();
    checkActive();
    var token = cached ?? await _renew(scope, null);
    for (var retried = false; ; retried = true) {
      checkActive();
      try {
        final result = await read(token);
        checkActive();
        return result;
      } on WemustClientException catch (error) {
        if (error.code != WemustAuthErrorCode.tokenExpired) rethrow;
        checkActive();
        if (retried) {
          if (await _store.readCachedToken() == token) {
            checkActive();
            await _store.clearToken();
          }
          rethrow;
        }
        token = await _renew(scope, token);
      }
    }
  }

  /// Refresh the inclusive range, caching empty days as well as matches.
  Future<void> refreshLessonMappings({DateTime? start, DateTime? end}) {
    final first = dateOnly(start ?? _now());
    final last = dateOnly(end ?? first);
    final key = (first, last);
    final scope = _scope;
    return _loading.putIfAbsent(key, () async {
      try {
        final lessons = await _withToken(
          scope,
          (token) =>
              _client.fetchLessonsInRange(token, start: first, end: last),
        );
        scope.checkActive();
        final fetchedAt = _now();
        final byDay = <DateTime, List<WemustLesson>>{};
        for (final lesson in lessons) {
          (byDay[dateOnly(lesson.lessonDate)] ??= []).add(lesson);
        }
        for (
          var day = first;
          !day.isAfter(last);
          day = DateTime(day.year, day.month, day.day + 1)
        ) {
          _days[day] = (lessons: byDay[day] ?? const [], fetchedAt: fetchedAt);
        }
      } finally {
        if (!scope.isCancelled) _loading.remove(key);
      }
    });
  }

  bool _fresh(DateTime fetchedAt, Duration ttl) {
    final age = _now().difference(fetchedAt);
    return !age.isNegative && age < ttl;
  }

  Future<List<WemustLesson>> _lessonsFor(DateTime day, bool force) async {
    final scope = _scope;
    final key = dateOnly(day);
    final cached = _days[key];
    if (force ||
        cached == null ||
        !_fresh(cached.fetchedAt, const Duration(minutes: 5))) {
      await refreshLessonMappings(start: key);
      scope.checkActive();
    }
    return _days[key]!.lessons;
  }

  Future<WemustLessonAttendanceSummary?> _history(
    SchoolSyncRequest scope,
    _LessonKey key,
    WemustSignRecord record,
  ) async {
    try {
      return await _withToken(
        scope,
        (token) => _client.fetchLessonAttendance(token, key.$2),
      );
    } on WemustClientException catch (error) {
      // A live result remains useful during a history outage. Never turn a
      // failure into a negative result when there is no other evidence.
      final hasLiveResult =
          record.completion != null ||
          record.isActiveAt(
            record.currTimestamp > 0
                ? record.currTimestamp
                : _now().millisecondsSinceEpoch,
          );
      if (!isAttendanceDataError(error) || !hasLiveResult) rethrow;
      return _results[key]?.summary;
    }
  }

  Future<WemustActiveSignCheck> checkActiveSign({
    List<CourseSession> sessions = const [],
    bool refreshMappings = false,
    bool reuseHistory = false,
  }) async {
    final scope = _scope;
    final record = await _withToken(scope, _client.fetchActiveSignRecord);
    final received = _now();
    final sample = received.millisecondsSinceEpoch;
    final lessonId = record.lessonId;
    final active = record.isActiveAt(
      record.currTimestamp > 0 ? record.currTimestamp : sample,
    );
    CourseSession? matched;
    final key = active && lessonId != null
        ? (dateOnly(received), lessonId)
        : null;
    final sign = key == null ? null : '$lessonId:${record.id}';
    final summary = key == null
        ? null
        : reuseHistory && _historySign == sign && _signSummary != null
        ? _signSummary
        : await _history(scope, key, record);
    scope.checkActive();
    _historySign = sign;
    _signSummary = summary;
    final today = wemustDaySessions(received, sessions);
    if (refreshMappings || (active && lessonId != null && today.isNotEmpty)) {
      scope.checkActive();
      try {
        final lessons = await _lessonsFor(received, refreshMappings);
        if (key != null) matched = _matchSession(key.$2, today, lessons);
      } on WemustClientException catch (error) {
        if (!active || !isAttendanceDataError(error)) rethrow;
        // The live sign can still be shown without a local timetable match.
      }
    }
    scope.checkActive();
    final attendance = resolveWemustAttendance(
      nowMillis: _now().millisecondsSinceEpoch,
      recordReceivedAtMillis: sample,
      record: record,
      summary: summary,
    );
    if (key != null) _results[key] = attendance;
    return (attendance: attendance, matchedSession: matched);
  }

  Future<WemustSessionAttendance> fetchSessionAttendance(
    CourseSession session, {
    bool forceRefresh = false,
  }) async {
    final scope = _scope;
    if (session.isExam || session.deletedAt != null) return _none();
    final lessons = await _lessonsFor(session.date, forceRefresh);
    scope.checkActive();
    return _fetchSession(scope, session, lessons, forceRefresh);
  }

  WemustSessionAttendance _none() =>
      resolveWemustAttendance(nowMillis: _now().millisecondsSinceEpoch);

  Future<WemustSessionAttendance> _fetchSession(
    SchoolSyncRequest scope,
    CourseSession session,
    List<WemustLesson> lessons,
    bool force, {
    SchoolSyncRequest? batch,
  }) async {
    scope.checkActive();
    final lesson = matchWemustLesson(session, lessons);
    if (lesson == null) return _none();
    final key = (dateOnly(session.date), lesson.id);
    final cached = _results[key];
    if (!force && cached != null) {
      final active = cached.kind == WemustAttendanceKind.active;
      final ttl = !active && !session.endAt.isAfter(_now())
          ? const Duration(minutes: 5)
          : const Duration(seconds: 15);
      final expired =
          active &&
          !cached.record!.isActiveAt(
            _now().millisecondsSinceEpoch + cached.serverOffsetMs,
          );
      if (!expired && _fresh(cached.updatedAt, ttl)) return cached;
    }
    if (batch != null) {
      // Closed meetings cannot have an actionable live roll call.
      final summary = await _withToken(
        scope,
        (token) => _client.fetchLessonAttendance(token, lesson.id),
        batch: batch,
      );
      scope.checkActive();
      batch.checkActive();
      return _results[key] = resolveWemustAttendance(
        nowMillis: _now().millisecondsSinceEpoch,
        summary: summary,
      );
    }
    return _refreshing.putIfAbsent(
      key,
      () => _readSession(scope, key).whenComplete(() {
        if (!scope.isCancelled) _refreshing.remove(key);
      }),
    );
  }

  Future<WemustSessionAttendance> _readSession(
    SchoolSyncRequest scope,
    _LessonKey key,
  ) async {
    final record = await _withToken(
      scope,
      (token) => _client.fetchLessonSignRecord(token, key.$2),
    );
    final sample = _now().millisecondsSinceEpoch;
    final summary = await _history(scope, key, record);
    scope.checkActive();
    return _results[key] = resolveWemustAttendance(
      nowMillis: _now().millisecondsSinceEpoch,
      recordReceivedAtMillis: sample,
      record: record,
      summary: summary,
    );
  }

  Future<Map<String, WemustSessionAttendance>> fetchDayAttendances(
    DateTime day,
    List<CourseSession> daySessions, {
    bool forceRefresh = false,
  }) async {
    final scope = _scope;
    final eligible = wemustDaySessions(day, daySessions, startedBy: _now());
    if (eligible.isEmpty) return const {};
    final lessons = await _lessonsFor(day, forceRefresh);
    final results = <String, WemustSessionAttendance>{};
    // Each worker reads live and history sequentially to bound HTTP fan-out.
    final queue = eligible.iterator;
    Future<void> worker() async {
      while (queue.moveNext()) {
        final session = queue.current;
        results[session.id] = await _fetchSession(
          scope,
          session,
          lessons,
          forceRefresh,
        );
      }
    }

    await Future.wait(
      List.generate(eligible.length.clamp(1, 3), (_) => worker()),
    );
    scope.checkActive();
    return results;
  }

  /// Fetch one inclusive timetable window at a time. A failed read leaves
  /// any previously known badge intact; an unmatched lesson returns none.
  Future<Map<String, WemustSessionAttendance>> checkSessionsAttendanceBatch(
    List<CourseSession> targets, {
    WemustAttendanceBatchScope scope = WemustAttendanceBatchScope.term,
    bool forceRefresh = true,
    void Function(WemustAttendanceBatchProgress)? onProgress,
    void Function(CourseSession, WemustSessionAttendance?)? onResult,
    SchoolSyncRequest? cancelToken,
  }) async {
    final now = _now();
    final eligible = {
      for (final session in targets)
        if (!session.isExam &&
            session.deletedAt == null &&
            !session.endAt.isAfter(now))
          session.id: session,
    }.values.toList()..sort((a, b) => a.startAt.compareTo(b.startAt));
    final account = _scope;
    final batch = cancelToken ?? SchoolSyncRequest();
    bool cancelled() => account.isCancelled || batch.isCancelled;
    var stopped = false;
    final results = <String, WemustSessionAttendance>{};
    var progress = WemustAttendanceBatchProgress(
      scope: scope,
      total: eligible.length,
    );
    void publish(CourseSession session, WemustSessionAttendance? result) {
      if (stopped || cancelled()) return;
      if (result != null) results[session.id] = result;
      progress = progress.advance(result?.kind);
      onResult?.call(session, result);
      onProgress?.call(progress);
    }

    Future<void> checkWindow(List<CourseSession> window) async {
      if (forceRefresh ||
          window.any((session) {
            final day = _days[dateOnly(session.date)];
            return day == null ||
                !_fresh(day.fetchedAt, const Duration(minutes: 5));
          })) {
        try {
          await refreshLessonMappings(
            start: window.first.date,
            end: window.last.date,
          );
        } catch (error) {
          if (cancelled()) return;
          if (error is WemustClientException && !isAttendanceDataError(error)) {
            rethrow;
          }
          for (final session in window) {
            publish(session, null);
          }
          return;
        }
      }
      final queue = window.iterator;
      Future<void> worker() async {
        while (!stopped && !cancelled() && queue.moveNext()) {
          final session = queue.current;
          WemustSessionAttendance? result;
          try {
            result = await _fetchSession(
              account,
              session,
              _days[dateOnly(session.date)]!.lessons,
              forceRefresh,
              batch: batch,
            );
          } catch (error) {
            if (cancelled()) return;
            if (error is WemustClientException &&
                !isAttendanceDataError(error)) {
              rethrow;
            }
          }
          publish(session, result);
        }
      }

      await Future.wait(
        List.generate(window.length.clamp(1, 3), (_) => worker()),
        eagerError: true,
      );
    }

    Future<void> run() async {
      var first = 0;
      while (first < eligible.length && !cancelled()) {
        final start = eligible[first].date;
        final limit = DateTime(start.year, start.month, start.day + 42);
        var next = first + 1;
        while (next < eligible.length && eligible[next].date.isBefore(limit)) {
          next++;
        }
        await checkWindow(eligible.sublist(first, next));
        first = next;
      }
    }

    onProgress?.call(progress);
    try {
      // Return partial results even if an in-flight transport is stalled.
      await batch.waitFor(account.waitFor(run()));
    } catch (_) {
      if (!cancelled()) rethrow;
    } finally {
      stopped = true;
      onProgress?.call(progress.finish(cancelled: cancelled()));
    }
    return results;
  }
}
