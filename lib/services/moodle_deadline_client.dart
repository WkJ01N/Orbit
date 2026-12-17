import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:orbit/models/moodle_history.dart';

import 'must_cas_client.dart';

part 'moodle_assignments.dart';

class MoodleDeadlineEvent {
  const MoodleDeadlineEvent({
    required this.eventId,
    required this.title,
    required this.courseName,
    required this.courseShortName,
    this.courseId,
    required this.dueAt,
    required this.moduleName,
    required this.eventType,
    required this.actionable,
    this.hasActionStatus = true,
    this.assignmentId,
    this.courseModuleId,
    this.completedAt,
    this.url,
  });

  final String eventId;
  final String title;
  final String courseName;
  final String courseShortName;
  final int? courseId;
  final DateTime dueAt;
  final String moduleName;
  final String eventType;
  final bool actionable;

  /// Missing or malformed action metadata cannot confirm submission.
  final bool hasActionStatus;
  final String? url;
  final int? assignmentId;
  final int? courseModuleId;
  final DateTime? completedAt;
  bool get isAssignment => moduleName.toLowerCase() == 'assign';
  bool get isAssignmentDeadline =>
      isAssignment && _assignmentDeadlineTypes.contains(eventType);

  MoodleDeadlineEvent withAssignment(int? id, DateTime due) =>
      MoodleDeadlineEvent(
        eventId: eventId,
        title: title,
        courseName: courseName,
        courseShortName: courseShortName,
        courseId: courseId,
        dueAt: due,
        moduleName: moduleName,
        eventType: eventType,
        actionable: actionable,
        hasActionStatus: hasActionStatus,
        assignmentId: id,
        courseModuleId: courseModuleId,
        completedAt: completedAt,
        url: url,
      );
}

class MoodleDeadlineFetchResult {
  const MoodleDeadlineFetchResult({
    required this.events,
    required this.usedActionEventsApi,
    required this.windowStart,
    required this.windowEnd,
    bool? hasCompleteActionEvents,
    this.completions = const {},
    this.partial = false,
  }) : hasCompleteActionEvents = hasCompleteActionEvents ?? usedActionEventsApi;

  final List<MoodleDeadlineEvent> events;
  final bool usedActionEventsApi;
  final DateTime windowStart;
  final DateTime windowEnd;

  /// Pagination health only. Even a complete window omits rescheduled work.
  final bool hasCompleteActionEvents;

  /// A submitted assignment may have disappeared from the action calendar.
  final Map<String, DateTime> completions;
  final bool partial;

  /// Only the action API can confirm a transition to non-actionable.
  bool? confirmedActionable(MoodleDeadlineEvent event) =>
      usedActionEventsApi && event.hasActionStatus ? event.actionable : null;
}

typedef _MoodleFunction =
    Future<Map<String, dynamic>> Function(
      String name,
      Map<String, Object> args,
    );

class MoodleDeadlineClient {
  MoodleDeadlineClient({
    WemustHttpTransport? transport,
    String Function()? passportGenerator,
    DateTime Function()? now,
  }) : _cas = MustCasClient(transport: transport),
       _passportGenerator = passportGenerator ?? _newPassport,
       _now = now ?? DateTime.now;

  static const _origin = 'https://moodle.must.edu.mo';
  static const _allowedOrigins = {_origin, MustCasClient.casBase};
  static const _mobileScheme = 'moodlemobile';
  static const _mobileSchemes = {_mobileScheme};
  static const _actionEvents = 'core_calendar_get_action_events_by_timesort';
  static const _upcomingEvents = 'core_calendar_get_calendar_upcoming_view';
  static const _pageSize = 50;
  static const _maxPages = 10;
  static final _restEndpoint = Uri.parse('$_origin/webservice/rest/server.php');
  static final _webLogin = Uri.parse(
    '$_origin/login/index.php?authMustCAS=MustCAS',
  );
  static final _ajaxEndpoint = Uri.parse('$_origin/lib/ajax/service.php');

  final MustCasClient _cas;
  final String Function() _passportGenerator;
  final DateTime Function() _now;

