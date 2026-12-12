import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../models/wemust_attendance.dart';
import 'must_cas_client.dart';
import 'wemust_lesson_mapper.dart';
import 'wemust_signature.dart';

export 'must_cas_client.dart'
    show
        WemustAuthErrorCode,
        WemustClientException,
        WemustHttpRequest,
        WemustHttpResponse,
        WemustHttpTransport;

class WemustTermFetchResult {
  const WemustTermFetchResult({
    required this.lessons,
    this.exams = const [],
    this.studentName,
    this.studentNumber,
  });

  final List<Map<String, dynamic>> lessons;
  final List<Map<String, dynamic>> exams;
  final String? studentName;
  final String? studentNumber;
}

class WemustTimetableClient {
  WemustTimetableClient({WemustHttpTransport? transport})
    : _cas = MustCasClient(transport: transport);

  static const casBase = MustCasClient.casBase;
  static const timetableAppBase =
      'https://classtimetable-coes-wmweb.must.edu.mo';
  static const tokenCookieName = 'wm.class-timetable.at';
  static const coesApiBase = 'https://api.must.edu.mo/classtimetable-coes';

  static final _appUri = Uri.parse('$timetableAppBase/');
  static final _loginOrigins = {
    casBase,
    timetableAppBase,
    Uri.parse(coesApiBase).origin,
  };
  static const _expiredTokenCodes = {
    'ACCESS_CHECK',
    'AUTHORIZATION_NULL_AND_VOID',
    'F_GET_TOKEN_FAILED',
    'ERRCODE_AUTHORIZATION_NULL_AND_VOID',
    'ERRCODE_ACCESS_CARD_IS_INVALID_OR_EXPIRED',
    'ACCOUNT_DISABLE',
    'ACCOUNT_FREEZE_OR_DEACTIVATE',
    'ACCOUNT_EXCEPTION',
    'ERRCODE_ERROR_OF_UPDATING_SCEPTER',
  };

  final MustCasClient _cas;

  void close() => _cas.close();

  Future<String> loginAndFetchToken({
    required String username,
    required String password,
  }) async {
    MustCasClient.validateCredentials(username: username, password: password);
    // Each login has its own cookies so concurrent logins cannot share tokens.
    final cookies = MustCasCookieJar();
    final loginPage = await _cas.followRedirects(
      WemustHttpRequest(
        method: 'GET',
        uri: _appUri,
        headers: MustCasClient.webHeaders,
      ),
      cookies,
      allowedOrigins: _loginOrigins,
    );
    if (!loginPage.response.isSuccessful) {
      throw MustCasClient.unexpectedWebResponse;
    }
    var finalUri = loginPage.uri;
    if (MustCasClient.isCasUri(loginPage.uri)) {
      final result = await _cas.authenticateAtCas(
        loginPage,
        cookies,
        username: username,
        password: password,
        allowedOrigins: _loginOrigins,
      );
      if (!result.response.isSuccessful) {
        throw MustCasClient.unexpectedWebResponse;
      }
      finalUri = result.uri;
    }
    var token = cookies.findToken(_appUri, tokenCookieName);
    if (token == null && !MustCasClient.isCasUri(finalUri)) {
      // Some callbacks only establish the session. The localized timetable
      // page sets its application cookie on the subsequent GET.
      await _cas.followRedirects(
        WemustHttpRequest(
          method: 'GET',
          uri: _appUri.replace(
            queryParameters: {'locale': 'zh_MO', 'lang': 'zh_MO'},
          ),
          headers: MustCasClient.webHeaders,
        ),
        cookies,
        allowedOrigins: _loginOrigins,
      );
      token = cookies.findToken(_appUri, tokenCookieName);
    }
    if (token != null) return token;
    throw const WemustClientException(
      WemustAuthErrorCode.tokenMissing,
      '未取得 WeMUST 课表访问令牌。',
    );
  }

  Future<List<String>> fetchTerms(String token) async {
    try {
      final terms = _termCodes(await _api(token, '/common/my-terms'));
      if (terms.isNotEmpty) return terms;
    } on WemustClientException catch (error) {
      if (error.code == WemustAuthErrorCode.tokenExpired) rethrow;
      // The general endpoint also works for accounts with no personal terms.
    }
    return _termCodes(await _api(token, '/common/terms'));
  }

