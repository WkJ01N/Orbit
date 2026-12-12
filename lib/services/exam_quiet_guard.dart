import '../models/course_session.dart';
import '../models/custom_reminder_rule.dart';
import '../models/reminder_alarm_spec.dart';

/// Closed intervals, shared with the native workers as epoch milliseconds.
class ExamQuietWindow {
  const ExamQuietWindow(this.startAtMillis, this.endAtMillis);

  final int startAtMillis;
  final int endAtMillis;

  Map<String, int> toJson() => {
    'startAtMillis': startAtMillis,
    'endAtMillis': endAtMillis,
  };
}

List<ExamQuietWindow> examQuietWindows(Iterable<CourseSession> sessions) {
  const buffer = Duration(minutes: 5);
  return [
    for (final exam in sessions)
      if (exam.isExam && !exam.archived && exam.deletedAt == null)
        ExamQuietWindow(
          exam.startAt.millisecondsSinceEpoch,
          exam.endAt.add(buffer).millisecondsSinceEpoch,
        ),
  ];
}

bool conflictsWithExam(
  Iterable<ExamQuietWindow> windows, {
  required int fireAtMillis,
  required int durationSeconds,
}) {
  final duration = StrongReminderTiming.duration.normalize(durationSeconds);
  final last = fireAtMillis + (duration * 3 + 30) * 1000;
  return windows.any(
    (w) => fireAtMillis <= w.endAtMillis && last >= w.startAtMillis,
  );
}

List<ReminderAlarmSpec> applyExamQuietGuard(
  Iterable<ReminderAlarmSpec> specs,
  List<ExamQuietWindow> windows,
) => [
  for (final spec in specs)
    if (spec.payload != 'test_strong_reminder' &&
        (spec.strong.enabled || spec.acknowledgementMode == 'openApp') &&
        conflictsWithExam(
          windows,
          fireAtMillis: spec.fireAt.millisecondsSinceEpoch,
          durationSeconds: spec.strong.durationSeconds,
        ))
      spec.asOrdinary()
    else
      spec,
];