  void close() => _cas.close();

  Future<String> loginAndFetchToken({
    required String username,
    required String password,
  }) async {
    final passport = _passportGenerator();
    final launch = Uri.parse('$_origin/admin/tool/mobile/launch.php').replace(
      queryParameters: {'service': 'moodle_mobile_app', 'passport': passport},
    );
    final page = await _login(
      launch,
      MustCasCookieJar(),
      username: username,
      password: password,
      stopOnSchemes: _mobileSchemes,
    );

    final String? callback;
    if (page.uri.scheme == _mobileScheme) {
      // Uri treats token=... as an authority and can lowercase the Base64.
      callback = page.response
          .headerValues(HttpHeaders.locationHeader)
          .firstOrNull;
    } else if (page.response.isSuccessful) {
      final html = decodeMustHtmlEntities(
        page.response.body,
      ).replaceAll(r'\/', '/');
      callback = _mobileLink.firstMatch(html)?[0];
    } else {
      callback = null;
    }
    if (callback == null) {
      throw const WemustClientException(
        WemustAuthErrorCode.tokenMissing,
        '未取得 Moodle 移动端访问令牌。',
      );
    }
    return _readMobileToken(callback.trim(), passport);
  }

  /// Uses the web session when Moodle's mobile launch supplies no callback.
  Future<MoodleDeadlineFetchResult> fetchDeadlines({
    required String username,
    required String password,
  }) async {
    final String token;
    try {
      token = await loginAndFetchToken(username: username, password: password);
    } on WemustClientException catch (error) {
      if (error.code != WemustAuthErrorCode.tokenMissing) rethrow;
      return fetchDeadlinesViaWebSession(
        username: username,
        password: password,
      );
    }
    return fetchDeadlinesWithToken(token);
  }

  Future<MoodleDeadlineFetchResult> fetchDeadlinesWithToken(
    String wstoken, {
    bool history = false,
    MoodleHistoryRun? report,
    Set<String>? pendingIds,
    SchoolSyncRequest? request,
  }) async {
    if (wstoken.trim().isEmpty) {
      throw const WemustClientException(
        WemustAuthErrorCode.tokenMissing,
        '缺少 Moodle 移动端访问令牌。',
      );
    }
    Future<Map<String, dynamic>> call(String name, Map<String, Object> args) {
      request?.checkActive();
      return _callRest(wstoken, name, args);
    }

    final assignments = _MoodleAssignments(
      call,
      _now(),
      history ? report : null,
    );
    if (history) {
      report?.start(MoodleHistorySource.assignments);
      try {
        return await assignments.history();
      } on WemustClientException catch (error) {
        if (!_unavailableFunctionCodes.contains(
          error.serverCode?.toLowerCase(),
        )) {
          rethrow;
        }
        report?.start(MoodleHistorySource.calendar);
        final fallback = await _calendarHistory(call, report);
        return assignments.checkCalendar(fallback, const {});
      }
    }
    final calendar = await _fetch(call);
    // The sync service supplies pendingIds (also when empty) for a full
    // reconciliation. Calendar-only callers can skip the catalogue read.
    if (pendingIds == null &&
        !calendar.events.any(
          (e) => e.assignmentId != null || e.courseModuleId != null,
        )) {
      return calendar;
    }
    return assignments.checkCalendar(
      calendar,
      pendingIds ?? const {},
      includeCutoffs: pendingIds != null,
    );
  }

  Future<MoodleDeadlineFetchResult> fetchDeadlinesViaWebSession({
    required String username,
    required String password,
    bool history = false,
    MoodleHistoryRun? report,
    SchoolSyncRequest? request,
  }) async {
    try {
      return await _fetchWebSession(
        username,
        password,
        history,
        request,
        report,
      );
    } on WemustClientException catch (error) {
      if (error.code != WemustAuthErrorCode.tokenExpired) rethrow;
      // Restart pagination once with a new cookie jar and matching sesskey.
      request?.checkActive();
      return _fetchWebSession(username, password, history, request, report);
    }
  }

