import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:orbit/l10n/app_localizations_en.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/notification_copy.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/services/custom_reminder_planner.dart';
import 'package:orbit/services/deadline_reminder_planner.dart';
import 'package:orbit/services/exam_quiet_guard.dart';
import 'package:orbit/services/reminder_alarm_planner.dart';
import 'package:orbit/services/windows_notification_worker.dart';

import 'archive_and_first_class_test.dart' show sampleClass;

void main() {
  setUpAll(initializeDateFormatting);
  final start = DateTime(2026, 12, 12, 10);
  final now = start.subtract(const Duration(hours: 2));
  final a = sampleClass('exam-a', start).copyWith(kind: SessionKind.exam);
  final b = sampleClass('exam-b', a.endAt).copyWith(kind: SessionKind.exam);
  final course = sampleClass('course', start.add(const Duration(minutes: 30)));
  final copy = NotificationCopy.fromL10n(AppLocalizationsEn());
  const strong = StrongReminderSettings(
    enabled: true,
    types: {
      StrongReminderType.classLead,
      StrongReminderType.checkIn,
      StrongReminderType.summary,
    },
  );
  const settings = ReminderSettings(
    strong: strong,
    nextDaySummaryHour: 10,
    nextDaySummaryMinute: 20,
  );

  test('all live exams protect even when their own reminders are off', () {
    final windows = examQuietWindows([
      a.copyWith(examReminderEnabled: false),
      b,
      course,
      b.copyWith(archivedAt: now),
      a.copyWith(deletedAt: now),
    ]);
    expect(windows, hasLength(2));
    expect(windows.first.toJson(), {
      'startAtMillis': start.millisecondsSinceEpoch,
      'endAtMillis': a.endAt
          .add(const Duration(minutes: 5))
          .millisecondsSinceEpoch,
    });
  });

  test('closed boundaries include all three rounds and the hand-in buffer', () {
    final windows = examQuietWindows([a]);
    bool blocked(DateTime fire, [int duration = 30]) => conflictsWithExam(
      windows,
      fireAtMillis: fire.millisecondsSinceEpoch,
      durationSeconds: duration,
    );
    expect(blocked(start.subtract(const Duration(minutes: 1))), isTrue);
    expect(blocked(start.subtract(const Duration(minutes: 2))), isTrue);
    expect(
      blocked(start.subtract(const Duration(minutes: 2, milliseconds: 1))),
      isFalse,
    );
    expect(blocked(start.subtract(const Duration(seconds: 930)), 300), isTrue);
    expect(blocked(start.subtract(const Duration(minutes: 30))), isFalse);
    expect(blocked(start), isTrue);
    expect(blocked(a.endAt.add(const Duration(minutes: 5))), isTrue);
    expect(
      blocked(a.endAt.add(const Duration(minutes: 5, milliseconds: 1))),
      isFalse,
    );
  });

  test(
    'back-to-back exams silence the second lead, not the first safe lead',
    () {
      final sessions = [a, b, course];
      final specs = buildReminderAlarmSpecs(
        upcomingSessions: sessions,
        settings: settings,
        now: now,
        copy: copy,
      );
      expect(specs.every((s) => s.strong.enabled), isTrue);
      final guarded = applyExamQuietGuard(specs, examQuietWindows(sessions));
      expect(guarded.singleWhere((s) => s.strong.enabled).payload, a.id);
      expect(
        guarded.where((s) => !s.strong.enabled).map((s) => s.payload),
        unorderedEquals([b.id, course.id, 'checkin_course']),
      );
      expect(guarded.map((s) => s.fireAt), specs.map((s) => s.fireAt));
      final short = a.copyWith(examLeadMinutes: 1);
      final lead = buildReminderAlarmSpecs(
        upcomingSessions: [short],
        settings: settings,
        now: now,
        copy: copy,
      );
      expect(
        applyExamQuietGuard(
          lead,
          examQuietWindows([short]),
        ).single.strong.enabled,
        isFalse,
      );
    },
  );

  test(
    'DDL uses an ordinary notification with no openApp mode or alarm XML',
    () {
      final deadline = Deadline(
        id: 'd',
        subject: 'Lab',
        title: 'Report',
        dueAt: a.endAt,
        leadMinutes: const [30, 120],
        strongReminderEnabled: true,
      );
      final specs = buildDeadlineReminderSpecs(
        deadlines: [deadline],
        notificationIds: const {'d|30': 31, 'd|120': 32},
        now: now,
        text: copy.deadlineText,
        strongSettings: strong,
      );
      final guarded = applyExamQuietGuard(specs, examQuietWindows([a]));
      expect(guarded.first.strong.enabled, isFalse);
      expect(guarded.first.acknowledgementMode, isNull);
      expect(guarded.first.deadlineId, 'd');
      expect(guarded.first.originalFireAt, specs.first.originalFireAt);
      expect(guarded.first.notificationId, 31);
      expect(
        windowsReminderXml(guarded.first),
        isNot(contains('scenario="alarm"')),
      );
      expect(guarded.last, same(specs.last));
      expect(guarded.last.acknowledgementMode, 'openApp');
    },
  );

  test('custom repeats and daily summaries are guarded per occurrence', () {
    final rule = CustomReminderRule(
      id: 'alarm',
      name: 'Class',
      activeFrom: now,
      strength: ReminderStrength.strong,
      sendCount: 2,
      intervalSeconds: 30,
    );
    final custom = planCustomReminders(
      sessions: [course],
      rules: [rule],
      strong: strong,
      now: now,
      states: const [],
    );
    expect(custom, hasLength(2));
    final summaries = buildNextDaySummaryAlarmSpecs(
      allSessions: [a, course],
      settings: settings,
      now: now,
      copy: copy,
    );
    final summary = summaries.firstWhere((s) => s.fireAt.day == start.day);
    final specs = [...custom, summary, summary.asOrdinary()];
    expect(specs.take(3).every((s) => s.strong.enabled), isTrue);
    final guarded = applyExamQuietGuard(specs, examQuietWindows([a]));
    expect(guarded.every((s) => !s.strong.enabled), isTrue);
    expect(guarded.last, same(specs.last));
    expect(guarded.first.ruleId, 'alarm');
    expect(guarded[1].sendIndex, 2);
    expect(guarded.map((s) => s.fireAt), specs.map((s) => s.fireAt));
    expect(applyExamQuietGuard(guarded, examQuietWindows([a])), guarded);
  });
}