  Future<({DateTime start, DateTime end})> resolveTermDateRange(
    String token,
    String termCode,
  ) async {
    try {
      final weeks = await _api(
        token,
        '/common/weeks/term-code/${Uri.encodeComponent(termCode)}',
      );
      final range = _dateRange(weeks);
      if (range != null) return range;
    } on WemustClientException catch (error) {
      if (error.code == WemustAuthErrorCode.tokenExpired) rethrow;
      // Some terms only have dates available on the term-date endpoint.
    }
    try {
      final dates = await _api(
        token,
        '/common/term-code/date',
        payload: {'termCode': termCode},
      );
      final range = _dateRange(dates);
      if (range != null) return range;
    } on WemustClientException catch (error) {
      if (error.code == WemustAuthErrorCode.tokenExpired) rethrow;
      // The term code provides a date range when both endpoints fail.
    }

    final term = _parseTerm(termCode);
    if (term == null) {
      throw const WemustClientException(
        WemustAuthErrorCode.unexpectedResponse,
        '无法确定 WeMUST 学期日期。',
      );
    }
    final (:year, :month) = term;
    return switch (month) {
      >= 8 => (start: DateTime(year, 8, 20), end: DateTime(year + 1, 1, 31)),
      <= 4 => (start: DateTime(year, 1, 15), end: DateTime(year, 6, 30)),
      _ => (start: DateTime(year, 5, 20), end: DateTime(year, 8, 31)),
    };
  }

  Future<WemustTermFetchResult> fetchTermLessons({
    required String token,
    required String termCode,
    DateTime? start,
    DateTime? end,
  }) async {
    if (start == null || end == null) {
      final range = await resolveTermDateRange(token, termCode);
      start ??= range.start;
      end ??= range.end;
    }
    // Use UTC for calendar arithmetic so DST cannot move a window boundary.
    var windowStart = DateTime.utc(start.year, start.month, start.day);
    final lastDay = DateTime.utc(end.year, end.month, end.day);
    if (lastDay.isBefore(windowStart)) {
      throw ArgumentError('The end date must be on or after the start date.');
    }

    final lessons = <Map<String, dynamic>>[];
    final seen = <Object>{};
    final examsByKey = <(String?, String), Map<String, dynamic>>{};
    void collectExam(Map<String, dynamic> exam) {
      final key = (_nonemptyText(exam['termCode']), wemustExamKey(exam));
      // A cancellation in a later window supersedes an earlier active row.
      if (!examsByKey.containsKey(key) || isWemustCancelled(exam)) {
        examsByKey[key] = exam;
      }
    }

    while (!windowStart.isAfter(lastDay)) {
      final limit = windowStart.add(const Duration(days: 41));
      final windowEnd = limit.isBefore(lastDay) ? limit : lastDay;
      final model = await _api(
        token,
        '/lessons/student',
        query: {
          'startDate': _dateString(windowStart),
          'endDate': _dateString(windowEnd),
        },
      );
      for (final lesson in _lessons(model, onExam: collectExam)) {
        final id = _nonemptyText(lesson['id']);
        final code = _nonemptyText(lesson['courseCode']);
        // Without a code the mapper derives identity from localized fields.
        // It is too early to deduplicate these meetings by time alone.
        if (id == null && code == null) {
          lessons.add(lesson);
          continue;
        }
        final key =
            id ??
            (
              _nonemptyText(lesson['lessonDate']),
              code,
              _nonemptyText(lesson['classCode']),
              _nonemptyText(lesson['lessonStartTime']),
            );
        // Windows overlap neighboring terms. A row from a different term
        // must not shadow the selected term before the service filters it.
        if (seen.add((_nonemptyText(lesson['termCode']), key))) {
          lessons.add(lesson);
        }
      }
      windowStart = windowEnd.add(const Duration(days: 1));
    }
    // Enrich only once per exam, keeping the original order. Await the
    // entire batch before retrying an expired token or starting more work.
    const concurrency = 3;
    final exams = examsByKey.values.toList();
    final enriched = <Map<String, dynamic>>[];
    for (var i = 0; i < exams.length; i += concurrency) {
      enriched.addAll(
        await Future.wait(
          exams
              .skip(i)
              .take(concurrency)
              .map((exam) => _enrichExam(token, exam)),
        ),
      );
    }
    final rows = lessons.followedBy(enriched);
    String? firstValue(String key) =>
        rows.map((row) => _nonemptyText(row[key])).nonNulls.firstOrNull;
    return WemustTermFetchResult(
      lessons: List.unmodifiable(lessons),
      exams: List.unmodifiable(enriched),
      studentName: firstValue('currUsername'),
      studentNumber: firstValue('currUserno'),
    );
  }