  Future<MoodleDeadlineFetchResult> _fetchWebSession(
    String username,
    String password,
    bool history,
    SchoolSyncRequest? request,
    MoodleHistoryRun? report,
  ) async {
    if (history) report?.start(MoodleHistorySource.webCalendar);
    final cookies = MustCasCookieJar();
    final page = await _login(
      _webLogin,
      cookies,
      username: username,
      password: password,
    );
    if (!page.response.isSuccessful) throw _unexpectedResponse;

    final html = decodeMustHtmlEntities(page.response.body);
    final sesskey = _sesskeyPattern.firstMatch(html)?[1];
    final cookieHeader = cookies.headerFor(_ajaxEndpoint);
    if (sesskey == null ||
        !cookieHeader
            .split('; ')
            .any(
              (cookie) =>
                  cookie.startsWith('MoodleSession=') &&
                  cookie.length > 'MoodleSession='.length,
            )) {
      throw const WemustClientException(
        WemustAuthErrorCode.tokenMissing,
        '未取得 Moodle 网页会话。',
      );
    }
    Future<Map<String, dynamic>> call(String name, Map<String, Object> args) {
      request?.checkActive();
      return _callAjax(sesskey, cookies, name, args);
    }

    return history
        ? _calendarHistory(call, report)
        : _fetch(call, webOnly: true);
  }

  // The web session exposes calendar views but not the mobile assignment
  // service. Read all enrolled months, including items absent from actions.
  Future<MoodleDeadlineFetchResult> _calendarHistory(
    _MoodleFunction call,
    MoodleHistoryRun? report,
  ) async {
    final now = _now();
    var firstMonth = DateTime(now.year, now.month);
    final events = <String, MoodleDeadlineEvent>{};
    try {
      final catalogue = await call(
        'core_course_get_enrolled_courses_by_timeline_classification',
        {'classification': 'all', 'limit': 0},
      );
      final courses = catalogue['courses'];
      if (courses is! List) throw _unexpectedResponse;
      report?.count(MoodleCount.courses, courses.length);
      for (final course in courses.whereType<Map>()) {
        final start = _moodleDate(course['startdate']);
        if (start != null && start.year >= 2002 && start.isBefore(firstMonth)) {
          firstMonth = DateTime(start.year, start.month);
        }
      }
      final months =
          (now.year - firstMonth.year) * 12 + now.month - firstMonth.month + 1;
      var finished = 0;
      report?.progress(MoodleHistoryStage.calendar, 0, months);
      for (
        var month = DateTime(now.year, now.month);
        !month.isBefore(firstMonth);
        month = DateTime(month.year, month.month - 1)
      ) {
        final payload = await call('core_calendar_get_calendar_monthly_view', {
          'year': month.year,
          'month': month.month,
          'includenavigation': 0,
        });
        final weeks = payload['weeks'];
        if (weeks is! List) throw _unexpectedResponse;
        for (final week in weeks.whereType<Map>()) {
          if (week['days'] is! List) continue;
          for (final day in (week['days'] as List).whereType<Map>()) {
            if (day['events'] case final List items) {
              _appendEvents(events, items, now: now);
            }
          }
        }
        report?.progress(MoodleHistoryStage.calendar, ++finished, months);
      }
    } on WemustClientException catch (error) {
      if (error.code == WemustAuthErrorCode.tokenExpired) rethrow;
      if (events.isEmpty) {
        report?.progress(MoodleHistoryStage.calendar);
        return _fetch(call, history: true);
      }
    }
    return MoodleDeadlineFetchResult(
      events: _calendarDeadlines(
        events.values,
      ).where((e) => e.isAssignmentDeadline && !e.dueAt.isAfter(now)).toList(),
      usedActionEventsApi: false,
      partial: true,
      windowStart: firstMonth,
      windowEnd: now,
    );
  }

