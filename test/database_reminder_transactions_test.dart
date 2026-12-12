import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/archive_settings.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/reminder_alarm_spec.dart';
import 'package:orbit/models/statistics.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late AppDatabase db;
  const account = SyncAccount(uid: 'one', email: 'one@example.com');
  final now = DateTime(2026, 12, 12);
  final started = DateTime(2025, 10, 5, 23, 30);
  final exam = CourseSession(
    id: 'imported-A',
    kind: SessionKind.exam,
    classType: 'Final',
    room: 'A',
    date: started,
    weekday: started.weekday,
    courseName: 'Physics',
    courseCode: 'P',
    section: '1',
    startAt: started,
    endAt: started.add(const Duration(hours: 1)),
    teachers: const [],
    faculty: '',
    semester: 'Fall',
  );
  final deadline = Deadline(
    id: 'a',
    subject: 'Physics',
    title: 'Report',
    dueAt: now.add(const Duration(hours: 1)),
    leadMinutes: const [30],
  );
  final custom = ReminderAlarmSpec(
    alarmId: 0,
    notificationId: 0,
    title: 'Reminder',
    body: '',
    payload: 'lesson',
    fireAt: now,
    ruleId: 'rule',
    sessionId: 'lesson',
  );

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('orbit_reminder_tx_');
    db = await AppDatabase.open(dir.path);
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  test(
    'concurrent receipts, sync and snapshots preserve a single acknowledgement',
    () async {
      await db.setActiveSyncAccount(account);
      await db.materializeReminderSchedules([custom]);
      final lesson = exam.copyWith(kind: SessionKind.course);
      await db.upsertSessions([lesson]);
      await db.refreshStatistics(now: now);
      final remote = SyncEntity(
        type: SyncEntityType.deadline,
        id: deadline.id,
        revision: 7,
        payload: deadline.copyWith(completedAt: now).toSyncPayload(),
      );
      await Future.wait([
        db.markReminderProcessed('rule', 'lesson', 3),
        db.acknowledgeReminder('rule', 'lesson'),
        db.applyRemoteEntities([remote], accountUid: account.uid),
        db.markCatchUpQueued('rule', 'lesson', 2),
        db.saveStrongSession('session', 111, {'phase': 'completed'}),
        db.markReminderProcessed('rule', 'lesson', 1),
        db.statisticsRecords().then((records) {
          expect(OrbitStatistics(records: records).classMinutes, 60);
        }),
      ]);
      expect(await db.materializeReminderSchedules([custom]), isEmpty);
      expect(await db.reminderSchedules(), isEmpty);
      final receipt = (await db.reminderDeliveryStates()).single;
      expect(receipt['processed_index'], 3);
      expect(receipt['catchup_index'], 2);
      expect(receipt['acknowledged'], 1);
      expect((await db.strongSessions()).single['phase'], 'completed');
      await db.refreshStatistics(now: now);
      expect(
        OrbitStatistics(
          records: await db.statisticsRecords(),
        ).completedDeadlines,
        1,
      );
      expect((await db.localDeadlineSyncEntities()).single.revision, 7);
    },
  );

  test(
    'clearing history rolls back receipts when the schedule delete fails',
    () async {
      await db.materializeReminderSchedules([custom]);
      await db.acknowledgeReminder('rule', 'other');
      final connection = await openDatabase(db.path, singleInstance: false);
      try {
        await connection.execute('''
        CREATE TRIGGER fail_schedule_delete BEFORE DELETE ON reminder_schedule
        BEGIN SELECT RAISE(ABORT, 'schedule busy'); END
      ''');
      } finally {
        await connection.close();
      }
      await expectLater(
        db.clearReminderHistory(),
        throwsA(isA<DatabaseException>()),
      );
      expect((await db.reminderDeliveryStates()).single['acknowledged'], 1);
      expect((await db.reminderSchedules()).single['session_id'], 'lesson');
    },
  );

  test(
    'an echoed upload cannot re-enable a reminder disabled in flight',
    () async {
      await db.setActiveSyncAccount(account);
      await db.saveDeadline(deadline);
      final sent = (await db.pendingSyncMutations()).single;
      await db.disableDeadlineReminders({
        'a': {30},
      }, now: now);
      await db.acknowledgeSyncMutations({sent.mutationId: 5}, sent: [sent]);
      await db.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.deadline,
          id: 'a',
          revision: 5,
          payload: sent.entity.payload,
        ),
      ], accountUid: account.uid);
      expect((await db.getDeadlineById('a'))!.reminderEnabledAt(30), isFalse);
      final subsequent = (await db.pendingSyncMutations()).single;
      expect(subsequent.baseRevision, 5);
      await db.acknowledgeSyncMutations(
        {subsequent.mutationId: 6},
        sent: [subsequent],
      );
      await db.acknowledgeSyncMutations({sent.mutationId: 5}, sent: [sent]);
      expect((await db.localDeadlineSyncEntities()).single.revision, 6);
    },
  );

  test(
    'purging old IDs does not exclude the surviving course after a move',
    () async {
      final moved = exam.copyWith(id: 'edited', kind: SessionKind.course);
      final original = moved.copyWith(id: 'old');
      final removed = moved.copyWith(id: 'removed');
      await db.upsertSessions([original, removed]);
      await db.replaceSessions(
        deleteIds: [original.id, removed.id],
        upsert: [moved],
        identityChanges: {original.id: moved.id},
      );
      expect(await db.purgeAllDeleted(deleteStatistics: true), 2);
      await db.refreshStatistics(now: now);
      final statistics = OrbitStatistics(records: await db.statisticsRecords());
      expect(statistics.attended.single['id'], 'course|old');
      expect(statistics.classMinutes, 60);
    },
  );

  test(
    'an archived exam retains its stable identity and deletion stays queued',
    () async {
      await db.setActiveSyncAccount(account);
      await db.upsertSessions([exam]);
      await db.updateSessionWithIdChange(exam.id, exam.copyWith(id: 'edited'));
      await db.updateArchive(
        sessionIds: ['edited'],
        action: ArchiveMutation.archive,
        at: now,
      );
      Future<SyncMutation> edit() async => (await db.pendingSyncMutations())
          .singleWhere((mutation) => mutation.entity.id == 'edited');
      expect((await edit()).entity.payload['statisticsSourceId'], exam.id);
      expect(await db.getUpcomingSessions(started), isEmpty);
      expect(await db.getUnarchivedEndedSessionIds(now), isEmpty);
      expect(
        OrbitStatistics(records: await db.statisticsRecords()).completedExams,
        1,
      );
      await db.deleteSessionById('edited', deleteStatistics: true);
      await db.assignSemester(['edited'], 'spring', 'Spring');
      expect((await edit()).operation, SyncOperation.delete);
      expect(
        OrbitStatistics(records: await db.statisticsRecords()).completedExams,
        0,
      );
      await db.restoreDeletedSessionIds(['edited']);
      expect(
        OrbitStatistics(records: await db.statisticsRecords()).completedExams,
        1,
      );
    },
  );
}
