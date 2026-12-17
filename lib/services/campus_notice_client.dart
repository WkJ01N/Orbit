import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import '../models/campus_notice.dart';
import 'must_cas_client.dart';
import 'wemust_signature.dart';

typedef NoticePage = ({List<CampusNotice> items, bool hasMore});

/// The student portal uses its own CAS session. Never forward timetable tokens.
class CampusNoticeClient {
  CampusNoticeClient({WemustHttpTransport? transport})
    : _cas = MustCasClient(transport: transport);

  static const _origin = 'https://student-wmweb.must.edu.mo';
  static const _origins = {MustCasClient.casBase, _origin};
  static const _path = '$_origin/x-info-portal-api/article-portals';
  static const pageSize = 20;

  final MustCasClient _cas;
  MustCasCookieJar? _session;
  void close() => _cas.close();

  Future<void> connect({
    required String username,
    required String password,
  }) async {
    if (_session != null) return;
    MustCasClient.validateCredentials(username: username, password: password);
    final cookies = MustCasCookieJar();
    final login = await _cas.followRedirects(
      WemustHttpRequest(
        method: 'GET',
        uri: Uri.parse(
          '${MustCasClient.casBase}/login',
        ).replace(queryParameters: const {'service': '$_origin/'}),
        headers: MustCasClient.webHeaders,
      ),
      cookies,
      allowedOrigins: _origins,
    );
    final result = MustCasClient.isCasUri(login.uri)
        ? await _cas.authenticateAtCas(
            login,
            cookies,
            username: username,
            password: password,
            allowedOrigins: _origins,
          )
        : login;
    if (!result.response.isSuccessful ||
        result.uri.origin != _origin ||
        cookies.headerFor(Uri.parse(_path)).isEmpty) {
      throw MustCasClient.unexpectedWebResponse;
    }
    _session = cookies;
  }

  Future<NoticePage> fetch(
    NoticeChannel channel, {
    required int page,
    required bool english,
  }) async {
    final session = _session;
    if (session == null) throw _expired;
    final pinned = channel == NoticeChannel.important;
    final params = {
      'lang': english ? 'en_US' : 'zh_MO',
      'nonce': md5.convert(utf8.encode(const Uuid().v4())).toString(),
      if (!pinned) ...{
        'category': channel.category,
        'offsetStart': '$page',
        'maxPageItems': '$pageSize',
      },
    };
    params['signature'] = createWemustSignature(params, salt: 'wm-info-portal');
    final uri = Uri.parse(
      pinned ? '$_path/top-notice' : _path,
    ).replace(queryParameters: params);
    final response = await _cas.send(
      WemustHttpRequest(
        method: 'GET',
        uri: uri,
        headers: {
          ...MustCasClient.webHeaders,
          HttpHeaders.cookieHeader: session.headerFor(uri),
          HttpHeaders.acceptHeader: 'application/json',
          'X-Requested-With': 'XMLHttpRequest',
        },
      ),
    );
    if (response.statusCode == 401 ||
        response.statusCode == 403 ||
        response.statusCode ~/ 100 == 3) {
      _session = null;
      throw _expired;
    }
    session.update(uri, response.headerValues(HttpHeaders.setCookieHeader));
    if (!response.isSuccessful) throw MustCasClient.unexpectedWebResponse;
    final Object? data;
    try {
      data = jsonDecode(response.body);
    } on FormatException {
      _session = null;
      throw MustCasClient.unexpectedWebResponse;
    }
    if (data is! Map) throw MustCasClient.unexpectedWebResponse;
    if (pinned && data['errorCode'] == 'NO_EXISTS') {
      return (items: const <CampusNotice>[], hasMore: false);
    }
    if (const {
      'ACCESS_CHECK',
      'F_GET_TOKEN_FAILED',
      'AUTHORIZATION_NULL_AND_VOID',
      'F_REFRESH_TOKEN_FAILED',
    }.contains(data['errorCode'])) {
      _session = null;
      throw _expired;
    }
    if (data['success'] == false) {
      throw const WemustClientException(
        WemustAuthErrorCode.apiError,
        'Portal unavailable',
      );
    }
    final raw = pinned
        ? [if (data['model'] != null) data['model']]
        : data['data'];
    if (raw is! List || (pinned && !data.containsKey('model'))) {
      throw MustCasClient.unexpectedWebResponse;
    }
    final items = raw
        .whereType<Map>()
        .map((value) => CampusNotice.parse(channel, value))
        .whereType<CampusNotice>()
        .toList();
    if (raw.isNotEmpty && items.isEmpty) {
      throw MustCasClient.unexpectedWebResponse;
    }
    final total = int.tryParse('${data['total']}');
    return (
      items: items,
      hasMore:
          !pinned &&
          raw.isNotEmpty &&
          (total == null ? raw.length >= pageSize : page * pageSize < total),
    );
  }

  static const _expired = WemustClientException(
    WemustAuthErrorCode.tokenExpired,
    'Portal session expired',
  );
}
