import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/data/repositories/schedule_repository.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/notification_copy.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/reminder_scheduler.dart';
import 'package:orbit/services/secure_key_value_store.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/settings_sync_codec.dart';
import 'package:orbit/services/wemust_credential_store.dart';
import 'package:orbit/services/wemust_schedule_sync_service.dart';
import 'package:orbit/services/wemust_timetable_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_attendance_cache.dart';

const _term = '2609';
const _source = 'wemust:2609';
const _username = 'sample-login-12345';
const _password = 'sample-password';
const _studentName = 'Sample Student';
const _studentNo = 'sample-student-98765';
const _freshToken = 'sample-new-token';
const _cachedToken = 'sample-old-token';
final _day = DateTime(2026, 9, 8);

CourseSession _course(
  String code, {
  int hour = 9,
  String? sourceFile = _source,
  String room = 'A101',
  List<String> teachers = const ['Teacher One'],
  SessionKind kind = SessionKind.course,
}) {
  final start = _day.add(Duration(hours: hour));
  return CourseSession(
    id: CourseSession.buildId(
      date: _day,
      courseCode: code,
      startAt: start,
      section: 'A',
    ),
    kind: kind,
    classType: '',
    room: room,
    date: _day,
    weekday: _day.weekday,
    courseName: 'Course $code',
    courseCode: code,
    section: 'A',
    startAt: start,
    endAt: start.add(const Duration(hours: 1)),
    teachers: teachers,
    faculty: '',
    semester: _term,
    sourceFile: sourceFile,
  );
}

Map<String, dynamic> _lesson(CourseSession course) => {
  'lessonDate': '2026-09-08',
  'lessonStartTime': course.startAt.toIso8601String().substring(11, 19),
  'lessonEndTime': course.endAt.toIso8601String().substring(11, 19),
  'courseCode': course.courseCode,
  'courseName': course.courseName,
  'courseEnName': course.courseName,
  'classCode': course.section,
  'classroomCode': course.room,
  'lessonTeacherVOList': [
    for (final name in course.teachers) {'name': name},
  ],
  'termCode': course.semester,
};

const _exam = <String, dynamic>{
  'id': 42,
  'termCode': _term,
  'examDate': '2026-09-08',
  'examStartTime': '09:00',
  'examEndTime': '10:00',
  'examType': 'FINAL_EXAM',
  'roomCode': 'R101',
  'seatNo': 'A12',
  'courseCode': 'CS101',
  'classCode': 'A',
};

class _MemorySecureStore implements SecureKeyValueStore {
  final values = <String, String>{};
  Future<void> Function(String value)? beforeWrite;
  String? blockedDelete;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    await beforeWrite?.call(value);
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (key == blockedDelete) throw Exception(values[key]);
    values.remove(key);
  }
}

class _Repository implements ScheduleRepository {
  _Repository([Iterable<CourseSession> existing = const []])
    : sessions = {for (final course in existing) course.id: course};

  final Map<String, CourseSession> sessions;
  int writes = 0;
  final migrated = <String, String>{};

  @override
  Future<List<CourseSession>> getAllSessions() async =>
      sessions.values.toList();

  @override
  Future<List<CourseSession>> getUpcomingSessions({DateTime? from}) =>
      getAllSessions();

