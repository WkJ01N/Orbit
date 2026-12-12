import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

  Iterable<String> headerValues(String name) sync* {
    final normalizedName = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == normalizedName) yield* entry.value;
    }
  }

  bool get isSuccessful => statusCode >= 200 && statusCode < 300;
}

/// Sends one HTTP request. Redirect handling and cookies belong to the client.
abstract interface class WemustHttpTransport {
  Future<WemustHttpResponse> send(WemustHttpRequest request);
}

/// Stops waiting even if a platform call never completes. Call [checkActive]
/// again before committing the result of work which cannot itself be aborted.
class SchoolSyncRequest {
  final _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;

  void cancel() {
    if (!isCancelled) _cancelled.complete();
  }

  void checkActive() {
    if (isCancelled) throw _networkError;
  }

  Future<T> waitFor<T>(Future<T> work) async {
    final result = await Future.any<T>([
      work,
      _cancelled.future.then<T>((_) => throw _networkError),
    ]);
    checkActive();
    return result;
  }
}

/// A redirect chain owns its connection pool, deadline and decoded byte
/// allowance. Aborting one exchange must not interrupt another login.
class _HttpExchange {
  _HttpExchange(this._transport, this._timeout, this._remainingBytes);

  final WemustHttpTransport? _transport;
  final Duration _timeout;
  final _elapsed = Stopwatch()..start();
  final cancellation = SchoolSyncRequest();
  int _remainingBytes;
  HttpClient? _client;
  HttpClientRequest? _request;
  StreamIterator<List<int>>? _body;

  void _check() {
    cancellation.checkActive();
    if (_elapsed.elapsed >= _timeout) throw _networkError;
  }

  void _consume(int length) {
    _check();
    _remainingBytes -= length;
    if (_remainingBytes < 0) throw _responseTooLarge;
  }

  Future<WemustHttpResponse> send(WemustHttpRequest input) async {
    _check();
    final transport = _transport;
    if (transport != null) {
      final response = await transport.send(input);
      _check();
      if (response.body.length > _remainingBytes) throw _responseTooLarge;
      _consume(utf8.encode(response.body).length);
      return response;
    }

    final client = _client ??= HttpClient()..connectionTimeout = _timeout;
    final request = await client.openUrl(input.method, input.uri);
    if (cancellation.isCancelled) {
      request.abort();
      throw _networkError;
    }
    _request = request;
    _check();
    request.followRedirects = false;
    input.headers.forEach(request.headers.set);
    final body = input.body;
    if (body != null) {
      final bytes = utf8.encode(body);
      request.contentLength = bytes.length;
      request.add(bytes);
    }

    final response = await request.close();
    _request = null;
    _check();
    if (response.contentLength > _remainingBytes) throw _responseTooLarge;
    final headers = <String, List<String>>{};
    response.headers.forEach((name, values) => headers[name] = values);
    // Also count chunked and automatically decompressed data before retaining
    // any of it. The Content-Length may describe a much smaller gzip body.
    final chunks = _body = StreamIterator<List<int>>(response);
    final bytes = BytesBuilder();
    while (await chunks.moveNext()) {
      _consume(chunks.current.length);
      bytes.add(chunks.current);
    }
    _body = null;
    _check();
    return WemustHttpResponse(
      statusCode: response.statusCode,
      headers: headers,
      body: utf8.decode(bytes.takeBytes(), allowMalformed: true),
    );
  }

  void close() {
    cancellation.cancel();
    // Subscription cleanup may itself wait for the peer to disconnect.
    _body?.cancel().ignore();
    _request?.abort();
    _client?.close(force: true);
  }
}

typedef MustCasPage = ({Uri uri, WemustHttpResponse response});

class MustCasClient {
  MustCasClient({
    this._transport,
    this.timeout = const Duration(seconds: 30),
    this.maxHtmlBytes = 2 * 1024 * 1024,
    this.maxJsonBytes = 8 * 1024 * 1024,
  });

  static const casBase = 'https://login.must.edu.mo';
  static const webHeaders = {
    HttpHeaders.userAgentHeader:
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    HttpHeaders.acceptLanguageHeader: 'zh-MO,zh;q=0.9,en;q=0.8',
  };
  static const unexpectedWebResponse = WemustClientException(
    WemustAuthErrorCode.unexpectedResponse,
    'WeMUST 登录返回了异常响应。',
  );

  final Duration timeout;
  final int maxHtmlBytes;
  final int maxJsonBytes;
  final WemustHttpTransport? _transport;
  final _active = <SchoolSyncRequest>{};
  bool _closed = false;

  void close() {
    _closed = true;
    for (final request in _active) {
      request.cancel();
    }
  }

  Future<T> _run<T>(
    int byteLimit,
    Future<T> Function(_HttpExchange) action,
  ) async {
    if (_closed) throw _networkError;
    final exchange = _HttpExchange(_transport, timeout, byteLimit);
    final request = exchange.cancellation;
    _active.add(request);
    final timer = Timer(timeout, request.cancel);
    try {
      final result = await request.waitFor(action(exchange));
      exchange._check();
      return result;
    } on IOException {
      throw _networkError;
    } on TimeoutException {
      throw _networkError;
    } finally {
      timer.cancel();
      _active.remove(request);
      exchange.close();
    }
  }

