import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/moodle_history.dart';
import 'package:orbit/services/moodle_deadline_client.dart';
import 'package:orbit/services/wemust_timetable_client.dart';

const _site = 'https://moodle.must.edu.mo';
const _launchPath = '/admin/tool/mobile/launch.php';
const _loginPath = '/login/index.php';
const _restPath = '/webservice/rest/server.php';
const _ajaxPath = '/lib/ajax/service.php';
const _casUrl = 'https://login.must.edu.mo/login?service=fixture';
const _passport = '0123456789abcdef0123456789abcdef';
const _username = 'fixture-user';
const _password = 'fixture-password';
const _token = 'fixture-ws-token';
const _sessionCookie = 'MoodleSession=fixture-session';
const _sesskey = 'FixtureSesskey123';
const _actionFunction = 'core_calendar_get_action_events_by_timesort';
const _upcomingFunction = 'core_calendar_get_calendar_upcoming_view';
// Synthetic RSA key shared with the WeMUST login tests.
const _publicKey =
    'MIGsMA0GCSqGSIb3DQEBAQUAA4GaADCBlgKBjgD'
    '//////////////////////////////////////////////////////////////////////////////////////'
    '3/////////////+AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAECAwEAAQ==';

final _now = DateTime.utc(2026, 9, 1, 12, 0, 0, 750);
final _windowStart = _now.subtract(const Duration(days: 7));
final _windowEnd = _now.add(const Duration(days: 180));
final _due = DateTime.utc(2026, 10, 8, 15, 30);
final _dueSeconds = _seconds(_due);