  @override
  Future<void> applyWemustIncrementalSync({
    required List<String> deleteIds,
    required List<CourseSession> upsert,
    Map<String, String> identityChanges = const {},
  }) async {
    writes++;
    migrated.addAll(identityChanges);
    for (final id in deleteIds) {
      sessions.remove(id);
    }
    sessions.addEntries(upsert.map((course) => MapEntry(course.id, course)));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

class _Client extends Fake implements WemustTimetableClient {
  _Client([List<CourseSession> incoming = const []])
    : lessons = incoming.map(_lesson).toList();

  final List<Map<String, dynamic>> lessons;
  final exams = <Map<String, dynamic>>[];
  String? studentNo = _studentNo;
  int loginCalls = 0;
  WemustAuthErrorCode? loginError;
  final termsTokens = <String>[];
  final lessonTokens = <String>[];
  final expiredTokens = <String>{};
  final termRequests = <String>[];
  Completer<void>? termsStarted;
  Future<void>? holdTerms;

  @override
  Future<String> loginAndFetchToken({
    required String username,
    required String password,
  }) async {
    loginCalls++;
    final error = loginError;
    if (error != null) throw WemustClientException(error, 'Fixture error');
    return _freshToken;
  }

  @override
  Future<List<String>> fetchTerms(String token) async {
    termsTokens.add(token);
    if (termsStarted?.isCompleted == false) termsStarted!.complete();
    await holdTerms;
    return const [_term, '2602'];
  }

  @override
  Future<({DateTime start, DateTime end})> resolveTermDateRange(
    String token,
    String termCode,
  ) async {
    termRequests.add(termCode);
    return (start: _day, end: _day);
  }

  @override
  Future<WemustTermFetchResult> fetchTermLessons({
    required String token,
    required String termCode,
    DateTime? start,
    DateTime? end,
    bool includeCourseExams = false,
  }) async {
    lessonTokens.add(token);
    if (expiredTokens.contains(token)) {
      throw const WemustClientException(
        WemustAuthErrorCode.tokenExpired,
        'Fixture token expired',
      );
    }
    expect(start, _day);
    expect(end, _day);
    expect(includeCourseExams, isTrue);
    return WemustTermFetchResult(
      lessons: lessons,
      exams: exams,
      studentName: _studentName,
      studentNumber: studentNo,
    );
  }

  @override
  void close() {}
}

class _ScriptedTransport implements WemustHttpTransport {
  _ScriptedTransport(this.responses);

  final List<WemustHttpResponse> responses;
  final requests = <WemustHttpRequest>[];

  @override
  Future<WemustHttpResponse> send(WemustHttpRequest request) async {
    final index = requests.length;
    requests.add(request);
    return responses[index];
  }
}

class _Reminders extends ReminderSettingsNotifier {
  int syncs = 0;
  bool failRefresh = false;

  @override
  Future<ReminderSettings> build() async => const ReminderSettings();

  @override
  Future<int> resyncReminders() async {
    syncs++;
    if (failRefresh) throw StateError(_studentNo);
    return 0;
  }
}

class _Locale extends LocaleNotifier {
  @override
  Locale build() => const Locale('en');
}

class _ReminderDb implements AppDatabase {
  @override
  Future<List<Deadline>> getDeadlines({bool includeDeleted = false}) async =>
      [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Scheduler extends ReminderScheduler {
  _Scheduler() : super.forTesting();
  int attempts = 0;

  @override
  Future<void> rescheduleAll({
    required List<CourseSession> upcomingSessions,
    required List<CourseSession> allSessions,
    List<Deadline> deadlines = const [],
    required ReminderSettings settings,
    required NotificationCopy copy,
    bool requestPermissions = true,
    List<PeriodTimePlan> periodPlans = const [],
  }) async {
    if (++attempts <= 2) throw const FormatException(_studentName);
  }
}

class _SyncHarness {
  _SyncHarness({
    required this.client,
    required this.repository,
    this.scheduler,
  });

  final _Scheduler? scheduler;
  final _Client client;
  final _Repository repository;
  final reminders = _Reminders();
  final secure = _MemorySecureStore();
  final owners = _MemorySecureStore();
  final attendance = MemoryAttendanceCache();
  DateTime now = _day;
  List<ConnectivityResult> network = [ConnectivityResult.wifi];
  Future<List<ConnectivityResult>>? connectivity;
  late final credentials = FlutterWemustCredentialStore(
    storage: secure,
    now: () => now,
  );
  late final container = ProviderContainer(
    overrides: [
      scheduleRepositoryProvider.overrideWithValue(repository),
      if (scheduler == null)
        reminderSettingsProvider.overrideWith(() => reminders)
      else ...[
        appDatabaseProvider.overrideWithValue(_ReminderDb()),
        reminderSchedulerProvider.overrideWithValue(scheduler!),
      ],
      wemustOwnershipStorageProvider.overrideWithValue(owners),
      wemustAttendanceCacheProvider.overrideWithValue(attendance),
      localeProvider.overrideWith(_Locale.new),
      wemustCredentialStoreProvider.overrideWithValue(credentials),
      wemustTimetableClientProvider.overrideWithValue(client),
      wemustClockProvider.overrideWithValue(() => now),
      wemustConnectivityCheckProvider.overrideWithValue(
        () => connectivity ?? Future.value(network),
      ),
    ],
  );

  WemustSyncState get state => container.read(wemustSyncProvider).requireValue;

  Future<WemustSyncNotifier> start({bool signedIn = true}) async {
    await SettingsService().saveWemustSyncSettings(
      const WemustSyncSettings(moodleSyncEnabled: false),
    );
    if (signedIn) await credentials.saveCredentials(_username, _password);
    addTearDown(container.dispose);
    await container.read(wemustSyncProvider.future);
    return container.read(wemustSyncProvider.notifier);
  }
}

Matcher _error(WemustAuthErrorCode code) =>
    isA<WemustClientException>().having((error) => error.code, 'code', code);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'fresh and missing WeMUST settings have the same sync defaults',
    () async {
      for (final settings in [
        const WemustSyncSettings(),
        WemustSyncSettings.fromJson(const {}),
        await SettingsService().loadWemustSyncSettings(),
      ]) {
        expect(settings.moodleSyncEnabled, isTrue);
        expect(settings.shiftMidnightDeadlines, isTrue);
        expect(
          settings.autoUpdateInterval,
          WemustAutoUpdateInterval.every12Hours,
        );
        expect(settings.attendanceMonitoringEnabled, isTrue);
        expect(settings.backgroundCheckInAlertEnabled, isTrue);
        expect(settings.strongAlertFirstCheckIn, isFalse);
        expect(settings.strongAlertSubsequentCheckIn, isFalse);
      }
    },
  );

  test('manual mode remembers only a valid automatic period', () {
    for (final period in WemustAutoUpdateInterval.values.where(
      (value) => value.duration != null,
    )) {
      final disabled = WemustSyncSettings(
        autoUpdateInterval: period,
      ).copyWith(autoUpdateInterval: WemustAutoUpdateInterval.manualOnly);
      final restored = WemustSyncSettings.fromJson(
        disabled.toJson(),
      ).copyWith(wifiOnly: true);
      expect(restored.autoUpdateInterval, WemustAutoUpdateInterval.manualOnly);
      expect(restored.lastAutoUpdateInterval, period);
    }
    for (final invalid in [null, 'manualOnly', 'invalid']) {
      final settings = WemustSyncSettings.fromJson({
        'autoUpdateInterval': 'manualOnly',
        'lastAutoUpdateInterval': invalid,
      });
      expect(settings.autoUpdateInterval, WemustAutoUpdateInterval.manualOnly);
      expect(
        settings.lastAutoUpdateInterval,
        WemustAutoUpdateInterval.every12Hours,
      );
    }
  });

  group('incremental plan', () {
    test(
      'migrates tagged exams and preserves both sides through seat changes and clearing',
      () {
        final exam = _course(
          'CS101',
          kind: SessionKind.exam,
        ).copyWith(id: 'wemust_exam:42');
        CourseSession update(CourseSession stored, String? official) =>
            planWemustIncrementalSync(
              termCode: _term,
              existing: [stored],
              fetched: [
                exam.copyWith(note: official, clearNote: official == null),
              ],
              syncedAt: _day,
            ).upsert.single;
        final old = exam.copyWith(
          note: '复习第三章\n[WeMUST]\n座位号：A1\n[/WeMUST]\n带学生证',
        );
        final first = update(old, '座位号：A2\n考试形式：闭卷');
        expect(first.note, '复习第三章\n座位号：A2\n考试形式：闭卷\n带学生证');
        final second = update(
          first,
          'Seat number: B12\nAllowed tools: Calculator',
        );
        expect(
          second.note,
          '复习第三章\nSeat number: B12\nAllowed tools: Calculator\n带学生证',
        );
        expect(update(second, null).note, '复习第三章\n带学生证');
        expect(update(exam.copyWith(note: '座位号：A1'), null).note, isNull);
      },
    );

    test('never replaces or removes a manual or foreign exam, even by ID', () {
      final exam = _course(
        'CS101',
        kind: SessionKind.exam,
      ).copyWith(id: 'wemust_exam:42');
      for (final source in [null, '', 'saved.xlsx', 'wemust:2602:other']) {
        final protected = _course(
          'CS101',
          kind: SessionKind.exam,
          sourceFile: source,
        ).copyWith(id: exam.id, note: 'Private');
        final missing = protected.copyWith(id: 'wemust_exam:43');
        final plan = planWemustIncrementalSync(
          termCode: _term,
          existing: [protected, missing],
          fetched: [exam, _course('VALID')],
          replaceIds: {protected.id, missing.id},
          syncedAt: _day,
        );
        expect(plan.summary.total, 1);
        expect(plan.upsert.single.courseCode, 'VALID');
        expect(plan.deleteIds, isEmpty);
      }
    });

    test('does not pair a removed course or another exam with a new exam', () {
      final course = _course('CS101').copyWith(note: 'Course note');
      final exam = course.copyWith(
        kind: SessionKind.exam,
        id: 'wemust_exam:42',
      );
      for (final old in [course, exam]) {
        final next = exam.copyWith(id: 'wemust_exam:43', note: 'New seat');
        final plan = planWemustIncrementalSync(
          termCode: _term,
          existing: [old],
          fetched: [next],
          syncedAt: _day,
        );
        expect(plan.deleteIds, [old.id]);
        expect(plan.identityChanges, isEmpty);
        expect(plan.upsert.single.note, next.note);
      }
    });

    test('leaves same-ID manual and neighboring term courses untouched', () {
      final manual = _course('PERSONAL', sourceFile: null);
      final other = _course('OTHER', sourceFile: 'wemust:2606');
      final plan = planWemustIncrementalSync(
        termCode: _term,
        existing: [manual, other],
        fetched: [_course('PERSONAL'), _course('OTHER')],
        syncedAt: _day,
      );
      expect(plan.summary.hasChanges, isFalse);
      expect(plan.summary.total, 0);
      expect(plan.upsert, isEmpty);
    });

    test('collisions alone cannot authorize deleting a whole term', () {
      expect(
        () => planWemustIncrementalSync(
          termCode: _term,
          existing: [_course('PERSONAL', sourceFile: null), _course('KEEP')],
          fetched: [_course('PERSONAL')],
          syncedAt: _day,
        ),
        throwsA(_error(WemustAuthErrorCode.unexpectedResponse)),
      );
    });

    test('retains local metadata across a move and converges on replay', () {
      final old = _course('MOVE').copyWith(
        archivedAt: _day,
        archiveHidden: true,
        autoArchivePaused: true,
        recurrenceSeriesId: 'series',
        recurrenceMeetingId: 'meeting',
        semesterId: 'semester',
        startPeriod: 1,
        periodTimePlanId: 'plan',
      );
      final incoming = _course('MOVE', hour: 11);
      WemustIncrementalSyncPlan replay(CourseSession session) =>
          planWemustIncrementalSync(
            termCode: _term,
            existing: [session],
            fetched: [incoming],
            syncedAt: _day,
          );
      final updated = replay(old).upsert.single;
      expect(updated.id, incoming.id);
      expect(updated.archivedAt, _day);
      expect(updated.archiveHidden, isTrue);
      expect(updated.autoArchivePaused, isTrue);
      expect(updated.recurrenceSeriesId, 'series');
      expect(updated.recurrenceMeetingId, 'meeting');
      expect(updated.semesterId, 'semester');
      expect(updated.startPeriod, isNull);
      expect(updated.periodTimePlanId, 'plan');
      expect(replay(updated).summary.hasChanges, isFalse);
    });

    test('recognizes start changes within the same ID minute', () {
      final old = _course('SECONDS');
      final start = old.startAt.add(const Duration(seconds: 15));
      final plan = planWemustIncrementalSync(
        termCode: _term,
        existing: [old],
        fetched: [old.copyWith(startAt: start)],
        syncedAt: _day,
      );
      expect(plan.summary.updated, 1);
      expect(plan.upsert.single.startAt, start);
    });

    test(
      'imports a new class and upgrades Excel while preserving metadata',
      () {
        final excel = _course('EXCEL', sourceFile: 'schedule.xlsx').copyWith(
          note: 'User note',
          archivedAt: _day,
          archiveHidden: true,
          autoArchivePaused: true,
          startPeriod: 2,
          periodTimePlanId: 'period-plan',
          recurrenceSeriesId: 'recurrence-series',
          recurrenceMeetingId: 'recurrence-meeting',
        );
        final added = _course('NEW');
        final plan = planWemustIncrementalSync(
          termCode: _term,
          existing: [excel],
          fetched: [_course('EXCEL'), added],
          syncedAt: _day,
        );

        expect(plan.summary.added, 1);
        expect(plan.summary.updated, 1);
        expect(plan.summary.removed, 0);
        expect(plan.summary.total, 2);
        expect(plan.summary.hasChanges, isTrue);
        expect(plan.deleteIds, isEmpty);
        expect(plan.identityChanges, isEmpty);
        expect(plan.upsert.map((course) => course.id), contains(added.id));
        final updated = plan.upsert.singleWhere(
          (course) => course.id == excel.id,
        );
        expect(updated.sourceFile, _source);
        expect(updated.note, excel.note);
        expect(updated.archivedAt, excel.archivedAt);
        expect(updated.archiveHidden, isTrue);
        expect(updated.autoArchivePaused, isTrue);
        expect(updated.startPeriod, 2);
        expect(updated.periodTimePlanId, 'period-plan');
        expect(updated.recurrenceSeriesId, 'recurrence-series');
        expect(updated.recurrenceMeetingId, 'recurrence-meeting');
      },
    );

    test(
      'updates courses, removes withdrawals, and migrates a moved course',
      () {
        final changed = _course('CHANGE');
        final dropped = _course('DROP');
        final previous = _course('MOVE').copyWith(note: 'Carry to new slot');
        final moved = _course('MOVE', hour: 11);
        final newCourse = _course('NEW');
        final manual = _course('MANUAL', sourceFile: null);
        final exam = _course('EXAM', kind: SessionKind.exam, sourceFile: null);
        final sameIdExam = _course(
          'COLLISION',
          kind: SessionKind.exam,
          sourceFile: 'exam.xlsx',
        );
        final otherTerm = _course('SAVED', sourceFile: 'wemust:2602');
        final unchanged = _course('SAME');
        final plan = planWemustIncrementalSync(
          termCode: _term,
          existing: [
            changed,
            dropped,
            previous,
            manual,
            exam,
            sameIdExam,
            otherTerm,
            unchanged,
          ],
          fetched: [
            changed.copyWith(room: 'B202', teachers: ['Teacher Two']),
            moved,
            newCourse,
            unchanged,
            _course('COLLISION'),
          ],
          syncedAt: _day,
        );

        expect(plan.summary.added, 2);
        expect(plan.summary.updated, 1);
        expect(plan.summary.removed, 2);
        expect(plan.deleteIds, unorderedEquals([dropped.id, previous.id]));
        expect(plan.identityChanges, {previous.id: moved.id});
        expect(
          plan.upsert.map((course) => course.id),
          unorderedEquals([changed.id, moved.id, newCourse.id]),
        );
        final updated = plan.upsert.singleWhere(
          (course) => course.id == changed.id,
        );
        expect(updated.room, 'B202');
        expect(updated.teachers, ['Teacher Two']);
        final relocated = plan.upsert.singleWhere(
          (course) => course.id == moved.id,
        );
        expect(relocated.note, 'Carry to new slot');
        expect(relocated.startAt, moved.startAt);
      },
    );

    test('leaves shifts with multiple candidate meetings unpaired', () {
      final previous = _course(
        'MOVE',
      ).copyWith(note: 'Keep original association');
      final plan = planWemustIncrementalSync(
        termCode: _term,
        existing: [previous],
        fetched: [_course('MOVE', hour: 11), _course('MOVE', hour: 14)],
        syncedAt: _day,
      );
      expect(plan.identityChanges, isEmpty);
      expect(plan.upsert.every((course) => course.note == null), isTrue);
    });
  });

  group('synchronization service', () {
    late _MemorySecureStore secure;
    late WemustCredentialStore credentials;

    setUp(() async {
      secure = _MemorySecureStore();
      credentials = FlutterWemustCredentialStore(
        storage: secure,
        now: () => _day,
      );
      await credentials.saveCredentials(_username, _password);
    });

    WemustScheduleSyncService service(
      _Repository repository,
      WemustTimetableClient client,
    ) => WemustScheduleSyncService(
      credentialStore: credentials,
      ownershipStorage: secure,
      client: client,
      repository: repository,
      now: () => _day,
    );

    test(
      'historical finals reach incremental sync with scoped, redacted diagnostics',
      () async {
        await credentials.saveToken(_cachedToken);
        const settings = WemustSyncSettings(selectedTerm: '2602');
        final fall = _course('FALL');
        final repository = _Repository([fall]);
        WemustHttpResponse model(Object data) => WemustHttpResponse(
          statusCode: 200,
          body: jsonEncode({'model': data}),
        );
        final spring = {
          ..._lesson(_course('CS101')),
          'termCode': 2602,
          'lessonDate': '2026-02-12',
          'currUserno': _studentNo,
          'currUsername': _studentName,
        };
        final windows = [
          model(['2602', '2606', '2609', '2702']),
          model([
            {'startDate': '2026-02-09', 'endDate': '2026-06-14'},
          ]),
          model({'clStartDate': '2026-01-27', 'clEndDate': '2026-07-01'}),
          model({
            'lesson': [spring],
            'exam': [],
          }),
          model({'lesson': [], 'exam': []}),
          model({'lesson': [], 'exam': []}),
        ];
        final transport = _ScriptedTransport([
          ...windows,
          model({
            'lesson': [
              {...spring, 'lessonDate': '2026-07-02', 'termCode': '2606'},
              {...spring, 'lessonDate': '2026-07-03', 'termCode': null},
            ],
            'exam': [
              {
                'id': 42,
                'classdata': {'termCode': 2606},
              },
              {
                'id': 42,
                'planType': 'FINAL_EXAM',
                'course': {'termCode': 2602, 'courseCode': 'CS101'},
                'examDate': '2026/07/05',
                'examStartTime': '9:00',
                'examEndTime': '10:30',
              },
              {'id': 43, 'examDate': '2026-07-04T00:00:00'},
              {'id': 45, 'termCode': '2602', 'examDate': '2026-02-30'},
              {'id': 46, 'examDate': '2026-06-05'},
              {
                'lessonDate': '2026/07/03',
                'startTime': '10:00',
                'endTime': '11:00',
              },
            ],
          }),
          model([
            {
              'code': 'CS101',
              'name': 'Course CS101',
              'classCode': 'A',
              'exam': [
                {'id': 42},
                {
                  'id': 49,
                  'lessonDate': '2026/05/27',
                  'startTime': '13:00',
                  'endTime': '15:00',
                },
              ],
            },
          ]),
          const WemustHttpResponse(statusCode: 503, body: '{"success":false}'),
          model({
            'exam': {
              'classdata': {'termCode': 2602, 'code': 'A'},
              'course': {'courseCode': 'CS101'},
              'startTime': '10:00',
              'endTime': '11:45',
            },
          }),
          model({'roomCode': 'Invalid date'}),
          model({
            'course': {'termCode': 2606},
          }),
          model({'seatNo': 'B12'}),
          // After archiving, only the term-wide course list still has exams.
          ...windows.take(3),
          for (var i = 0; i < 3; i++) model({'lesson': [], 'exam': []}),
          model({'lesson': [], 'exam': []}),
          model([
            {
              'code': 'CS101',
              'classCode': 'A',
              'exam': [
                for (final id in [42, 43, 49])
                  {
                    'id': id,
                    'examDate': '2026-07-05',
                    'examStartTime': '09:00',
                    'examEndTime': '10:30',
                  },
              ],
            },
          ]),
          for (final id in [42, 43, 49]) model({'seatNo': 'C$id'}),
          // Missing exam data must not wipe previously imported finals.
          ...windows,
          model({'lesson': []}),
          const WemustHttpResponse(statusCode: 503, body: '{"success":false}'),
        ]);
        final sync = service(
          repository,
          WemustTimetableClient(transport: transport),
        );
        Future<WemustSyncSummary> refresh() async =>
            (await sync.sync(settings: settings, preferEnglish: false)).summary;
        final first = await refresh();
        expect(first.termCode, '2602');
        expect(first.added, 4);
        final query = transport.requests[6].uri.queryParameters;
        expect(query['endDate'], '2026-07-12');
        expect(
          DateTime.parse(query['startDate']!).isAfter(DateTime(2026, 7, 5)),
          isFalse,
        );
        expect(jsonDecode(transport.requests[2].body!), ['2602']);
        expect(
          transport.requests[7].uri.path,
          endsWith('/lessons/student-courses'),
        );
        expect(transport.requests[7].uri.queryParameters['termCode'], '2602');
        expect(
          transport.requests
              .skip(8)
              .map((r) => r.uri.queryParameters['examId']),
          ['42', '43', '45', '46', '49'],
        );
        final exams = repository.sessions.values.where((s) => s.isExam);
        expect(exams.map((e) => e.id), [
          'wemust_exam:42',
          'wemust_exam:43',
          'wemust_exam:49',
        ]);
        expect(exams.map((e) => e.semester), everyElement('2602'));
        expect(
          exams.map((e) => e.linkedCourseKey),
          everyElement('code:cs101|section:a'),
        );
        expect(exams.first.classType, '期末考试');
        expect(exams.first.startAt, DateTime(2026, 7, 5, 9));
        expect(exams.elementAt(1).endAt, DateTime(2026, 7, 4, 11, 45));
        expect(exams.last.note, contains('B12'));
        final saved = settings.copyWith(lastSummary: first).toJson();
        for (final value in [
          _studentName,
          _studentNo,
          _cachedToken,
          _username,
          'B12',
          'CS101',
        ]) {
          expect(jsonEncode(saved), isNot(contains(value)));
        }
        final info = WemustSyncSettings.fromJson(
          saved,
        ).lastSummary!.examDiagnostics!;
        expect(
          (info.startDate, info.endDate, info.windows),
          ('2026-01-27', '2026-07-12', 4),
        );
        expect(
          (
            info.raw,
            info.courseRows,
            info.mapped,
            info.filtered,
            info.invalid,
            info.detailFailures,
          ),
          (6, 2, 3, 3, 1, 1),
        );
        final archived = await refresh();
        expect(archived.examDiagnostics!.raw, 0);
        expect(archived.examDiagnostics!.courseRows, 3);
        expect(archived.examDiagnostics!.mapped, 3);
        expect(archived.updated, 3);
        expect(archived.removed, 0);
        expect(
          repository.sessions.values.where((s) => !s.isExam),
          hasLength(2),
        );
        expect(
          exams.map((e) => e.linkedCourseKey),
          everyElement('code:cs101|section:a'),
        );
        expect(repository.sessions['wemust_exam:49']!.note, contains('C49'));
        final missing = await refresh();
        expect(missing.examDiagnostics!.raw, 0);
        expect(missing.examDiagnostics!.courseRows, isNull);
        expect(missing.removed, 0);
        expect(exams, hasLength(3));
        expect(repository.sessions[fall.id], same(fall));
      },
    );

    test(
      'expired exam detail retries the full download before a single commit',
      () async {
        await credentials.saveToken(_cachedToken);
        final repository = _Repository();
        WemustHttpResponse model(Object data) => WemustHttpResponse(
          statusCode: 200,
          body: jsonEncode({'model': data}),
        );
        final download = [
          model([_term]),
          model({'startDate': '2026-09-08', 'endDate': '2026-09-08'}),
          model({'clStartDate': '2026-09-08', 'clEndDate': '2027-01-31'}),
          model({
            'lesson': [_lesson(_course('CS101'))],
            'exam': [_exam],
          }),
          for (var i = 0; i < 3; i++) model({'lesson': [], 'exam': []}),
          model([]),
        ];
        final transport = _ScriptedTransport([
          ...download,
          const WemustHttpResponse(statusCode: 401),
          const WemustHttpResponse(
            statusCode: 200,
            headers: {
              'set-cookie': ['wm.class-timetable.at=$_freshToken; Path=/'],
            },
          ),
          ...download,
          model({
            'seatNo': 'C12',
            'type': 'CLOSED_BOOK',
            'useToolList': ['CALC'],
            'otherRequirement': 'Bring ID',
          }),
        ]);
        final result = await service(
          repository,
          WemustTimetableClient(transport: transport),
        ).sync(settings: const WemustSyncSettings(), preferEnglish: false);
        expect(
          transport.requests
              .where((r) => r.uri.path.endsWith('/lessons/exams'))
              .map((r) => r.headers['authorization']),
          [_cachedToken, _freshToken],
        );
        expect(await credentials.readCachedToken(), _freshToken);
        expect(repository.writes, 1);
        expect(result.summary.added, 2);
        expect(result.summary.total, 2);
        final exam = repository.sessions['wemust_exam:42']!;
        expect(exam.classType, '期末考试');
        expect(exam.linkedCourseKey, 'code:cs101|section:a');
        expect(
          exam.note,
          contains('座位号：C12\n考试形式：闭卷\n允许工具：计算器\n其他要求：Bring ID'),
        );
      },
    );

    test(
      'exam-only terms reject empty snapshots and protect partial rows',
      () async {
        final client = _Client()
          ..exams.addAll([
            {..._exam, 'termCode': 2606, 'roomCode': 'Wrong'},
            {..._exam, 'termCode': 2609},
          ]);
        final repository = _Repository();
        final sync = service(repository, client);
        Future<WemustScheduleSyncResult> refresh() => sync.sync(
          settings: const WemustSyncSettings(),
          preferEnglish: false,
        );
        expect((await refresh()).summary.added, 1);
        final exam = repository.sessions.values.single;
        expect(exam.room, 'R101');
        client.exams.clear();
        await expectLater(
          refresh(),
          throwsA(_error(WemustAuthErrorCode.unexpectedResponse)),
        );
        expect(repository.writes, 1);
        client.studentNo = null;
        client.exams.add({'id': 42});
        client.lessons.add(_lesson(_course('NEW')));
        final partial = await refresh();
        expect(partial.summary.added, 1);
        expect(partial.summary.removed, 0);
        expect(repository.sessions[exam.id], same(exam));
      },
    );

    test(
      'retries expired cached token once before applying one transaction',
      () async {
        await credentials.saveToken(_cachedToken);
        final repository = _Repository();
        final incoming = _course('NEW');
        final client = _Client([incoming])..expiredTokens.add(_cachedToken);
        final result = await service(
          repository,
          client,
        ).sync(settings: const WemustSyncSettings(), preferEnglish: true);

        expect(client.loginCalls, 1);
        expect(client.lessonTokens, [_cachedToken, _freshToken]);
        expect(client.termRequests, everyElement(_term));
        expect(await credentials.readCachedToken(), _freshToken);
        expect(repository.writes, 1);
        expect(repository.sessions.keys, [incoming.id]);
        expect(result.summary.added, 1);
        expect(result.terms, [_term, '2602']);
        expect(result.studentName, _studentName);
        expect(result.studentNo, _studentNo);
      },
    );

    test(
      'gives up if both cached and replacement tokens are expired',
      () async {
        await credentials.saveToken(_cachedToken);
        final repository = _Repository();
        final client = _Client()
          ..expiredTokens.addAll([_cachedToken, _freshToken]);
        await expectLater(
          service(
            repository,
            client,
          ).sync(settings: const WemustSyncSettings(), preferEnglish: true),
          throwsA(_error(WemustAuthErrorCode.tokenExpired)),
        );
        expect(client.loginCalls, 1);
        expect(client.lessonTokens, [_cachedToken, _freshToken]);
        expect(repository.writes, 0);
      },
    );

    test(
      'API fallback endpoints surface token expiry for the sync retry',
      () async {
        const expired = WemustHttpResponse(
          statusCode: 401,
          body: '{"success":false,"errorCode":"ACCESS_CHECK"}',
        );
        const noWeeks = WemustHttpResponse(
          statusCode: 200,
          body: '{"model":[]}',
        );
        final transport = _ScriptedTransport([
          expired,
          expired,
          noWeeks,
          expired,
        ]);
        final client = WemustTimetableClient(transport: transport);

        final tokenExpired = throwsA(_error(WemustAuthErrorCode.tokenExpired));
        await expectLater(client.fetchTerms(_cachedToken), tokenExpired);
        await expectLater(
          client.resolveTermDateRange(_cachedToken, _term),
          tokenExpired,
        );
        await expectLater(
          client.resolveTermDateRange(_cachedToken, _term),
          tokenExpired,
        );
        expect(
          transport.requests.map(
            (request) => (request.method, request.uri.path),
          ),
          [
            ('GET', '/classtimetable-coes/common/my-terms'),
            ('GET', '/classtimetable-coes/common/weeks/term-code/2609'),
            ('GET', '/classtimetable-coes/common/weeks/term-code/2609'),
            ('POST', '/classtimetable-coes/common/term-code/date'),
          ],
        );
      },
    );

    test('a malformed active lesson never causes partial deletion', () async {
      final old = _course('KEEP');
      final repository = _Repository([old]);
      final client = _Client([_course('VALID'), old]);
      final sync = service(repository, client);
      for (final field in ['lessonDate', 'lessonEndTime']) {
        client.lessons.last = {..._lesson(old), field: 'invalid'};
        await expectLater(
          sync.sync(settings: const WemustSyncSettings(), preferEnglish: false),
          throwsA(_error(WemustAuthErrorCode.unexpectedResponse)),
        );
        expect(repository.writes, 0);
        expect(repository.sessions.values, [old]);
      }

      client.lessons.last = {'status': 'CANCELLED'};
      await expectLater(
        sync.sync(settings: const WemustSyncSettings(), preferEnglish: false),
        throwsA(isA<WemustImportCancelled>()),
      );
      expect(repository.writes, 0);
      await sync.sync(
        settings: const WemustSyncSettings(),
        preferEnglish: false,
        confirmRemoval: (removed, replaced) async {
          expect((removed, replaced), (1, 0));
          return WemustRemovalChoice.replace;
        },
      );
      expect(repository.writes, 1);
      expect(repository.sessions.keys, [_course('VALID').id]);
    });

    test(
      'filters numeric term codes before mapping or removing rows',
      () async {
        final old = _course('SAME');
        final repository = _Repository([old]);
        final client = _Client();
        client.lessons.addAll([
          {..._lesson(_course('SAME', room: 'Wrong')), 'termCode': 2606},
          {..._lesson(old), 'termCode': 2609},
          {..._lesson(_course('OTHER')), 'termCode': 2606},
        ]);
        await service(
          repository,
          client,
        ).sync(settings: const WemustSyncSettings(), preferEnglish: true);
        expect(repository.sessions.keys, [old.id]);
        expect(repository.sessions.values.single.room, old.room);
        expect(
          repository.sessions.values.single.sourceFile,
          startsWith('$_source:'),
        );
      },
    );

    test(
      'keeps the local timetable when a managed term comes back empty',
      () async {
        final old = _course('OLD');
        final repository = _Repository([old]);
        final client = _Client();
        await expectLater(
          service(
            repository,
            client,
          ).sync(settings: const WemustSyncSettings(), preferEnglish: true),
          throwsA(_error(WemustAuthErrorCode.unexpectedResponse)),
        );
        expect(repository.writes, 0);
        expect(repository.sessions.values, [old]);
      },
    );
  });

  test('credential writes stay ordered across provider recreation', () async {
    final secure = _MemorySecureStore();
    final first = FlutterWemustCredentialStore(storage: secure);
    final second = FlutterWemustCredentialStore(storage: secure);
    final blocked = Completer<void>();
    final resume = Completer<void>();
    secure.beforeWrite = (value) async {
      if (value == _username) {
        blocked.complete();
        await resume.future;
      }
    };
    final saving = first.saveCredentials(_username, _password);
    await blocked.future;
    final replacing = second.saveCredentials('replacement', 'new-password');
    await Future<void>.delayed(Duration.zero);
    resume.complete();
    await Future.wait([saving, replacing]);
    expect(await first.readCredentials(), (
      username: 'replacement',
      password: 'new-password',
    ));
  });

  test('sign-out attempts all keys after a deletion failure', () async {
    final secure = _MemorySecureStore();
    final store = FlutterWemustCredentialStore(storage: secure);
    await store.saveCredentials(_username, _password);
    await store.saveStudentIdentity(studentName: _studentName);
    await store.saveToken(_cachedToken);
    await store.saveMoodleToken(_freshToken);
    secure.blockedDelete = 'orbit.wemust.username';
    await expectLater(
      store.clearAll(),
      throwsA(
        isA<StateError>().having(
          (e) => e.toString(),
          'message',
          isNot(contains(_username)),
        ),
      ),
    );
    expect(secure.values, {'orbit.wemust.username': _username});
    expect(await store.readCredentials(), isNull);
    secure.blockedDelete = null;
    await store.clearAll();
    expect(secure.values, isEmpty);
  });

  test('storage failures hide input and release the queue', () async {
    final secure = _MemorySecureStore()
      ..beforeWrite = (value) async => throw Exception(value);
    final store = FlutterWemustCredentialStore(storage: secure);
    await expectLater(
      store.saveCredentials(_username, _password),
      throwsA(
        isA<StateError>().having(
          (e) => e.toString(),
          'message',
          isNot(contains(_password)),
        ),
      ),
    );
    secure.beforeWrite = null;
    expect(await store.readCredentials(), isNull);
    await store.saveCredentials(_username, _password);
    expect((await store.readCredentials())?.username, _username);
  });

  test(
    'secure token cache expires at 25 minutes and clears only WeMUST keys',
    () async {
      final secure = _MemorySecureStore()..values['another-service'] = 'keep';
      var now = _day;
      final store = FlutterWemustCredentialStore(
        storage: secure,
        now: () => now,
      );
      await store.saveCredentials(_username, _password);
      await store.saveToken(_cachedToken);
      await store.saveStudentIdentity(
        studentName: _studentName,
        studentNo: _studentNo,
      );

      expect(await store.readCredentials(), (
        username: _username,
        password: _password,
      ));
      expect(await store.readStudentIdentity(), (
        studentName: _studentName,
        studentNo: _studentNo,
      ));
      now = _day.add(const Duration(minutes: 24, seconds: 59));
      expect(await store.readCachedToken(), _cachedToken);
      now = _day.add(const Duration(minutes: 25));
      expect(await store.readCachedToken(), isNull);
      await store.clearAll();
      expect(secure.values, {'another-service': 'keep'});
    },
  );

  group('WeMUST synchronization provider', () {
    test(
      'auto sync honors a historical selection then returns to the current term',
      () async {
        final client = _Client()
          ..exams.add({
            ..._exam,
            'id': 23,
            'termCode': null,
            'course': {'termCode': 2602},
            'examDate': '2026/06/25',
          });
        final harness = _SyncHarness(client: client, repository: _Repository());
        final notifier = await harness.start();
        await notifier.updateSettings((s) => s.copyWith(selectedTerm: '2602'));
        await notifier.maybeAutoSync();
        final historical = harness.repository.sessions['wemust_exam:23']!;
        expect(historical.semester, '2602');
        expect(historical.date, DateTime(2026, 6, 25));
        expect(harness.state.settings.lastSummary!.examDiagnostics!.mapped, 1);
        await notifier.updateSettings((s) => s.copyWith(selectedTerm: null));
        client.exams.add(_exam);
        harness.now = DateTime(2026, 12, 12);
        await notifier.maybeAutoSync();
        expect(client.termRequests, ['2602', '2609']);
        expect(harness.repository.sessions['wemust_exam:23'], same(historical));
        expect(harness.repository.sessions['wemust_exam:42']!.semester, '2609');
        final saved = await SettingsService().loadWemustSyncSettings();
        expect(saved.lastSummary!.termCode, '2609');
        expect(saved.lastSummary!.examDiagnostics!.filtered, 1);
      },
    );

    test(
      'exam edits, moves and cancellation leave a simultaneous manual exam intact',
      () async {
        const id = 'wemust_exam:42';
        final manual = _course(
          'CS101',
          kind: SessionKind.exam,
          sourceFile: null,
        ).copyWith(id: 'exam|personal', note: 'My exam', examLeadMinutes: 90);
        final client = _Client([_course('CS101', hour: 14)])
          ..exams.add({..._exam});
        final repository = _Repository([manual]);
        final harness = _SyncHarness(client: client, repository: repository);
        final notifier = await harness.start();
        await notifier.maybeAutoSync();
        final original = repository.sessions[id]!;
        expect(original.startAt, manual.startAt);
        expect(original.sourceFile, startsWith('$_source:'));
        expect(original.examReminderEnabled, isTrue);
        expect(original.examStrongReminder, isTrue);
        expect(harness.state.settings.lastSummary?.added, 2);
        expect(harness.reminders.syncs, 1);
        expect(repository.sessions[manual.id], same(manual));

        repository.sessions[id] = original.copyWith(
          note: 'Before\n${original.note}\nAfter\nBring pens',
          examReminderEnabled: false,
          examStrongReminder: false,
          examLeadMinutes: 45,
          archivedAt: _day,
          archiveHidden: true,
          autoArchivePaused: true,
        );
        client.exams.single['seatNo'] = 'B16';
        await notifier.syncNow();
        expect(harness.state.settings.lastSummary?.updated, 1);
        expect(harness.reminders.syncs, 2);
        final note = repository.sessions[id]!.note!;
        expect(note, startsWith('Before\n'));
        expect(note, contains('Seat number: B16'));
        expect(note, isNot(contains('A12')));
        expect(note, endsWith('\nAfter\nBring pens'));
        await notifier.syncNow();
        expect(harness.state.settings.lastSummary?.hasChanges, isFalse);
        expect(harness.reminders.syncs, 2);
        expect(repository.writes, 2);

        client.exams.single.addAll({
          'examDate': '2026-09-10',
          'roomCode': 'R102',
        });
        await notifier.syncNow();
        final moved = repository.sessions[id]!;
        expect(moved.date, DateTime(2026, 9, 10));
        expect(moved.room, 'R102');
        expect(moved.note, note);
        expect(moved.examReminderEnabled, isFalse);
        expect(moved.examStrongReminder, isFalse);
        expect(moved.examLeadMinutes, 45);
        expect(moved.archivedAt, _day);
        expect(moved.archiveHidden, isTrue);
        expect(moved.autoArchivePaused, isTrue);
        expect(repository.sessions[manual.id], same(manual));
        expect(repository.migrated, isEmpty);
        final summary = harness.state.settings.lastSummary!;
        expect(
          (summary.added, summary.updated, summary.removed, summary.total),
          (0, 1, 0, 2),
        );

        client.exams.single['status'] = 'CANCEL';
        await notifier.syncNow();
        expect(repository.sessions.containsKey(id), isFalse);
        expect(repository.sessions[manual.id], same(manual));
        expect(harness.state.settings.lastSummary?.removed, 1);
        expect(harness.reminders.syncs, 4);
      },
    );

    for (final choice in WemustRemovalChoice.values) {
      test(
        'account switch includes exams in the ${choice.name} decision',
        () async {
          final client = _Client()
            ..exams.addAll([
              _exam,
              {..._exam, 'id': 43},
            ]);
          final manual = _course(
            'CS101',
            kind: SessionKind.exam,
            sourceFile: null,
          );
          final repository = _Repository([manual]);
          final harness = _SyncHarness(client: client, repository: repository);
          final notifier = await harness.start();
          await notifier.syncNow();
          const shared = 'wemust_exam:42';
          const firstOnly = 'wemust_exam:43';
          final original = repository.sessions[shared]!.copyWith(
            note: 'Private',
            examLeadMinutes: 90,
            examStrongReminder: false,
          );
          repository.sessions[shared] = original;
          final old = repository.sessions[firstOnly];
          await notifier.signOut();
          client.studentNo = 'student-B';
          client.exams
            ..clear()
            ..addAll([
              {..._exam, 'seatNo': 'B3'},
              {..._exam, 'id': 44},
            ]);
          Future<void> signIn() => notifier.signInAndImport(
            username: 'login-B',
            password: 'password-B',
          );
          await signIn();
          expect(repository.writes, 1);
          expect(harness.state.isSignedIn, isFalse);
          var prompts = 0;
          await notifier.withRemovalPrompt((removed, replaced) async {
            prompts++;
            expect((removed, replaced), (1, 1));
            expect(repository.sessions[shared], same(original));
            return choice;
          }, signIn);
          expect(prompts, 1);
          final next = repository.sessions['wemust_exam:44']!;
          expect(next.sourceFile, isNot(original.sourceFile));
          expect(next.sourceFile, startsWith('$_source:'));
          await notifier.syncNow();
          expect(repository.writes, 2);
          expect(repository.sessions[manual.id], same(manual));
          if (choice == WemustRemovalChoice.keep) {
            expect(repository.sessions[shared], same(original));
            expect(repository.sessions[firstOnly], same(old));
          } else {
            final replaced = repository.sessions[shared]!;
            expect(replaced.sourceFile, next.sourceFile);
            expect(replaced.note, contains('B3'));
            expect(replaced.note, isNot(contains('Private')));
            expect(replaced.examLeadMinutes, 30);
            expect(replaced.examStrongReminder, isTrue);
            expect(repository.sessions.containsKey(firstOnly), isFalse);
          }
        },
      );
    }

    test('exam identities cannot authorize a cached account change', () async {
      final client = _Client()..exams.add({..._exam});
      final harness = _SyncHarness(client: client, repository: _Repository());
      final notifier = await harness.start();
      await notifier.syncNow();
      client.exams.single['currUserno'] = 'student-B';
      await expectLater(
        notifier.syncNow(),
        throwsA(_error(WemustAuthErrorCode.unexpectedResponse)),
      );
      client.studentNo = null;
      await expectLater(
        notifier.syncNow(),
        throwsA(_error(WemustAuthErrorCode.tokenExpired)),
      );
      expect(await harness.credentials.readCachedToken(), isNull);
      expect(harness.repository.writes, 1);
    });

    test(
      'mixed identities and a mismatched cached session fail before import',
      () async {
        final client = _Client([_course('FIRST')]);
        final harness = _SyncHarness(client: client, repository: _Repository());
        final notifier = await harness.start();
        await notifier.syncNow();
        final owner = Map.of(harness.owners.values);
        client.studentNo = 'another-number';
        await expectLater(
          notifier.syncNow(),
          throwsA(_error(WemustAuthErrorCode.tokenExpired)),
        );
        expect(await harness.credentials.readCachedToken(), isNull);
        client.lessons.add({
          ..._lesson(_course('OTHER')),
          'currUserno': _studentNo,
        });
        await expectLater(
          notifier.signInAndImport(
            username: 'another-login',
            password: _password,
          ),
          throwsA(_error(WemustAuthErrorCode.unexpectedResponse)),
        );
        expect(harness.state.settings.studentNo, _studentNo);
        expect(harness.repository.writes, 1);
        expect(harness.owners.values, owner);
      },
    );

    test(
      'switching after sign-out previews the impact and keeps old classes across syncs',
      () async {
        final a = _course('FIRST');
        final b = _course('SECOND');
        final client = _Client([a]);
        final harness = _SyncHarness(client: client, repository: _Repository());
        final notifier = await harness.start();
        await notifier.syncNow();
        final original = harness.repository.sessions[a.id]!;
        harness.attendance.rows['old'] = resolveWemustAttendance(nowMillis: 1);
        await notifier.signOut();
        expect(harness.attendance.rows, isEmpty);
        expect(harness.secure.values, isEmpty);
        expect(harness.owners.values, isNotEmpty);
        for (final value in [_username, _studentNo, _studentName]) {
          expect(jsonEncode(original.toMap()), isNot(contains(value)));
          expect(jsonEncode(harness.owners.values), isNot(contains(value)));
        }
        client.studentNo = 'student-B';
        client.lessons
          ..clear()
          ..add(_lesson(b));
        await notifier.withRemovalPrompt(
          (removed, replaced) async {
            expect((removed, replaced), (1, 0));
            expect(harness.repository.writes, 1);
            expect(await harness.credentials.readCredentials(), isNull);
            return WemustRemovalChoice.keep;
          },
          () => notifier.signInAndImport(
            username: 'login-B',
            password: 'password-B',
          ),
        );
        expect(harness.repository.sessions.keys, unorderedEquals([a.id, b.id]));
        expect(harness.repository.sessions[a.id], same(original));
        expect(
          harness.repository.sessions[b.id]!.sourceFile,
          isNot(original.sourceFile),
        );
        expect(harness.state.settings.lastSummary?.removed, 0);
        await notifier.syncNow();
        expect(harness.repository.sessions[a.id], same(original));
        expect(harness.repository.writes, 2);
      },
    );

    test(
      'a failed credential or ownership write never commits a replacement',
      () async {
        final a = _course('A');
        final b = _course('B');
        final client = _Client([a]);
        final harness = _SyncHarness(client: client, repository: _Repository());
        final notifier = await harness.start();
        await notifier.syncNow();
        final initialOwner = Map.of(harness.owners.values);
        client.studentNo = 'student-B';
        client.lessons
          ..clear()
          ..add(_lesson(b));
        var prompts = 0;
        Future<void> replace() => notifier.withRemovalPrompt(
          (removed, replaced) async {
            prompts++;
            expect((removed, replaced), (1, 0));
            expect(harness.repository.sessions.keys, [a.id]);
            expect(
              (await harness.credentials.readCredentials())?.username,
              _username,
            );
            return WemustRemovalChoice.replace;
          },
          () => notifier.signInAndImport(
            username: 'login-B',
            password: 'password-B',
          ),
        );
        for (final storage in [harness.secure, harness.owners]) {
          var writes = 0;
          storage.beforeWrite = (value) async {
            if (++writes == (storage == harness.secure ? 2 : 1)) {
              throw StateError(value);
            }
          };
          await expectLater(
            replace(),
            throwsA(_error(WemustAuthErrorCode.unexpectedResponse)),
          );
          storage.beforeWrite = null;
          expect(harness.repository.writes, 1);
          expect(harness.owners.values, initialOwner);
          expect(harness.repository.sessions.keys, [a.id]);
          expect(harness.state.settings.studentNo, _studentNo);
          expect(harness.state.isSignedIn, isTrue);
          expect(harness.state.isSyncing, isFalse);
          expect(
            (await harness.credentials.readCredentials())?.username,
            _username,
          );
        }
        await replace();
        expect(prompts, 3);
        expect(harness.repository.sessions.keys, [b.id]);
        expect(harness.state.settings.lastSummary?.removed, 1);
        expect(harness.state.settings.studentNo, 'student-B');
        expect(harness.repository.writes, 2);
      },
    );

    test(
      'an unowned term requires fresh consent after a concurrent edit',
      () async {
        final original = _course('OLD');
        final added = _course('EXTRA');
        final manual = _course('MANUAL', sourceFile: null);
        final incoming = _course('NEW');
        final harness = _SyncHarness(
          client: _Client([incoming]),
          repository: _Repository([original, manual]),
        );
        final notifier = await harness.start();
        await notifier.maybeAutoSync();
        expect(harness.repository.writes, 0);
        final counts = <int>[];
        await notifier.withRemovalPrompt((removed, replaced) async {
          counts.add(removed);
          if (counts.length == 1) {
            harness.repository.sessions[added.id] = added;
            return WemustRemovalChoice.replace;
          }
          return null;
        }, notifier.syncNow);
        expect(counts, [1, 2]);
        expect(harness.repository.writes, 0);
        expect(harness.owners.values, isEmpty);
        expect(harness.state.isSyncing, isFalse);
      },
    );

    test(
      'sign-out preempts a stalled download and rejects late writes',
      () async {
        final gate = Completer<void>();
        final client = _Client([_course('LATE')])
          ..termsStarted = Completer<void>()
          ..holdTerms = gate.future;
        final harness = _SyncHarness(client: client, repository: _Repository());
        final notifier = await harness.start();
        final first = notifier.syncNow();
        await client.termsStarted!.future;
        final queued = notifier.signInAndImport(
          username: 'queued',
          password: _password,
        );
        await notifier.signOut().timeout(const Duration(seconds: 2));
        await Future.wait([first, queued]);
        gate.complete();
        await Future<void>.delayed(Duration.zero);
        expect(harness.repository.writes, 0);
        expect(harness.secure.values, isEmpty);
        expect(harness.owners.values, isEmpty);
        expect(harness.state.isSignedIn, isFalse);
        expect(client.lessonTokens, isEmpty);
        expect(client.loginCalls, 1);
      },
    );

    test(
      'the real reminder catch retries identical snapshots until success across reloads',
      () async {
        final scheduler = _Scheduler();
        final harness = _SyncHarness(
          client: _Client([_course('REMINDER')]),
          repository: _Repository(),
          scheduler: scheduler,
        );
        final notifier = await harness.start();
        final container = harness.container;
        await container.read(reminderSettingsProvider.future);
        await notifier.syncNow();
        expect(container.read(lastRescheduleErrorProvider), 'schedule');
        expect(harness.state.reminderFailures, greaterThan(0));
        container.invalidate(wemustSyncProvider);
        await container.read(wemustSyncProvider.future);
        final reloaded = container.read(wemustSyncProvider.notifier);
        await reloaded.syncNow();
        expect(harness.state.reminderFailures, greaterThan(0));
        await reloaded.syncNow();
        expect(harness.state.reminderFailures, 0);
        await reloaded.syncNow();
        expect(scheduler.attempts, 3);
        expect(harness.repository.writes, 1);
      },
    );

    test(
      'sign-in validates the download before saving and keeps identity local',
      () async {
        final incoming = _course('FIRST');
        final client = _Client([incoming]);
        final gate = Completer<void>();
        client.termsStarted = Completer<void>();
        client.holdTerms = gate.future;
        final harness = _SyncHarness(client: client, repository: _Repository());
        final notifier = await harness.start(signedIn: false);

        final importing = notifier.signInAndImport(
          username: _username,
          password: _password,
        );
        await client.termsStarted!.future;
        expect(await harness.credentials.readCredentials(), isNull);
        expect(harness.repository.writes, 0);
        gate.complete();
        await importing;

        expect(harness.state.isSignedIn, isTrue);
        expect(harness.state.settings.studentName, _studentName);
        expect(harness.state.settings.studentNo, _studentNo);
        expect(await harness.credentials.readCredentials(), (
          username: _username,
          password: _password,
        ));
        expect(await harness.credentials.readStudentIdentity(), (
          studentName: _studentName,
          studentNo: _studentNo,
        ));
        expect(harness.repository.sessions.keys, [incoming.id]);
        expect(harness.reminders.syncs, 1);
        expect(harness.container.read(scheduleRefreshProvider), 1);

        final preferences = await SharedPreferences.getInstance();
        final preferencesJson = jsonEncode({
          for (final key in preferences.getKeys()) key: preferences.get(key),
        });
        final portable = await SettingsService().exportPortableSettings();
        final portableJson = jsonEncode(portable.toJson());
        final cloudJson = jsonEncode(SettingsSyncCodec.groups(portable));
        for (final sensitive in [
          _username,
          _password,
          _studentName,
          _studentNo,
          _freshToken,
        ]) {
          expect(preferencesJson, isNot(contains(sensitive)));
          expect(portableJson, isNot(contains(sensitive)));
          expect(cloudJson, isNot(contains(sensitive)));
        }
        expect(preferences.getString(WemustSyncSettings.storageKey), isNotNull);
        expect(portableJson, isNot(contains(WemustSyncSettings.storageKey)));
        expect(cloudJson, isNot(contains(WemustSyncSettings.storageKey)));

        await notifier.updateSettings(
          (settings) =>
              settings.copyWith(autoUpdatePausedReason: 'captcha_required'),
        );
        await notifier.signOut();
        expect(harness.state.isSignedIn, isFalse);
        expect(harness.state.settings.autoUpdatePausedReason, isNull);
        expect(harness.state.settings.studentNo, isNull);
        expect(harness.secure.values, isEmpty);
        expect(harness.repository.sessions.keys, [incoming.id]);
        expect(harness.repository.writes, 1);
      },
    );

    test(
      'rejects wrong sign-in and clears the pause after a successful sign-in',
      () async {
        final client = _Client([_course('REAUTH')])
          ..loginError = WemustAuthErrorCode.invalidCredentials;
        final harness = _SyncHarness(client: client, repository: _Repository());
        final notifier = await harness.start(signedIn: false);

        await expectLater(
          notifier.signInAndImport(username: _username, password: _password),
          throwsA(_error(WemustAuthErrorCode.invalidCredentials)),
        );
        expect(harness.state.isSignedIn, isFalse);
        expect(
          harness.state.settings.autoUpdatePausedReason,
          'invalid_credentials',
        );
        expect(harness.secure.values, isEmpty);
        expect(harness.repository.writes, 0);

        client.loginError = null;
        await notifier.signInAndImport(
          username: _username,
          password: _password,
        );
        expect(harness.state.isSignedIn, isTrue);
        expect(harness.state.settings.autoUpdatePausedReason, isNull);
        expect(
          (await SettingsService().loadWemustSyncSettings())
              .autoUpdatePausedReason,
          isNull,
        );
      },
    );

    test(
      'zero changes skip database writes, reminder resync and timetable refresh',
      () async {
        final existing = _course('SAME').copyWith(note: 'Preserved note');
        final harness = _SyncHarness(
          client: _Client([existing]),
          repository: _Repository([existing]),
        );
        final notifier = await harness.start();

        // First sync adopts the untagged row. Replaying is a true no-op.
        await notifier.syncNow();
        final adopted = harness.repository.sessions.values.single;
        expect(adopted.note, existing.note);
        await notifier.syncNow();

        expect(harness.state.settings.lastSummary?.hasChanges, isFalse);
        expect(harness.state.settings.lastCheckedAt, _day);
        expect(harness.repository.writes, 1);
        expect(harness.reminders.syncs, 1);
        expect(harness.container.read(scheduleRefreshProvider), 1);
        expect(harness.repository.sessions.values, [adopted]);
      },
    );

    test('coalesces overlapping manual and lifecycle checks', () async {
      final client = _Client()..termsStarted = Completer<void>();
      final gate = Completer<void>();
      client.holdTerms = gate.future;
      final harness = _SyncHarness(client: client, repository: _Repository());
      final notifier = await harness.start();

      final first = notifier.syncNow();
      await client.termsStarted!.future;
      var finished = false;
      final repeated = notifier.syncNow().whenComplete(() => finished = true);
      final lifecycle = notifier.maybeAutoSync();
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      gate.complete();
      await Future.wait([first, repeated, lifecycle]);

      expect(client.termsTokens, [_freshToken]);
      expect(client.loginCalls, 1);
    });

    test(
      'manual refresh is not lost during an automatic policy check',
      () async {
        final client = _Client();
        final harness = _SyncHarness(client: client, repository: _Repository());
        final check = Completer<List<ConnectivityResult>>();
        harness.connectivity = check.future;
        final notifier = await harness.start();
        final auto = notifier.maybeAutoSync();
        await Future<void>.delayed(Duration.zero);
        final manual = notifier.syncNow();
        check.complete([ConnectivityResult.none]);
        await Future.wait([auto, manual]);
        expect(client.termRequests, [_term]);
      },
    );

    test('a stalled connectivity check releases the sync queue', () async {
      final client = _Client();
      final harness = _SyncHarness(client: client, repository: _Repository());
      final notifier = await harness.start();
      harness.connectivity = Completer<List<ConnectivityResult>>().future;
      await runZoned(
        notifier.maybeAutoSync,
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) =>
              parent.createTimer(
                zone,
                duration == const Duration(seconds: 10)
                    ? Duration.zero
                    : duration,
                callback,
              ),
        ),
      ).timeout(const Duration(seconds: 2));
      expect(client.termRequests, isEmpty);
      await notifier.syncNow();
      expect(client.termRequests, [_term]);
    });

    test('new credentials and term wait for the running import', () async {
      final gate = Completer<void>();
      final client = _Client()
        ..termsStarted = Completer<void>()
        ..holdTerms = gate.future;
      final harness = _SyncHarness(client: client, repository: _Repository());
      final notifier = await harness.start();
      final first = notifier.syncNow();
      await client.termsStarted!.future;
      harness.attendance.rows['old'] = resolveWemustAttendance(nowMillis: 1);
      final next = notifier.signInAndImport(
        username: 'other-account',
        password: _password,
        termCode: '2602',
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.loginCalls, 1);
      gate.complete();
      await Future.wait([first, next]);
      expect(harness.attendance.rows, isEmpty);
      expect(client.termRequests, [_term, '2602']);
      expect(
        (await harness.credentials.readCredentials())?.username,
        'other-account',
      );
    });

    test(
      'post-import refresh failure clears busy flags and allows replay',
      () async {
        final client = _Client([_course('REFRESH')]);
        final harness = _SyncHarness(client: client, repository: _Repository());
        final notifier = await harness.start();
        harness.reminders.failRefresh = true;
        await notifier.syncNow();
        expect(harness.state.isSyncing, isFalse);
        expect(harness.state.isMoodleSyncing, isFalse);
        expect(harness.state.reminderFailures, 1);
        expect(harness.state.lastError, isNull);
        harness.reminders.failRefresh = false;
        await notifier.syncNow();
        expect(harness.reminders.syncs, 2);
        expect(harness.state.reminderFailures, 0);
        expect(harness.repository.writes, 1);
        expect(client.termRequests, [_term, _term]);
      },
    );

    test(
      'partial sign-out clears displayed identity and allows cleanup retry',
      () async {
        final harness = _SyncHarness(
          client: _Client(),
          repository: _Repository(),
        );
        final notifier = await harness.start();
        await notifier.syncNow();
        expect(harness.state.settings.studentNo, _studentNo);
        harness.secure.blockedDelete = 'orbit.wemust.token';
        await expectLater(notifier.signOut(), throwsStateError);
        expect(harness.state.isSignedIn, isFalse);
        expect(harness.state.settings.studentNo, isNull);
        expect(harness.state.settings.studentName, isNull);
        harness.secure.blockedDelete = null;
        await notifier.signOut();
        expect(harness.secure.values, isEmpty);
      },
    );

    const pauseReasons = {
      WemustAuthErrorCode.invalidCredentials: 'invalid_credentials',
      WemustAuthErrorCode.accountLocked: 'account_locked',
      WemustAuthErrorCode.captchaRequired: 'captcha_required',
    };
    for (final entry in pauseReasons.entries) {
      test(
        'persists the ${entry.value} circuit breaker without an automatic retry',
        () async {
          final client = _Client()..loginError = entry.key;
          final harness = _SyncHarness(
            client: client,
            repository: _Repository(),
          );
          final notifier = await harness.start();

          await notifier.maybeAutoSync();
          expect(harness.state.settings.autoUpdatePausedReason, entry.value);
          expect(harness.state.lastError?.code, entry.key);
          expect(
            (await SettingsService().loadWemustSyncSettings())
                .autoUpdatePausedReason,
            entry.value,
          );
          expect(client.loginCalls, 1);

          harness.now = _day.add(const Duration(days: 2));
          await notifier.maybeAutoSync();
          expect(client.loginCalls, 1);
          expect(client.termsTokens, isEmpty);
          expect(harness.repository.writes, 0);
        },
      );
    }

    test(
      'sign-out preserves the paused interval and Wi-Fi preference',
      () async {
        final harness = _SyncHarness(
          client: _Client(),
          repository: _Repository(),
        );
        final notifier = await harness.start();
        await notifier.updateSettings(
          (s) => s.copyWith(
            autoUpdateInterval: WemustAutoUpdateInterval.every24Hours,
            wifiOnly: true,
          ),
        );
        await notifier.updateSettings(
          (s) => s.copyWith(
            autoUpdateInterval: WemustAutoUpdateInterval.manualOnly,
          ),
        );
        await notifier.signOut();
        final saved = await SettingsService().loadWemustSyncSettings();
        expect(saved.autoUpdateInterval, WemustAutoUpdateInterval.manualOnly);
        expect(
          saved.lastAutoUpdateInterval,
          WemustAutoUpdateInterval.every24Hours,
        );
        expect(saved.wifiOnly, isTrue);
      },
    );

    test(
      'automatic checks wait for the full interval and respect manual-only',
      () async {
        final client = _Client();
        final harness = _SyncHarness(client: client, repository: _Repository());
        final notifier = await harness.start();
        await notifier.updateSettings(
          (settings) => settings.copyWith(lastCheckedAt: _day),
        );

        harness.now = _day.add(
          const Duration(hours: 11, minutes: 59, seconds: 59),
        );
        await notifier.maybeAutoSync();
        expect(client.termsTokens, isEmpty);

        harness.now = _day.add(const Duration(hours: 12));
        await notifier.maybeAutoSync();
        expect(client.termsTokens, hasLength(1));
        expect(harness.state.settings.lastCheckedAt, harness.now);

        await notifier.updateSettings(
          (settings) => settings.copyWith(
            autoUpdateInterval: WemustAutoUpdateInterval.manualOnly,
          ),
        );
        harness.now = _day.add(const Duration(days: 2));
        await notifier.maybeAutoSync();
        expect(client.termsTokens, hasLength(1));
        await notifier.syncNow();
        expect(client.termsTokens, hasLength(2));
      },
    );

    test(
      'automatic checks require a network and accept Wi-Fi or Ethernet when restricted',
      () async {
        final client = _Client();
        final harness = _SyncHarness(client: client, repository: _Repository());
        final notifier = await harness.start();

        harness.network = [ConnectivityResult.none];
        await notifier.maybeAutoSync();
        expect(client.termsTokens, isEmpty);
        await notifier.updateSettings(
          (settings) => settings.copyWith(wifiOnly: true),
        );
        harness.network = [ConnectivityResult.mobile];
        await notifier.maybeAutoSync();
        expect(client.termsTokens, isEmpty);

        harness.network = [ConnectivityResult.mobile, ConnectivityResult.wifi];
        await notifier.maybeAutoSync();
        expect(client.termsTokens, hasLength(1));

        harness.now = _day.add(const Duration(hours: 12));
        harness.network = [ConnectivityResult.ethernet];
        await notifier.maybeAutoSync();
        expect(client.termsTokens, hasLength(2));
      },
    );

    test(
      'automatic checks never send credentials or requests while signed out',
      () async {
        final client = _Client();
        final harness = _SyncHarness(client: client, repository: _Repository());
        final notifier = await harness.start(signedIn: false);
        await notifier.maybeAutoSync();
        expect(client.loginCalls, 0);
        expect(client.termsTokens, isEmpty);
      },
    );
  });
}
