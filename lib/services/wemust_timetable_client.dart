import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'wemust_rsa.dart';

enum WemustAuthErrorCode {
  missingCredentials,
  invalidCredentials,
  accountLocked,
  captchaRequired,
  pageStructureChanged,
  tokenMissing,
  tokenExpired,
  networkError,
  apiError,
  unexpectedResponse,
}

class WemustClientException implements Exception {
  const WemustClientException(this.code, this.message, {this.serverCode});

  final WemustAuthErrorCode code;
  final String message;
  final String? serverCode;

  @override
  String toString() => 'WemustClientException(${code.name}): $message';
}

class WemustHttpRequest {
  const WemustHttpRequest({
    required this.method,
    required this.uri,
    required this.headers,
    this.body,
  });

  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final String? body;
}

class WemustHttpResponse {
  const WemustHttpResponse({
    required this.statusCode,
    this.headers = const {},
    this.body = '',
  });

  final int statusCode;
  final Map<String, List<String>> headers;
  final String body;

  Iterable<String> _headerValues(String name) sync* {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == name) yield* entry.value;
    }
  }

  bool get _isSuccessful => statusCode >= 200 && statusCode < 300;
}

/// Sends one HTTP request. Redirect handling and cookies belong to the client.
abstract interface class WemustHttpTransport {
  Future<WemustHttpResponse> send(WemustHttpRequest request);
}

class _IoWemustHttpTransport implements WemustHttpTransport {
  static const _timeout = Duration(seconds: 30);

  final _client = HttpClient()..connectionTimeout = _timeout;

  @override
  Future<WemustHttpResponse> send(WemustHttpRequest input) async {
    final request = await _client.openUrl(input.method, input.uri);
    request.followRedirects = false;
    input.headers.forEach(request.headers.set);
    final body = input.body;
    if (body != null) {
      final bytes = utf8.encode(body);
      request.contentLength = bytes.length;
      request.add(bytes);
    }

    final response = await request.close().timeout(
      _timeout,
      onTimeout: () {
        request.abort();
        throw TimeoutException('WeMUST did not respond in time.');
      },
    );
    final headers = <String, List<String>>{};
    response.headers.forEach((name, values) => headers[name] = values);
    return WemustHttpResponse(
      statusCode: response.statusCode,
      headers: headers,
      body: await response
          .timeout(_timeout)
          .transform(const Utf8Decoder(allowMalformed: true))
          .join(),
    );
  }

