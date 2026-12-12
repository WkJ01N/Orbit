import '../models/course_session.dart';
import '../models/wemust_attendance.dart';
import 'must_cas_client.dart' show SchoolSyncRequest;
import 'schedule_layout_engine.dart' show dateOnly, isSameScheduleDate;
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
  final exact = <int, WemustLesson>{};
  final fallback = <int, WemustLesson>{};
  for (final lesson in lessons) {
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

  void clear() {
    _scope.cancel();
    _scope = SchoolSyncRequest();
    _login = null;
    _days.clear();
    _loading.clear();
    _results.clear();
    _refreshing.clear();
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
    return token;
  }

  Future<T> _withToken<T>(
    SchoolSyncRequest scope,
    Future<T> Function(String) read,
  ) async {
    scope.checkActive();
    var token = await _store.readCachedToken() ?? await _renew(scope, null);
    for (var retried = false; ; retried = true) {
      scope.checkActive();
      try {
        final result = await read(token);
        scope.checkActive();
        return result;
      } on WemustClientException catch (error) {
        if (error.code != WemustAuthErrorCode.tokenExpired) rethrow;
        scope.checkActive();
        if (retried) {
          if (await _store.readCachedToken() == token) {
            scope.checkActive();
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
    final summary = key == null ? null : await _history(scope, key, record);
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
    bool force,
  ) async {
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
}