  Future<Map<String, dynamic>> fetchExamDetails(
    String token,
    Object examId,
  ) async {
    final model = await _signedGet(
      token,
      '/lessons/exams',
      query: {'examId': '$examId'},
    );
    if (model is Map<String, dynamic>) return model;
    throw const WemustClientException(
      WemustAuthErrorCode.unexpectedResponse,
      'WeMUST 考试详情格式无效。',
    );
  }

  Future<Map<String, dynamic>> _enrichExam(
    String token,
    Map<String, dynamic> exam,
  ) async {
    final id = wemustExamId(exam);
    if (id == null || isWemustCancelled(exam)) return exam;
    final Map<String, dynamic> details;
    try {
      details = await fetchExamDetails(token, id);
    } on WemustClientException catch (error) {
      if (error.code == WemustAuthErrorCode.tokenExpired) rethrow;
      return exam;
    } on Exception {
      // Transports can also fail before a response reaches the API parser.
      return exam;
    }
    final term = _nonemptyText(exam['termCode']);
    final detailTerm = _nonemptyText(details['termCode']);
    if (term != null && detailTerm != null && term != detailTerm) return exam;
    final student = _nonemptyText(exam['currUserno']);
    final detailStudent = _nonemptyText(details['currUserno']);
    if (student != null && detailStudent != null && student != detailStudent) {
      throw const WemustClientException(
        WemustAuthErrorCode.unexpectedResponse,
        'WeMUST 课表身份不一致。',
      );
    }

    final merged = {...exam};
    // The list may call the exam category "type". Details use that same
    // field for OPEN_BOOK / CLOSED_BOOK, so keep both pieces of information.
    if (_nonemptyText(exam['examType']) == null &&
        exam['type'] != null &&
        details['type'] != null) {
      merged['examType'] = exam['type'];
    }
    for (final MapEntry(:key, :value) in details.entries) {
      if (key == 'id' || key == 'examId' || value == null) continue;
      if (value is String && value.trim().isEmpty) continue;
      final original = exam[key];
      merged[key] = value is Map && original is Map
          ? {...original, ...value}
          : value;
    }
    return merged;
  }

  Future<List<WemustLesson>> fetchLessonsInRange(
    String token, {
    required DateTime start,
    required DateTime end,
  }) async {
    final startDate = _dateString(start);
    final endDate = _dateString(end);
    if (startDate.compareTo(endDate) > 0) {
      throw ArgumentError('The end date must be on or after the start date.');
    }
    final model = await _signedGet(
      token,
      '/lessons/student',
      query: {'startDate': startDate, 'endDate': endDate},
    );
    final lessons = <WemustLesson>[];
    for (final row in _lessons(model ?? const [])) {
      final id = _positiveId(row['id']);
      if (id == null) continue;
      // Map each row separately so two distinct lesson IDs with the same
      // timetable key remain ambiguous rather than being deduplicated.
      final session = mapWemustLessonsToSessions(
        [row],
        termCode: '',
        preferEnglish: false,
      ).firstOrNull;
      if (session == null) continue;
      lessons.add(
        WemustLesson(
          id: id,
          session: session,
          courseEnName: _nonemptyText(row['courseEnName']) ?? '',
          signing: _flag(row['signing']),
        ),
      );
    }
    return List.unmodifiable(lessons);
  }

  Future<WemustSignRecord> fetchActiveSignRecord(String token) async =>
      _signRecord(await _signedGet(token, '/sign-records/users'));

  Future<WemustSignRecord> fetchLessonSignRecord(
    String token,
    int lessonId,
  ) async => _signRecord(
    await _signedGet(token, '/sign-records/users/lessons/$lessonId'),
    lessonId: lessonId,
  );