  void close() => _client.close();
}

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
    : _transport = transport ?? _IoWemustHttpTransport();

  static const casBase = 'https://login.must.edu.mo';
  static const timetableAppBase =
      'https://classtimetable-coes-wmweb.must.edu.mo';
  static const tokenCookieName = 'wm.class-timetable.at';
  static const coesApiBase = 'https://api.must.edu.mo/classtimetable-coes';

  static final _appUri = Uri.parse('$timetableAppBase/');
  static const _webHeaders = {
    HttpHeaders.userAgentHeader:
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    HttpHeaders.acceptLanguageHeader: 'zh-MO,zh;q=0.9,en;q=0.8',
  };
  static const _expiredTokenCodes = {
    'ACCESS_CHECK',
    'AUTHORIZATION_NULL_AND_VOID',
    'F_GET_TOKEN_FAILED',
  };

  final WemustHttpTransport _transport;

  void close() {
    final transport = _transport;
    if (transport is _IoWemustHttpTransport) transport.close();
  }

  Future<String> loginAndFetchToken({
    required String username,
    required String password,
  }) async {
    if (username.trim().isEmpty || password.isEmpty) {
      throw const WemustClientException(
        WemustAuthErrorCode.missingCredentials,
        '请输入学号和密码。',
      );
    }
    // Each login has its own cookies so concurrent logins cannot share tokens.
    final cookies = _CookieJar();
    final loginPage = await _followRedirects(
      WemustHttpRequest(method: 'GET', uri: _appUri, headers: _webHeaders),
      cookies,
    );
    if (!loginPage.response._isSuccessful) throw _unexpectedWebResponse;
    if (loginPage.uri.origin != casBase) return _readToken(cookies);

    final html = loginPage.response.body;
    final publicKey = _publicKey(html);
    final execution = _execution(html);
    if (publicKey == null || execution.isEmpty) throw _changedLoginPage;

    final body = Uri(
      queryParameters: {
        'username': _encryptCredential(username, publicKey),
        'password': _encryptCredential(password, publicKey),
        'capcha': '',
        'privacyPolicyId': 'on',
        'execution': execution,
        '_eventId': 'submit',
        'geolocation': '',
      },
    ).query;
    final result = await _followRedirects(
      WemustHttpRequest(
        method: 'POST',
        uri: loginPage.uri,
        headers: {
          ..._webHeaders,
          HttpHeaders.contentTypeHeader: 'application/x-www-form-urlencoded',
          HttpHeaders.refererHeader: loginPage.uri.toString(),
          'origin': casBase,
        },
        body: body,
      ),
      cookies,
    );
    if (result.uri.origin == casBase) throw _loginFailure(result.response.body);
    if (!result.response._isSuccessful) throw _unexpectedWebResponse;
    return _readToken(cookies);
  }

  static String _readToken(_CookieJar cookies) {
    final token = cookies.findToken(_appUri, tokenCookieName);
    if (token != null) return token;
    throw const WemustClientException(
      WemustAuthErrorCode.tokenMissing,
      '未取得 WeMUST 课表访问令牌。',
    );
  }

  Future<({Uri uri, WemustHttpResponse response})> _followRedirects(
    WemustHttpRequest request,
    _CookieJar cookies,
  ) async {
    var method = request.method;
    var uri = request.uri;
    var body = request.body;
    final headers = Map.of(request.headers);

    for (var redirects = 0; ; redirects++) {
      final cookie = cookies.headerFor(uri);
      final response = await _send(
        WemustHttpRequest(
          method: method,
          uri: uri,
          headers: {
            ...headers,
            if (cookie.isNotEmpty) HttpHeaders.cookieHeader: cookie,
          },
          body: body,
        ),
      );
      cookies.update(uri, response._headerValues(HttpHeaders.setCookieHeader));
      final status = response.statusCode;
      if (!const {301, 302, 303, 307, 308}.contains(status)) {
        return (uri: uri, response: response);
      }
      final location = response
          ._headerValues(HttpHeaders.locationHeader)
          .firstOrNull;
      if (redirects == 12 || location == null || location.trim().isEmpty) {
        throw _unexpectedWebResponse;
      }

      final target = Uri.tryParse(location.trim());
      if (target == null) throw _unexpectedWebResponse;
      uri = uri.resolveUri(target).removeFragment();
      if (!const {'http', 'https'}.contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) {
        throw _unexpectedWebResponse;
      }
      if (status == 301 || status == 302 || status == 303) {
        method = 'GET';
        body = null;
        headers.remove(HttpHeaders.contentTypeHeader);
      }
      // A 307 or 308 can carry the encrypted credentials to the next hop.
      if (body != null && !_isWemustHttpsUri(uri)) {
        throw _unexpectedWebResponse;
      }
    }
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
        final key =
            id ??
            (
              _nonemptyText(lesson['lessonDate']),
              _nonemptyText(lesson['courseCode']),
              _nonemptyText(lesson['classCode']),
              _nonemptyText(lesson['lessonStartTime']),
            );
        if (seen.add(key)) lessons.add(lesson);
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
    final response = await _send(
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
    final Object? data;
    try {
      data = jsonDecode(response.body);
    } on FormatException {
      throw WemustClientException(
        WemustAuthErrorCode.unexpectedResponse,
        'WeMUST 课表接口返回了无法解析的响应（HTTP ${response.statusCode}）。',
      );
    }
    if (data is Map && data['success'] == false) {
      final serverCode = _nonemptyText(data['errorCode']);
      final expired = _expiredTokenCodes.contains(serverCode);
      throw WemustClientException(
        expired
            ? WemustAuthErrorCode.tokenExpired
            : WemustAuthErrorCode.apiError,
        expired ? 'WeMUST 课表访问令牌已失效。' : 'WeMUST 课表接口请求失败。',
        serverCode: serverCode,
      );
    }
    if (!response._isSuccessful) {
      throw WemustClientException(
        WemustAuthErrorCode.apiError,
        'WeMUST 课表接口请求失败（HTTP ${response.statusCode}）。',
      );
    }
    return data is Map && data.containsKey('model') ? data['model'] : data;
  }

  Future<WemustHttpResponse> _send(WemustHttpRequest request) async {
    try {
      return await _transport.send(request);
    } on IOException {
      throw _networkError;
    } on TimeoutException {
      throw _networkError;
    }
  }
}