int _seconds(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;

class _MockTransport implements WemustHttpTransport {
  _MockTransport(this.responses);

  final List<WemustHttpResponse> responses;
  final requests = <WemustHttpRequest>[];

  @override
  Future<WemustHttpResponse> send(WemustHttpRequest request) async {
    final index = requests.length;
    requests.add(request);
    expect(
      index,
      lessThan(responses.length),
      reason: 'Unexpected ${request.method} ${request.uri}',
    );
    return responses[index];
  }
}

MoodleDeadlineClient _client(_MockTransport transport) {
  final client = MoodleDeadlineClient(
    transport: transport,
    passportGenerator: () => _passport,
    now: () => _now,
  );
  addTearDown(client.close);
  return client;
}

WemustHttpResponse _json(Object body, {int statusCode = 200}) =>
    WemustHttpResponse(statusCode: statusCode, body: jsonEncode(body));

WemustHttpResponse _redirect(
  String location, {
  int status = 302,
  List<String> cookies = const [],
}) => WemustHttpResponse(
  statusCode: status,
  headers: {
    'location': [location],
    if (cookies.isNotEmpty) 'set-cookie': cookies,
  },
);

WemustHttpResponse _casPage() => const WemustHttpResponse(
  statusCode: 200,
  headers: {
    'set-cookie': ['CASSESSION=fixture-cas; Secure; Path=/login'],
  },
  body:
      '''
<script>var publicKey = "$_publicKey";</script>
<form><input name="execution" type="hidden" value="fixture-execution"></form>
''',
);

String _signature({String base = _site, String passport = _passport}) =>
    md5.convert(utf8.encode('$base$passport')).toString();

String _encodedToken({String? signature, String token = _token}) =>
    base64.encode(utf8.encode('${signature ?? _signature()}:::$token'));

List<WemustHttpResponse> _mobileLogin(WemustHttpResponse launchResult) => [
  _redirect(_loginPath, cookies: ['$_sessionCookie; Secure; HttpOnly; Path=/']),
  _redirect('$_casUrl&gateway=true'),
  _redirect('$_site$_loginPath'),
  _redirect(_casUrl),
  _casPage(),
  _redirect('$_site$_launchPath?service=moodle_mobile_app&passport=$_passport'),
  launchResult,
];

List<WemustHttpResponse> _webLogin() => [
  _redirect(_casUrl, cookies: ['$_sessionCookie; Secure; HttpOnly; Path=/']),
  _casPage(),
  _redirect('$_site/my/'),
  const WemustHttpResponse(
    statusCode: 200,
    body: '<script>M.cfg = {"sesskey":"$_sesskey"};</script>',
  ),
];

Map<String, Object?> _event(
  int id, {
  String eventType = 'due',
  String title = 'Fixture deadline',
  bool? actionable = true,
  int? timesort,
  int? timestart,
}) => {
  'id': id,
  'name': title,
  'course': {'id': 17, 'fullname': 'Fixture course', 'shortname': 'FIX101'},
  'modulename': 'assign',
  'eventtype': eventType,
  'timesort': timesort ?? _dueSeconds,
  'timestart': timestart ?? _dueSeconds - 3600,
  'url': '$_site/mod/assign/view.php?id=$id',
  if (actionable != null) 'action': {'actionable': actionable},
};

List<Map<String, Object?>> _page(int firstId) =>
    List.generate(50, (offset) => _event(firstId + offset));

Map<String, String> _form(WemustHttpRequest request) =>
    Uri.splitQueryString(request.body!);

String? _header(WemustHttpRequest request, String name) => request
    .headers
    .entries
    .where((entry) => entry.key.toLowerCase() == name)
    .firstOrNull
    ?.value;

Map<String, Object?> _ajaxArgs(WemustHttpRequest request, String function) {
  expect(request.method, 'POST');
  expect(request.uri.host, 'moodle.must.edu.mo');
  expect(request.uri.path, _ajaxPath);
  expect(request.uri.queryParameters, {'sesskey': _sesskey, 'info': function});
  expect(_header(request, 'content-type'), startsWith('application/json'));
  final cookies = _header(request, 'cookie')?.split('; ') ?? [];
  expect(cookies, contains(_sessionCookie));
  expect(cookies, isNot(contains('CASSESSION=fixture-cas')));
  final calls = jsonDecode(request.body!) as List<dynamic>;
  final call = calls.single as Map<String, dynamic>;
  expect(call['index'], 0);
  expect(call['methodname'], function);
  return call['args'] as Map<String, dynamic>;
}

Map<String, String> _restForm(WemustHttpRequest request, String function) {
  expect(request.method, 'POST');
  expect(request.uri.toString(), '$_site$_restPath');
  expect(
    _header(request, 'content-type'),
    startsWith('application/x-www-form-urlencoded'),
  );
  final form = _form(request);
  expect(form['wstoken'], _token);
  expect(form['moodlewsrestformat'], 'json');
  expect(form['wsfunction'], function);
  return form;
}

Map<String, Object?> _errorBody(
  String code, [
  String message = 'Fixture error',
]) => {'exception': 'fixture_exception', 'errorcode': code, 'message': message};

Matcher _clientError(WemustAuthErrorCode code, {String? serverCode}) {
  final error = isA<WemustClientException>().having(
    (e) => e.code,
    'code',
    code,
  );
  return serverCode == null
      ? error
      : error.having((e) => e.serverCode, 'serverCode', serverCode);
}

void main() {
  group('Moodle mobile SSO', () {
    test(
      'follows the gateway chain and stops at the signed app callback',
      () async {
        final transport = _MockTransport(
          _mobileLogin(_redirect('moodlemobile://token=${_encodedToken()}')),
        );

        expect(
          await _client(
            transport,
          ).loginAndFetchToken(username: _username, password: _password),
          _token,
        );
        final requests = transport.requests;
        expect(requests, hasLength(7));
        expect(requests.map((r) => r.uri.scheme), everyElement('https'));
        expect(requests.first.uri.path, _launchPath);
        expect(requests.first.uri.queryParameters, {
          'service': 'moodle_mobile_app',
          'passport': _passport,
        });
        expect(requests[2].uri.queryParameters['gateway'], 'true');
        expect(requests.map((r) => r.method), [
          'GET',
          'GET',
          'GET',
          'GET',
          'GET',
          'POST',
          'GET',
        ]);
        final login = requests[5];
        expect(login.uri.toString(), _casUrl);
        expect(_header(login, 'cookie'), contains('CASSESSION=fixture-cas'));
        expect(_header(login, 'cookie'), isNot(contains(_sessionCookie)));
        final encrypted = _form(login);
        expect(encrypted['execution'], 'fixture-execution');
        expect(base64Decode(encrypted['username']!), hasLength(141));
        expect(base64Decode(encrypted['password']!), hasLength(141));
        expect(_header(requests.last, 'cookie'), contains(_sessionCookie));
      },
    );

    test(
      'accepts an unpadded URL-safe HTML callback with a private token',
      () async {
        final signature = _signature(base: '$_site/');
        final payload = '$signature:::$_token:::😀';
        final encoded = base64Url
            .encode(utf8.encode(payload))
            .replaceAll('=', '');
        expect(encoded, contains(RegExp(r'[-_]')));
        final transport = _MockTransport(
          _mobileLogin(
            WemustHttpResponse(
              statusCode: 200,
              body:
                  '<script>location.href = "moodlemobile://token=$encoded";</script>',
            ),
          ),
        );

        expect(
          await _client(
            transport,
          ).loginAndFetchToken(username: _username, password: _password),
          _token,
        );
        expect(transport.requests, hasLength(7));
      },
    );

    test('rejects a callback signature for a different passport', () async {
      final encoded = _encodedToken(
        signature: _signature(passport: 'other-fixture'),
      );
      final transport = _MockTransport(
        _mobileLogin(_redirect('moodlemobile://token=$encoded', status: 303)),
      );

      await expectLater(
        _client(
          transport,
        ).fetchDeadlines(username: _username, password: _password),
        throwsA(_clientError(WemustAuthErrorCode.unexpectedResponse)),
      );
      expect(transport.requests, hasLength(7));
    });

    test('rejects a signed callback with an empty web-service token', () async {
      final transport = _MockTransport(
        _mobileLogin(
          _redirect(
            'moodlemobile://token=${_encodedToken(token: '')}',
            status: 303,
          ),
        ),
      );

      await expectLater(
        _client(
          transport,
        ).loginAndFetchToken(username: _username, password: _password),
        throwsA(_clientError(WemustAuthErrorCode.unexpectedResponse)),
      );
    });

    for (final (message, code) in const [
      ('帳號或密碼錯誤', WemustAuthErrorCode.invalidCredentials),
      ('帳號已鎖定，請一小時後再試', WemustAuthErrorCode.accountLocked),
      ('請輸入驗證碼', WemustAuthErrorCode.captchaRequired),
    ]) {
      test('classifies CAS ${code.name} without retrying sign-in', () async {
        final transport = _MockTransport([
          _redirect(_casUrl),
          _casPage(),
          WemustHttpResponse(
            statusCode: 200,
            body: '<p class="warning">$message</p>',
          ),
        ]);

        await expectLater(
          _client(
            transport,
          ).fetchDeadlines(username: _username, password: _password),
          throwsA(_clientError(code)),
        );
        expect(transport.requests, hasLength(3));
      });
    }
  });

  group('Moodle REST deadlines', () {
    test(
      'paginates action events using the window and incrementing cursor',
      () async {
        final transport = _MockTransport([
          _json({'events': _page(1), 'lastid': 50}),
          _json({
            'events': [_event(51), _event(52)],
            'lastid': 52,
          }),
        ]);

        final result = await _client(transport).fetchDeadlinesWithToken(_token);

        expect(result.usedActionEventsApi, isTrue);
        expect(result.windowStart, _windowStart);
        expect(result.windowEnd, _windowEnd);
        expect(result.hasCompleteActionEvents, isTrue);
        expect(
          result.events.map((event) => event.eventId),
          List.generate(52, (i) => '${i + 1}'),
        );
        expect(transport.requests, hasLength(2));
        final first = _restForm(transport.requests.first, _actionFunction);
        final second = _restForm(transport.requests.last, _actionFunction);
        expect(
          first,
          containsPair('timesortfrom', '${_seconds(_windowStart)}'),
        );
        expect(first, containsPair('timesortto', '${_seconds(_windowEnd)}'));
        expect(first, containsPair('limitnum', '50'));
        expect(first, containsPair('limittononsuspendedevents', '1'));
        expect(first, isNot(contains('aftereventid')));
        expect(second, {...first, 'aftereventid': '50'});
      },
    );

    test('stops pagination when a full page repeats the cursor', () async {
      final transport = _MockTransport([
        _json({'events': _page(1), 'lastid': 50}),
        _json({'events': _page(51), 'lastid': 50}),
      ]);

      final result = await _client(transport).fetchDeadlinesWithToken(_token);
      expect(result.hasCompleteActionEvents, isFalse);
      expect(transport.requests, hasLength(2));
    });

    test(
      'follows distinct decreasing event IDs in time-sorted pages',
      () async {
        final transport = _MockTransport([
          _json({'events': _page(101), 'lastid': 150}),
          _json({'events': _page(1), 'lastid': 50}),
          _json({
            'events': [_event(51)],
          }),
        ]);
        final result = await _client(transport).fetchDeadlinesWithToken(_token);
        expect(result.hasCompleteActionEvents, isTrue);
        expect(result.events, hasLength(101));
        expect(_form(transport.requests.last)['aftereventid'], '50');
      },
    );

    test('an empty feed with a BOM differs from a partial feed', () async {
      final transport = _MockTransport([
        const WemustHttpResponse(statusCode: 200, body: '\uFEFF{"events":[]}'),
        _json({
          'events': [],
          'warnings': [
            {'warningcode': 'partial'},
          ],
        }),
        _json({
          'events': [null, _event(2)],
        }),
        _json({
          'events': [_event(3, timesort: 0, timestart: 0)],
        }),
        _json({
          'events': [_event(4, actionable: null)],
        }),
        _json({
          'events': _page(51),
          'lastid': 100,
          'warnings': ['partial'],
        }),
        _json({
          'events': [_event(1)],
        }),
      ]);
      final client = _client(transport);
      final empty = await client.fetchDeadlinesWithToken(_token);
      expect(empty.events, isEmpty);
      expect(empty.hasCompleteActionEvents, isTrue);
      for (var i = 0; i < 5; i++) {
        final partial = await client.fetchDeadlinesWithToken(_token);
        expect(partial.hasCompleteActionEvents, isFalse, reason: 'case $i');
      }
    });

    test('a repeated event cannot confirm a conflicting submission', () async {
      final transport = _MockTransport([
        _json({
          'events': [
            _event(1, actionable: false),
            _event(1),
            _event(2),
            _event(2, actionable: false),
          ],
        }),
      ]);
      final result = await _client(transport).fetchDeadlinesWithToken(_token);
      expect(result.hasCompleteActionEvents, isFalse);
      expect(result.events.map((e) => e.eventId), ['1', '2']);
      expect(result.events.every((e) => e.actionable), isTrue);
    });

    test(
      'HTTP 401 wins over a generic API error and echoed values stay private',
      () async {
        final body = _errorBody('wstoken=$_token', 'sesskey=$_sesskey');
        final transport = _MockTransport([
          _json(body, statusCode: 401),
          _json(body),
        ]);
        final client = _client(transport);
        for (final code in [
          WemustAuthErrorCode.tokenExpired,
          WemustAuthErrorCode.apiError,
        ]) {
          await expectLater(
            client.fetchDeadlinesWithToken(_token),
            throwsA(
              isA<WemustClientException>()
                  .having((e) => e.code, 'code', code)
                  .having((e) => e.serverCode, 'serverCode', isNull)
                  .having(
                    (e) => e.toString(),
                    'message',
                    allOf(isNot(contains(_token)), isNot(contains(_sesskey))),
                  ),
            ),
          );
        }
      },
    );

    test(
      'bounds a sequence of full action-event pages at ten requests',
      () async {
        final transport = _MockTransport([
          for (var page = 0; page < 10; page++)
            _json({'events': _page(page * 50 + 1), 'lastid': (page + 1) * 50}),
        ]);

        final result = await _client(transport).fetchDeadlinesWithToken(_token);
        expect(result.hasCompleteActionEvents, isFalse);
        expect(result.events, hasLength(500));
        expect(transport.requests, hasLength(10));
        expect(
          _restForm(transport.requests.last, _actionFunction)['aftereventid'],
          '450',
        );
      },
    );

    for (final (code, message) in const [
      ('invalidtoken', 'Invalid token'),
      ('expiredtoken', 'Expired token'),
      ('requireloginerror', 'Login required'),
      ('accessexception', 'Invalid or expired token for this service'),
    ]) {
      test(
        'maps HTTP 200 $code token failures without attempting fallback',
        () async {
          final transport = _MockTransport([_json(_errorBody(code, message))]);

          await expectLater(
            _client(transport).fetchDeadlinesWithToken(_token),
            throwsA(
              _clientError(WemustAuthErrorCode.tokenExpired, serverCode: code),
            ),
          );
          expect(transport.requests, hasLength(1));
        },
      );
    }

    for (final code in [
      'invalidfunction',
      'servicenotavailable',
      'accessexception',
    ]) {
      test('falls back to the upcoming view for non-token $code', () async {
        final transport = _MockTransport([
          _json(
            _errorBody(code, 'The action calendar feature is not available'),
          ),
          _json({
            'events': [_event(7, actionable: false)],
          }),
        ]);

        final result = await _client(transport).fetchDeadlinesWithToken(_token);

        expect(result.usedActionEventsApi, isFalse);
        expect(result.hasCompleteActionEvents, isFalse);
        expect(result.events.single.eventId, '7');
        expect(transport.requests, hasLength(2));
        _restForm(transport.requests[0], _actionFunction);
        _restForm(transport.requests[1], _upcomingFunction);
      });
    }

    test(
      'infers actionability for upcoming deadlines without action',
      () async {
        final transport = _MockTransport([
          _json(_errorBody('invalidfunction')),
          _json({
            'events': [
              _event(1, actionable: null),
              _event(2, eventType: 'close', actionable: null),
              _event(3, eventType: 'expectcompletionon', actionable: null),
              _event(4, actionable: false),
              _event(5, eventType: 'custom', actionable: null),
              {..._event(6), 'action': 'malformed'},
            ],
          }),
        ]);

        final result = await _client(transport).fetchDeadlinesWithToken(_token);

        expect(result.usedActionEventsApi, isFalse);
        expect(result.hasCompleteActionEvents, isFalse);
        expect(
          {for (final event in result.events) event.eventId: event.actionable},
          {'1': true, '2': true, '3': true, '4': false, '6': false},
        );
        expect(transport.requests, hasLength(2));
        _restForm(transport.requests[0], _actionFunction);
        _restForm(transport.requests[1], _upcomingFunction);
      },
    );

    test(
      'maps deadline timestamps and entities while filtering calendar noise',
      () async {
        final transport = _MockTransport([
          _json({
            'events': [
              {
                ..._event(
                  1,
                  title:
                      '&nbsp;Submit &quot;&lt;Draft&gt;&quot; &amp; review &#39;notes&#39; &nbsp;',
                  actionable: false,
                ),
                'course': {
                  'id': 17,
                  'fullname': '  Fixtures &amp; Examples  ',
                  'shortname': ' FIX101&nbsp;',
                },
              },
              _event(2, eventType: 'open'),
              _event(3, eventType: 'opens'),
              _event(4, eventType: 'start'),
              _event(5, eventType: 'gradingdue'),
              _event(
                6,
                eventType: 'close',
                timesort: -1,
                timestart: _dueSeconds + 60,
              ),
              _event(7, eventType: 'expectcompletionon'),
              _event(8, eventType: 'custom'),
              _event(9, eventType: 'custom', actionable: false),
              _event(10, timesort: 0, timestart: -1),
              _event(11, eventType: 'custom', title: 'Assignment opens'),
              _event(12, actionable: null),
            ],
          }),
        ]);

        final events = (await _client(
          transport,
        ).fetchDeadlinesWithToken(_token)).events;

        expect(
          events.map((event) => event.eventId),
          unorderedEquals(['1', '6', '7', '8', '12']),
        );
        expect(
          events.singleWhere((event) => event.eventId == '12').actionable,
          isFalse,
        );
        final due = events.singleWhere((event) => event.eventId == '1');
        expect(due.title, 'Submit "<Draft>" & review \'notes\'');
        expect(due.courseName, 'Fixtures & Examples');
        expect(due.courseShortName, 'FIX101');
        expect(due.courseId, 17);
        expect(due.moduleName, 'assign');
        expect(due.eventType, 'due');
        expect(due.actionable, isFalse);
        expect(due.url, '$_site/mod/assign/view.php?id=1');
        expect(due.dueAt.isUtc, isFalse);
        expect(due.dueAt.isAtSameMomentAs(_due), isTrue);
        final close = events.singleWhere((event) => event.eventId == '6');
        expect(
          close.dueAt.isAtSameMomentAs(_due.add(const Duration(minutes: 1))),
          isTrue,
        );
      },
    );
  });

  group('Moodle web session deadlines', () {
    test(
      'historical calendar reads enrolled months and reports limited status coverage',
      () async {
        WemustHttpResponse month(List<Object?> events) => _json([
          {
            'error': false,
            'data': {
              'weeks': [
                {
                  'days': [
                    {'events': events},
                  ],
                },
              ],
            },
          },
        ]);
        final past = _seconds(DateTime.utc(2026, 8, 2));
        final transport = _MockTransport([
          ..._webLogin(),
          _json([
            {
              'error': false,
              'data': {
                'courses': [
                  {'startdate': _seconds(DateTime.utc(2026, 8, 1))},
                ],
              },
            },
          ]),
          month([_event(5)]),
          month([
            _event(1, timesort: past, actionable: null),
            _event(1, timesort: past, actionable: null),
            {..._event(2, timesort: past), 'modulename': 'quiz'},
            _event(3, timesort: past, eventType: 'gradingdue'),
            {..._event(6, timesort: past, eventType: 'close'), 'cmid': 91},
            {..._event(7, timesort: past, eventType: 'close'), 'cmid': 92},
            {..._event(8, timesort: past), 'cmid': 92},
            {
              ..._event(9, eventType: 'cutoff', timesort: 0, timestart: 0),
              'cutoffdate': past,
            },
            {
              ..._event(4, timesort: past),
              'completiondata': {'state': 1, 'timecompleted': past},
            },
          ]),
        ]);
        final progress = <MoodleHistoryProgress>[];
        final report = MoodleHistoryRun(onProgress: progress.add);
        final result = await _client(transport).fetchDeadlinesViaWebSession(
          username: _username,
          password: _password,
          history: true,
          report: report,
        );
        final snapshot = report.snapshot(_now, MoodleHistoryOutcome.partial);
        expect(snapshot.source, MoodleHistorySource.webCalendar);
        expect(snapshot[MoodleCount.courses], 1);
        expect(snapshot[MoodleCount.completionRequests], 0);
        expect(snapshot[MoodleCount.submissionRequests], 0);
        expect(progress.where((p) => p.total == 2).map((p) => p.finished), [
          0,
          1,
          2,
        ]);
        expect(result.events.map((e) => e.eventId), ['1', '6', '8', '9', '4']);
        expect(result.partial, isTrue);
        expect(result.events.first.completedAt, isNull);
        expect(
          result.events.last.completedAt?.millisecondsSinceEpoch,
          past * 1000,
        );
        expect(
          _ajaxArgs(
            transport.requests.last,
            'core_calendar_get_calendar_monthly_view',
          )['month'],
          8,
        );
      },
    );

    test(
      'expired AJAX page starts over with a fresh cookie and sesskey',
      () async {
        final transport = _MockTransport([
          ..._webLogin(),
          _json([
            {
              'error': false,
              'data': {'events': _page(1), 'lastid': 50},
            },
          ]),
          _json([
            {'error': true, 'exception': _errorBody('invalidsesskey')},
          ]),
          const WemustHttpResponse(
            statusCode: 200,
            headers: {
              'set-cookie': ['MoodleSession=renewed; Secure; Path=/'],
            },
            body: "<script>M.cfg = {'sesskey' : 'NewKey'};</script>",
          ),
          _json([
            {
              'error': false,
              'data': {
                'events': [_event(70)],
              },
            },
          ]),
        ]);
        final result = await _client(
          transport,
        ).fetchDeadlinesViaWebSession(username: _username, password: _password);
        expect(result.events.single.eventId, '70');
        expect(
          _ajaxArgs(transport.requests[5], _actionFunction)['aftereventid'],
          50,
        );
        expect(_header(transport.requests[6], 'cookie'), isNull);
        final retry = transport.requests.last;
        expect(_header(retry, 'cookie'), 'MoodleSession=renewed');
        expect(retry.uri.queryParameters['sesskey'], 'NewKey');
        expect(
          (jsonDecode(retry.body!) as List).single['args'],
          isNot(contains('aftereventid')),
        );
      },
    );

    test('a second invalid sesskey stops without a login loop', () async {
      final transport = _MockTransport([
        for (var attempt = 0; attempt < 2; attempt++) ...[
          ..._webLogin(),
          _json([
            {'error': true, 'exception': _errorBody('invalidsesskey')},
          ]),
        ],
      ]);
      await expectLater(
        _client(
          transport,
        ).fetchDeadlinesViaWebSession(username: _username, password: _password),
        throwsA(_clientError(WemustAuthErrorCode.tokenExpired)),
      );
      expect(transport.requests, hasLength(10));
    });

    test(
      'authenticates through CAS and sends the dashboard cookie and sesskey',
      () async {
        final transport = _MockTransport([
          ..._webLogin(),
          _json([
            {
              'error': false,
              'data': {'events': _page(1), 'lastid': 50},
            },
          ]),
          _json([
            {
              'error': false,
              'data': {
                'events': [_event(51)],
                'lastid': 51,
              },
            },
          ]),
        ]);

        final result = await _client(
          transport,
        ).fetchDeadlinesViaWebSession(username: _username, password: _password);

        expect(result.usedActionEventsApi, isTrue);
        expect(result.events, hasLength(51));
        expect(transport.requests, hasLength(6));
        final requests = transport.requests;
        expect(requests.first.uri.path, _loginPath);
        expect(requests.first.uri.queryParameters['authMustCAS'], 'MustCAS');
        expect(requests[2].method, 'POST');
        expect(requests[2].uri.toString(), _casUrl);
        expect(requests[3].uri.path, '/my/');
        final first = _ajaxArgs(requests[4], _actionFunction);
        expect(first, {
          'timesortfrom': _seconds(_windowStart),
          'timesortto': _seconds(_windowEnd),
          'limitnum': 50,
          'limittononsuspendedevents': 1,
        });
        expect(_ajaxArgs(requests[5], _actionFunction), {
          ...first,
          'aftereventid': 50,
        });
      },
    );

    test('falls back to the upcoming AJAX view for access errors', () async {
      final transport = _MockTransport([
        ..._webLogin(),
        _json([
          {
            'error': true,
            'exception': _errorBody('accessexception', 'Feature disabled'),
          },
        ]),
        _json([
          {
            'error': false,
            'data': {
              'events': [_event(3)],
            },
          },
        ]),
      ]);

      final result = await _client(
        transport,
      ).fetchDeadlinesViaWebSession(username: _username, password: _password);

      expect(result.usedActionEventsApi, isFalse);
      expect(result.events.single.eventId, '3');
      expect(transport.requests, hasLength(6));
      _ajaxArgs(transport.requests.last, _upcomingFunction);
    });

    test('uses the web session when the mobile callback is missing', () async {
      final transport = _MockTransport([
        ..._mobileLogin(
          const WemustHttpResponse(statusCode: 200, body: '<p>Install app</p>'),
        ),
        ..._webLogin(),
        _json([
          {
            'error': false,
            'data': {
              'events': [_event(5)],
            },
          },
        ]),
      ]);

      final result = await _client(
        transport,
      ).fetchDeadlines(username: _username, password: _password);

      expect(result.events.single.eventId, '5');
      expect(transport.requests, hasLength(12));
      expect(
        transport.requests[7].uri.queryParameters['authMustCAS'],
        'MustCAS',
      );
      _ajaxArgs(transport.requests.last, _actionFunction);
    });
  });
}