  Future<MustCasPage> _login(
    Uri start,
    MustCasCookieJar cookies, {
    required String username,
    required String password,
    Set<String> stopOnSchemes = const {},
  }) async {
    MustCasClient.validateCredentials(username: username, password: password);
    final page = await _cas.followRedirects(
      WemustHttpRequest(
        method: 'GET',
        uri: start,
        headers: MustCasClient.webHeaders,
      ),
      cookies,
      stopOnSchemes: stopOnSchemes,
      allowedOrigins: _allowedOrigins,
    );
    if (!MustCasClient.isCasUri(page.uri)) return page;
    return _cas.authenticateAtCas(
      page,
      cookies,
      username: username,
      password: password,
      stopOnSchemes: stopOnSchemes,
      allowedOrigins: _allowedOrigins,
    );
  }

  static String _readMobileToken(String callback, String passport) {
    final match = _mobileLink.matchAsPrefix(callback);
    if (match == null || match.end != callback.length) throw _invalidCallback;
    final String payload;
    try {
      final encoded = Uri.decodeComponent(match[1]!);
      if (!_base64Token.hasMatch(encoded)) throw _invalidCallback;
      // Normalize both the URL-safe alphabet and any missing padding.
      payload = utf8.decode(base64Decode(base64.normalize(encoded)));
    } on FormatException {
      throw _invalidCallback;
    } on ArgumentError {
      throw _invalidCallback;
    }

    final fields = payload.split(':::');
    if (fields.length < 2 || fields.length > 3) throw _invalidCallback;
    final signature = fields.first;
    final token = fields[1].trim();
    if (token.isEmpty ||
        (signature != _siteSignature(_origin, passport) &&
            signature != _siteSignature('$_origin/', passport))) {
      throw _invalidCallback;
    }
    return token;
  }

  Future<MoodleDeadlineFetchResult> _fetch(
    _MoodleFunction call, {
    bool history = false,
    bool webOnly = false,
  }) async {
    final now = _now();
    final windowStart = history
        ? DateTime.fromMillisecondsSinceEpoch(1000)
        : now.subtract(const Duration(days: 7));
    final windowEnd = history ? now : now.add(const Duration(days: 180));
    final args = <String, int>{
      'timesortfrom': windowStart.millisecondsSinceEpoch ~/ 1000,
      'timesortto': windowEnd.millisecondsSinceEpoch ~/ 1000,
      'limitnum': _pageSize,
      'limittononsuspendedevents': 1,
    };
    final events = <String, MoodleDeadlineEvent>{};
    var usedActionEventsApi = true;
    var hasCompleteActionEvents = false;
    try {
      final seenCursors = <int>{};
      var intact = true;
      var after = 0;
      for (var page = 0; page < (history ? 100 : _maxPages); page++) {
        final payload = await call(_actionEvents, {
          ...args,
          if (after > 0) 'aftereventid': after,
        });
        final items = _eventItems(payload);
        final valid = _appendEvents(events, items, now: now);
        final warnings = payload['warnings'];
        if (!valid ||
            (warnings != null && (warnings is! List || warnings.isNotEmpty))) {
          intact = false;
        }
        if (items.length < _pageSize) {
          hasCompleteActionEvents = intact;
          break;
        }
        // Pages are sorted by time. Event IDs can decrease between pages.
        final lastId = _positiveInt(payload['lastid']);
        if (items.length != _pageSize ||
            lastId == null ||
            !seenCursors.add(lastId)) {
          break;
        }
        after = lastId;
      }
    } on WemustClientException catch (error) {
      if (history ||
          error.code != WemustAuthErrorCode.apiError ||
          !_unavailableFunctionCodes.contains(
            error.serverCode?.toLowerCase(),
          )) {
        rethrow;
      }
      final payload = await call(_upcomingEvents, const {});
      events.clear();
      _appendEvents(
        events,
        _eventItems(payload),
        now: now,
        defaultActionableWhenMissing: true,
      );
      usedActionEventsApi = false;
    }
    return MoodleDeadlineFetchResult(
      events: List.unmodifiable(
        _calendarDeadlines(events.values).where(
          (e) => !history || (e.isAssignmentDeadline && !e.dueAt.isAfter(now)),
        ),
      ),
      partial:
          history ||
          webOnly &&
              events.values.any((e) => e.isAssignment && e.completedAt == null),
      usedActionEventsApi: usedActionEventsApi,
      windowStart: windowStart,
      windowEnd: windowEnd,
      hasCompleteActionEvents: hasCompleteActionEvents,
    );
  }