const _unexpectedWebResponse = WemustClientException(
  WemustAuthErrorCode.unexpectedResponse,
  'WeMUST 登录返回了异常响应。',
);
const _changedLoginPage = WemustClientException(
  WemustAuthErrorCode.pageStructureChanged,
  '无法读取 WeMUST 登录表单，页面结构可能已变更。',
);
const _networkError = WemustClientException(
  WemustAuthErrorCode.networkError,
  '无法连接 WeMUST，请检查网络后重试。',
);

final _assignedKey = RegExp(r'\bpublicKey\s*=\s*"([^"]+)"');
final _embeddedKey = RegExp(r'"(MIG[A-Za-z0-9+/=\s]{60,})"');
final _inputTag = RegExp(
  r'''<input\b((?:[^"'<>]|"[^"]*"|'[^']*')*)>''',
  caseSensitive: false,
);
final _htmlTag = RegExp(
  r'''<([a-z][\w:-]*)\b((?:[^"'<>]|"[^"]*"|'[^']*')*)>''',
  caseSensitive: false,
);
final _attribute = RegExp(
  r'''([^\s=/'"<>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?''',
);
final _whitespace = RegExp(r'\s+');
final _nonContent = RegExp(
  r'<!--.*?-->|<(script|style|template)\b[^>]*>.*?</\1\s*>',
  caseSensitive: false,
  dotAll: true,
);
final _hiddenStyle = RegExp(
  r'(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)\s*(?:!important\s*)?(?:;|$)',
  caseSensitive: false,
);

String? _publicKey(String html) =>
    _assignedKey.firstMatch(html)?[1] ?? _embeddedKey.firstMatch(html)?[1];

Map<String, String> _attributes(String text) => {
  for (final match in _attribute.allMatches(text))
    match[1]!.toLowerCase(): _decodeEntities(
      match[2] ?? match[3] ?? match[4] ?? '',
    ),
};

String _execution(String html) {
  for (final tag in _inputTag.allMatches(html)) {
    final attributes = _attributes(tag[1]!);
    if (attributes['name']?.toLowerCase() == 'execution') {
      return attributes['value'] ?? '';
    }
  }
  return '';
}

String _encryptCredential(String value, String publicKey) {
  try {
    return encryptWemustRsaPkcs1v15(value, publicKey);
  } on FormatException {
    throw _changedLoginPage;
  } on ArgumentError {
    throw const WemustClientException(
      WemustAuthErrorCode.invalidCredentials,
      '学号或密码长度超出 WeMUST 登录限制。',
    );
  }
}

WemustClientException _loginFailure(String html) {
  final visible = _visibleMarkup(html);
  final warning = _warningText(visible);
  if (RegExp(r'锁|鎖|lock|小時|小时|hour', caseSensitive: false).hasMatch(warning)) {
    return const WemustClientException(
      WemustAuthErrorCode.accountLocked,
      'WeMUST 账号已锁定，请稍后再试。',
    );
  }
  if (RegExp(r'驗證碼|验证码|captcha', caseSensitive: false).hasMatch(warning) ||
      _hasCaptchaPrompt(visible)) {
    return const WemustClientException(
      WemustAuthErrorCode.captchaRequired,
      'WeMUST 登录需要输入验证码。',
    );
  }
  return const WemustClientException(
    WemustAuthErrorCode.invalidCredentials,
    'WeMUST 学号或密码错误。',
  );
}