  Future<WemustLessonAttendanceSummary> fetchLessonAttendance(
    String token,
    int lessonId,
  ) async {
    WemustClientException? failure;
    var receivedData = false;
    Future<Object?> optional(String path) async {
      try {
        final model = await _signedGet(token, path);
        receivedData = true;
        return model;
      } on WemustClientException catch (error) {
        if (!isAttendanceDataError(error)) rethrow;
        failure ??= error;
        return null;
      }
    }

    final primary = await optional(
      '/sign-records/student-mobiles/lesson-zooms/$lessonId/',
    );
    final data = primary is Map ? primary : const {};
    final zoom = data['mobileSignRecordZoomVO'];
    var entries = _historyEntries(data['mobileSignRecordVOList']);
    if (entries.isEmpty) {
      entries = _historyEntries(data['mobileSignRecordStatisticsVOList']);
    }
    if (entries.isEmpty) {
      final backup = await optional('/sign-records/lessons/$lessonId/users');
      entries = _historyEntries(backup);
    }
    final historyAvailable = receivedData;
    final teacher = await optional('/sign-statistics/$lessonId/teacher-resign');
    final teacherResign = _flag(data['teacherResignInd']) || _flag(teacher);
    if (!historyAvailable && !teacherResign) {
      // An unavailable history must not overwrite cached attendance with none.
      throw failure!;
    }
    return WemustLessonAttendanceSummary(
      lessonId: lessonId,
      entries: List.unmodifiable(entries),
      zoomLoginTime: zoom is Map ? _attendanceTime(zoom['loginTime']) : null,
      zoomLogoutTime: zoom is Map ? _attendanceTime(zoom['logoutTime']) : null,
      teacherResign: teacherResign,
    );
  }

  Future<Object?> _signedGet(
    String token,
    String path, {
    Map<String, String> query = const {},
  }) {
    final params = {'lang': 'zh_MO', ...query, 'nonce': const Uuid().v4()};
    params['signature'] = createWemustSignature(params);
    return _api(token, path, query: params);
  }

  Future<Object?> _api(
    String token,
    String path, {
    Map<String, String> query = const {},
    Map<String, String>? payload,
  }) async {
    final uri = Uri.parse(
      '$coesApiBase$path',
    ).replace(queryParameters: {...query, 'lang': 'zh_MO'});
    final response = await _cas.send(
      WemustHttpRequest(
        method: payload == null ? 'GET' : 'POST',
        uri: uri,
        headers: {
          HttpHeaders.authorizationHeader: token,
          HttpHeaders.acceptHeader: 'application/json',
          HttpHeaders.userAgentHeader: 'okhttp/4.9.0',
          if (payload != null)
            HttpHeaders.contentTypeHeader: 'application/json;charset=UTF-8',
        },
        body: payload == null ? null : jsonEncode(payload),
      ),
    );
    final location = response
        .headerValues(HttpHeaders.locationHeader)
        .firstOrNull;
    final redirect = location == null ? null : Uri.tryParse(location);
    final unauthorized =
        response.statusCode == HttpStatus.unauthorized ||
        (const {301, 302, 303, 307, 308}.contains(response.statusCode) &&
            redirect != null &&
            MustCasClient.isCasUri(redirect));
    final Object? data;
    try {
      data = jsonDecode(response.body);
    } on FormatException {
      if (unauthorized) throw _expiredToken;
      throw WemustClientException(
        WemustAuthErrorCode.unexpectedResponse,
        'WeMUST 课表接口返回了无法解析的响应（HTTP ${response.statusCode}）。',
      );
    }
    final serverCode = data is Map ? _nonemptyText(data['errorCode']) : null;
    if (_expiredTokenCodes.contains(serverCode)) {
      throw WemustClientException(
        _expiredToken.code,
        _expiredToken.message,
        serverCode: serverCode,
      );
    }
    if (unauthorized) throw _expiredToken;
    // A closed roll call can have history even when no live record exists.
    if (serverCode == 'NO_EXISTS' &&
        (path == '/sign-records/users' ||
            path.startsWith('/sign-records/users/lessons/'))) {
      return null;
    }
    if (data is Map && data['success'] == false) {
      throw const WemustClientException(
        WemustAuthErrorCode.apiError,
        'WeMUST 课表接口请求失败。',
      );
    }
    if (!response.isSuccessful) {
      throw WemustClientException(
        WemustAuthErrorCode.apiError,
        'WeMUST 课表接口请求失败（HTTP ${response.statusCode}）。',
      );
    }
    return data is Map && data.containsKey('model') ? data['model'] : data;
  }
}