  Future<Map<String, dynamic>> _callRest(
    String token,
    String name,
    Map<String, Object> args,
  ) async {
    final response = await _cas.send(
      WemustHttpRequest(
        method: 'POST',
        uri: _restEndpoint,
        headers: const {
          HttpHeaders.contentTypeHeader: 'application/x-www-form-urlencoded',
          HttpHeaders.acceptHeader: 'application/json',
        },
        body: Uri(
          queryParameters: {
            'wstoken': token,
            'moodlewsrestformat': 'json',
            'wsfunction': name,
            for (final arg in args.entries) arg.key: arg.value.toString(),
          },
        ).query,
      ),
    );
    final payload = _responseObject(_decodeResponse(response), response);
    _checkServiceError(payload);
    _checkHttpStatus(response);
    return payload;
  }

  Future<Map<String, dynamic>> _callAjax(
    String sesskey,
    MustCasCookieJar cookies,
    String name,
    Map<String, Object> args,
  ) async {
    final uri = _ajaxEndpoint.replace(
      queryParameters: {'sesskey': sesskey, 'info': name},
    );
    final response = await _cas.send(
      WemustHttpRequest(
        method: 'POST',
        uri: uri,
        headers: {
          ...MustCasClient.webHeaders,
          HttpHeaders.contentTypeHeader: 'application/json',
          HttpHeaders.acceptHeader: 'application/json',
          HttpHeaders.cookieHeader: cookies.headerFor(uri),
          'origin': _origin,
        },
        body: jsonEncode([
          {'index': 0, 'methodname': name, 'args': args},
        ]),
      ),
    );
    cookies.update(uri, response.headerValues(HttpHeaders.setCookieHeader));
    final decoded = _decodeResponse(response);
    final envelope = _responseObject(
      decoded is List ? decoded.firstOrNull : decoded,
      response,
    );
    _checkServiceError(envelope);
    _checkHttpStatus(response);
    if (envelope['error'] != false ||
        envelope['data'] is! Map<String, dynamic>) {
      throw _unexpectedResponse;
    }
    return envelope['data'] as Map<String, dynamic>;
  }
}

const _invalidCallback = WemustClientException(
  WemustAuthErrorCode.unexpectedResponse,
  'Moodle 移动端登录回调校验失败。',
);
const _unexpectedResponse = WemustClientException(
  WemustAuthErrorCode.unexpectedResponse,
  'Moodle 返回了无法识别的响应。',
);
const _expiredSession = 'Moodle 会话已失效，请重新登录。';
const _serviceError = 'Moodle 日历请求失败。';

final _mobileLink = RegExp(
  r'''moodlemobile://token=([^\s"'<>\x60]*)''',
  caseSensitive: false,
);
final _base64Token = RegExp(r'^[A-Za-z0-9+/_-]+={0,2}$');
final _sesskeyPattern = RegExp(
  r'''["']sesskey["']\s*:\s*["']([A-Za-z0-9]+)["']''',
);

String _newPassport() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String _siteSignature(String origin, String passport) =>
    md5.convert(utf8.encode('$origin$passport')).toString();

const _unavailableFunctionCodes = {
  'invalidfunction',
  'servicenotavailable',
  'accessexception',
  'nopermissions',
  'accessdenied',
  'notallowed',
  'wsfunctionnotavailable',
};
const _expiredSessionCodes = {
  'invalidtoken',
  'expiredtoken',
  'requireloginerror',
  'servicerequireslogin',
  'invalidsesskey',
};
final _accessTokenFailure = RegExp(
  r'\b(?:invalid|expired|revoked)\s+(?:(?:web ?service|access|authentication|security)\s+)?token\b|'
  r'\btoken\b.{0,24}\b(?:expired|invalid|revoked|no longer valid|not valid|not found)\b|'
  r'(?:令牌|權杖|权杖).{0,10}(?:无效|無效|过期|過期|失效)|'
  r'(?:无效|無效|过期|過期|失效).{0,10}(?:令牌|權杖|权杖)',
  caseSensitive: false,
);

