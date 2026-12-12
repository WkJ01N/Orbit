import 'package:orbit/models/v162_text.dart';
import 'package:orbit/core/formatters/date_time_formatters.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/notification_copy.dart';
import 'package:orbit/models/reminder_alarm_spec.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/services/class_notification_builder.dart';
import 'package:orbit/services/next_day_summary_builder.dart';
import 'package:orbit/services/reminder_id_ranges.dart';
import 'package:orbit/services/strong_reminder_resolver.dart';
import 'package:orbit/models/custom_reminder_rule.dart';

bool isPendingCourseCandidate(ReminderAlarmSpec spec, DateTime plannedAt) =>
    spec.alarmId >= classLeadAlarmBase &&
    spec.alarmId < checkInAlarmLimit &&
    !spec.fireAt.isAfter(plannedAt);

/// Preserve the local anchor separately from the elapsed offset. Moving to
/// another time zone can put a DST transition between the two instants.
Map<String, Object?> Function(ReminderAlarmSpec) reminderTimeMetadata({
  required ReminderSettings settings,
  required List<CourseSession> sessions,
  required Map<String, String> sessionAliases,
  DateTime? plannedAt,
}) {
  final rules = {for (final r in settings.customRules) r.id: r};
  final byIdentity = {
    if (rules.isNotEmpty)
      for (final s in sessions) sessionAliases[s.id] ?? s.id: s,
  };
  // Normalize calendar overflow without the device's DST gap shifting the
  // requested wall hour. The native receiver resolves it in its current zone.
  String wallTime(DateTime day, int dayOffset, int seconds) => DateTime.utc(
    day.year,
    day.month,
    day.day + dayOffset,
    0,
    0,
    seconds,
  ).toIso8601String().replaceFirst('Z', '');

  return (spec) {
    if (plannedAt != null && isPendingCourseCandidate(spec, plannedAt)) {
      return const {'recoverIfPending': true};
    }
    if (spec.alarmId >= nextDaySummaryAlarmBase &&
        spec.alarmId < nextDaySummaryAlarmLimit) {
      return {
        'wallTime': wallTime(
          spec.fireAt,
          0,
          settings.nextDaySummaryHour * 3600 +
              settings.nextDaySummaryMinute * 60,
        ),
        'elapsedSeconds': 0,
      };
    }
    final rule = rules[spec.ruleId];
    final session = byIdentity[spec.sessionId];
    if (rule == null || session == null) return const {};
    final basis = rule.basis;
    return {
      'wallTime': switch (basis) {
        ReminderTimeBasis.start => session.startAt.toIso8601String(),
        ReminderTimeBasis.end => session.endAt.toIso8601String(),
        ReminderTimeBasis.date => wallTime(
          session.date,
          rule.dayOffset,
          rule.secondOfDay,
        ),
      },
      'elapsedSeconds':
          (spec.sendIndex - 1) * rule.intervalSeconds +
          (basis == ReminderTimeBasis.date ? 0 : rule.offsetSeconds),
    };
  };
}