/// Only optional data sources may degrade. Authentication errors must reach
/// the caller so token renewal still runs.
bool isAttendanceDataError(WemustClientException error) => switch (error.code) {
  WemustAuthErrorCode.apiError ||
  WemustAuthErrorCode.networkError ||
  WemustAuthErrorCode.unexpectedResponse => true,
  _ => false,
};

int _integer(Object? value) => value is num
    ? value.toInt()
    : int.tryParse(_nonemptyText(value) ?? '') ?? 0;

int? _positiveId(Object? value) {
  final id = _integer(value);
  return id > 0 ? id : null;
}

bool _flag(Object? value) =>
    value == true ||
    value == 1 ||
    (value is String &&
        const {'Y', 'YES', 'TRUE', '1'}.contains(value.trim().toUpperCase()));

DateTime? _attendanceTime(Object? value) {
  final text = _nonemptyText(value);
  if (text == null) return null;
  final number = num.tryParse(text);
  if (number == null) return DateTime.tryParse(text)?.toLocal();
  if (!number.isFinite || number <= 0) return null;
  final ms = number < 100000000000 ? number * 1000 : number;
  if (ms > 8640000000000000) return null;
  return DateTime.fromMillisecondsSinceEpoch(ms.toInt());
}

WemustSignRecord _signRecord(Object? model, {int? lessonId}) {
  final data = model is Map ? model : const {};
  final lesson = data['lessonVO'];
  return WemustSignRecord(
    id: _nonemptyText(data['id']),
    open: data['open'] == null || _flag(data['open']),
    lessonId:
        _positiveId(data['lessonId']) ??
        (lesson is Map ? _positiveId(lesson['id']) : null) ??
        lessonId,
    status: _nonemptyText(data['status'])?.toUpperCase() ?? '',
    currTimestamp: _integer(data['currTimestamp']),
    signStartTimestamp: _integer(data['signStartTimestamp']),
    signEndTimestamp: _integer(data['signEndTimestamp']),
    signTime: _attendanceTime(data['signTime']),
    resignTime: _attendanceTime(data['resignTime']),
    room: lesson is Map ? _nonemptyText(lesson['classroomCode']) ?? '' : '',
  );
}

List<WemustSignHistoryEntry> _historyEntries(Object? model) {
  if (model is Map) {
    for (final key in ['list', 'records']) {
      if (model[key] is List) {
        final rows = _historyEntries(model[key]);
        if (rows.isNotEmpty) return rows;
      }
    }
    model = [model];
  }
  if (model is! List) return const [];
  return [
    for (final row in model.whereType<Map>())
      if (_nonemptyText(row['status']) case final status?)
        WemustSignHistoryEntry(
          status: status.toUpperCase(),
          signTime: _attendanceTime(row['signTime']),
          resignTime: _attendanceTime(row['resignTime']),
          remark: _nonemptyText(row['remark']),
        ),
  ];
}

const _expiredToken = WemustClientException(
  WemustAuthErrorCode.tokenExpired,
  'WeMUST 课表访问令牌已失效。',
);

final _termPattern = RegExp(r'^\d{4}$');

({int year, int month})? _parseTerm(String code) {
  if (!_termPattern.hasMatch(code)) return null;
  final month = int.parse(code.substring(2));
  return month >= 1 && month <= 12
      ? (year: 2000 + int.parse(code.substring(0, 2)), month: month)
      : null;
}

List<String> _termCodes(Object? data) {
  final codes = <String>{};
  void collect(Object? value) {
    if (value is List) {
      value.forEach(collect);
    } else if (value is Map) {
      for (final key in const [
        'termCode',
        'code',
        'terms',
        'list',
        'records',
        'items',
        'data',
      ]) {
        if (value.containsKey(key)) collect(value[key]);
      }
    } else {
      final code = _nonemptyText(value);
      if (code != null && _parseTerm(code) != null) codes.add(code);
    }
  }

  collect(data);
  return codes.toList();
}