String _warningText(String html) {
  final warnings = <String>[];
  for (final tag in _htmlTag.allMatches(html)) {
    final classes = _attributes(tag[2]!)['class']?.split(_whitespace);
    if (classes?.contains('warning') != true) continue;
    final close = _closingTag(html, tag);
    if (close != null) {
      warnings.add(_plainText(html.substring(tag.end, close.start)));
    }
  }
  return warnings.join(' ');
}

String _visibleMarkup(String html) {
  final source = html.replaceAll(_nonContent, ' ');
  final visible = StringBuffer();
  var cursor = 0;
  for (final tag in _htmlTag.allMatches(source)) {
    if (tag.start < cursor) continue;
    final attributes = _attributes(tag[2]!);
    if (!attributes.containsKey('hidden') &&
        attributes['type']?.toLowerCase() != 'hidden' &&
        !_hiddenStyle.hasMatch(attributes['style'] ?? '')) {
      continue;
    }
    visible.write(source.substring(cursor, tag.start));
    cursor = _closingTag(source, tag)?.end ?? tag.end;
  }
  return (visible..write(source.substring(cursor))).toString();
}

RegExpMatch? _closingTag(String html, RegExpMatch opening) {
  final name = opening[1]!.toLowerCase();
  const voidTags = {
    'area',
    'base',
    'br',
    'col',
    'embed',
    'hr',
    'img',
    'input',
    'link',
    'meta',
    'param',
    'source',
    'track',
    'wbr',
  };
  if (voidTags.contains(name)) return null;
  final tags = RegExp(
    '''<(/?)${RegExp.escape(name)}(?=[\\s/>])(?:[^"'<>]|"[^"]*"|'[^']*')*>''',
    caseSensitive: false,
  );
  var depth = 1;
  for (final tag in tags.allMatches(html, opening.end)) {
    depth += tag[1] == '/' ? -1 : 1;
    if (depth == 0) return tag;
  }
  return null;
}

bool _hasCaptchaPrompt(String html) {
  final prompt = RegExp(
    r'(?:輸入|输入|填寫|填写)\s*(?:驗證碼|验证码)|enter.{0,20}captcha',
    caseSensitive: false,
  );
  if (prompt.hasMatch(_plainText(html))) return true;
  for (final tag in _inputTag.allMatches(html)) {
    final attributes = _attributes(tag[1]!);
    if (attributes.containsKey('disabled')) continue;
    if (prompt.hasMatch(attributes['placeholder'] ?? '')) return true;
    const names = {'captcha', 'capcha', 'verifycode'};
    if (names.contains(attributes['name']?.toLowerCase()) ||
        names.contains(attributes['id']?.toLowerCase())) {
      return true;
    }
  }
  return false;
}

String _plainText(String html) => _decodeEntities(
  html.replaceAll(RegExp(r'<[^>]*>'), ' '),
).replaceAll(_whitespace, ' ').trim();

final _entity = RegExp(
  r'&(#(?:[0-9]+|[xX][0-9a-fA-F]+)|amp|quot|apos|lt|gt|nbsp);',
);

String _decodeEntities(String text) => text.replaceAllMapped(_entity, (match) {
  final entity = match[1]!;
  if (entity.startsWith('#')) {
    final hex = entity[1].toLowerCase() == 'x';
    final code = int.tryParse(
      entity.substring(hex ? 2 : 1),
      radix: hex ? 16 : 10,
    );
    return code != null && code >= 0 && code <= 0x10ffff
        ? String.fromCharCode(code)
        : match[0]!;
  }
  return const {
    'amp': '&',
    'quot': '"',
    'apos': "'",
    'lt': '<',
    'gt': '>',
    'nbsp': ' ',
  }[entity]!;
});

bool _domainMatches(String host, String domain) =>
    host == domain || host.endsWith('.$domain');

bool _isWemustHttpsUri(Uri uri) =>
    uri.scheme == 'https' && _domainMatches(uri.host, 'must.edu.mo');

class _StoredCookie {
  const _StoredCookie(
    this.cookie,
    this.source,
    this.domain,
    this.hostOnly,
    this.path,
    this.expires,
  );

  final Cookie cookie;
  final Uri source;
  final String domain;
  final bool hostOnly;
  final String path;
  final DateTime? expires;

