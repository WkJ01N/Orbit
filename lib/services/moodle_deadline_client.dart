import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'must_cas_client.dart';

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
}

class MoodleDeadlineFetchResult {
  const MoodleDeadlineFetchResult({
    required this.events,
    required this.usedActionEventsApi,
    required this.windowStart,
    required this.windowEnd,
    bool? hasCompleteActionEvents,
  }) : hasCompleteActionEvents = hasCompleteActionEvents ?? usedActionEventsApi;

  final List<MoodleDeadlineEvent> events;
  final bool usedActionEventsApi;
  final DateTime windowStart;
  final DateTime windowEnd;

  /// Pagination health only. Even a complete window omits rescheduled work.
  final bool hasCompleteActionEvents;

  /// Only the action API can confirm a transition to non-actionable.
  bool? confirmedActionable(MoodleDeadlineEvent event) =>
      usedActionEventsApi && event.hasActionStatus ? event.actionable : null;
}

typedef _MoodleFunction =
    Future<Map<String, dynamic>> Function(String name, Map<String, int> args);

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
    String wstoken,
  ) async {
    if (wstoken.trim().isEmpty) {
      throw const WemustClientException(
        WemustAuthErrorCode.tokenMissing,
        '缺少 Moodle 移动端访问令牌。',
      );
    }
    return _fetch((name, args) => _callRest(wstoken, name, args));
  }

  Future<MoodleDeadlineFetchResult> fetchDeadlinesViaWebSession({
    required String username,
    required String password,
  }) async {
    try {
      return await _fetchWebSession(username, password);
    } on WemustClientException catch (error) {
      if (error.code != WemustAuthErrorCode.tokenExpired) rethrow;
      // Restart pagination once with a new cookie jar and matching sesskey.
      return _fetchWebSession(username, password);
    }
  }

  Future<MoodleDeadlineFetchResult> _fetchWebSession(
    String username,
    String password,
  ) async {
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
    return _fetch((name, args) => _callAjax(sesskey, cookies, name, args));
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

  Future<MoodleDeadlineFetchResult> _fetch(_MoodleFunction call) async {
    final now = _now();
    final windowStart = now.subtract(const Duration(days: 7));
    final windowEnd = now.add(const Duration(days: 180));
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
      for (var page = 0; page < _maxPages; page++) {
        final payload = await call(_actionEvents, {
          ...args,
          if (after > 0) 'aftereventid': after,
        });
        final items = _eventItems(payload);
        final valid = _appendEvents(events, items);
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
      if (error.code != WemustAuthErrorCode.apiError ||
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
        defaultActionableWhenMissing: true,
      );
      usedActionEventsApi = false;
    }
    return MoodleDeadlineFetchResult(
      events: List.unmodifiable(events.values),
      usedActionEventsApi: usedActionEventsApi,
      windowStart: windowStart,
      windowEnd: windowEnd,
      hasCompleteActionEvents: hasCompleteActionEvents,
    );
  }

  Future<Map<String, dynamic>> _callRest(
    String token,
    String name,
    Map<String, int> args,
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
    Map<String, int> args,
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
      defaultActionableWhenMissing: defaultActionableWhenMissing,
    );
    if (event == null) {
      intact = false;
      continue;
    }
    if (_nonDeadlineTypes.contains(event.eventType)) continue;
    if (!event.hasActionStatus) intact = false;
    if (!_deadlineTypes.contains(event.eventType) &&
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

const _deadlineTypes = {'due', 'close', 'expectcompletionon'};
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
  bool defaultActionableWhenMissing = false,
}) {
  final id = event['id'] ?? event['eventid'];
  final eventId = id is int && id > 0 ? id.toString() : _text(id);
  final title = _text(event['name']) ?? _text(event['title']);
  final timestamp =
      _unixSeconds(event['timesort']) ?? _unixSeconds(event['timestart']);
  if (eventId == null || title == null || timestamp == null) return null;

  final eventType = _text(event['eventtype'])?.toLowerCase() ?? '';
  final action = event['action'];
  final actionable = switch (action) {
    Map metadata => switch (metadata['actionable']) {
      true || 1 || '1' || 'true' => true,
      false || 0 || '0' || 'false' => false,
      _ => null,
    },
    _ => null,
  };
  final moduleName = _text(event['modulename']) ?? '';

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
    dueAt: DateTime.fromMillisecondsSinceEpoch(timestamp * 1000),
    moduleName: moduleName,
    eventType: eventType,
    actionable:
        actionable ??
        (action == null &&
            defaultActionableWhenMissing &&
            _deadlineTypes.contains(eventType)),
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
