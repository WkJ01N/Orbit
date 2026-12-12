import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/reminder_alarm_spec.dart';
import 'package:orbit/models/statistics.dart';
import 'package:orbit/services/reminder_scheduler.dart';
import 'package:orbit/services/windows_notification_worker.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _EmptyWindowsQueue extends WindowsNotificationWorker {
  @override
  Future<void> initialize() async {}

  @override
  Future<List<int>> pendingIds() async => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late AppDatabase db;
  late Database other;
  final instant = DateTime.utc(2026, 11, 1, 6, 30);
  final lesson = CourseSession(
    id: 'lesson',
    classType: '',
    room: 'R',
    date: DateTime(2020),
    weekday: DateTime(2020).weekday,
    courseName: 'Math',
    courseCode: 'M',
    section: '1',
    startAt: DateTime(2020, 1, 1, 23, 30),
    endAt: DateTime(2020, 1, 2, 0, 30),
    teachers: const [],
    faculty: '',
    semester: '2020',
  );

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('orbit_ledger_');
    db = await AppDatabase.open(directory.path);
    other = await openDatabase(db.path, singleInstance: false);
  });
  tearDown(() async {
    await other.close();
    await db.close();
    await directory.delete(recursive: true);
  });

  ReminderAlarmSpec deadline(DateTime original, {DateTime? replay}) =>
      ReminderAlarmSpec(
        alarmId: 4000001,
        notificationId: 4000001,
        title: 'Report',
        body: '',
        payload: 'deadline:d',
        deadlineId: 'd',
        leadMinutes: 30,
        fireAt: replay ?? original,
        originalFireAt: original,
        catchUp: replay != null,
      );

  ReminderAlarmSpec custom(int index) => ReminderAlarmSpec(
    alarmId: 0,
    notificationId: 0,
    title: 'Math',
    body: '',
    payload: 'lesson',
    ruleId: 'r',
    sessionId: lesson.id,
    sendIndex: index,
    fireAt: instant.add(Duration(minutes: index)),
  );

  test('explicit cancellation retires the plan but keeps receipts', () async {
    if (!Platform.isWindows) return;
    final scheduler = ReminderScheduler.forTesting(
      windows: _EmptyWindowsQueue(),
    )..database = db;
    await db.markReminderProcessed('r', lesson.id, 1);
    await db.materializeReminderSchedules([custom(2)]);
    await db.storeDeadlineSchedules([deadline(instant)]);
    expect(await db.reminderSchedules(), hasLength(2));
    await scheduler.cancelAllReminders();
    expect(await db.reminderSchedules(), isEmpty);
    expect((await db.reminderDeliveryStates()).single['processed_index'], 1);
  });

  test(
    'DDL replay keeps its original instant across retries and edits',
    () async {
      await db.storeDeadlineSchedules([deadline(instant)]);
      final first = (await db.missedDeadlineSchedules(instant)).single;
      final firstId = first['session_id'] as String;
      expect(firstId, '@deadline|d|30|${instant.millisecondsSinceEpoch}');
      await db.markQueuedReminders({4000001});
      expect((await db.reminderSchedules()).single['queued'], 1);
      await db.storeDeadlineSchedules([
        deadline(instant, replay: instant.add(const Duration(seconds: 20))),
      ]);
      final last = instant.add(const Duration(days: 1));
      expect(
        (await db.missedDeadlineSchedules(last)).single['session_id'],
        firstId,
      );
      expect(
        await db.missedDeadlineSchedules(
          last.add(const Duration(milliseconds: 1)),
        ),
        isEmpty,
      );
      await db.markReminderProcessed('@deadline', firstId, 1);
      expect(await db.missedDeadlineSchedules(instant), isEmpty);
      await db.pruneReminderSchedules({});
      await db.storeDeadlineSchedules([deadline(last)]);
      await db.markReminderProcessed('@deadline', firstId, 1);
      final edited = (await db.missedDeadlineSchedules(last)).single;
      expect(edited['session_id'], isNot(firstId));
      await db.markReminderProcessed('@deadline', '@deadline|d|30', 1);
      expect(await db.missedDeadlineSchedules(last), isEmpty);
    },
  );

  test(
    'custom plans respect a receipt from a second connection and return exact cancellation IDs',
    () async {
      final plan = [custom(1), custom(2), custom(2), custom(3)];
      await other.insert('reminder_delivery', {
        'rule_id': 'r',
        'session_id': lesson.id,
        'processed_index': 1,
      });
      final installed = await db.materializeReminderSchedules(
        plan,
        timeMetadata: (spec) => {'elapsedSeconds': spec.sendIndex * 60},
      );
      expect(installed.map((spec) => spec.sendIndex), [2, 3]);
      final raw = (await db.reminderSchedules()).first['spec'] as String;
      expect(jsonDecode(raw)['elapsedSeconds'], 120);
      final cancelled = await db.acknowledgeReminderAndGetAlarmIds(
        'r',
        lesson.id,
      );
      expect(cancelled, unorderedEquals(installed.map((spec) => spec.alarmId)));
      expect(
        await db.acknowledgeReminderAndGetAlarmIds('r', lesson.id),
        isEmpty,
      );
      expect(await db.materializeReminderSchedules(plan), isEmpty);
      expect(await other.query('reminder_schedule'), isEmpty);
    },
  );

  test('a failed catch-up update rolls back its provisional receipt', () async {
    await other.execute('''
      CREATE TRIGGER fail_update BEFORE UPDATE ON reminder_delivery
      BEGIN SELECT RAISE(ABORT, 'busy'); END
    ''');
    await expectLater(
      db.markCatchUpQueued('r', lesson.id, 2),
      throwsA(isA<DatabaseException>()),
    );
    expect(await db.reminderDeliveryStates(), isEmpty);
  });

  test('an older remote tombstone cannot erase a newer statistic', () async {
    await db.applyRemoteEntities([
      const SyncEntity(
        type: SyncEntityType.statistic,
        id: 'day|2026-01-02',
        revision: 3,
        payload: {
          'kind': 'day',
          'date': '2026-01-02',
          'updatedAt': '2026-01-02T12:00:00Z',
        },
      ),
      const SyncEntity(
        type: SyncEntityType.statistic,
        id: 'day|2026-01-02',
        revision: 2,
        deleted: true,
        payload: {},
      ),
    ]);
    expect((await db.localStatisticsSyncEntities()).single.revision, 3);
  });

  test(
    'restored rule IDs with separators do not share schedule rows',
    () async {
      final specs = [
        for (final (rule, session) in [('a|b', 'c'), ('a', 'b|c')])
          ReminderAlarmSpec.fromJson({
            ...custom(1).toJson(),
            'ruleId': rule,
            'sessionId': session,
          }),
      ];
      final first = await db.materializeReminderSchedules(specs);
      expect(first.map((spec) => spec.alarmId).toSet(), hasLength(2));
      await db.pruneReminderSchedules(
        specs.map(customReminderDeliveryKey).toSet(),
      );
      await db.acknowledgeReminder('a|b', 'c');
      expect((await db.reminderSchedules()).single['session_id'], 'b|c');
      expect(
        (await db.materializeReminderSchedules(specs)).single.alarmId,
        first.last.alarmId,
      );
    },
  );

  test(
    'a failed statistics write also rolls back the lesson and sync outbox',
    () async {
      await db.setActiveSyncAccount(
        const SyncAccount(uid: 'one', email: 'a@b.c'),
      );
      await other.execute('''
      CREATE TRIGGER fail_stats BEFORE INSERT ON statistics_records
      BEGIN SELECT RAISE(ABORT, 'full'); END
    ''');
      await expectLater(
        db.updateSession(lesson),
        throwsA(isA<DatabaseException>()),
      );
      expect(await db.getAllSessions(), isEmpty);
      expect(await db.pendingSyncMutationCount(), 0);
      expect(await db.statisticsRecords(), isEmpty);
    },
  );

  test(
    'clock rollback cannot undo a later exclusion on a repeated sync',
    () async {
      await db.updateSession(lesson);
      final old = (await db.localStatisticsSyncEntities()).single;
      final future = SyncEntity(
        type: SyncEntityType.statistic,
        id: old.id,
        payload: {...old.payload, 'updatedAt': '2099-01-01T00:00:00Z'},
      );
      await db.applyRemoteEntities([future]);
      await db.deleteSessionById(lesson.id, deleteStatistics: true);
      await db.applyRemoteEntities([future]);
      final record = (await db.statisticsRecords()).single;
      expect(record['excluded'], true);
      expect(record['minutes'], 60);
      expect(
        DateTime.parse(
          record['updatedAt'] as String,
        ).isAfter(DateTime.utc(2099)),
        isTrue,
      );
    },
  );

  test(
    'a corrupt strong session cache entry leaves valid states readable',
    () async {
      await db.saveStrongSession('ok', 1, {'phase': 'ringing'});
      await db.saveStrongSession('ok', 2, {'phase': 'completed'});
      for (final invalid in ['{', 'null', '[]']) {
        await other.insert('strong_reminder_sessions', {
          'id': invalid,
          'expires_at': 3,
          'state': invalid,
        });
      }
      expect((await db.strongSessions()).single['phase'], 'completed');
    },
  );

  test(
    'unreadable history is isolated and incomplete active statistics recover',
    () async {
      await db.upsertSessions([lesson]);
      await db.applyRemoteEntities([
        for (final id in [lesson.id, 'partial'])
          SyncEntity(
            type: SyncEntityType.statistic,
            id: 'course|$id',
            payload: {'kind': 'course', 'counted': true, 'minutes': null},
          ),
      ]);
      await other.insert('statistics_records', {
        'owner': 'guest',
        'id': 'course|bad-json',
        'payload': '{',
      });
      await db.refreshStatistics(recordActivity: true);
      final stats = OrbitStatistics(records: await db.statisticsRecords());
      expect(stats.classMinutes, 60);
      expect(stats.learnedCourses.single.name, lesson.courseName);
      expect(stats.activeDays, 1);
      expect(
        await other.query(
          'statistics_records',
          where: 'id=?',
          whereArgs: ['course|bad-json'],
        ),
        hasLength(1),
      );
    },
  );

  test(
    'replanning only allocates new notification IDs for new DDL slots',
    () async {
      final item = Deadline(
        id: 'd',
        subject: 'Math',
        title: 'Report',
        dueAt: instant,
        leadMinutes: const [30, 30, 60],
      );
      final reserved = await db.reserveDeadlineNotificationIds([item]);
      expect(await db.reserveDeadlineNotificationIds([item, item]), reserved);
      final seq = await other.rawQuery(
        "SELECT seq FROM sqlite_sequence WHERE name='deadline_notification_ids'",
      );
      expect(seq.single['seq'], 2);
    },
  );

  test(
    'replacement handles more than 999 bound IDs in one transaction',
    () async {
      await db.upsertSessions([lesson]);
      await db.replaceSessions(
        deleteIds: [for (var i = 0; i < 1100; i++) 'missing-$i', lesson.id],
        upsert: const [],
        deleteStatistics: true,
      );
      expect(await db.getAllSessions(), isEmpty);
      expect((await db.statisticsRecords()).single['excluded'], true);
    },
  );
}
