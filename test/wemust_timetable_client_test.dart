import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/services/wemust_signature.dart';
import 'package:orbit/services/wemust_timetable_client.dart';

const _appUrl = 'https://classtimetable-coes-wmweb.must.edu.mo/';
const _casUrl = 'https://login.must.edu.mo/cas/login?service=fixture';
const _tokenCookie = 'wm.class-timetable.at';
const _token = 'fixture-token';
const _username = 'fixture-user';
const _password = 'fixture-password';
// Synthetic RSA key shared with the offline RSA tests.
const _publicKey =
    'MIGsMA0GCSqGSIb3DQEBAQUAA4GaADCBlgKBjgD'
    '//////////////////////////////////////////////////////////////////////////////////////'
    '3/////////////+AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAECAwEAAQ==';

class _MockTransport implements WemustHttpTransport {
  _MockTransport(this.responses);

  final List<WemustHttpResponse> responses;
  final requests = <WemustHttpRequest>[];
  Future<void> Function(WemustHttpRequest)? beforeResponse;

  @override
  Future<WemustHttpResponse> send(WemustHttpRequest request) async {
    final index = requests.length;
    requests.add(request);
    expect(index, lessThan(responses.length), reason: 'Unexpected $request');
    await beforeResponse?.call(request);
    return responses[index];
  }
}

class _FailingTransport implements WemustHttpTransport {
  @override
  Future<WemustHttpResponse> send(WemustHttpRequest request) async {
    throw const SocketException('Fixture connection failure');
  }
}

WemustHttpResponse _redirect(
  int status,
  String location, {
  List<String> cookies = const [],
}) => WemustHttpResponse(
  statusCode: status,
  headers: {
    'location': [location],
    if (cookies.isNotEmpty) 'set-cookie': cookies,
  },
);

WemustHttpResponse _casPage({bool useFallbackKey = false}) =>
    WemustHttpResponse(
      statusCode: 200,
      body:
          '''
<script>${useFallbackKey ? 'var fixture' : 'var publicKey'} = "$_publicKey";</script>
<form><input type="hidden" value="fixture-execution" name="execution"></form>
''',
    );

WemustHttpResponse _jsonResponse(Object? body, {int statusCode = 200}) =>
    WemustHttpResponse(statusCode: statusCode, body: jsonEncode(body));

Matcher _clientError(WemustAuthErrorCode code) =>
    isA<WemustClientException>().having((error) => error.code, 'code', code);

Set<String> _cookiePairs(WemustHttpRequest request) =>
    request.headers['cookie']?.split('; ').toSet() ?? {};

