import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/deadline_text.dart';
import 'package:orbit/models/notification_copy.dart';
import 'package:orbit/models/reminder_alarm_spec.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/services/android_native_reminder_service.dart';
import 'package:orbit/services/custom_reminder_planner.dart';
import 'package:orbit/services/deadline_reminder_planner.dart';
import 'package:orbit/services/reminder_alarm_planner.dart';
import 'package:timezone/data/latest.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

CourseSession _class(DateTime start) => CourseSession(
  id: 'lesson',
  classType: 'Lecture',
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

Deadline _deadline(DateTime due) => Deadline(
  id: 'd',
  subject: 'Math',
  title: 'Exam',
  dueAt: due,
  leadMinutes: const [30, 60, 30, 5],
);

List<ReminderAlarmSpec> _plan(
  Deadline deadline,
  DateTime now, {
  Map<String, int> missed = const {},
}) => buildDeadlineReminderSpecs(
  deadlines: [deadline],
  now: now,
  notificationIds: const {'d|30': 4000001, 'd|60': 4000002, 'd|5': 4000003},
  text: const DeadlineText(Locale('en')),
  missedFireAtMillis: missed,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(zones.initializeTimeZones);
  setUpAll(() => initializeDateFormatting());
  final copy = NotificationCopy.fromL10n(lookupL10n(const Locale('en')));

  test('midnight and shifted deadlines retain their exact UTC instant', () {
    final midnight = DateTime(2028, 3);
    for (final shift in [0, 1]) {
      final due = midnight.subtract(Duration(minutes: shift));
      final specs = _plan(_deadline(due), DateTime(2028, 2, 29, 21));
      expect(specs, hasLength(3));
      final first = specs.first;
      expect(first.fireAt, DateTime(2028, 2, 29, 23, 30 - shift));
      expect(first.originalFireAt, first.fireAt.toUtc());
      expect(first.toJson()['originalFireAt'], endsWith('Z'));
    }
  });

  test('deadline recovery validates the slot and only replays the latest', () {
    final due = DateTime(2028, 3);
    final now = due.subtract(const Duration(minutes: 30));
    final missed = {
      '@deadline|d|30': now.millisecondsSinceEpoch,
      '@deadline|d|60': now
          .subtract(const Duration(minutes: 30))
          .millisecondsSinceEpoch,
    };
    final d = _deadline(due);
    final specs = _plan(d, now, missed: missed);
    final replay = specs.singleWhere((s) => s.catchUp);
    expect(replay.leadMinutes, 30);
    expect(replay.originalFireAt, now.toUtc());
    expect(replay.fireAt, now.add(const Duration(seconds: 1)));
    expect(specs.singleWhere((s) => !s.catchUp).leadMinutes, 5);
    for (final changed in [
      _deadline(due.subtract(const Duration(minutes: 1))),
      d.copyWith(disabledReminderLeadMinutes: [30, 60]),
      d.copyWith(completedAt: now),
      d.copyWith(archivedAt: now),
      d.copyWith(deletedAt: now),
    ]) {
      expect(
        _plan(changed, now, missed: missed).any((s) => s.catchUp),
        isFalse,
      );
    }
    expect(_plan(d, due, missed: missed), isEmpty);
  });

  test('lead times span DST gaps and folds as elapsed minutes', () {
    final zone = tz.getLocation('America/New_York');
    for (final start in [
      tz.TZDateTime(zone, 2026, 3, 8, 3, 15),
      tz.TZDateTime(zone, 2026, 11, 1, 2, 15),
    ]) {
      final now = start.subtract(const Duration(hours: 3));
      final alarm = buildReminderAlarmSpecs(
        upcomingSessions: [_class(start)],
        settings: const ReminderSettings(
          leadMinutes: 30,
          checkInReminderEnabled: false,
        ),
        now: now,
        copy: copy,
      ).single;
      expect(alarm.leadMinutes, 30);
      expect(start.difference(alarm.fireAt), const Duration(minutes: 30));
      expect(alarm.fireAt.hour, 1);
      expect(alarm.fireAt.minute, 45);
      expect(
        _plan(_deadline(start), now).first.fireAt.millisecondsSinceEpoch,
        alarm.fireAt.millisecondsSinceEpoch,
      );
    }
  });

  test(
    'overnight custom rules keep local anchors and repeat offsets in native batches',
    () {
      final start = DateTime(2026, 12, 31, 23, 30);
      final session = _class(start);
      final now = DateTime(2026, 12, 31, 20);
      final rule = CustomReminderRule(
        id: 'end',
        name: '',
        basis: ReminderTimeBasis.end,
        activeFrom: now,
        offsetSeconds: -600,
        sendCount: 2,
        intervalSeconds: 300,
      );
      final rules = [
        rule,
        rule.copyWith(
          id: 'calendar',
          basis: ReminderTimeBasis.date,
          dayOffset: 1,
          secondOfDay: 3600,
          sendCount: 1,
        ),
      ];
      const aliases = {'lesson': 'stable'};
      final specs = planCustomReminders(
        sessions: [session],
        rules: rules,
        strong: const StrongReminderSettings(),
        now: now,
        sessionAliases: aliases,
      );
      expect(specs.first.fireAt, DateTime(2027, 1, 1, 0, 20));
      final args = AndroidNativeReminderService.instance
          .buildBatchScheduleArguments(
            specs,
            copy: copy,
            exactPreferred: true,
            allowInexactFallback: true,
            restoreOnReboot: true,
            replaceCourseReminders: true,
            timeMetadata: reminderTimeMetadata(
              settings: ReminderSettings(customRules: rules),
              sessions: [session],
              sessionAliases: aliases,
            ),
          );
      final metadata = [
        for (final item in args['items'] as List)
          jsonDecode(item['metadata'] as String) as Map<String, dynamic>,
      ];
      expect(
        metadata.every((m) => m['replaceCourseReminders'] == true),
        isTrue,
      );
      expect(metadata.map((m) => m['elapsedSeconds']), [-600, -300, 0]);
      expect(metadata.first['wallTime'], '2027-01-01T00:30:00.000');
      expect(metadata.last['wallTime'], '2027-01-01T01:00:00.000');
    },
  );

  test('archived and deleted courses cannot enable strong summary audio', () {
    final now = DateTime(2026, 12, 31, 20);
    final lesson = _class(DateTime(2027, 1, 1, 9));
    final specs = buildNextDaySummaryAlarmSpecs(
      allSessions: [
        lesson.copyWith(archivedAt: now),
        lesson.copyWith(deletedAt: now),
      ],
      settings: const ReminderSettings(
        strong: StrongReminderSettings(
          enabled: true,
          courseScope: ReminderCourseScope.sessions,
          courseKeys: ['lesson'],
        ),
      ),
      now: now,
      copy: copy,
    );
    expect(specs.first.strong.enabled, isFalse);
  });

  test('only just-due courses can request conditional native recovery', () {
    final now = DateTime(2027, 1, 1, 0, 3);
    final sessions = [
      _class(now.add(const Duration(minutes: 12))),
      _class(now.subtract(const Duration(minutes: 1))).copyWith(id: 'started'),
      _class(now.subtract(const Duration(minutes: 15))).copyWith(id: 'stale'),
    ];
    const settings = ReminderSettings();
    List<ReminderAlarmSpec> plan(Duration grace) => buildReminderAlarmSpecs(
      upcomingSessions: sessions,
      settings: settings,
      now: now,
      copy: copy,
      pendingGrace: grace,
    );
    final metadata = reminderTimeMetadata(
      settings: settings,
      sessions: sessions,
      sessionAliases: const {},
      plannedAt: now,
    );
    expect(plan(Duration.zero).single.payload, 'checkin_lesson');
    final specs = plan(const Duration(minutes: 15));
    final candidates = specs.where(
      (s) => metadata(s)['recoverIfPending'] == true,
    );
    expect(candidates.map((s) => s.payload), ['lesson', 'checkin_started']);
    expect(candidates.first.fireAt, DateTime(2027));
    expect(specs, hasLength(3));
  });

  test('pending catch-ups are rebuilt only for current unprocessed slots', () {
    final start = DateTime(2027, 1, 1, 9);
    final session = _class(start);
    final rule = CustomReminderRule(
      id: 'r',
      name: '',
      offsetSeconds: 0,
      activeFrom: DateTime(2026),
    );
    List<ReminderAlarmSpec> plan(
      CustomReminderRule current, {
      int processed = 0,
    }) => planCustomReminders(
      sessions: [session],
      rules: [current],
      strong: const StrongReminderSettings(),
      now: start.add(const Duration(minutes: 5)),
      states: [
        {
          'rule_id': 'r',
          'session_id': 'lesson',
          'catchup_index': 1,
          'processed_index': processed,
        },
      ],
      pendingCatchUps: {('r', 'lesson', 1, start.millisecondsSinceEpoch)},
    );
    expect(plan(rule).single.catchUp, isTrue);
    expect(plan(rule, processed: 1), isEmpty);
    expect(plan(rule.copyWith(offsetSeconds: -600)), isEmpty);
    expect(plan(rule.copyWith(weekdays: [DateTime.monday])), isEmpty);
    expect(plan(rule.copyWith(sendCount: 2)).single.sendIndex, 2);
  });
}