  static bool isCasUri(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host == 'login.must.edu.mo' &&
      uri.port == 443 &&
      uri.userInfo.isEmpty;

  static void validateCredentials({
    required String username,
    required String password,
  }) {
    if (username.trim().isEmpty || password.isEmpty) {
      throw const WemustClientException(
        WemustAuthErrorCode.missingCredentials,
        '请输入学号和密码。',
      );
    }
  }

  /// Follows HTTP redirects, updating the cookies in this session. A requested
  /// callback scheme returns the redirect response without making a request.
  /// Use the original Location header for case-sensitive callback payloads.
  /// When provided, [allowedOrigins] limits requests to those HTTPS origins.
  Future<MustCasPage> followRedirects(
    WemustHttpRequest request,
    MustCasCookieJar cookies, {
    Set<String> stopOnSchemes = const {},
    Set<String>? allowedOrigins,
  }) => _run(
    maxHtmlBytes,
    (exchange) => _followRedirects(
      exchange,
      request,
      cookies,
      stopOnSchemes: stopOnSchemes,
      allowedOrigins: allowedOrigins,
    ),
  );

  Future<MustCasPage> _followRedirects(
    _HttpExchange exchange,
    WemustHttpRequest request,
    MustCasCookieJar cookies, {
    required Set<String> stopOnSchemes,
    required Set<String>? allowedOrigins,
  }) async {
    var method = request.method;
    var uri = request.uri;
    var body = request.body;
    final headers = Map.of(request.headers);

    for (var redirects = 0; ; redirects++) {
      if (allowedOrigins != null &&
          (uri.scheme != 'https' ||
              uri.host.isEmpty ||
              uri.userInfo.isNotEmpty ||
              !allowedOrigins.contains(uri.origin))) {
        throw unexpectedWebResponse;
      }
      final cookie = cookies.headerFor(uri);
      final response = await exchange.send(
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
      cookies.update(uri, response.headerValues(HttpHeaders.setCookieHeader));
      final status = response.statusCode;
      if (!const {301, 302, 303, 307, 308}.contains(status)) {
        return (uri: uri, response: response);
      }
      final location = response
          .headerValues(HttpHeaders.locationHeader)
          .firstOrNull;
      if (redirects == 12 || location == null || location.trim().isEmpty) {
        throw unexpectedWebResponse;
      }

      final target = Uri.tryParse(location.trim());
      if (target == null) throw unexpectedWebResponse;
      if (target.hasScheme && stopOnSchemes.contains(target.scheme)) {
        return (uri: target, response: response);
      }
      uri = uri.resolveUri(target).removeFragment();
      if (!const {'http', 'https'}.contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) {
        throw unexpectedWebResponse;
      }
      if (status == 301 || status == 302 || status == 303) {
        method = 'GET';
        body = null;
        headers.remove(HttpHeaders.contentTypeHeader);
      }
      // A 307 or 308 can carry the encrypted credentials to the next hop.
      if (body != null && !_isMustHttpsUri(uri)) {
        throw unexpectedWebResponse;
      }
    }
  }

  Future<MustCasPage> authenticateAtCas(
    MustCasPage loginPage,
    MustCasCookieJar cookies, {
    required String username,
    required String password,
    Set<String> stopOnSchemes = const {},
    Set<String>? allowedOrigins,
  }) async {
    validateCredentials(username: username, password: password);
    if (!isCasUri(loginPage.uri) || !loginPage.response.isSuccessful) {
      throw unexpectedWebResponse;
    }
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
    final result = await followRedirects(
      WemustHttpRequest(
        method: 'POST',
        uri: loginPage.uri,
        headers: {
          ...webHeaders,
          HttpHeaders.contentTypeHeader: 'application/x-www-form-urlencoded',
          HttpHeaders.refererHeader: loginPage.uri.toString(),
          'origin': casBase,
        },
        body: body,
      ),
      cookies,
      stopOnSchemes: stopOnSchemes,
      allowedOrigins: allowedOrigins,
    );
    if (isCasUri(result.uri)) throw loginFailure(result.response.body);
    return result;
  }

  static WemustClientException loginFailure(String html) =>
      _classifyLoginFailure(html);

  /// Sends a single timetable or Moodle API request without following redirects.
  Future<WemustHttpResponse> send(WemustHttpRequest request) =>
      _run(maxJsonBytes, (exchange) => exchange.send(request));
}

const _responseTooLarge = WemustClientException(
  WemustAuthErrorCode.unexpectedResponse,
  '校方响应超出大小限制，已停止同步。',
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
    match[1]!.toLowerCase(): decodeMustHtmlEntities(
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

WemustClientException _classifyLoginFailure(String html) {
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

String _plainText(String html) => decodeMustHtmlEntities(
  html.replaceAll(RegExp(r'<[^>]*>'), ' '),
).replaceAll(_whitespace, ' ').trim();

final _entity = RegExp(
  r'&(#(?:[0-9]+|[xX][0-9a-fA-F]+)|amp|quot|apos|lt|gt|nbsp);',
);

String decodeMustHtmlEntities(String text) =>
    text.replaceAllMapped(_entity, (match) {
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

bool _isMustHttpsUri(Uri uri) =>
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

class MustCasCookieJar {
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
          _isMustHttpsUri(c.source),
    );
    final token =
        candidates.where((c) => c.matchesHost(app)).firstOrNull ??
        candidates.firstOrNull;
    return token?.cookie.value;
  }
}