Object? _decodeResponse(WemustHttpResponse response) {
  if (response.statusCode == 401) _checkHttpStatus(response);
  try {
    return jsonDecode(response.body.trim());
  } on FormatException {
    _checkHttpStatus(response);
    throw _unexpectedResponse;
  }
}

Map<String, dynamic> _responseObject(
  Object? data,
  WemustHttpResponse response,
) {
  if (data is Map<String, dynamic>) return data;
  _checkHttpStatus(response);
  throw _unexpectedResponse;
}

void _checkHttpStatus(WemustHttpResponse response) {
  if (response.isSuccessful) return;
  final status = response.statusCode;
  throw WemustClientException(
    status == 401
        ? WemustAuthErrorCode.tokenExpired
        : WemustAuthErrorCode.apiError,
    status == 401 ? _expiredSession : _serviceError,
  );
}

void _checkServiceError(Map<String, dynamic> envelope) {
  final exception = envelope['exception'];
  final details = exception is Map<String, dynamic> ? exception : envelope;
  final serverCode =
      _text(details['errorcode']) ?? _text(envelope['errorcode']);
  if (exception == null && serverCode == null && envelope['error'] != true) {
    return;
  }
  final code = serverCode?.toLowerCase();
  final errorMessage =
      _text(details['message']) ?? _text(envelope['message']) ?? '';
  final expired =
      _expiredSessionCodes.contains(code) ||
      (code == 'accessexception' && _accessTokenFailure.hasMatch(errorMessage));
  // A server can echo private request parameters even in the error code.
  throw WemustClientException(
    expired ? WemustAuthErrorCode.tokenExpired : WemustAuthErrorCode.apiError,
    expired ? _expiredSession : _serviceError,
    serverCode:
        _expiredSessionCodes.contains(code) ||
            _unavailableFunctionCodes.contains(code)
        ? serverCode
        : null,
  );
}

List<dynamic> _eventItems(Map<String, dynamic> payload) {
  final events = payload['events'];
  if (events is List) return events;
  throw _unexpectedResponse;
}

bool _appendEvents(
  Map<String, MoodleDeadlineEvent> events,
  List<dynamic> items, {
  required DateTime now,
  bool defaultActionableWhenMissing = false,
}) {
  var intact = true;
  for (final item in items) {
    if (item is! Map<String, dynamic>) {
      intact = false;
      continue;
    }
    final event = _parseEvent(
      item,
      now: now,
      defaultActionableWhenMissing: defaultActionableWhenMissing,
    );
    if (event == null) {
      intact = false;
      continue;
    }
    if (_nonDeadlineTypes.contains(event.eventType)) continue;
    if (!event.hasActionStatus) intact = false;
    if (!event.isAssignmentDeadline &&
        !_deadlineTypes.contains(event.eventType) &&
        (!event.actionable ||
            _nonDeadlineTypes.contains(event.moduleName.toLowerCase()) ||
            _openingTitle.hasMatch(event.title))) {
      continue;
    }
    final old = events[event.eventId];
    if (old != null) intact = false;
    // Overlapping pages can disagree. Prefer pending or unknown to completed.
    if (old == null ||
        (!old.actionable && (event.actionable || !event.hasActionStatus))) {
      events[event.eventId] = event;
    }
  }
  return intact;
}

const _assignmentDeadlineTypes = {'due', 'close', 'cutoff'};
const _deadlineTypes = {'due', 'close', 'expectcompletionon'};

// A hard close can also be exported as a separate calendar event. Prefer
// the ordinary due event only when the two definitely refer to the same job.
Iterable<MoodleDeadlineEvent> _calendarDeadlines(
  Iterable<MoodleDeadlineEvent> events,
) {
  final due = events.where((e) => e.isAssignment && e.eventType == 'due');
  final ids = {for (final e in due) ?e.assignmentId};
  final modules = {for (final e in due) ?e.courseModuleId};
  return events.where(
    (e) =>
        !e.isAssignmentDeadline ||
        e.eventType == 'due' ||
        !(ids.contains(e.assignmentId) || modules.contains(e.courseModuleId)),
  );
}

