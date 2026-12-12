import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/notification_copy.dart';
import 'package:orbit/models/reminder_schedule_report.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/services/custom_reminder_planner.dart';
import 'package:orbit/services/deadline_reminder_planner.dart';
import 'package:orbit/services/reminder_alarm_planner.dart';
import 'package:orbit/services/reminder_scheduler.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

CourseSession _course(DateTime start) => CourseSession(
  id: 'course',
  classType: 'class',
  room: 'A',
  date: DateTime(start.year, start.month, start.day),
  weekday: start.weekday,
  courseName: 'Math',
  courseCode: 'M',
  section: '1',
  startAt: start,
  endAt: start.add(const Duration(hours: 1)),
  teachers: const [],
  faculty: '',
  semester: '',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(tz_data.initializeTimeZones);
  setUpAll(() => initializeDateFormatting());
  final copy = NotificationCopy.fromL10n(lookupL10n(const Locale('en')));
  final now = DateTime(2026, 12, 31, 23);
  final rule = CustomReminderRule(
    id: 'custom',
    name: 'Test',
    activeFrom: DateTime(2026),
    offsetSeconds: 0,
  );

  test(
    'small clock changes use debounce, jumps in either direction bypass it',
    () async {
      var wallTime = now;
      final scheduler = ReminderScheduler.forTesting(now: () => wallTime);
      scheduler.markRescheduleSuccess();
      expect(await scheduler.shouldResyncOnForeground(), isFalse);
      wallTime = now.subtract(const Duration(minutes: 1));
      expect(await scheduler.shouldResyncOnForeground(), isTrue);
      wallTime = now.add(const Duration(minutes: 1));
      expect(await scheduler.shouldResyncOnForeground(), isTrue);
    },
  );

  test(
    'a partial or unverifiable schedule is retried on the next resume',
    () async {
      final scheduler = ReminderScheduler.forTesting(now: () => now);
      scheduler.markRescheduleSuccess();
      for (final report in const [
        ReminderScheduleReport(
          expected: 2,
          scheduled: 1,
          pending: 1,
          failed: 1,
        ),
        ReminderScheduleReport(
          expected: 2,
          scheduled: 2,
          pending: -1,
          failed: 0,
        ),
      ]) {
        scheduler.lastScheduleReport = report;
        scheduler.markRescheduleSuccess();
        expect(await scheduler.shouldResyncOnForeground(), isTrue);
      }
    },
  );

  test(
    'a one-minute lead for midnight on New Year fires the previous year',
    () {
      final specs = buildDeadlineReminderSpecs(
        deadlines: [
          Deadline(
            id: 'd',
            subject: 'Math',
            title: 'Project',
            dueAt: DateTime(2027),
            leadMinutes: const [1, 1],
          ),
        ],
        notificationIds: const {'d|1': 4000001},
        now: now,
        text: copy.deadlineText,
      );
      expect(specs.single.fireAt, DateTime(2026, 12, 31, 23, 59));
    },
  );

  test(
    'a cross-midnight class keeps its start date and next-day end alarm',
    () {
      final course = _course(DateTime(2026, 12, 31, 23, 55));
      final specs = planCustomReminders(
        sessions: [course],
        rules: [
          rule.copyWith(basis: ReminderTimeBasis.end, offsetSeconds: -60),
        ],
        strong: const StrongReminderSettings(),
        now: DateTime(2027),
      );
      expect(specs.single.fireAt, DateTime(2027, 1, 1, 0, 54));
      expect(specs.single.courseStartAt, course.startAt);
    },
  );

  test('class lead preserves elapsed minutes through both DST transitions', () {
    final zone = tz.getLocation('America/New_York');
    for (final start in [
      tz.TZDateTime(zone, 2026, 3, 8, 3, 10),
      tz.TZDateTime.from(DateTime.utc(2026, 11, 1, 6, 10), zone),
    ]) {
      final alarm = buildReminderAlarmSpecs(
        upcomingSessions: [_course(start)],
        settings: const ReminderSettings(checkInReminderEnabled: false),
        now: start.subtract(const Duration(hours: 1)),
        copy: copy,
      ).single;
      expect(start.difference(alarm.fireAt), const Duration(minutes: 15));
      expect(alarm.fireAt.hour, 1);
      expect(alarm.fireAt.minute, 55);
      expect(alarm.fireAt.timeZoneOffset, isNot(start.timeZoneOffset));
    }
  });

  test('clock rollback cannot replay a reserved catch-up as a new alarm', () {
    final specs = planCustomReminders(
      sessions: [_course(now.add(const Duration(minutes: 1)))],
      rules: [rule.copyWith(sendCount: 3)],
      strong: const StrongReminderSettings(),
      now: now,
      states: const [
        {'rule_id': 'custom', 'session_id': 'course', 'catchup_index': 2},
      ],
    );
    expect(specs.single.sendIndex, 3);
  });

  test('a live send due before catch-up wins over the stale index', () {
    final specs = planCustomReminders(
      sessions: [_course(now.subtract(const Duration(milliseconds: 500)))],
      rules: [rule.copyWith(sendCount: 2, intervalSeconds: 1)],
      strong: const StrongReminderSettings(),
      now: now,
    );
    expect(specs.single.sendIndex, 2);
    expect(specs.single.catchUp, isFalse);
    expect(specs.single.fireAt, now.add(const Duration(milliseconds: 500)));
  });

  test('identities containing pipes do not share delivery receipts', () {
    final specs = planCustomReminders(
      sessions: [_course(now).copyWith(id: 'a|b', weekday: 0)],
      rules: [rule.copyWith(titleTemplate: '{weekday}')],
      strong: const StrongReminderSettings(),
      now: now.subtract(const Duration(minutes: 1)),
      states: const [
        {'rule_id': 'custom|a', 'session_id': 'b', 'acknowledged': 1},
      ],
    );
    expect(specs.single.title, 'Thursday');
  });
}