  bool matchesHost(Uri uri) =>
      (!cookie.secure || uri.scheme == 'https') &&
      (hostOnly ? uri.host == domain : _domainMatches(uri.host, domain));

  bool matchesPath(String requestPath) =>
      requestPath == path ||
      requestPath.startsWith(path.endsWith('/') ? path : '$path/');
}

class _CookieJar {
  final _cookies = <(String, String, String), _StoredCookie>{};

  void update(Uri uri, Iterable<String> setCookies) {
    final now = DateTime.now();
    for (final value in setCookies) {
      final Cookie cookie;
      try {
        cookie = Cookie.fromSetCookieValue(value);
      } on HttpException {
        continue;
      } on FormatException {
        continue;
      }
      final attributeDomain = cookie.domain?.toLowerCase().replaceFirst(
        RegExp(r'^\.'),
        '',
      );
      final domain = attributeDomain == null || attributeDomain.isEmpty
          ? uri.host
          : attributeDomain;
      if (!_domainMatches(uri.host, domain) ||
          (cookie.secure && uri.scheme != 'https')) {
        continue;
      }

      final attributePath = cookie.path;
      final lastSlash = uri.path.lastIndexOf('/');
      final path = attributePath != null && attributePath.startsWith('/')
          ? attributePath
          : lastSlash <= 0
          ? '/'
          : uri.path.substring(0, lastSlash);
      final key = (cookie.name, domain, path);
      final maxAge = cookie.maxAge;
      final expires = maxAge == null
          ? cookie.expires
          : now.add(Duration(seconds: maxAge.clamp(0, 3155760000)));
      if (expires != null && !expires.isAfter(now)) {
        _cookies.remove(key);
      } else {
        _cookies[key] = _StoredCookie(
          cookie,
          uri,
          domain,
          attributeDomain == null || attributeDomain.isEmpty,
          path,
          expires,
        );
      }
    }
  }

  Iterable<_StoredCookie> get _activeCookies {
    final now = DateTime.now();
    _cookies.removeWhere((_, c) => c.expires?.isAfter(now) == false);
    return _cookies.values;
  }

  String headerFor(Uri uri) {
    final path = uri.path.isEmpty ? '/' : uri.path;
    final cookies =
        _activeCookies
            .where((c) => c.matchesHost(uri) && c.matchesPath(path))
            .toList()
          ..sort((a, b) => b.path.length.compareTo(a.path.length));
    return cookies.map((c) => '${c.cookie.name}=${c.cookie.value}').join('; ');
  }

  String? findToken(Uri app, String name) {
    final candidates = _activeCookies.where(
      (c) =>
          c.cookie.name == name &&
          c.cookie.value.isNotEmpty &&
          _isWemustHttpsUri(c.source),
    );
    final token =
        candidates.where((c) => c.matchesHost(app)).firstOrNull ??
        candidates.firstOrNull;
    return token?.cookie.value;
  }
}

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
  void collect(Object? value) {
    if (value is List) {
      value.forEach(collect);
    } else if (value is Map) {
      value.keys.forEach(collect);
      value.values.forEach(collect);
    } else {
      final date = _parseDate(value);
      if (date == null) return;
      if (start == null || date.isBefore(start!)) start = date;
      if (end == null || date.isAfter(end!)) end = date;
    }
  }

  collect(data);
  return start == null ? null : (start: start!, end: end!);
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
    const wrappers = {'lesson', 'list', 'records', 'items', 'data'};
    var hasChildren = false;
    for (final entry in value.entries) {
      if ((entry.value is List || entry.value is Map) &&
          (wrappers.contains(entry.key) || _parseDate(entry.key) != null)) {
        hasChildren = true;
        yield* _lessons(entry.value);
      }
    }
    if (!hasChildren &&
        const {
          'id',
          'lessonDate',
          'lessonStartTime',
          'courseCode',
        }.any(value.containsKey)) {
      yield value;
    }
  }
}

String? _nonemptyText(Object? value) {
  if (value is! String && value is! num) return null;
  final text = value.toString().trim();
  return text.isEmpty ? null : text;
}
