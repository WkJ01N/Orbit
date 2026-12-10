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

/// Builds Android AlarmManager specs for class-lead and check-in reminders.
List<ReminderAlarmSpec> buildReminderAlarmSpecs({
  required List<CourseSession> upcomingSessions,
  required ReminderSettings settings,
  required DateTime now,
  required NotificationCopy copy,
  List<CourseSession>? allSessions,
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
      if (!reminderAt.isAfter(now)) {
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
      if (!session.startAt.isAfter(now)) {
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
  return buildNextDaySummarySlots(
        allSessions: allSessions
            .where((s) => !s.archived && s.deletedAt == null)
            .toList(),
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
            summarySessions: allSessions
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
