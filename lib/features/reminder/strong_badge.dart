import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/wake_text.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/import_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/services/custom_reminder_planner.dart';
import 'package:orbit/services/exam_quiet_guard.dart';
import 'package:orbit/services/strong_reminder_resolver.dart';

final strongCourseIdsProvider = FutureProvider<Set<String>>((ref) async {
  final settings = await ref.watch(effectiveReminderSettingsProvider.future);
  final sessions = await ref.watch(sessionsProvider.future);
  if (!sessions.any(
        (s) => s.isExam && s.examReminderEnabled && s.examStrongReminder,
      ) &&
      !settings.strong.enabled &&
      !settings.customRules.any(
        (r) => r.enabled && r.strength == ReminderStrength.strong,
      )) {
    return {};
  }
  final configuration = await ref.watch(importConfigurationProvider.future);
  final database = ref.read(appDatabaseProvider);
  final aliases = await database.reminderSessionAliases();
  final memberships = await database.reminderSeriesMemberships();
  final states = await database.reminderDeliveryStates();
  final result = <String>{};
  final examWindows = examQuietWindows(sessions);
  for (final session in sessions.where(
    (s) => !s.archived && s.deletedAt == null,
  )) {
    for (final type in [
      if (settings.enabled || session.isExam) StrongReminderType.classLead,
      if (!session.isExam && settings.checkInReminderEnabled)
        StrongReminderType.checkIn,
    ]) {
      final strong = resolveStrongReminder(
        global: settings.strong,
        type: type,
        session: session,
        dailySessions: sessions,
        periodPlans: configuration.periodTimes,
        aliases: aliases,
        memberships: memberships,
      );
      final lead = session.isExam
          ? session.examLeadMinutes
          : settings.leadMinutes;
      final fireAt = type == StrongReminderType.classLead
          ? session.startAt.subtract(Duration(minutes: lead))
          : session.startAt;
      if (strong.enabled &&
          !conflictsWithExam(
            examWindows,
            fireAtMillis: fireAt.millisecondsSinceEpoch,
            durationSeconds: strong.durationSeconds,
          )) {
        result.add(session.id);
      }
    }
  }
  final custom = planCustomReminders(
    sessions: sessions,
    rules: settings.customRules,
    strong: settings.strong,
    now: DateTime.now(),
    states: states,
    periodPlans: configuration.periodTimes,
    sessionAliases: aliases,
    seriesMemberships: memberships,
  );
  for (final spec in applyExamQuietGuard(custom, examWindows)) {
    if (spec.strong.enabled) {
      for (final session in sessions) {
        if ((aliases[session.id] ?? session.id) == spec.sessionId) {
          result.add(session.id);
        }
      }
    }
  }
  return result;
});

class StrongCourseBadge extends ConsumerWidget {
  const StrongCourseBadge({
    super.key,
    required this.session,
    this.compact = false,
    this.color,
    this.layout,
  });
  final CourseSession session;
  final bool compact;
  final Color? color;
  final Widget Function(IconData icon, String label)? layout;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!(ref
            .watch(strongCourseIdsProvider)
            .valueOrNull
            ?.contains(session.id) ??
        false)) {
      return const SizedBox.shrink();
    }
    final label = WakeText(Localizations.localeOf(context)).strong;
    const icon = Icons.notifications_active_outlined;
    return Semantics(
      label: label,
      child: Tooltip(
        message: '$label：${WakeText.of(context).guide}',
        triggerMode: TooltipTriggerMode.tap,
        child:
            layout?.call(icon, label) ??
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: color),
                if (!compact) ...[
                  const SizedBox(width: 4),
                  Text(label, style: Theme.of(context).textTheme.labelSmall),
                ],
              ],
            ),
      ),
    );
  }
}