/// Builds Android AlarmManager specs for class-lead and check-in reminders.
List<ReminderAlarmSpec> buildReminderAlarmSpecs({
  required List<CourseSession> upcomingSessions,
  required ReminderSettings settings,
  required DateTime now,
  required NotificationCopy copy,
  List<CourseSession>? allSessions,
  Duration pendingGrace = Duration.zero,
  List<PeriodTimePlan> periodPlans = const [],
  Map<String, String> sessionAliases = const {},
  Map<String, List<String>> seriesMemberships = const {},
}) {
  final specs = <ReminderAlarmSpec>[];
  var classLeadId = classLeadAlarmBase;
  var checkInId = checkInAlarmBase;
  final locale = copy.deadlineText.locale;
  final examLabel = V162Text(locale).exam;
  final labelSeparator = locale.languageCode == 'zh' ? '：' : ': ';

  // Android can verify whether a just-due alarm is still awaiting delivery
  // before replacing the plan. Other platforms only schedule future alarms.
  bool eligible(DateTime at, DateTime expires) =>
      at.isAfter(now) ||
      (expires.isAfter(now) && now.difference(at) < pendingGrace);

  {
    for (final session in upcomingSessions.where(
      (s) =>
          s.deletedAt == null &&
          !s.archived &&
          (s.isExam ? s.examReminderEnabled : settings.enabled),
    )) {
      final lead = session.isExam
          ? session.examLeadMinutes
          : settings.leadMinutes;
      final reminderAt = session.startAt.subtract(Duration(minutes: lead));
      if (!eligible(reminderAt, session.startAt)) {
        continue;
      }

      final id = classLeadId++;
      final text = buildClassLeadNotificationText(
        session: session,
        settings: settings,
        copy: copy,
        leadMinutes: lead,
      );
      specs.add(
        ReminderAlarmSpec(
          alarmId: id,
          notificationId: id,
          title: session.isExam
              ? '$examLabel$labelSeparator${session.courseName}'
              : text.title,
          body: text.body,
          courseName: session.courseName,
          courseStartAt: session.startAt,
          courseEndAt: session.endAt,
          payload: session.id,
          fireAt: reminderAt,
          leadMinutes: lead,
          strong: resolveStrongReminder(
            global: settings.strong,
            type: StrongReminderType.classLead,
            session: session,
            dailySessions: allSessions ?? upcomingSessions,
            periodPlans: periodPlans,
            aliases: sessionAliases,
            memberships: seriesMemberships,
          ),
          localeTag: copy.deadlineText.locale.toLanguageTag(),
          stopLabel: copy.stopLabel,
          bigText: session.isExam
              ? "${session.courseName}\n${formatIsoDate(session.date)} ${formatTimeHm(session.startAt)}–${formatTimeHm(session.endAt)}\n${session.room}"
              : text.bigText,
        ),
      );
      if (classLeadId >= checkInAlarmBase) {
        break;
      }
    }
  }

  if (settings.checkInReminderEnabled) {
    for (final session in upcomingSessions.where(
      (s) => !s.isExam && s.deletedAt == null && !s.archived,
    )) {
      if (!eligible(session.startAt, session.endAt)) {
        continue;
      }

      final id = checkInId++;
      final text = buildCheckInNotificationText(
        session: session,
        settings: settings,
        copy: copy,
      );
      specs.add(
        ReminderAlarmSpec(
          alarmId: id,
          notificationId: id,
          title: text.title,
          body: text.body,
          courseName: session.courseName,
          courseStartAt: session.startAt,
          courseEndAt: session.endAt,
          payload: 'checkin_${session.id}',
          fireAt: session.startAt,
          strong: resolveStrongReminder(
            global: settings.strong,
            type: StrongReminderType.checkIn,
            session: session,
            dailySessions: allSessions ?? upcomingSessions,
            periodPlans: periodPlans,
            aliases: sessionAliases,
            memberships: seriesMemberships,
          ),
          localeTag: copy.deadlineText.locale.toLanguageTag(),
          stopLabel: copy.stopLabel,
        ),
      );
      if (checkInId >= checkInAlarmLimit) {
        break;
      }
    }
  }

  return specs;
}

/// Builds Android AlarmManager specs for next-day summary notifications.
List<ReminderAlarmSpec> buildNextDaySummaryAlarmSpecs({
  required List<CourseSession> allSessions,
  required ReminderSettings settings,
  required DateTime now,
  required NotificationCopy copy,
  Map<String, String> sessionAliases = const {},
  Map<String, List<String>> seriesMemberships = const {},
}) {
  final activeSessions = allSessions
      .where((s) => !s.archived && s.deletedAt == null)
      .toList();
  return buildNextDaySummarySlots(
        allSessions: activeSessions,
        settings: settings,
        now: now,
        copy: copy,
      )
      .map(
        (slot) => ReminderAlarmSpec(
          alarmId: slot.notificationId,
          notificationId: slot.notificationId,
          title: slot.title,
          body: slot.body,
          payload: slot.payload,
          fireAt: slot.fireAt,
          strong: resolveStrongReminder(
            global: settings.strong,
            type: StrongReminderType.summary,
            summarySessions: activeSessions
                .where(
                  (s) =>
                      s.date.year == slot.targetDay.year &&
                      s.date.month == slot.targetDay.month &&
                      s.date.day == slot.targetDay.day,
                )
                .toList(),
            aliases: sessionAliases,
            memberships: seriesMemberships,
          ),
          localeTag: copy.deadlineText.locale.toLanguageTag(),
          stopLabel: copy.stopLabel,
        ),
      )
      .toList();
}