String? pickCurrentTermCode(List<String> terms, DateTime now) {
  final codes = _termCodes(terms);
  String codeFor(int year, String month) =>
      '${(year % 100).toString().padLeft(2, '0')}$month';
  final preferred = switch (now.month) {
    1 => [codeFor(now.year - 1, '09')],
    <= 6 => [codeFor(now.year, '02')],
    <= 8 => [codeFor(now.year, '06'), codeFor(now.year, '09')],
    _ => [codeFor(now.year, '09')],
  };
  for (final code in preferred) {
    if (codes.contains(code)) return code;
  }

  int monthIndex(({int year, int month}) term) => term.year * 12 + term.month;
  final current = now.year * 12 + now.month;
  codes.sort((a, b) {
    final first = monthIndex(_parseTerm(a)!);
    final second = monthIndex(_parseTerm(b)!);
    final distance = (first - current).abs().compareTo(
      (second - current).abs(),
    );
    return distance == 0 ? first.compareTo(second) : distance;
  });
  return codes.firstOrNull;
}

final _datePattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})(?:[Tt ].+)?$');

DateTime? _parseDate(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  final match = _datePattern.firstMatch(text);
  if (match == null || DateTime.tryParse(text) == null) return null;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final date = DateTime(year, month, day);
  return date.month == month && date.day == day ? date : null;
}

({DateTime start, DateTime end})? _dateRange(Object? data) {
  DateTime? start;
  DateTime? end;
  var dates = 0;
  void collect(Object? value) {
    if (value is List) {
      value.forEach(collect);
    } else if (value is Map) {
      value.keys.forEach(collect);
      value.values.forEach(collect);
    } else {
      final date = _parseDate(value);
      if (date == null) return;
      dates++;
      if (start == null || date.isBefore(start!)) start = date;
      if (end == null || date.isAfter(end!)) end = date;
    }
  }

  collect(data);
  // A lone boundary is not a term, and unrelated dates in metadata must
  // not cause unbounded 42-day requests. Try the next source of dates.
  if (dates < 2 || end!.difference(start!).inDays > 366) return null;
  return (start: start!, end: end!);
}

String _dateString(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

Iterable<Map<String, dynamic>> _lessons(
  Object? value, {
  void Function(Map<String, dynamic>)? onExam,
}) sync* {
  if (value is List) {
    for (final item in value) {
      yield* _lessons(item, onExam: onExam);
    }
  } else if (value is Map<String, dynamic>) {
    if (value.isEmpty) return;
    const wrappers = {'lesson', 'list', 'records', 'items', 'data'};
    var hasChildren = false;
    for (final entry in value.entries) {
      if (const {'exam', 'exams', 'examList'}.contains(entry.key)) {
        hasChildren = true;
        final rows = entry.value;
        if (onExam == null || rows == null) continue;
        if (rows is! List) throw _invalidLessonWindow;
        for (final exam in rows) {
          if (exam is! Map<String, dynamic>) throw _invalidLessonWindow;
          onExam(exam);
        }
        continue;
      }
      if ((entry.value is List || entry.value is Map) &&
          (wrappers.contains(entry.key) || _parseDate(entry.key) != null)) {
        hasChildren = true;
        yield* _lessons(entry.value, onExam: onExam);
      }
    }
    if (hasChildren) return;
    if (const {
      'id',
      'lessonDate',
      'lessonStartTime',
      'courseCode',
    }.any(value.containsKey)) {
      yield value;
      return;
    }
    throw _invalidLessonWindow;
  } else {
    throw _invalidLessonWindow;
  }
}

// Treating an unrecognized window as empty would delete previously imported
// sessions when another window in the same term has valid lessons.
const _invalidLessonWindow = WemustClientException(
  WemustAuthErrorCode.unexpectedResponse,
  'WeMUST 课表数据不完整，已停止同步。',
);

String? _nonemptyText(Object? value) {
  if (value is! String && value is! num) return null;
  final text = value.toString().trim();
  return text.isEmpty ? null : text;
}