void main() {
  group('CAS login', () {
    test('only visits approved HTTPS origins before and after login', () async {
      for (final script in [
        [_redirect(302, 'http://login.must.edu.mo/cas/login')],
        [_redirect(302, 'https://outside.example/')],
        [
          _redirect(302, _casUrl),
          _casPage(),
          _redirect(302, 'https://outside.example/'),
        ],
        [
          _redirect(302, _casUrl),
          _casPage(),
          _redirect(307, 'https://other.must.edu.mo/'),
        ],
      ]) {
        final transport = _MockTransport(script);
        await expectLater(
          WemustTimetableClient(
            transport: transport,
          ).loginAndFetchToken(username: _username, password: _password),
          throwsA(_clientError(WemustAuthErrorCode.unexpectedResponse)),
        );
        expect(transport.requests, hasLength(script.length));
      }
    });

    test(
      'posts encrypted fields and follows redirects with scoped cookies',
      () async {
        final transport = _MockTransport([
          _redirect(
            302,
            _casUrl,
            cookies: [
              'appSession=initial; Path=/; Secure',
              'shared=initial; Domain=.must.edu.mo; Path=/; Secure',
              'obsolete=initial; Domain=.must.edu.mo; Path=/',
              'foreignSession=ignored; Domain=example.test; Path=/',
            ],
          ),
          WemustHttpResponse(
            statusCode: 200,
            headers: const {
              'set-cookie': [
                'casSession=initial; Path=/cas',
                'loginOnly=initial; Path=/cas/login',
                'shared=updated; Domain=.must.edu.mo; Path=/; Secure',
                'obsolete=deleted; Domain=.must.edu.mo; Path=/; Max-Age=0',
              ],
            },
            body: _casPage().body,
          ),
          _redirect(307, '/cas/login-continue'),
          _redirect(308, '/cas/complete'),
          _redirect(303, '${_appUrl}callback?ticket=fixture'),
          _redirect(
            302,
            '/',
            cookies: const ['$_tokenCookie=$_token; Secure; HttpOnly; Path=/'],
          ),
          const WemustHttpResponse(statusCode: 200),
        ]);

        final token = await WemustTimetableClient(
          transport: transport,
        ).loginAndFetchToken(username: _username, password: _password);

        expect(token, _token);
        final requests = transport.requests;
        expect(requests.map((request) => request.method), [
          'GET',
          'GET',
          'POST',
          'POST',
          'POST',
          'GET',
          'GET',
        ]);
        expect(requests.first.uri.toString(), _appUrl);
        expect(requests.first.headers['user-agent'], contains('Mozilla'));
        expect(
          requests.first.headers['accept-language'],
          'zh-MO,zh;q=0.9,en;q=0.8',
        );
        expect(_cookiePairs(requests[1]), {
          'shared=initial',
          'obsolete=initial',
        });

        final post = requests[2];
        expect(post.uri.toString(), _casUrl);
        expect(post.headers['referer'], _casUrl);
        expect(post.headers['origin'], 'https://login.must.edu.mo');
        expect(
          post.headers['content-type'],
          startsWith('application/x-www-form-urlencoded'),
        );
        expect(_cookiePairs(post), {
          'casSession=initial',
          'loginOnly=initial',
          'shared=updated',
        });

        final form = Uri.splitQueryString(post.body!);
        expect(form, {
          'username': isNot(_username),
          'password': isNot(_password),
          'capcha': '',
          'privacyPolicyId': 'on',
          'execution': 'fixture-execution',
          '_eventId': 'submit',
          'geolocation': '',
        });
        expect(base64Decode(form['username']!), hasLength(141));
        expect(base64Decode(form['password']!), hasLength(141));

        expect(requests[3].uri.path, '/cas/login-continue');
        expect(requests[4].uri.path, '/cas/complete');
        for (final request in requests.sublist(3, 5)) {
          expect(request.body, post.body);
          expect(_cookiePairs(request), {
            'casSession=initial',
            'shared=updated',
          });
        }
        expect(requests[5].uri.toString(), '${_appUrl}callback?ticket=fixture');
        expect(requests[5].body, isNull);
        expect(_cookiePairs(requests[5]), {
          'appSession=initial',
          'shared=updated',
        });
        expect(_cookiePairs(requests.last), {
          'appSession=initial',
          'shared=updated',
          '$_tokenCookie=$_token',
        });
      },
    );

    test('uses an existing timetable token without a CAS POST', () async {
      final transport = _MockTransport([
        const WemustHttpResponse(
          statusCode: 200,
          headers: {
            'set-cookie': ['$_tokenCookie=$_token; Path=/'],
          },
        ),
      ]);

      expect(
        await WemustTimetableClient(
          transport: transport,
        ).loginAndFetchToken(username: _username, password: _password),
        _token,
      );
      expect(transport.requests.single.method, 'GET');
    });

    test(
      'reads a token from a trusted callback without forwarding its cookie',
      () async {
        final transport = _MockTransport([
          _redirect(302, 'https://api.must.edu.mo/callback'),
          _redirect(
            302,
            _appUrl,
            cookies: const ['$_tokenCookie=$_token; Path=/'],
          ),
          const WemustHttpResponse(statusCode: 200),
        ]);
        final token = await WemustTimetableClient(
          transport: transport,
        ).loginAndFetchToken(username: _username, password: _password);
        expect(token, _token);
        expect(_cookiePairs(transport.requests.last), isEmpty);
      },
    );

    test('rejects missing credentials before sending a request', () async {
      final transport = _MockTransport([]);
      await expectLater(
        WemustTimetableClient(
          transport: transport,
        ).loginAndFetchToken(username: '', password: _password),
        throwsA(_clientError(WemustAuthErrorCode.missingCredentials)),
      );
      expect(transport.requests, isEmpty);
    });

    test('maps connection failures to networkError', () async {
      await expectLater(
        WemustTimetableClient(
          transport: _FailingTransport(),
        ).loginAndFetchToken(username: _username, password: _password),
        throwsA(_clientError(WemustAuthErrorCode.networkError)),
      );
    });

    test('stops following redirects after 12 hops', () async {
      final transport = _MockTransport(List.filled(15, _redirect(302, '/')));

      await expectLater(
        WemustTimetableClient(
          transport: transport,
        ).loginAndFetchToken(username: _username, password: _password),
        throwsA(_clientError(WemustAuthErrorCode.unexpectedResponse)),
      );
      expect(transport.requests, hasLength(13));
    });

    final htmlByError = {
      WemustAuthErrorCode.invalidCredentials:
          '''
<p class="warning">Incorrect <b>password</b> $_password</p>
<div style="display: none"><div>請輸入驗證碼</div><input name="captcha"></div>
''',
      WemustAuthErrorCode.accountLocked:
          '<div class="warning"><div>登入失敗</div><div>帳號已 <b>鎖</b>定 2 小時</div></div>',
      WemustAuthErrorCode.captchaRequired:
          '<input name="captcha" placeholder="請輸入驗證碼">',
    };
    for (final entry in htmlByError.entries) {
      test(
        'classifies ${entry.key.name} without exposing credentials',
        () async {
          final transport = _MockTransport([
            _redirect(302, _casUrl),
            _casPage(useFallbackKey: true),
            WemustHttpResponse(statusCode: 200, body: entry.value),
          ]);

          await expectLater(
            WemustTimetableClient(
              transport: transport,
            ).loginAndFetchToken(username: _username, password: _password),
            throwsA(
              allOf(
                _clientError(entry.key),
                isA<WemustClientException>().having(
                  (error) => error.message,
                  'message',
                  isNot(contains(_password)),
                ),
              ),
            ),
          );
          expect(transport.requests.last.method, 'POST');
        },
      );
    }

    test('reports changed login markup when execution is absent', () async {
      final transport = _MockTransport([
        _redirect(302, _casUrl),
        const WemustHttpResponse(
          statusCode: 200,
          body: '<script>var publicKey = "$_publicKey";</script>',
        ),
      ]);

      await expectLater(
        WemustTimetableClient(
          transport: transport,
        ).loginAndFetchToken(username: _username, password: _password),
        throwsA(_clientError(WemustAuthErrorCode.pageStructureChanged)),
      );
      expect(transport.requests, hasLength(2));
    });

    test('reports missing token after returning from CAS', () async {
      final transport = _MockTransport([
        _redirect(302, _casUrl),
        _casPage(),
        _redirect(302, _appUrl),
        const WemustHttpResponse(statusCode: 200),
        const WemustHttpResponse(statusCode: 200), // Localized cookie retry.
      ]);

      await expectLater(
        WemustTimetableClient(
          transport: transport,
        ).loginAndFetchToken(username: _username, password: _password),
        throwsA(_clientError(WemustAuthErrorCode.tokenMissing)),
      );
      expect(transport.requests.last.method, 'GET');
      expect(
        transport.requests.last.uri.toString(),
        '$_appUrl?locale=zh_MO&lang=zh_MO',
      );
      expect(transport.requests.last.body, isNull);
    });
  });

  group('timetable API', () {
    test('collects mixed windows and signs one detail GET per exam', () async {
      const lesson = {'id': 17, 'lessonDate': '2026-09-01'};
      const exam = {
        'id': 17,
        'termCode': '2609',
        'examDate': '2026-09-15',
        'type': 'FINAL_EXAM',
        'course': {'courseCode': 'CS101'},
        'seatNo': 'A1',
      };
      const fallback = {
        'examDate': '2026-10-20',
        'examStartTime': '08:30',
        'classCode': 'A',
        'courseCode': 'CS101',
      };
      final transport = _MockTransport([
        _jsonResponse({
          'model': {
            'lesson': [lesson],
            'exam': [exam, fallback],
          },
        }),
        _jsonResponse({
          'model': {
            'exams': [
              {'examId': '17', 'termCode': 2609},
              {...exam, 'termCode': '2606'},
            ],
            'examList': [
              {...fallback, 'roomCode': 'R4'},
              {'examId': 'e-2', 'classroomCode': 'R5'},
            ],
          },
        }),
        _jsonResponse({
          'model': {
            'type': 'OPEN_BOOK',
            'course': {'courseName': '算法'},
            'classdata': {'code': 'A'},
            'seatNo': 'A12',
            'useToolList': ['CALC'],
            'otherRequirement': 'Bring ID',
          },
        }),
        _jsonResponse({
          'model': {'seatNo': 12},
        }),
      ]);
      final result = await WemustTimetableClient(transport: transport)
          .fetchTermLessons(
            token: _token,
            termCode: '2609',
            start: DateTime(2026, 9),
            end: DateTime(2026, 10, 20),
          );
      expect(result.lessons, [lesson]);
      expect(result.exams, [
        {
          ...exam,
          'examType': 'FINAL_EXAM',
          'type': 'OPEN_BOOK',
          'course': {'courseCode': 'CS101', 'courseName': '算法'},
          'classdata': {'code': 'A'},
          'seatNo': 'A12',
          'useToolList': ['CALC'],
          'otherRequirement': 'Bring ID',
        },
        {...fallback, 'roomCode': 'R4'},
        {...exam, 'termCode': '2606'},
        {'examId': 'e-2', 'classroomCode': 'R5', 'seatNo': 12},
      ]);
      final details = transport.requests.skip(2);
      expect(details.map((r) => r.uri.queryParameters['examId']), [
        '17',
        'e-2',
      ]);
      final nonces = <String>{};
      for (final request in details) {
        expect(request.method, 'GET');
        expect(request.uri.path, '/classtimetable-coes/lessons/exams');
        expect(request.headers['authorization'], _token);
        final query = Map.of(request.uri.queryParameters);
        final signature = query.remove('signature');
        expect(query['lang'], 'zh_MO');
        expect(query['nonce'], isNotEmpty);
        expect(nonces.add(query['nonce']!), isTrue);
        expect(signature, createWemustSignature(query));
      }
    });

    test('a later cancellation prevents an obsolete detail lookup', () async {
      const cancelled = {'examId': '42', 'status': 'CANCEL'};
      final transport = _MockTransport([
        _jsonResponse({
          'model': {
            'exam': [
              {'id': 42},
            ],
          },
        }),
        _jsonResponse({
          'model': {
            'examList': [cancelled],
          },
        }),
      ]);
      final result = await WemustTimetableClient(transport: transport)
          .fetchTermLessons(
            token: _token,
            termCode: '2609',
            start: DateTime(2026, 9),
            end: DateTime(2026, 10, 20),
          );
      expect(result.exams, [cancelled]);
      expect(transport.requests, hasLength(2));
    });

    test('limits concurrent lookups and degrades per exam', () async {
      final rows = [
        for (var id = 1; id <= 7; id++)
          {'id': id, 'seatNo': 'list-$id', 'currUserno': 'student'},
      ];
      var inFlight = 0;
      var peak = 0;
      final transport =
          _MockTransport([
              _jsonResponse({
                'model': {'exam': rows},
              }),
              for (var id = 1; id <= rows.length; id++)
                _jsonResponse({
                  'model': id == 3 ? [] : {'seatNo': 'detail-$id'},
                }),
            ])
            ..beforeResponse = (request) async {
              final id = request.uri.queryParameters['examId'];
              if (id == null) return;
              inFlight++;
              if (inFlight > peak) peak = inFlight;
              await Future<void>.delayed(Duration.zero);
              inFlight--;
              if (id == '2') throw const SocketException('offline');
            };
      final result = await WemustTimetableClient(transport: transport)
          .fetchTermLessons(
            token: _token,
            termCode: '2609',
            start: DateTime(2026, 9),
            end: DateTime(2026, 9),
          );
      expect(peak, 3);
      expect(result.detailFailures, 2);
      expect(result.studentNumber, 'student');
      expect(result.lessons, isEmpty);
      expect(result.exams.map((e) => e['seatNo']), [
        'detail-1',
        'list-2',
        'list-3',
        'detail-4',
        'detail-5',
        'detail-6',
        'detail-7',
      ]);
    });

    test('attendance ignores exams without requesting their details', () async {
      final transport = _MockTransport([
        _jsonResponse({
          'model': {
            'exam': [
              {'id': 17},
            ],
          },
        }),
      ]);
      final lessons = await WemustTimetableClient(transport: transport)
          .fetchLessonsInRange(
            _token,
            start: DateTime(2026, 9),
            end: DateTime(2026, 9),
          );
      expect(lessons, isEmpty);
      expect(transport.requests, hasLength(1));
    });

    test('does not fall back to terms when the session expired', () async {
      for (final response in [
        const WemustHttpResponse(statusCode: 401, body: '<html>login</html>'),
        _jsonResponse({'message': _token}, statusCode: 401),
        _redirect(302, _casUrl),
        _jsonResponse({'errorCode': 'ACCESS_CHECK'}),
      ]) {
        final transport = _MockTransport([response]);
        await expectLater(
          WemustTimetableClient(transport: transport).fetchTerms(_token),
          throwsA(_clientError(WemustAuthErrorCode.tokenExpired)),
        );
        expect(transport.requests, hasLength(1));
      }
    });

    test('does not expose arbitrary error fields as server codes', () async {
      final transport = _MockTransport([
        _jsonResponse({'success': false, 'errorCode': _token}),
      ]);
      await expectLater(
        WemustTimetableClient(transport: transport).fetchTermLessons(
          token: _token,
          termCode: '2609',
          start: DateTime(2026, 9),
          end: DateTime(2026, 9),
        ),
        throwsA(
          isA<WemustClientException>()
              .having((e) => e.serverCode, 'serverCode', isNull)
              .having((e) => e.toString(), 'message', isNot(contains(_token))),
        ),
      );
    });

    test(
      'rejects unknown or damaged windows following a valid window',
      () async {
        for (final malformed in [
          null,
          {'unknown': []},
          ['invalid'],
        ]) {
          final transport = _MockTransport([
            _jsonResponse({
              'model': [
                {'id': 1},
              ],
            }),
            _jsonResponse({'model': malformed}),
          ]);
          await expectLater(
            WemustTimetableClient(transport: transport).fetchTermLessons(
              token: _token,
              termCode: '2609',
              start: DateTime(2026, 9),
              end: DateTime(2026, 10, 13),
            ),
            throwsA(_clientError(WemustAuthErrorCode.unexpectedResponse)),
          );
          expect(transport.requests, hasLength(2));
        }
      },
    );

    test(
      'keeps same-ID adjacent terms and independent code-less meetings',
      () async {
        final base = {
          'lessonDate': '2026-09-01',
          'classCode': 'A',
          'lessonStartTime': '10:30',
          'lessonEndTime': '11:30',
        };
        final rows = [
          {...base, 'id': 1, 'termCode': '2606'},
          {...base, 'id': 1, 'termCode': '2609'},
          {...base, 'courseName': 'First'},
          {...base, 'courseName': 'Second'},
        ];
        final transport = _MockTransport([
          _jsonResponse({'model': rows}),
        ]);
        final result = await WemustTimetableClient(transport: transport)
            .fetchTermLessons(
              token: _token,
              termCode: '2609',
              start: DateTime(2026, 9),
              end: DateTime(2026, 9),
            );
        expect(result.lessons, rows);
      },
    );

    test('returns valid distinct terms without a fallback request', () async {
      final transport = _MockTransport([
        _jsonResponse({
          'success': true,
          'model': ['2609', '', 'invalid', '2613', '2609', '2602'],
        }),
      ]);

      expect(
        await WemustTimetableClient(transport: transport).fetchTerms(_token),
        ['2609', '2602'],
      );
      expect(
        transport.requests.single.uri.path,
        '/classtimetable-coes/common/my-terms',
      );
    });

    final unavailableMyTerms = {
      'empty result': {'success': true, 'model': []},
      'API error': {'success': false, 'errorCode': 'MY_TERMS_UNAVAILABLE'},
    };
    for (final entry in unavailableMyTerms.entries) {
      test('falls back to common terms after ${entry.key}', () async {
        final transport = _MockTransport([
          _jsonResponse(entry.value),
          _jsonResponse({
            'model': ['2609', '2602', '2609'],
          }),
        ]);

        expect(
          await WemustTimetableClient(transport: transport).fetchTerms(_token),
          ['2609', '2602'],
        );
        expect(transport.requests.map((request) => request.uri.path), [
          '/classtimetable-coes/common/my-terms',
          '/classtimetable-coes/common/terms',
        ]);
        for (final request in transport.requests) {
          expect(request.method, 'GET');
          expect(request.uri.host, 'api.must.edu.mo');
          expect(request.uri.queryParameters, {'lang': 'zh_MO'});
          expect(request.headers['authorization'], _token);
          expect(request.headers['accept'], 'application/json');
          expect(request.headers['user-agent'], 'okhttp/4.9.0');
        }
      });
    }

    test(
      'unions unordered teaching weeks with official limits and finals',
      () async {
        final transport = _MockTransport([
          _jsonResponse({
            'model': [
              {'startDate': '2026-10-05', 'endDate': '2026-10-11'},
              {'startDate': '2026-08-31', 'endDate': '2026-09-06'},
              {'startDate': '2026-12-28', 'endDate': '2027-01-03'},
            ],
          }),
          _jsonResponse({
            'model': {
              'clStartDate': '2026-08-29',
              'clEndDate': '2027-01-12',
              'createdAt': '2019-02-01',
            },
          }),
        ]);

        final range = await WemustTimetableClient(
          transport: transport,
        ).resolveTermDateRange(_token, '2609');

        expect(range, (
          start: DateTime(2026, 8, 29),
          end: DateTime(2027, 1, 31),
        ));
        expect(jsonDecode(transport.requests.last.body!), ['2609']);
        final request = transport.requests.first;
        expect(request.method, 'GET');
        expect(
          request.uri.path,
          '/classtimetable-coes/common/weeks/term-code/2609',
        );
      },
    );

    test('ignores partial or unbounded ranges at a year boundary', () async {
      for (final end in ['2027-02-30', '9999-12-31']) {
        final transport = _MockTransport([
          _jsonResponse({
            'model': {'startDate': '2026-09-01', 'endDate': end},
          }),
          _jsonResponse({
            'model': {
              'startDate': '2026-09-01',
              'endDate': '2027-01-01T00:00:00+08:00',
            },
          }),
        ]);
        final range = await WemustTimetableClient(
          transport: transport,
        ).resolveTermDateRange(_token, '2609');
        expect(range, (start: DateTime(2026, 9), end: DateTime(2027, 1, 31)));
        expect(transport.requests, hasLength(2));
      }
    });

    test(
      'keeps later official exams, supports legacy dates and caps the buffer',
      () async {
        final legacy = _MockTransport([
          _jsonResponse({
            'model': {'startDate': '2026-09-01', 'endDate': '2026-12-10'},
          }),
          _jsonResponse({'success': false}, statusCode: 400),
          _jsonResponse({
            'model': {'clStartDate': '2026/09/05', 'clEndDate': '2027/02/09'},
          }),
        ]);
        final range = await WemustTimetableClient(
          transport: legacy,
        ).resolveTermDateRange(_token, '2609');
        expect(range, (start: DateTime(2026, 9), end: DateTime(2027, 2, 9)));
        expect(jsonDecode(legacy.requests[1].body!), ['2609']);
        expect(jsonDecode(legacy.requests.last.body!), {'termCode': '2609'});

        final capped = _MockTransport([
          _jsonResponse({
            'model': {'startDate': '2026-09-01', 'endDate': '2027-03-22'},
          }),
          _jsonResponse({
            'model': {'clStartDate': '2026-09-05', 'clEndDate': '2027-01-16'},
          }),
        ]);
        final bounded = await WemustTimetableClient(
          transport: capped,
        ).resolveTermDateRange(_token, '2609');
        expect(bounded.end, DateTime(2027, 3, 28));
      },
    );

    test('uses date endpoint when weeks contain no dates', () async {
      final transport = _MockTransport([
        _jsonResponse({'model': <String, dynamic>{}}),
        _jsonResponse({
          'model': {'startDate': '2026-02-09', 'endDate': '2026-06-12'},
        }),
      ]);

      final range = await WemustTimetableClient(
        transport: transport,
      ).resolveTermDateRange(_token, '2602');

      expect(range, (start: DateTime(2026, 2, 9), end: DateTime(2026, 7, 10)));
      final request = transport.requests.last;
      expect(request.method, 'POST');
      expect(request.uri.path, '/classtimetable-coes/common/term-code/date');
      expect(request.uri.queryParameters, {'lang': 'zh_MO'});
      expect(jsonDecode(request.body!), ['2602']);
    });

    test(
      'infers safe bounds for each term when both endpoints lack dates',
      () async {
        final expected = {
          '2609': (start: DateTime(2026, 8, 20), end: DateTime(2027, 1, 31)),
          '2602': (start: DateTime(2026, 1, 15), end: DateTime(2026, 6, 30)),
          '2606': (start: DateTime(2026, 5, 20), end: DateTime(2026, 8, 31)),
        };

        for (final entry in expected.entries) {
          final transport = _MockTransport([
            _jsonResponse({'success': false, 'errorCode': 'WEEKS_UNAVAILABLE'}),
            _jsonResponse({'model': []}),
            _jsonResponse({'model': []}),
          ]);
          expect(
            await WemustTimetableClient(
              transport: transport,
            ).resolveTermDateRange(_token, entry.key),
            entry.value,
            reason: entry.key,
          );
          expect(transport.requests, hasLength(3));
          expect(jsonDecode(transport.requests.last.body!), {
            'termCode': entry.key,
          });
        }
      },
    );

    test(
      'fetches inclusive 42-day windows and deduplicates across shapes',
      () async {
        final identified = {
          'id': 100,
          'lessonDate': '2026-08-20',
          'courseCode': 'TEST101',
          'classCode': 'A',
          'lessonStartTime': '10:30:00',
          'currUsername': 'Fixture Student',
          'currUserno': 'FIXTURE-01',
        };
        final unidentified = {
          'lessonDate': '2026-09-30',
          'courseCode': 'TEST101',
          'classCode': 'B',
          'lessonStartTime': '12:00',
        };
        final separateSection = {...unidentified, 'classCode': 'C'};
        final transport = _MockTransport([
          _jsonResponse({
            'model': {
              '2026-08-20': [identified],
              '2026-09-30': [unidentified],
            },
          }),
          _jsonResponse({
            'model': [
              {...identified, 'lessonDate': '2026-10-02'},
              unidentified,
            ],
          }),
          _jsonResponse({
            'model': {
              'data': {
                'records': [unidentified, separateSection],
              },
            },
          }),
        ]);

        final result = await WemustTimetableClient(transport: transport)
            .fetchTermLessons(
              token: _token,
              termCode: '2609',
              start: DateTime(2026, 8, 20),
              end: DateTime(2026, 11, 15),
            );

        expect(result.lessons, [identified, unidentified, separateSection]);
        expect(result.studentName, 'Fixture Student');
        expect(result.studentNumber, 'FIXTURE-01');
        final requests = transport.requests;
        expect(requests, hasLength(3));
        expect(requests.map((request) => request.uri.queryParameters), [
          {'startDate': '2026-08-20', 'endDate': '2026-09-30', 'lang': 'zh_MO'},
          {'startDate': '2026-10-01', 'endDate': '2026-11-11', 'lang': 'zh_MO'},
          {'startDate': '2026-11-12', 'endDate': '2026-11-15', 'lang': 'zh_MO'},
        ]);
        for (final request in requests) {
          expect(request.method, 'GET');
          expect(request.uri.path, '/classtimetable-coes/lessons/student');
        }
      },
    );

    for (final errorCode in [
      'ACCESS_CHECK',
      'AUTHORIZATION_NULL_AND_VOID',
      'F_GET_TOKEN_FAILED',
    ]) {
      test('maps $errorCode to tokenExpired', () async {
        final transport = _MockTransport([
          _jsonResponse({
            'success': false,
            'errorCode': errorCode,
          }, statusCode: 401),
        ]);

        await expectLater(
          WemustTimetableClient(transport: transport).fetchTermLessons(
            token: _token,
            termCode: '2609',
            start: DateTime(2026, 9),
            end: DateTime(2026, 9),
          ),
          throwsA(
            isA<WemustClientException>()
                .having(
                  (error) => error.code,
                  'code',
                  WemustAuthErrorCode.tokenExpired,
                )
                .having((error) => error.serverCode, 'serverCode', errorCode),
          ),
        );
      });
    }
  });

  group('pickCurrentTermCode', () {
    const terms = ['2709', '2512', '2606', '2602', '2702', '2609', '2509'];

    test('selects the expected term in each month', () {
      const expected = [
        '2509',
        '2602',
        '2602',
        '2602',
        '2602',
        '2602',
        '2606',
        '2606',
        '2609',
        '2609',
        '2609',
        '2609',
      ];
      for (var month = 1; month <= 12; month++) {
        expect(
          pickCurrentTermCode(terms, DateTime(2026, month, 15)),
          expected[month - 1],
          reason: '2026 month $month',
        );
      }
      expect(pickCurrentTermCode(terms, DateTime(2027, 1, 31)), '2609');
    });

    test('uses upcoming fall when summer is unavailable', () {
      expect(pickCurrentTermCode(['2602', '2609'], DateTime(2026, 7)), '2609');
    });

    test('uses a nearby valid term and handles an empty list', () {
      expect(
        pickCurrentTermCode([
          '2510',
          'invalid',
          '2709',
          '2603',
        ], DateTime(2026, 4)),
        '2603',
      );
      expect(pickCurrentTermCode([], DateTime(2026, 4)), isNull);
      expect(
        pickCurrentTermCode(['2509', '2602', '2702'], DateTime(2026, 12, 12)),
        isNull,
      );
    });
  });
}
