import 'dart:convert';
import 'dart:io';

import 'must_cas_client.dart';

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
    this.studentName,
    this.studentNumber,
  });

  final List<Map<String, dynamic>> lessons;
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
    }
    return _readToken(cookies);
  }

  static String _readToken(MustCasCookieJar cookies) {
    final token = cookies.findToken(_appUri, tokenCookieName);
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
      for (final lesson in _lessons(model)) {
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
    final first = lessons.firstOrNull;
    return WemustTermFetchResult(
      lessons: List.unmodifiable(lessons),
      studentName: _nonemptyText(first?['currUsername']),
      studentNumber: _nonemptyText(first?['currUserno']),
    );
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

Iterable<Map<String, dynamic>> _lessons(Object? value) sync* {
  if (value is List) {
    for (final item in value) {
      yield* _lessons(item);
    }
  } else if (value is Map<String, dynamic>) {
    if (value.isEmpty) return;
    const wrappers = {'lesson', 'list', 'records', 'items', 'data'};
    var hasChildren = false;
    for (final entry in value.entries) {
      if ((entry.value is List || entry.value is Map) &&
          (wrappers.contains(entry.key) || _parseDate(entry.key) != null)) {
        hasChildren = true;
        yield* _lessons(entry.value);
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
