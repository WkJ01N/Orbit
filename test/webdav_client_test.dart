import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/services/webdav_client.dart';

class _Transport implements WebDavHttpTransport {
  _Transport(this.respond);

  final WebDavHttpResponse Function(WebDavHttpRequest) respond;
  final requests = <WebDavHttpRequest>[];

  @override
  Future<WebDavHttpResponse> send(WebDavHttpRequest request) async {
    requests.add(request);
    return respond(request);
  }
}

class _StalledClient implements HttpClient {
  final pending = Completer<HttpClientRequest>();
  bool forceClosed = false;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => pending.future;

  @override
  void close({bool force = false}) => forceClosed = force;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

WebDavHttpResponse _multistatus(String resources) => WebDavHttpResponse(
  statusCode: 207,
  body: utf8.encode('<multistatus xmlns="DAV:">$resources</multistatus>'),
);

const _credentials = WebDavCredentials(
  config: WebDavConfig(serverUrl: 'https://cloud.example/dav/', username: '用户'),
  password: '密码:é',
);

TypeMatcher<WebDavException> _hasError(
  WebDavErrorCode code, {
  int? statusCode,
}) {
  final matcher = isA<WebDavException>().having((e) => e.code, 'code', code);
  return statusCode == null
      ? matcher
      : matcher.having((e) => e.statusCode, 'status code', statusCode);
}

void main() {
  test('normalizes URLs and paths and keeps account identity stable', () {
    const canonical = WebDavConfig(
      serverUrl: 'https://cloud.example/dav',
      remotePath: '/Orbit/我的课表',
      username: 'User',
    );
    const variant = WebDavConfig(
      serverUrl: ' HTTPS://CLOUD.EXAMPLE:443//dav/// ',
      remotePath: ' //Orbit//我的课表// ',
      username: ' user ',
    );

    expect(variant.normalizedServerUrl, canonical.normalizedServerUrl);
    expect(variant.normalizedRemotePath, canonical.normalizedRemotePath);
    expect(variant.accountUid, canonical.accountUid);
    expect(canonical.accountUid, matches(r'^webdav:[a-f\d]{24}$'));
    final account = canonical.toSyncAccount();
    expect(account.uid, canonical.accountUid);
    expect(account.email, 'User');
    expect(account.username, 'cloud.example');
    expect(
      variant.resolvePath('snapshots/course schedule.json').toString(),
      'https://cloud.example/dav/Orbit/%E6%88%91%E7%9A%84%E8%AF%BE%E8%A1%A8/'
      'snapshots/course%20schedule.json',
    );
  });

  test('rejects raw and encoded traversal before sending a request', () async {
    final transport = _Transport(
      (_) => const WebDavHttpResponse(statusCode: 200),
    );
    final client = WebDavClient(transport: transport);
    for (final path in [
      '../outside.json',
      '%2e%2e/outside.json',
      '%252e%252e/outside.json',
      '..%2foutside.json',
      r'..\outside.json',
    ]) {
      await expectLater(
        client.getFile(_credentials, path),
        throwsA(_hasError(WebDavErrorCode.invalidConfig)),
        reason: path,
      );
    }
    for (final serverUrl in [
      'https://cloud.example/dav/%2e%2e',
      'https://user:secret@cloud.example/dav',
      'http://192.168.0.2/dav',
    ]) {
      await expectLater(
        client.testConnection(
          WebDavCredentials(
            config: WebDavConfig(serverUrl: serverUrl, username: 'user'),
            password: 'secret',
          ),
        ),
        throwsA(_hasError(WebDavErrorCode.invalidConfig)),
      );
    }
    expect(transport.requests, isEmpty);
  });

  test('rejects non-Basic usernames without sending a request', () async {
    final transport = _Transport(
      (_) => const WebDavHttpResponse(statusCode: 207),
    );
    final client = WebDavClient(transport: transport);
    for (final username in [' ', 'name:realm', 'name\n']) {
      await expectLater(
        client.testConnection(
          WebDavCredentials(
            config: WebDavConfig(
              serverUrl: _credentials.config.serverUrl,
              username: username,
            ),
            password: _credentials.password,
          ),
        ),
        throwsA(_hasError(WebDavErrorCode.invalidConfig)),
      );
    }
    expect(transport.requests, isEmpty);
  });

  test(
    'uses a child collection and supports an explicit HTTP opt-in',
    () async {
      final transport = _Transport(
        (_) => const WebDavHttpResponse(statusCode: 207),
      );
      final client = WebDavClient(transport: transport);
      await client.testConnection(
        const WebDavCredentials(
          config: WebDavConfig(
            serverUrl: 'http://192.168.0.2/dav',
            remotePath: '//',
            username: 'user',
            allowInsecureHttp: true,
          ),
          password: 'test',
        ),
      );
      expect(
        transport.requests.single.uri.toString(),
        'http://192.168.0.2/dav/Orbit/',
      );
    },
  );

  test('probes with Depth 0 and UTF-8 Basic Auth', () async {
    for (final status in [200, 207, 404]) {
      final transport = _Transport(
        (_) => WebDavHttpResponse(statusCode: status),
      );
      await WebDavClient(transport: transport).testConnection(_credentials);
      final probe = transport.requests.single;
      expect(probe.method, 'PROPFIND');
      expect(probe.uri.path, '/dav/Orbit/');
      expect(probe.headers['Depth'], '0');
      expect(probe.headers['Content-Type'], 'application/xml; charset=utf-8');
      final authorization = probe.headers['Authorization']!;
      expect(authorization, startsWith('Basic '));
      expect(
        utf8.decode(base64Decode(authorization.substring('Basic '.length))),
        '用户:密码:é',
      );
    }
  });

  test(
    'maps authentication, permission, throttling and server errors',
    () async {
      const errors = {
        401: WebDavErrorCode.unauthorized,
        403: WebDavErrorCode.forbidden,
        429: WebDavErrorCode.rateLimited,
        503: WebDavErrorCode.serverError,
      };
      for (final entry in errors.entries) {
        final transport = _Transport(
          (_) => WebDavHttpResponse(statusCode: entry.key),
        );
        await expectLater(
          WebDavClient(transport: transport).testConnection(_credentials),
          throwsA(_hasError(entry.value, statusCode: entry.key)),
        );
      }
    },
  );

  test(
    'rejects HTML and reports embedded DAV errors without retrying',
    () async {
      for (final (response, code) in [
        (
          WebDavHttpResponse(statusCode: 200, body: utf8.encode('<html/>')),
          WebDavErrorCode.invalidData,
        ),
        (
          _multistatus('''
<response><href>/dav/Orbit</href>
  <status>HTTP/1.1 401 Unauthorized</status>
</response>'''),
          WebDavErrorCode.unauthorized,
        ),
        (
          _multistatus('''
<response><href>/dav/Orbit/</href><propstat>
  <prop><resourcetype/></prop><status>HTTP/2 429 Too Many Requests</status>
</propstat></response>'''),
          WebDavErrorCode.rateLimited,
        ),
      ]) {
        final transport = _Transport((_) => response);
        final client = WebDavClient(transport: transport);
        await expectLater(
          client.testConnection(_credentials),
          throwsA(_hasError(code)),
        );
        await expectLater(
          client.listDirectory(_credentials, ''),
          throwsA(_hasError(code)),
        );
        expect(transport.requests, hasLength(2));
      }
    },
  );

  test(
    'a timed out connection force closes its client and ignores late errors',
    () async {
      final stalled = _StalledClient();
      const timeout = Duration(milliseconds: 5);
      await HttpOverrides.runZoned(() async {
        final client = WebDavClient(
          transport: const IoWebDavHttpTransport(timeout: timeout),
        );
        await expectLater(
          client.testConnection(_credentials),
          throwsA(_hasError(WebDavErrorCode.networkError)),
        );
        expect(stalled.connectionTimeout, timeout);
        expect(stalled.forceClosed, isTrue);
        stalled.pending.completeError(StateError('late transport failure'));
        await Future<void>.value();
      }, createHttpClient: (_) => stalled);
    },
  );

  test(
    'creates each remote collection below the server base in order',
    () async {
      final statuses = [201, 405, 301, 200, 204].iterator;
      final transport = _Transport((_) {
        expect(statuses.moveNext(), isTrue);
        return WebDavHttpResponse(statusCode: statuses.current);
      });
      await WebDavClient(transport: transport).ensureDirectory(
        const WebDavCredentials(
          config: WebDavConfig(
            serverUrl: 'https://cloud.example/remote.php/dav/files/user/',
            remotePath: '/Orbit/nested',
            username: 'user',
          ),
          password: 'test',
        ),
        ['snapshots', 'year', 'month'],
      );
      const base = '/remote.php/dav/files/user/';
      expect(
        transport.requests.map((request) => request.method),
        everyElement('MKCOL'),
      );
      expect(transport.requests.map((request) => request.uri.path), [
        '${base}Orbit/',
        '${base}Orbit/nested/',
        '${base}Orbit/nested/snapshots/',
        '${base}Orbit/nested/snapshots/year/',
        '${base}Orbit/nested/snapshots/year/month/',
      ]);
    },
  );

  test('handles GET bytes and case-insensitive ETags, 304 and 404', () async {
    final responses = const [
      WebDavHttpResponse(
        statusCode: 200,
        headers: {'eTaG': '"v1"'},
        body: [1, 2],
      ),
      WebDavHttpResponse(statusCode: 304),
      WebDavHttpResponse(statusCode: 404),
    ].iterator;
    final transport = _Transport((_) {
      expect(responses.moveNext(), isTrue);
      return responses.current;
    });
    final client = WebDavClient(transport: transport);
    final download = await client.getFile(_credentials, 'a.json');
    expect(download!.bytes, [1, 2]);
    expect(download.etag, '"v1"');
    expect(download.notModified, isFalse);
    final cached = await client.getFile(
      _credentials,
      'a.json',
      ifNoneMatch: '"v1"',
    );
    expect(transport.requests[1].headers['If-None-Match'], '"v1"');
    expect(cached!.notModified, isTrue);
    expect(cached.bytes, isEmpty);
    expect(cached.etag, '"v1"');
    expect(await client.getFile(_credentials, 'missing.json'), isNull);
  });

  test(
    'accepts slash redirects but stops at an unrelated MKCOL location',
    () async {
      final transport = _Transport(
        (request) => WebDavHttpResponse(
          statusCode: 301,
          headers: {
            'location': switch (request.uri.path) {
              '/dav/Orbit/' => '/dav/Orbit',
              '/dav/Orbit/%E8%AF%BE%E8%A1%A8%20%23+100%25/' =>
                '/dav/Orbit/%E8%AF%BE%E8%A1%A8%20%23%2B100%25',
              _ => 'https://other.example/login',
            },
          },
        ),
      );
      await expectLater(
        WebDavClient(
          transport: transport,
        ).ensureDirectory(_credentials, ['课表%20%23+100%', 'nested', 'later']),
        throwsA(_hasError(WebDavErrorCode.serverError, statusCode: 301)),
      );
      expect(transport.requests.map((r) => r.uri.toString()), [
        'https://cloud.example/dav/Orbit/',
        'https://cloud.example/dav/Orbit/%E8%AF%BE%E8%A1%A8%20%23+100%25/',
        'https://cloud.example/dav/Orbit/%E8%AF%BE%E8%A1%A8%20%23+100%25/nested/',
      ]);
    },
  );

  test('never replays merged ETags as a set of permissible versions', () async {
    for (final headers in const [
      {'ETag': '"one", "two"'},
      {'ETag': '"one"', 'etag': '"two"'},
      {'ETag': '*'},
      {'ETag': 'one,two'},
    ]) {
      final transport = _Transport(
        (_) => WebDavHttpResponse(statusCode: 200, headers: headers),
      );
      final client = WebDavClient(transport: transport);
      expect((await client.getFile(_credentials, 'a.json'))!.etag, isNull);
      expect(await client.putFile(_credentials, 'a.json', [1]), isNull);
    }

    final transport = _Transport(
      (_) => const WebDavHttpResponse(
        statusCode: 304,
        headers: {'ETag': 'W/"one,two"'},
      ),
    );
    final client = WebDavClient(transport: transport);
    final match = await client.getFile(
      _credentials,
      'a.json',
      ifNoneMatch: '"one,two"',
    );
    expect(match!.etag, 'W/"one,two"');
    await expectLater(
      client.getFile(_credentials, 'a.json', ifNoneMatch: '"other"'),
      throwsA(_hasError(WebDavErrorCode.invalidData, statusCode: 304)),
    );
  });

  test('rejects an unsolicited 304 response', () async {
    final transport = _Transport(
      (_) => const WebDavHttpResponse(statusCode: 304),
    );
    await expectLater(
      WebDavClient(transport: transport).getFile(_credentials, 'a.json'),
      throwsA(_hasError(WebDavErrorCode.invalidData, statusCode: 304)),
    );
  });

  test('uses conditional PUT and classifies 412 as a conflict', () async {
    final transport = _Transport((request) {
      if (request.headers['If-Match'] == '"stale"') {
        return const WebDavHttpResponse(statusCode: 412);
      }
      return const WebDavHttpResponse(
        statusCode: 201,
        headers: {'etag': '"new"'},
      );
    });
    final client = WebDavClient(transport: transport);
    expect(
      await client.putFile(_credentials, 'a.json', [1, 2], ifNoneMatch: '*'),
      '"new"',
    );
    final create = transport.requests.single;
    expect(create.method, 'PUT');
    expect(create.uri.path, '/dav/Orbit/a.json');
    expect(create.headers['If-None-Match'], '*');
    expect(create.headers['Content-Type'], 'application/octet-stream');
    expect(create.body, [1, 2]);
    await expectLater(
      client.putFile(
        _credentials,
        'a.json',
        [3],
        contentType: 'application/json',
        ifMatch: '"stale"',
      ),
      throwsA(_hasError(WebDavErrorCode.conflict, statusCode: 412)),
    );
    expect(transport.requests.last.headers['Content-Type'], 'application/json');
    expect(transport.requests.last.headers['If-Match'], '"stale"');
  });

  test('deletes idempotently and returns an empty missing directory', () async {
    final transport = _Transport(
      (request) => WebDavHttpResponse(
        statusCode: switch (request.uri.pathSegments.last) {
          'old.json' => 200,
          'current.json' => 204,
          _ => 404,
        },
      ),
    );
    final client = WebDavClient(transport: transport);
    await client.deleteFile(_credentials, 'old.json');
    await client.deleteFile(_credentials, 'current.json');
    await client.deleteFile(_credentials, 'missing.json');
    expect(await client.listDirectory(_credentials, 'snapshots'), isEmpty);
  });

  test(
    'parses mixed DAV namespaces, escaped names and successful properties',
    () async {
      final transport = _Transport(
        (_) => WebDavHttpResponse(
          statusCode: 207,
          body: utf8.encode('''
<?xml version="1.0" encoding="UTF-8"?>
<d:multistatus xmlns:d="DAV:" xmlns:D="DAV:" xmlns:lp1="DAV:">
  <d:response><D:href>/dav/Orbit/snapshots/</D:href></d:response>
  <D:response>
    <d:href>https://cloud.example/dav/Orbit/snapshots/Lab%20A&amp;B.json</d:href>
    <d:propstat><d:prop><lp1:getcontentlength>999</lp1:getcontentlength></d:prop>
      <d:status>HTTP/1.1 404 Not Found</d:status></d:propstat>
    <D:propstat><D:prop><lp1:getcontentlength>42</lp1:getcontentlength>
      <lp1:getlastmodified>Wed, 09 Dec 2026 15:30:00 GMT</lp1:getlastmodified>
    </D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
  </D:response>
  <d:response><d:href>archive/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
    <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response><d:href>https://elsewhere.example/dav/Orbit/snapshots/foreign.json</d:href></d:response>
  <d:response><d:href>/dav/Orbit/outside.json</d:href></d:response>
  <d:response><d:href>archive/nested.json</d:href></d:response>
</d:multistatus>'''),
        ),
      );
      final entries = await WebDavClient(
        transport: transport,
      ).listDirectory(_credentials, 'snapshots');
      expect(transport.requests.single.headers['Depth'], '1');
      expect(entries.map((entry) => entry.fileName), [
        'Lab A&B.json',
        'archive',
      ]);
      expect(entries.first.sizeBytes, 42);
      expect(entries.first.lastModified, DateTime.utc(2026, 12, 9, 15, 30));
      expect(entries.last.isDirectory, isTrue);
    },
  );

  test(
    'does not expose credentials from transport errors or server bodies',
    () async {
      final transports = [
        _Transport(
          (request) =>
              throw StateError('${request.headers} ${_credentials.password}'),
        ),
        _Transport(
          (request) => WebDavHttpResponse(
            statusCode: 207,
            body: utf8.encode(
              '<invalid>${request.headers} ${_credentials.password}',
            ),
          ),
        ),
      ];
      for (final (index, transport) in transports.indexed) {
        await expectLater(
          WebDavClient(transport: transport).listDirectory(_credentials, ''),
          throwsA(
            _hasError(
                  index == 0
                      ? WebDavErrorCode.networkError
                      : WebDavErrorCode.invalidData,
                )
                .having(
                  (e) => e.toString(),
                  'redacted error',
                  isNot(contains(_credentials.password)),
                )
                .having(
                  (e) => e.toString(),
                  'redacted headers',
                  isNot(contains('Authorization')),
                )
                .having(
                  (e) => e.toString(),
                  'redacted auth token',
                  isNot(contains('Basic ')),
                ),
          ),
        );
      }
    },
  );

  test(
    'retention sees unique children and skips failed or ambiguous files',
    () async {
      final transport = _Transport(
        (_) => _multistatus('''
<response><href>one.json</href></response>
<response><href>/dav/Orbit/snapshots/%6Fne.json</href></response>
<response><href>folder.json</href></response>
<response><href>folder.json/</href></response>
<response><href>folder.json</href></response>
<response><href>denied.json</href>
  <propstat><prop><getcontentlength/></prop><status>HTTP/1.1 403 Forbidden</status></propstat>
</response>
<response><href>unknown.json</href>
  <propstat><prop><resourcetype/></prop><status>HTTP/1.1 403 Forbidden</status></propstat>
  <propstat><prop><getcontentlength>123</getcontentlength></prop><status>HTTP/1.1 200 OK</status></propstat>
</response>
<response><href>gone.json</href><status>HTTP/1.1 404 Not Found 200 ignored</status></response>
<response><href>query.json?view=1</href></response>
<response><href>fragment.json#name</href></response>
<response><href>https:///dav/Orbit/snapshots/bad.json</href></response>
<response><href>%E8%AF%BE%E8%A1%A8%20%23+100%25.json</href></response>'''),
      );
      final entries = await WebDavClient(
        transport: transport,
      ).listDirectory(_credentials, 'snapshots');
      expect(entries.map((e) => (e.fileName, e.isDirectory)), [
        ('one.json', false),
        ('folder.json', true),
        ('课表 #+100%.json', false),
      ]);
    },
  );
}
