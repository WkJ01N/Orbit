import 'package:intl/intl.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/deadline_text.dart';
import 'package:orbit/models/reminder_alarm_spec.dart';

List<ReminderAlarmSpec> buildDeadlineReminderSpecs({
  required List<Deadline> deadlines,
  required Map<String, int> notificationIds,
  required DateTime now,
  required DeadlineText text,
  StrongReminderSettings strongSettings = const StrongReminderSettings(),
  Map<String, int> missedFireAtMillis = const {},
}) {
  final result = <ReminderAlarmSpec>[];
  for (final deadline in deadlines) {
    if (deadline.archived ||
        deadline.deleted ||
        deadline.completed ||
        !deadline.dueAt.isAfter(now)) {
      continue;
    }
    // Only replay the latest missed slot that still matches the current due
    // instant. An edited deadline can reuse a notification ID and lead time.
    final replayAt = now.add(const Duration(seconds: 1));
    ReminderAlarmSpec? replay;
    var imminent = false;
    for (final minutes in deadline.leadMinutes.toSet()) {
      if (minutes <= 0 || !deadline.reminderEnabledAt(minutes)) continue;
      final fireAt = deadline.dueAt.subtract(Duration(minutes: minutes));
      final id = notificationIds['${deadline.id}|$minutes'];
      if (id == null) continue;
      final missed = !fireAt.isAfter(now);
      if (missed &&
          (!replayAt.isBefore(deadline.dueAt) ||
              missedFireAtMillis['@deadline|${deadline.id}|$minutes'] !=
                  fireAt.millisecondsSinceEpoch ||
              (replay != null && minutes >= replay.leadMinutes!))) {
        continue;
      }
      final spec = ReminderAlarmSpec(
        alarmId: id,
        notificationId: id,
        title: text.reminderTitle(deadline.subject, deadline.title),
        body: text.reminderBody(
          DateFormat.yMd(
            text.locale.toString(),
          ).add_Hm().format(deadline.dueAt.toLocal()),
        ),
        payload: 'deadline:${deadline.id}',
        localeTag: text.locale.toLanguageTag(),
        fireAt: missed ? replayAt : fireAt,
        originalFireAt: fireAt.toUtc(),
        catchUp: missed,
        deadlineId: deadline.id,
        leadMinutes: minutes,
        acknowledgementMode: deadline.usesStrongReminderAt(minutes)
            ? 'openApp'
            : null,
        strong: strongSettings.copyWith(
          enabled: deadline.usesStrongReminderAt(minutes),
        ),
        acknowledgeLabel: text.pick('Open Orbit', '打开 Orbit', '開啟 Orbit'),
      );
      if (missed) {
        replay = spec;
      } else {
        if (!fireAt.isAfter(replayAt)) imminent = true;
        result.add(spec);
      }
    }
    if (replay != null && !imminent) result.add(replay);
  }
  return result;
}