const _nonDeadlineTypes = {
  'gradingdue',
  'open',
  'opens',
  'start',
  'starts',
  'opening',
  'quizopen',
};
final _openingTitle = RegExp(
  r'\b(?:assignment|quiz|activity|submission|submissions)\s+(?:open(?:s|ing)?|start(?:s|ing)?|begin(?:s|ning)?)\b|'
  r'\b(?:opens|starts|begins)\s*$|'
  r'(?:测验|測驗|作业|作業|提交|活动|活動).{0,4}(?:开始|開始|开放|開放)|'
  r'(?:开始|開始|开放|開放)(?:提交|时间|時間)',
  caseSensitive: false,
);

MoodleDeadlineEvent? _parseEvent(
  Map<String, dynamic> event, {
  required DateTime now,
  bool defaultActionableWhenMissing = false,
}) {
  final id = event['id'] ?? event['eventid'];
  final eventId = id is int && id > 0 ? id.toString() : _text(id);
  final title = _text(event['name']) ?? _text(event['title']);
  final eventType = _text(event['eventtype'])?.toLowerCase() ?? '';
  final moduleName = _text(event['modulename']) ?? '';
  final assignment =
      moduleName.toLowerCase() == 'assign' &&
      _assignmentDeadlineTypes.contains(eventType);
  final timestamp =
      _unixSeconds(event['timesort']) ??
      _unixSeconds(event['timestart']) ??
      (assignment
          ? _unixSeconds(event['duedate']) ?? _unixSeconds(event['cutoffdate'])
          : null);
  if (eventId == null || title == null || timestamp == null) return null;
  final action = event['action'];
  final actionable = switch (action) {
    Map metadata => switch (metadata['actionable']) {
      true || 1 || '1' || 'true' => true,
      false || 0 || '0' || 'false' => false,
      _ => null,
    },
    _ => null,
  };
  final course = event['course'] is Map ? event['course'] as Map : const {};
  return MoodleDeadlineEvent(
    eventId: eventId,
    title: title,
    courseName:
        _text(course['fullname']) ??
        _text(event['coursefullname']) ??
        _text(event['coursename']) ??
        '',
    courseShortName:
        _text(course['shortname']) ?? _text(event['courseshortname']) ?? '',
    courseId: _positiveInt(course['id']) ?? _positiveInt(event['courseid']),
    courseModuleId:
        _positiveInt(event['cmid']) ?? _positiveInt(event['instance']),
    assignmentId: _positiveInt(event['assignmentid']),
    completedAt:
        _confirmedCompletion(event['completiondata'], now) ??
        _submittedAt(event['submission'], now),
    dueAt: DateTime.fromMillisecondsSinceEpoch(timestamp * 1000),
    moduleName: moduleName,
    eventType: eventType,
    actionable:
        actionable ??
        (action == null &&
            ((defaultActionableWhenMissing &&
                    _deadlineTypes.contains(eventType)) ||
                (assignment &&
                    eventType != 'due' &&
                    timestamp * 1000 > now.millisecondsSinceEpoch))),
    hasActionStatus: actionable != null,
    url:
        _text(event['url']) ??
        (action is Map ? _text(action['url']) : null) ??
        _text(event['viewurl']),
  );
}

int? _positiveInt(Object? value) {
  final number = switch (value) {
    int n => n,
    String text => int.tryParse(text.trim(), radix: 10),
    _ => null,
  };
  return number != null && number > 0 ? number : null;
}

int? _unixSeconds(Object? value) {
  final number = _positiveInt(value);
  // Dart DateTime supports up to 100 million days from the Unix epoch.
  return number != null && number <= 8640000000000 ? number : null;
}

String? _text(Object? value) {
  if (value is! String) return null;
  final text = decodeMustHtmlEntities(value).trim();
  return text.isEmpty ? null : text;
}
