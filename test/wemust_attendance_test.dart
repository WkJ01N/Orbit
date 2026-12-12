import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/providers/wemust_attendance_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/must_cas_client.dart'
    show MustCasClient, SchoolSyncRequest;
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/wemust_attendance_service.dart';
import 'package:orbit/services/wemust_checkin_alerts.dart';
import 'package:orbit/services/strong_session_service.dart';
import 'package:orbit/services/wemust_credential_store.dart';
import 'package:orbit/services/wemust_signature.dart';
import 'package:orbit/services/wemust_timetable_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_attendance_cache.dart';

final _day = DateTime(2026, 12, 10);
final _start = _day.add(const Duration(hours: 9));
const _api = '/classtimetable-coes';
const _global = '$_api/sign-records/users';
const _range = '$_api/lessons/student';
const _live = '$_global/lessons/7';
const _primary = '$_api/sign-records/student-mobiles/lesson-zooms/7/';
const _backup = '$_api/sign-records/lessons/7/users';
const _teacher = '$_api/sign-statistics/7/teacher-resign';
const _lesson = {
  'id': '7',
  'lessonDate': '2026-12-10',
  'lessonStartTime': '09:00:30',
  'lessonEndTime': '10:00:00',
  'courseCode': 'C7',
  'courseName': '数学',
  'courseEnName': 'Math',
  'classCode': 'A',
  'classroomCode': 'R7',
  'teacherName': 'Teacher',
  'signing': true,
};
const _pending = {'id': 21, 'status': 'NOT', 'lessonId': 7};
const _history = {
  'mobileSignRecordVOList': [
    {'status': 'SIGNED', 'signTime': '2026-12-10T09:00:30+0800'},
    {'status': 'NOT'},
  ],
};

CourseSession _session([int id = 7]) => CourseSession(
  id: 'session-$id',
  classType: '',
  room: 'R$id',
  date: _day,
  weekday: _day.weekday,
  courseName: '数学',
  courseCode: 'C$id',
  section: 'A',
  startAt: _start,
  endAt: _start.add(const Duration(hours: 1)),
  teachers: const [],
  faculty: '',
  semester: '2609',
);

WemustHttpResponse _model(Object? model) => WemustHttpResponse(
  statusCode: 200,
  body: jsonEncode({'success': true, 'model': model}),
);

WemustHttpResponse _error(String code) => WemustHttpResponse(
  statusCode: 200,
  body: jsonEncode({'success': false, 'errorCode': code}),
);

const _newToken = WemustHttpResponse(
  statusCode: 200,
  headers: {
    'set-cookie': ['wm.class-timetable.at=new-token; Path=/'],
  },
);

Matcher _failure(WemustAuthErrorCode code) =>
    isA<WemustClientException>().having((e) => e.code, 'code', code);

typedef _Handler = FutureOr<WemustHttpResponse> Function(WemustHttpRequest);

class _Transport implements WemustHttpTransport {
  _Transport(this.handle);

  final _Handler handle;
  final requests = <WemustHttpRequest>[];
  Iterable<String> get paths => requests.map((r) => r.uri.path);

  @override
  Future<WemustHttpResponse> send(WemustHttpRequest request) async {
    requests.add(request);
    return handle(request);
  }
}

class _Store extends Fake implements WemustCredentialStore {
  String? token = 'cached';
  Duration tokenAge = Duration.zero;
  bool signedIn = true;

  @override
  Future<({String username, String password})?> readCredentials() async =>
      signedIn ? (username: 'fixture', password: 'password') : null;

  @override
  Future<({String? studentName, String? studentNo})?>
  readStudentIdentity() async => null;

  @override
  Future<String?> readCachedToken({
    Duration ttl = const Duration(minutes: 25),
  }) async => tokenAge < ttl ? token : null;

  @override
  Future<void> saveToken(String token) async {
    this.token = token;
    tokenAge = Duration.zero;
  }

  @override
  Future<void> clearToken() async => token = null;

  @override
  Future<void> clearAll() async {
    signedIn = false;
    token = null;
  }
}

class _Fixture {
  _Fixture(_Handler handle) : transport = _Transport(handle);
  final _Transport transport;
  final store = _Store();
  final cache = MemoryAttendanceCache();
  DateTime now = _start;
  late final client = WemustTimetableClient(transport: transport);
  late final service = WemustAttendanceService(
    client: client,
    credentialStore: store,
    now: () => now,
  );

  ProviderContainer monitor(
    List<CourseSession> sessions, {
    WemustCheckInAlerts? alerts,
  }) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          WemustCheckInAlerts.android,
          (_) async => null,
        );
    final container = ProviderContainer(
      overrides: [
        wemustClockProvider.overrideWithValue(() => now),
        wemustCredentialStoreProvider.overrideWithValue(store),
        wemustAttendanceCacheProvider.overrideWithValue(cache),
        if (alerts != null)
          wemustCheckInAlertsProvider.overrideWithValue(alerts),
        wemustTimetableClientProvider.overrideWith((ref) {
          ref.onDispose(client.close);
          return client;
        }),
        sessionsProvider.overrideWith((ref) async => sessions),
      ],
    );
    container.read(wemustAttendanceProvider);
    return container;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('CAS and COES protocol', () {
    test('ignores script warnings and reads a visible warning span', () {
      const template = '''
<script>
const lockAccountCountMessage = '<span class="warning">账号已锁定 3 小时</span>';
var warning = "请输入验证码";
</script>''';
      expect(
        MustCasClient.loginFailure(template).code,
        WemustAuthErrorCode.invalidCredentials,
      );
      expect(
        MustCasClient.loginFailure(
          '$template<span class="warning">請輸入驗證碼</span>',
        ).code,
        WemustAuthErrorCode.captchaRequired,
      );
      expect(
        MustCasClient.loginFailure(
          '$template<span class="warning">帳號已鎖定</span>',
        ).code,
        WemustAuthErrorCode.accountLocked,
      );
    });

    test(
      'revisits the localized root just once with the callback session cookie',
      () async {
        const app = WemustTimetableClient.timetableAppBase;
        final f = _Fixture(
          (r) => switch (r.uri.toString()) {
            '$app/' => const WemustHttpResponse(
              statusCode: 302,
              headers: {
                'location': ['/callback'],
              },
            ),
            '$app/callback' => const WemustHttpResponse(
              statusCode: 200,
              headers: {
                'set-cookie': ['session=abc; Path=/'],
              },
            ),
            '$app/?locale=zh_MO&lang=zh_MO' => _newToken,
            _ => throw StateError('unexpected URL'),
          },
        );
        expect(
          await f.client.loginAndFetchToken(username: 'u', password: 'p'),
          'new-token',
        );
        expect(f.transport.requests, hasLength(3));
        final retry = f.transport.requests.last;
        expect(retry.method, 'GET');
        expect(retry.body, isNull);
        expect(retry.headers['cookie'], 'session=abc');
      },
    );

    test('matches independently computed UTF-8 MD5 digests', () {
      expect(
        createWemustSignature({'missing': null}),
        '1be8129f18198f5c11c4cf3817ee79e8',
      );
      expect(
        createWemustSignature({
          'nonce': 'xyz',
          'b': '2',
          'lang': 'zh_MO',
          'a': 'a',
        }),
        '524ff5d121c655b1a2120801b86b7fde',
      );
      expect(
        createWemustSignature(
          {'k': 'query', 'a': '甲', 'skip': null},
          bodyJson: {
            'c': {
              'z': 1,
              'a': [true, null, '澳門'],
            },
            'k': 'body',
            'b': 2,
            'd': [3, false],
            'ignored': null,
          },
        ),
        'a9707dfadca1087b99529b188a170164',
      );
      final array = <Object?>[
        true,
        null,
        {'a': 1},
        [1, 2],
        ...List.filled(6, null),
        '十',
      ];
      expect(
        createWemustSignature({'x': '0'}, bodyJson: array, salt: 'custom'),
        '257fdf423fc1de6d51835dbf5a76b605',
      );
    });

    test(
      'signs only read requests, maps the lesson and keeps millisecond timestamps',
      () async {
        final f = _Fixture(
          (r) => _model(switch (r.uri.path) {
            _range => {
              'lesson': [
                _lesson,
                {..._lesson, 'status': 'CANCELLED'},
              ],
            },
            _global => {
              ..._pending,
              'lessonVO': {'classroomCode': 'R7'},
              'currTimestamp': '10123',
              'signStartTimestamp': 9900,
              'signEndTimestamp': 20123,
            },
            _live => {'id': -1, 'status': 'NOT'},
            _primary => _history,
            _teacher => false,
            _ => throw StateError('unexpected path'),
          }),
        );
        final lesson = (await f.client.fetchLessonsInRange(
          't',
          start: _start,
          end: _day.add(const Duration(days: 1)),
        )).single;
        expect(
          [
            lesson.id,
            lesson.lessonDate,
            lesson.courseName,
            lesson.courseCode,
            lesson.classCode,
            lesson.teacherName,
            lesson.classroomCode,
            lesson.signing,
          ],
          [7, _day, '数学', 'C7', 'A', 'Teacher', 'R7', true],
        );
        expect(lesson.lessonStartTime, _start.add(const Duration(seconds: 30)));
        expect(lesson.lessonEndTime, _session().endAt);
        final active = await f.client.fetchActiveSignRecord('t');
        expect(
          [
            active.id,
            active.lessonId,
            active.room,
            active.currTimestamp,
            active.signStartTimestamp,
            active.signEndTimestamp,
          ],
          ['21', 7, 'R7', 10123, 9900, 20123],
        );
        final live = await f.client.fetchLessonSignRecord('t', 7);
        expect(live.lessonId, 7);
        expect(live.isPendingSign, isFalse);
        final history = await f.client.fetchLessonAttendance('t', 7);
        expect(
          history.entries.first.signTime!.toUtc(),
          DateTime.utc(2026, 12, 10, 1, 0, 30),
        );
        expect(f.transport.paths, [_range, _global, _live, _primary, _teacher]);
        final nonces = <String>{};
        for (final request in f.transport.requests) {
          expect(request.method, 'GET');
          expect(request.body, isNull);
          expect(request.uri.origin, 'https://api.must.edu.mo');
          expect(request.headers['authorization'], 't');
          final q = Map.of(request.uri.queryParameters);
          final signature = q.remove('signature');
          expect(signature, createWemustSignature(q));
          final nonce = q.remove('nonce')!;
          expect(
            nonce,
            matches(
              r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
            ),
          );
          expect(nonces.add(nonce), isTrue);
          expect(q, {
            'lang': 'zh_MO',
            if (request.uri.path == _range) ...{
              'startDate': '2026-12-10',
              'endDate': '2026-12-11',
            },
          });
        }
      },
    );

    test(
      'reads alternate history, Zoom and teacher fields without a fallback',
      () async {
        final f = _Fixture(
          (r) => r.uri.path == _primary
              ? _model({
                  'mobileSignRecordVOList': [],
                  'mobileSignRecordStatisticsVOList': [
                    {},
                    {
                      'status': ' RESIGN ',
                      'signTime': 1700000000,
                      'resignTime': '1700000000123',
                    },
                  ],
                  'mobileSignRecordZoomVO': {
                    'loginTime': '2023-11-14T22:13:20Z',
                    'logoutTime': 1700000002000,
                  },
                  'teacherResignInd': 'Y',
                })
              : _error('UNAVAILABLE'),
        );
        final summary = await f.client.fetchLessonAttendance('t', 7);
        expect(f.transport.paths, [_primary, _teacher]);
        expect(summary.teacherResign, isTrue);
        final row = summary.entries.single;
        expect(row.signTime!.millisecondsSinceEpoch, 1700000000000);
        expect(row.effectiveTime!.millisecondsSinceEpoch, 1700000000123);
        expect(summary.zoomLoginTime, row.signTime);
        expect(summary.zoomLogoutTime!.millisecondsSinceEpoch, 1700000002000);
      },
    );

    test(
      'falls back for an empty or failed primary and accepts teacher flags',
      () async {
        const row = {'status': 'SIGNED', 'signTime': 0};
        final shapes = [
          [row],
          {
            'list': [row],
          },
          {
            'records': [row],
          },
          row,
        ];
        for (final (i, flag) in [
          true,
          'Y',
          'YES',
          'true',
          1,
          false,
          'N',
          0,
        ].indexed) {
          final f = _Fixture(
            (r) => switch (r.uri.path) {
              _primary =>
                i.isEven
                    ? _model({'mobileSignRecordVOList': []})
                    : _error('UNAVAILABLE'),
              _backup => _model(shapes[i % shapes.length]),
              _teacher => _model(flag),
              _ => throw StateError('unexpected path'),
            },
          );
          final summary = await f.client.fetchLessonAttendance('t', 7);
          expect(f.transport.paths, [_primary, _backup, _teacher]);
          expect(summary.completedCount, 1);
          expect(summary.entries.single.signTime, isNull);
          expect(summary.teacherResign, i < 5);
        }
      },
    );

    for (final path in [_primary, _backup, _teacher]) {
      test('propagates token expiry from $path before degrading', () async {
        final f = _Fixture(
          (r) => r.uri.path == path
              ? _error('ERRCODE_AUTHORIZATION_NULL_AND_VOID')
              : _model({}),
        );
        await expectLater(
          f.client.fetchLessonAttendance('t', 7),
          throwsA(_failure(WemustAuthErrorCode.tokenExpired)),
        );
        expect(f.transport.paths.last, path);
      });
    }
    test('classifies all known expiry codes on HTTP 200', () async {
      for (final code in [
        'ACCESS_CHECK',
        'AUTHORIZATION_NULL_AND_VOID',
        'ERRCODE_AUTHORIZATION_NULL_AND_VOID',
        'ERRCODE_ACCESS_CARD_IS_INVALID_OR_EXPIRED',
        'F_GET_TOKEN_FAILED',
        'ACCOUNT_DISABLE',
        'ACCOUNT_FREEZE_OR_DEACTIVATE',
        'ACCOUNT_EXCEPTION',
        'ERRCODE_ERROR_OF_UPDATING_SCEPTER',
      ]) {
        final f = _Fixture((_) => _error(code));
        await expectLater(
          f.client.fetchActiveSignRecord('t'),
          throwsA(_failure(WemustAuthErrorCode.tokenExpired)),
          reason: code,
        );
      }
    });
  });

  group('attendance precedence and clock', () {
    const signed = WemustSignHistoryEntry(status: 'SIGNED');
    const missed = WemustSignHistoryEntry(status: 'NOT');
    WemustSessionAttendance classify({
      WemustSignRecord? record,
      List<WemustSignHistoryEntry> entries = const [],
      bool teacher = false,
      DateTime? zoom,
    }) => resolveWemustAttendance(
      nowMillis: 1000,
      record: record,
      summary: WemustLessonAttendanceSummary(
        lessonId: 7,
        entries: entries,
        teacherResign: teacher,
        zoomLoginTime: zoom,
      ),
    );

    test(
      'an open call outranks an earlier completion and has no implicit deadline',
      () {
        final active = classify(
          record: const WemustSignRecord(id: '1', status: 'NOT'),
          entries: [signed, missed],
        );
        expect(active.kind, WemustAttendanceKind.active);
        expect(active.completedCount, 1);
        expect(active.totalCount, 2);
        expect(active.lessonId, 7);
        expect(active.updatedAt.millisecondsSinceEpoch, 1000);
        expect(
          classify(entries: [signed, missed]).kind,
          WemustAttendanceKind.partial,
        );
        expect(classify(entries: [signed, missed]).completedCount, 1);
        expect(classify(entries: [signed, missed]).totalCount, 2);
      },
    );

    test(
      'teacher override passes the meeting without changing the underlying fraction',
      () {
        const late = WemustSignHistoryEntry(status: 'RESIGN');
        for (final entries in [
          [late, missed],
          [signed, missed, missed],
          [signed, late, missed],
        ]) {
          final result = classify(entries: entries);
          expect(result.kind, WemustAttendanceKind.partial);
          final allowed = classify(entries: entries, teacher: true);
          expect(allowed.kind, WemustAttendanceKind.completed);
          expect(allowed.completedCount, result.completedCount);
          expect(allowed.totalCount, entries.length);
          expect(
            classify(
              entries: entries,
              teacher: true,
              record: const WemustSignRecord(id: 'open', status: 'NOT'),
            ).kind,
            WemustAttendanceKind.active,
          );
        }
        expect(
          classify(entries: [late, signed]).kind,
          WemustAttendanceKind.completed,
        );
        expect(
          classify(entries: [missed, missed], teacher: true).kind,
          WemustAttendanceKind.completed,
        );
      },
    );

    test('counts every batch outcome independently through finish', () {
      var batch = const WemustAttendanceBatchProgress(
        scope: WemustAttendanceBatchScope.allTerms,
        total: 6,
      );
      for (final kind in [...WemustAttendanceKind.values, null]) {
        batch = batch.advance(kind);
      }
      batch = batch.finish();
      expect(
        [
          batch.completedCount,
          batch.partialCount,
          batch.missedCount,
          batch.noneCount,
          batch.failedCount,
          batch.activeCount,
        ],
        [1, 1, 1, 1, 1, 1],
      );
    });

    test(
      'ignores placeholder ids and counts zero completed history as missed',
      () {
        for (final id in [null, '', ' ', ' -1', '0', 'null', 'None']) {
          expect(
            classify(
              record: WemustSignRecord(id: id, status: 'NOT'),
            ).kind,
            WemustAttendanceKind.none,
          );
        }
        expect(classify().kind, WemustAttendanceKind.none);
        expect(
          classify(
            entries: [
              missed,
              const WemustSignHistoryEntry(status: 'UNKNOWN'),
            ],
          ).kind,
          WemustAttendanceKind.missed,
        );
        expect(
          classify(entries: [missed, missed]).kind,
          WemustAttendanceKind.missed,
        );
      },
    );

    test(
      'live and historical signs are not double counted, even with different sources',
      () {
        for (final (status, type) in [
          ('SIGNED', WemustCompletedSubType.signed),
          ('RESIGN', WemustCompletedSubType.resigned),
        ]) {
          final record = WemustSignRecord(id: '-1', status: status);
          final live = classify(record: record);
          expect(live.kind, WemustAttendanceKind.completed);
          expect(live.completedSubType, type);
          expect(live.completedCount, 1);
          expect(classify(record: record, entries: [signed]).completedCount, 1);
          final row = WemustSignHistoryEntry(status: status, signTime: _start);
          expect(classify(entries: [row]).completedSubType, type);
          expect(classify(entries: [row]).latestSignedTime, _start);
        }
      },
    );

    test('uses the latest valid completion regardless of row order', () {
      final result = classify(
        entries: [
          WemustSignHistoryEntry(
            status: 'RESIGN',
            signTime: _day,
            resignTime: _start,
          ),
          WemustSignHistoryEntry(status: 'SIGNED', signTime: _day),
          WemustSignHistoryEntry(status: 'NOT', signTime: _session().endAt),
          signed,
        ],
      );
      expect(result.completedSubType, WemustCompletedSubType.resigned);
      expect(result.latestSignedTime, _start);
      expect(result.completedCount, 3);
      expect(result.totalCount, 4);
    });

    test('teacher override and Zoom each outrank all-NOT history', () {
      final teacher = classify(entries: [missed], teacher: true);
      expect(teacher.kind, WemustAttendanceKind.completed);
      expect(teacher.completedSubType, WemustCompletedSubType.teacherResigned);
      final zoom = classify(entries: [missed], zoom: _start);
      expect(zoom.kind, WemustAttendanceKind.completed);
      expect(zoom.completedSubType, WemustCompletedSubType.zoomSigned);
      expect(zoom.latestSignedTime, _start);
    });

    test(
      'calibrates both offset directions and expires at the exact millisecond',
      () {
        for (final local in [1000, 8000]) {
          const record = WemustSignRecord(
            id: '5',
            status: 'NOT',
            currTimestamp: 3000,
            signEndTimestamp: 4200,
          );
          final active = resolveWemustAttendance(
            nowMillis: local,
            record: record,
          );
          expect(active.serverOffsetMs, 3000 - local);
          expect(active.kind, WemustAttendanceKind.active);
          expect(
            active.remainingDuration(
              DateTime.fromMillisecondsSinceEpoch(local + 1199),
            ),
            const Duration(milliseconds: 1),
          );
          expect(
            active.remainingDuration(
              DateTime.fromMillisecondsSinceEpoch(local + 1201),
            ),
            Duration.zero,
          );
          final expired = resolveWemustAttendance(
            nowMillis: local + 1200,
            recordReceivedAtMillis: local,
            record: record,
            summary: const WemustLessonAttendanceSummary(
              lessonId: 7,
              entries: [missed],
            ),
          );
          expect(expired.kind, WemustAttendanceKind.missed);
        }
        expect(
          classify(
            record: const WemustSignRecord(
              id: '5',
              status: 'NOT',
              signEndTimestamp: 1000,
            ),
            entries: [signed],
          ).kind,
          WemustAttendanceKind.completed,
        );
      },
    );
  });

  group('lesson matching and monitoring service', () {
    test(
      'matches the canonical key before unique name or room at minute precision',
      () {
        final session = _session();
        final lesson = WemustLesson(
          id: 7,
          session: session.copyWith(
            startAt: _start.add(const Duration(seconds: 35)),
          ),
          courseEnName: 'Math',
        );
        final other = WemustLesson(id: 8, session: _session(8));
        final oldTerm = WemustLesson(
          id: 10,
          session: session.copyWith(semester: '2602'),
        );
        expect(matchWemustLesson(session, [oldTerm]), isNull);
        expect(matchWemustLesson(session, [oldTerm, lesson]), lesson);
        expect(
          matchWemustLesson(
            session.copyWith(room: 'moved', courseName: 'edited'),
            [other, lesson],
          ),
          lesson,
        );
        final imported = session.copyWith(courseCode: 'manual', section: '');
        expect(
          matchWemustLesson(imported.copyWith(room: ''), [lesson]),
          lesson,
        );
        expect(
          matchWemustLesson(imported.copyWith(room: '', courseName: ' MATH '), [
            lesson,
          ]),
          lesson,
        );
        expect(
          matchWemustLesson(imported.copyWith(courseName: 'edited'), [lesson]),
          lesson,
        );
        expect(matchWemustLesson(imported, [lesson, other]), isNull);
        expect(
          matchWemustLesson(
            imported.copyWith(date: _day.add(const Duration(days: 1))),
            [lesson],
          ),
          isNull,
        );
        expect(
          matchWemustLesson(
            imported.copyWith(startAt: _start.add(const Duration(minutes: 1))),
            [lesson],
          ),
          isNull,
        );
        expect(
          matchWemustLesson(imported.copyWith(room: '', courseName: ''), [
            lesson,
          ]),
          isNull,
        );
        expect(
          matchWemustLesson(session, [
            lesson,
            WemustLesson(id: 10, session: session),
          ]),
          isNull,
        );
      },
    );

    test(
      'one global read when idle, then enrich an active match without a per-lesson live call',
      () async {
        var active = false;
        late final _Fixture f;
        f = _Fixture((r) {
          switch (r.uri.path) {
            case _global:
              return _model(
                active
                    ? {
                        ..._pending,
                        'currTimestamp': _start.millisecondsSinceEpoch + 500,
                        'signEndTimestamp':
                            _start.millisecondsSinceEpoch + 5000,
                      }
                    : null,
              );
            case _primary:
              f.now = f.now.add(const Duration(seconds: 2));
              return _model(_history);
            case _teacher:
              return _model(false);
            case _range:
              return _model([_lesson]);
            default:
              throw StateError('unexpected path');
          }
        });
        final course = _session();
        expect(
          (await f.service.checkActiveSign(sessions: [course])).matchedSession,
          isNull,
        );
        expect(f.transport.paths, [_global]);
        active = true;
        final result = await f.service.checkActiveSign(sessions: [course]);
        expect(f.transport.paths, [
          _global,
          _global,
          _primary,
          _teacher,
          _range,
        ]);
        expect(result.matchedSession, course);
        expect(result.attendance.kind, WemustAttendanceKind.active);
        expect(result.attendance.completedCount, 1);
        expect(result.attendance.serverOffsetMs, 500);
        expect(
          result.attendance.remainingDuration(f.now),
          const Duration(milliseconds: 2500),
        );
        expect(
          await f.service.fetchSessionAttendance(course),
          same(result.attendance),
        );
      },
    );

    for (final path in [_range, _live, _primary, _backup, _teacher]) {
      test(
        'renews the cached token and retries an expired $path once',
        () async {
          final f = _Fixture((r) {
            if (r.uri.path == '/') return _newToken;
            if (r.uri.path == path && r.headers['authorization'] == 'cached') {
              return _error(
                path == _live
                    ? 'ERRCODE_AUTHORIZATION_NULL_AND_VOID'
                    : 'ERRCODE_ACCESS_CARD_IS_INVALID_OR_EXPIRED',
              );
            }
            return _model(switch (r.uri.path) {
              _range => [_lesson],
              _live || _primary || _backup => {},
              _teacher => 'YES',
              _ => throw StateError('unexpected path'),
            });
          });
          final result = await f.service.fetchSessionAttendance(_session());
          expect(
            result.completedSubType,
            WemustCompletedSubType.teacherResigned,
          );
          expect(f.store.token, 'new-token');
          expect(f.transport.paths.where((p) => p == '/'), hasLength(1));
          expect(
            f.transport.requests
                .where((r) => r.uri.path == path)
                .map((r) => r.headers['authorization']),
            ['cached', 'new-token'],
          );
        },
      );
    }

    test(
      'never attempts a second re-login for the same rejected request',
      () async {
        final f = _Fixture(
          (r) => r.uri.path == '/' ? _newToken : _error('ACCOUNT_EXCEPTION'),
        );
        await expectLater(
          f.service.checkActiveSign(),
          throwsA(_failure(WemustAuthErrorCode.tokenExpired)),
        );
        expect(f.transport.paths, [_global, '/', _global]);
        expect(f.store.token, isNull);
      },
    );

    test(
      'coalesces concurrent expiry and reuses the replacement on a late failure',
      () async {
        final login = Completer<WemustHttpResponse>();
        final lateFailure = Completer<WemustHttpResponse>();
        final started = Completer<void>();
        var stale = 0;
        final f = _Fixture((r) {
          if (r.uri.path == '/') {
            if (!started.isCompleted) started.complete();
            return login.future;
          }
          if (r.headers['authorization'] == 'new-token') return _model(null);
          if (++stale == 3) return lateFailure.future;
          return _error('ERRCODE_AUTHORIZATION_NULL_AND_VOID');
        });
        final requests = List.generate(3, (_) => f.service.checkActiveSign());
        await started.future;
        login.complete(_newToken);
        await Future.wait(requests.take(2));
        lateFailure.complete(
          _error('ERRCODE_ACCESS_CARD_IS_INVALID_OR_EXPIRED'),
        );
        await requests.last;
        expect(f.transport.paths.where((p) => p == '/'), hasLength(1));
        expect(f.transport.paths.where((p) => p == _global), hasLength(6));
      },
    );

    test(
      'clear invalidates an in-flight login before a token can be saved',
      () async {
        final login = Completer<WemustHttpResponse>();
        final started = Completer<void>();
        final f = _Fixture((r) {
          started.complete();
          return login.future;
        })..store.token = null;
        final result = expectLater(
          f.service.checkActiveSign(),
          throwsA(isA<WemustClientException>()),
        );
        await started.future;
        f.service.clear();
        login.complete(_newToken);
        await result;
        expect(f.store.token, isNull);
        expect(f.transport.paths, ['/']);
      },
    );
    test(
      'closed live calls still return history and reused IDs stay date-scoped',
      () async {
        final f = _Fixture((request) {
          if (request.uri.path == _live) return _error('NO_EXISTS');
          return _model(switch (request.uri.path) {
            _range => [
              _lesson,
              {..._lesson, 'lessonDate': '2026-12-09'},
            ],
            _primary => _history,
            _teacher => false,
            _ => throw StateError('unexpected path'),
          });
        });
        final yesterday = _day.subtract(const Duration(days: 1));
        await f.service.refreshLessonMappings(start: yesterday, end: _day);
        final current = await f.service.fetchSessionAttendance(_session());
        final prior = await f.service.fetchSessionAttendance(
          _session().copyWith(
            date: yesterday,
            startAt: _start.subtract(const Duration(days: 1)),
            endAt: _session().endAt.subtract(const Duration(days: 1)),
          ),
        );
        expect(current.kind, WemustAttendanceKind.partial);
        expect(prior.kind, WemustAttendanceKind.partial);
        expect(f.transport.paths.where((p) => p == _live), hasLength(2));
        expect(f.transport.paths.where((p) => p == _range), hasLength(1));
      },
    );

    test(
      'an unavailable history or mapping cannot hide an active sign',
      () async {
        final f = _Fixture(
          (request) => request.uri.path == _global
              ? _model(_pending)
              : _error('UNAVAILABLE'),
        );
        final check = await f.service.checkActiveSign(sessions: [_session()]);
        expect(check.attendance.kind, WemustAttendanceKind.active);
        expect(check.attendance.completedCount, 0);
        expect(check.matchedSession, isNull);
        expect(f.transport.paths, [
          _global,
          _primary,
          _backup,
          _teacher,
          _range,
        ]);
      },
    );

    test(
      'an expired history retry cannot be hidden by a live result',
      () async {
        final f = _Fixture(
          (request) => switch (request.uri.path) {
            '/' => _newToken,
            _global => _model(_pending),
            _primary => _error('ERRCODE_ACCESS_CARD_IS_INVALID_OR_EXPIRED'),
            _ => throw StateError('unexpected path'),
          },
        );
        await expectLater(
          f.service.checkActiveSign(),
          throwsA(_failure(WemustAuthErrorCode.tokenExpired)),
        );
        expect(f.transport.paths, [_global, _primary, '/', _primary]);
      },
    );

    test(
      'shares the daily map and results, honors TTL, force, range reload and clear',
      () async {
        final f = _Fixture(
          (r) => _model(switch (r.uri.path) {
            _range => [_lesson],
            _live => null,
            _primary => _history,
            _teacher => false,
            _ => throw StateError('unexpected path'),
          }),
        );
        final session = _session();
        await f.service.refreshLessonMappings(
          start: _day.subtract(const Duration(days: 1)),
          end: _day,
        );
        final pair = await Future.wait(
          List.generate(2, (_) => f.service.fetchSessionAttendance(session)),
        );
        expect(pair.first, same(pair.last));
        expect(f.transport.paths, [_range, _live, _primary, _teacher]);
        expect(pair.first.kind, WemustAttendanceKind.partial);
        f.now = _start.add(const Duration(seconds: 14));
        expect(
          await f.service.fetchSessionAttendance(session),
          same(pair.first),
        );
        f.now = _start.add(const Duration(seconds: 15));
        expect(
          await f.service.fetchSessionAttendance(session),
          isNot(same(pair.first)),
        );
        final forced = await f.service.fetchSessionAttendance(
          session,
          forceRefresh: true,
        );
        expect(f.transport.paths.where((p) => p == _live), hasLength(3));
        expect(forced.lessonId, 7);
        f.now = session.endAt;
        final ended = await f.service.fetchSessionAttendance(session);
        f.now = f.now.add(const Duration(minutes: 4, seconds: 59));
        expect(await f.service.fetchSessionAttendance(session), same(ended));
        f.now = f.now.add(const Duration(seconds: 1));
        expect(
          await f.service.fetchSessionAttendance(session),
          isNot(same(ended)),
        );
        f.service.clear();
        f.transport.requests.clear();
        final missing = await f.service.fetchSessionAttendance(
          session.copyWith(startAt: _start.add(const Duration(hours: 3))),
        );
        expect(missing.lessonId, isNull);
        expect(f.transport.paths, [_range]);
        await f.service.fetchSessionAttendance(session);
        expect(f.transport.paths, [_range, _live, _primary, _teacher]);
      },
    );

    test(
      'does not cache a pending sign past its calibrated deadline',
      () async {
        var expired = false;
        final f = _Fixture(
          (r) => _model(switch (r.uri.path) {
            _range => [_lesson],
            _live =>
              expired
                  ? null
                  : {
                      ..._pending,
                      'currTimestamp': 1000,
                      'signEndTimestamp': 1001,
                    },
            _primary => _history,
            _teacher => false,
            _ => throw StateError('unexpected path'),
          }),
        );
        expect(
          (await f.service.fetchSessionAttendance(_session())).kind,
          WemustAttendanceKind.active,
        );
        f.now = f.now.add(const Duration(milliseconds: 1));
        expired = true;
        expect(
          (await f.service.fetchSessionAttendance(_session())).kind,
          WemustAttendanceKind.partial,
        );
        expect(f.transport.paths.where((p) => p == _live), hasLength(2));
      },
    );

    test(
      'filters a mixed week before I/O and caps a batch at three simultaneous reads',
      () async {
        final gate = Completer<void>();
        final saturated = Completer<void>();
        var concurrent = 0;
        var peak = 0;
        final f = _Fixture((r) async {
          final path = r.uri.path;
          if (path == _range) {
            return _model([
              for (var i = 1; i <= 8; i++)
                {..._lesson, 'id': i, 'courseCode': 'C$i'},
            ]);
          }
          concurrent++;
          if (concurrent > peak) peak = concurrent;
          if (concurrent == 3 && !saturated.isCompleted) saturated.complete();
          await gate.future;
          concurrent--;
          if (path.startsWith('$_global/lessons/')) return _model(null);
          if (path.contains('lesson-zooms')) return _model(_history);
          if (path.endsWith('teacher-resign')) return _model(false);
          throw StateError('unexpected path');
        });
        final excluded = [
          _session(6).copyWith(kind: SessionKind.exam),
          _session(7).copyWith(startAt: _start.add(const Duration(minutes: 1))),
          _session(8).copyWith(date: _day.subtract(const Duration(days: 1))),
          _session(9).copyWith(deletedAt: _day),
        ];
        expect(await f.service.fetchDayAttendances(_day, excluded), isEmpty);
        expect(f.transport.requests, isEmpty);
        final courses = [for (var i = 1; i <= 5; i++) _session(i)];
        final result = f.service.fetchDayAttendances(_day, [
          ...excluded,
          ...courses,
        ], forceRefresh: true);
        await saturated.future;
        gate.complete();
        expect((await result).keys, unorderedEquals(courses.map((s) => s.id)));
        expect(peak, 3);
        expect(f.transport.paths.where((p) => p == _range), hasLength(1));
        expect(
          f.transport.paths.where((p) => p.startsWith('$_global/lessons/')),
          unorderedEquals([for (var i = 1; i <= 5; i++) '$_global/lessons/$i']),
        );
      },
    );
  });

  group('batch attendance', () {
    CourseSession meeting(int id, int daysAgo) {
      final offset = Duration(days: daysAgo);
      final date = _day.subtract(offset);
      return _session(id).copyWith(
        date: date,
        weekday: date.weekday,
        startAt: _start.subtract(offset),
        endAt: _session().endAt.subtract(offset),
      );
    }

    List<Map<String, dynamic>> rows(List<CourseSession> sessions) => [
      for (final session in sessions)
        {
          ..._lesson,
          'id': session.courseCode.substring(1),
          'courseCode': session.courseCode,
          'classroomCode': session.room,
          'lessonDate': session.date.toIso8601String().substring(0, 10),
        },
    ];

    test(
      'coalesces inclusive 42-day windows, skips old live calls and isolates failures',
      () async {
        final sessions = [
          meeting(1, 84),
          meeting(2, 83),
          meeting(3, 65),
          meeting(4, 43),
          meeting(5, 42),
          meeting(6, 1),
          meeting(7, 0),
        ];
        final windows = <(String?, String?)>[];
        final order = <int>[];
        var inFlight = 0;
        var peak = 0;
        final f = _Fixture((request) async {
          final path = request.uri.path;
          if (path == _range) {
            final query = request.uri.queryParameters;
            windows.add((query['startDate'], query['endDate']));
            return _model({'lesson': rows(sessions)});
          }
          if (path == _live) return _model(_pending);
          if (path.contains('/lesson-zooms/')) {
            final id = int.parse(
              request.uri.pathSegments.reversed.elementAt(1),
            );
            order.add(id);
            inFlight++;
            if (inFlight > peak) peak = inFlight;
            await Future<void>.delayed(Duration.zero);
            inFlight--;
            if (id == 2) return _error('UNAVAILABLE');
            if (id == 3) {
              return _model({
                'mobileSignRecordVOList': [
                  {'status': 'NOT'},
                ],
              });
            }
            return _model(id == 4 ? null : _history);
          }
          if (path.endsWith('/2/users')) return _error('UNAVAILABLE');
          return _model(null);
        });
        f.now = _session().endAt;
        final updates = <WemustAttendanceBatchProgress>[];
        final results = await f.service.checkSessionsAttendanceBatch([
          ...sessions.reversed,
          sessions.first,
          meeting(8, -1),
          meeting(9, 5).copyWith(deletedAt: _day),
          meeting(10, 6).copyWith(kind: SessionKind.exam),
          meeting(11, 0).copyWith(endAt: f.now.add(const Duration(minutes: 1))),
        ], onProgress: updates.add);
        expect(windows, [
          ('2026-09-17', '2026-10-28'),
          ('2026-10-29', '2026-12-09'),
          ('2026-12-10', '2026-12-10'),
        ]);
        expect(peak, 3);
        expect(order, [1, 2, 3, 4, 5, 6, 7]);
        expect(
          f.transport.paths.where(
            (path) => path.startsWith('$_global/lessons/'),
          ),
          isEmpty,
        );
        expect(results, hasLength(6));
        expect(results.keys, isNot(contains('session-2')));
        expect(results['session-3']!.kind, WemustAttendanceKind.missed);
        expect(results['session-7']!.kind, WemustAttendanceKind.partial);
        expect(updates.map((p) => p.processed), [0, 1, 2, 3, 4, 5, 6, 7, 7]);
        final done = updates.last;
        expect(done.running, isFalse);
        expect(done.cancelled, isFalse);
        expect(done.total, 7);
        expect(done.failedCount, 1);
        expect(done.completedCount, 0);
        expect(done.partialCount, 4);
        expect(done.missedCount, 1);
        expect(done.noneCount, 1);
        expect(done.activeCount, 0);
      },
    );

    test(
      'parallel expired histories share a single silent login and retry once',
      () async {
        final sessions = [meeting(1, 3), meeting(2, 2), meeting(3, 1)];
        final tried = <String>{};
        final f = _Fixture((request) {
          final path = request.uri.path;
          if (path == _range) return _model(rows(sessions));
          if (path == '/') return _newToken;
          if (path.contains('/lesson-zooms/')) {
            if (tried.add(path)) {
              return _error('ERRCODE_ACCESS_CARD_IS_INVALID_OR_EXPIRED');
            }
            return _model(_history);
          }
          return _model(null);
        });
        final results = await f.service.checkSessionsAttendanceBatch(sessions);
        expect(
          results.values.map((row) => row.kind),
          everyElement(WemustAttendanceKind.partial),
        );
        expect(results, hasLength(3));
        expect(f.transport.paths.where((p) => p == '/'), hasLength(1));
        expect(
          f.transport.paths.where((p) => p.contains('/lesson-zooms/')),
          hasLength(6),
        );
      },
    );

    test(
      'cancelling publishes only completed results despite stalled transports',
      () async {
        final sessions = [for (var i = 1; i <= 6; i++) meeting(i, 7 - i)];
        final gate = Completer<WemustHttpResponse>();
        final token = SchoolSyncRequest();
        final f = _Fixture((request) {
          final path = request.uri.path;
          if (path == _range) return _model(rows(sessions));
          if (path.endsWith('lesson-zooms/1/')) return _model(_history);
          if (path.contains('/lesson-zooms/')) return gate.future;
          return _model(null);
        });
        final updates = <WemustAttendanceBatchProgress>[];
        final results = await f.service
            .checkSessionsAttendanceBatch(
              sessions,
              scope: WemustAttendanceBatchScope.week,
              cancelToken: token,
              onProgress: (progress) {
                updates.add(progress);
                if (progress.processed == 1) token.cancel();
              },
            )
            .timeout(const Duration(seconds: 2));
        expect(results.keys, ['session-1']);
        expect(updates.last.cancelled, isTrue);
        expect(updates.last.running, isFalse);
        expect(updates.last.scope, WemustAttendanceBatchScope.week);
        gate.complete(_error('ERRCODE_ACCESS_CARD_IS_INVALID_OR_EXPIRED'));
        await Future<void>.delayed(Duration.zero);
        expect(f.transport.paths, isNot(contains('/')));
        expect(
          f.transport.paths.where((p) => p.contains('/lesson-zooms/')),
          hasLength(3),
        );
        expect(updates, hasLength(3));
        expect(results.keys, ['session-1']);
      },
    );
  });

  group('settings and foreground polling', () {
    test(
      'pre-class token refresh is shared and skipped for a fresh login',
      () async {
        final f = _Fixture((_) => _newToken);
        f.store.tokenAge = const Duration(minutes: 18);
        expect(await f.service.monitorToken(renewIfOld: false), 'cached');
        expect(f.transport.paths, isEmpty);
        final tokens = await Future.wait([
          f.service.monitorToken(renewIfOld: true),
          f.service.monitorToken(renewIfOld: true),
        ]);
        expect(tokens, ['new-token', 'new-token']);
        expect(await f.service.monitorToken(renewIfOld: true), 'new-token');
        expect(f.transport.paths, ['/']);
      },
    );
    testWidgets(
      'hidden Windows tray checks every 25 seconds only in class and releases timers at the end',
      (tester) async {
        final calls = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          StrongSessionService.windows,
          (call) async {
            calls.add(call.method);
            return null;
          },
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        late final _Fixture f;
        f = _Fixture(
          (r) => _model(switch (r.uri.path) {
            _global => f.now.isBefore(_start) ? null : _pending,
            _primary => _history,
            _teacher => false,
            _ => throw StateError('Unexpected tray request'),
          }),
        )..now = _start.subtract(const Duration(minutes: 1));
        final alerts = WemustCheckInAlerts(
          storage: MemoryCheckInStorage(),
          platform: TargetPlatform.windows,
        );
        final container = f.monitor([_session()], alerts: alerts);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        Future<void> tick(Duration delta) async {
          f.now = f.now.add(delta);
          await tester.pump(delta);
        }

        final initial = f.transport.requests.length;
        await tick(const Duration(seconds: 59));
        expect(f.transport.requests, hasLength(initial));
        await tick(const Duration(seconds: 1));
        expect(f.transport.paths.skip(initial), [_global, _primary, _teacher]);
        expect(calls.where((c) => c == 'strongAttendanceShow'), hasLength(1));
        await tick(const Duration(seconds: 24));
        expect(f.transport.requests, hasLength(initial + 3));
        await tick(const Duration(seconds: 1));
        expect(f.transport.requests, hasLength(initial + 4));
        expect(f.transport.paths.last, _global);
        expect(calls.where((c) => c == 'strongAttendanceShow'), hasLength(1));
        await tick(_session().endAt.difference(f.now));
        expect(container.read(wemustAttendanceProvider).isMonitoring, isFalse);
        expect(calls.last, 'strongAttendanceCancel');
        await tick(const Duration(hours: 8));
        expect(f.transport.requests, hasLength(initial + 4));
        container.dispose();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
      },
    );
    testWidgets(
      'late hydration loses to refresh, debounced writes survive restart and clear on account change',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final f = _Fixture(
          (r) => _model(switch (r.uri.path) {
            _range => [_lesson],
            _primary => _history,
            _ => null,
          }),
        );
        final session = _session();
        final old = resolveWemustAttendance(nowMillis: 1);
        f.cache.rows.addAll({session.id: old, 'previous-week': old});
        final gate = f.cache.loadGate = Completer<void>();
        var container = f.monitor([session]);
        await tester.pump();
        final monitor = container.read(wemustAttendanceProvider.notifier);
        await monitor.refreshTodayAttendances();
        await monitor.refreshSession(session, force: true);
        gate.complete();
        await tester.pump(const Duration(milliseconds: 500));
        expect(f.cache.writes, 1);
        expect(f.cache.rows[session.id]!.kind, WemustAttendanceKind.partial);
        expect(f.cache.rows['previous-week'], isNotNull);
        container.dispose();
        await tester.pump();

        final restarted = _Fixture((_) => _model(null));
        restarted.cache.rows.addAll(f.cache.rows);
        container = restarted.monitor([session]);
        await tester.pump();
        final sync = container.read(wemustSyncProvider.notifier);
        expect(
          container.read(wemustAttendanceProvider).bySession[session.id]!.kind,
          WemustAttendanceKind.partial,
        );
        expect(restarted.transport.paths, [_global]);
        await sync.updateSettings(
          (s) => s.copyWith(studentNo: 'another-account'),
        );
        await tester.pump();
        expect(container.read(wemustAttendanceProvider).bySession, isEmpty);
        expect(restarted.cache.loads, ['fixture', 'another-account']);
        expect(restarted.cache.rows, isEmpty);
        container.dispose();
      },
    );
    test(
      'the local switch defaults on and persists independently of identity',
      () async {
        expect(
          WemustSyncSettings.fromJson({}).attendanceMonitoringEnabled,
          isTrue,
        );
        final settings = const WemustSyncSettings(
          studentNo: 'fixture',
        ).copyWith(attendanceMonitoringEnabled: false);
        expect(settings.toJson().containsKey('studentNo'), isFalse);
        await SettingsService().saveWemustSyncSettings(settings);
        final saved = await SettingsService().loadWemustSyncSettings();
        expect(
          saved.copyWith(wifiOnly: true).attendanceMonitoringEnabled,
          isFalse,
        );
      },
    );

    testWidgets(
      'checks on resume, at the opening boundary and every 30 seconds until paused',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final f = _Fixture((_) => _model(null))
          ..now = _start.subtract(const Duration(minutes: 36));
        final container = f.monitor([_session()]);
        final monitor = container.read(wemustAttendanceProvider.notifier);
        Future<void> tick(Duration delta) async {
          f.now = f.now.add(delta);
          await tester.pump(delta);
        }

        await tester.pump();
        expect(f.transport.paths, [_global]);
        await tick(const Duration(minutes: 4, seconds: 59));
        expect(f.transport.requests, hasLength(1));
        await tick(const Duration(seconds: 1));
        expect(f.transport.requests, hasLength(2));
        await tick(const Duration(minutes: 1));
        expect(f.transport.requests, hasLength(3));
        await tick(const Duration(seconds: 29));
        expect(f.transport.requests, hasLength(3));
        await tick(const Duration(seconds: 1));
        expect(f.transport.requests, hasLength(4));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        expect(container.read(wemustAttendanceProvider).isMonitoring, isFalse);
        await tick(const Duration(hours: 3));
        expect(f.transport.requests, hasLength(4));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(f.transport.requests, hasLength(5));
        await tick(const Duration(minutes: 4));
        expect(f.transport.requests, hasLength(5));
        monitor.clear();
        await tick(const Duration(minutes: 6));
        expect(f.transport.requests, hasLength(5));
        container.dispose();
      },
    );

    testWidgets(
      'leaves the fast interval after the final 15-minute grace period',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final session = _session();
        final f = _Fixture((_) => _model(null))
          ..now = session.endAt.add(const Duration(minutes: 14, seconds: 30));
        final container = f.monitor([session]);
        await tester.pump();
        f.now = f.now.add(const Duration(seconds: 30));
        await tester.pump(const Duration(seconds: 30));
        expect(f.transport.requests, hasLength(2));
        f.now = f.now.add(const Duration(minutes: 4, seconds: 59));
        await tester.pump(const Duration(minutes: 4, seconds: 59));
        expect(f.transport.requests, hasLength(2));
        f.now = f.now.add(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(f.transport.requests, hasLength(3));
        container.dispose();
      },
    );

    testWidgets(
      'active calls poll outside class hours and resolve to history when closed',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        var active = true;
        late final _Fixture f;
        f = _Fixture(
          (r) => _model(switch (r.uri.path) {
            _global =>
              active
                  ? {
                      ..._pending,
                      'currTimestamp': f.now.millisecondsSinceEpoch - 15,
                    }
                  : null,
            _range => [_lesson],
            _live => null,
            _primary => _history,
            _teacher => false,
            _ => throw StateError('unexpected path'),
          }),
        )..now = _start.add(const Duration(hours: 2));
        final session = _session();
        final container = f.monitor([session]);
        WemustAttendanceState read() =>
            container.read(wemustAttendanceProvider);
        await tester.pump();
        expect(read().matchedSession, session);
        expect(read().activeSign?.id, '21');
        expect(read().serverOffsetMs, -15);
        expect(read().bySession[session.id]?.completedCount, 1);
        expect(read().lastRefreshedAt, f.now);
        active = false;
        f.now = f.now.add(const Duration(seconds: 30));
        await tester.pump(const Duration(seconds: 30));
        expect(read().activeSign, isNull);
        expect(read().matchedSession, isNull);
        expect(
          read().bySession[session.id]?.kind,
          WemustAttendanceKind.partial,
        );
        expect(f.transport.paths.where((p) => p == _global), hasLength(2));
        container.dispose();
        await tester.pump();
      },
    );

    testWidgets(
      'switch, manual errors and sign-out follow the real sync notifier',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        var fail = true;
        final f = _Fixture((r) {
          if (fail) return _error('UNAVAILABLE');
          return _model(switch (r.uri.path) {
            _global => _pending,
            _range => [_lesson],
            _live => null,
            _primary => _history,
            _teacher => false,
            _ => throw StateError('unexpected path'),
          });
        });
        final session = _session();
        final container = f.monitor([session]);
        final sync = container.read(wemustSyncProvider.notifier);
        final monitor = container.read(wemustAttendanceProvider.notifier);
        WemustAttendanceState read() =>
            container.read(wemustAttendanceProvider);
        await tester.pump();
        expect(read().lastError?.code, WemustAuthErrorCode.apiError);
        expect(read().lastErrorWasManual, isFalse);
        await monitor.refreshGlobal(manual: true);
        expect(read().lastErrorWasManual, isTrue);
        await sync.updateSettings(
          (s) => s.copyWith(attendanceMonitoringEnabled: false),
        );
        expect(read().isMonitoring, isFalse);
        expect(read().lastError, isNull);
        await tester.pump(const Duration(minutes: 6));
        expect(f.transport.requests, hasLength(2));
        fail = false;
        await sync.updateSettings(
          (s) => s.copyWith(attendanceMonitoringEnabled: true),
        );
        await tester.pump();
        expect(read().activeSign, isNotNull);
        expect(read().bySession, isNotEmpty);
        await tester.pump(const Duration(milliseconds: 500));
        expect(f.cache.rows, isNotEmpty);
        final requests = f.transport.requests.length;
        await sync.signOut();
        expect(f.cache.rows, isEmpty);
        expect(read().isMonitoring, isFalse);
        expect(read().activeSign, isNull);
        expect(read().bySession, isEmpty);
        expect(read().lastRefreshedAt, isNull);
        expect(f.store.token, isNull);
        await monitor.refreshSession(session, force: true);
        await tester.pump(const Duration(minutes: 6));
        expect(f.transport.requests, hasLength(requests));
        expect(f.cache.rows, isEmpty);
        container.dispose();
      },
    );

    testWidgets(
      'tracks day and single-session refreshes and ignores late responses after sign-out',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final gate = Completer<WemustHttpResponse>();
        var block = false;
        final f = _Fixture((r) {
          if (block && r.uri.path == _live) return gate.future;
          return _model(switch (r.uri.path) {
            _global || _live => null,
            _range => [_lesson],
            _primary => _history,
            _teacher => false,
            _ => throw StateError('unexpected path'),
          });
        });
        final session = _session();
        final container = f.monitor([
          session,
          _session(8).copyWith(kind: SessionKind.exam),
        ]);
        final monitor = container.read(wemustAttendanceProvider.notifier);
        WemustAttendanceState read() =>
            container.read(wemustAttendanceProvider);
        await tester.pump();
        await monitor.refreshTodayAttendances();
        expect(read().bySession.keys, [session.id]);
        expect(
          read().bySession[session.id]?.kind,
          WemustAttendanceKind.partial,
        );
        block = true;
        final refresh = monitor.refreshSession(session, force: true);
        await tester.pump();
        expect(read().refreshingSessionIds, {session.id});
        expect(f.transport.paths.last, _live);
        await container.read(wemustSyncProvider.notifier).signOut();
        await refresh;
        gate.complete(_model(_pending));
        // A standalone Riverpod container schedules invalidations via Timer.run.
        // Drain that event without advancing the clock to a polling deadline.
        await tester.pump(Duration.zero);
        expect(read().isMonitoring, isFalse);
        expect(read().refreshingSessionIds, isEmpty);
        expect(read().bySession, isEmpty);
        expect(read().lastError, isNull);
        container.dispose();
      },
    );

    testWidgets(
      'an initially signed-out account never schedules network calls',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final f = _Fixture((_) => _model(null))..store.signedIn = false;
        final container = f.monitor([_session()]);
        await tester.pump();
        await tester.pump(const Duration(minutes: 10));
        expect(f.transport.requests, isEmpty);
        expect(container.read(wemustAttendanceProvider).isMonitoring, isFalse);
        container.dispose();
      },
    );

    testWidgets('disposing during a stalled request releases all timers', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final delayed = Completer<WemustHttpResponse>();
      final f = _Fixture((_) => delayed.future);
      final container = f.monitor([]);
      await tester.pump();
      expect(
        container.read(wemustAttendanceProvider).isRefreshingGlobal,
        isTrue,
      );
      container.dispose();
      await tester.pump();
      delayed.complete(_model(_pending));
      await tester.pump();
      expect(f.transport.paths, [_global]);
    });
  });
}
