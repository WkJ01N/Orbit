import 'dart:math' as math;

import '../models/course_session.dart';
import '../models/wemust_attendance.dart';
import '../models/wemust_sync.dart';
import 'exam_quiet_guard.dart';

const checkInStrongDurationSeconds = 30;

enum CheckInAlertLevel { none, notification, strong }

class CheckInAlertDecision {
  const CheckInAlertDecision(this.level, this.rollNumber, this.remainingMs);
  final CheckInAlertLevel level;
  final int rollNumber;
  final int? remainingMs;

  bool get isSubsequentRollCall => rollNumber >= 2;
  bool get shouldAlert => level != CheckInAlertLevel.none;
}

/// [seenIds] is ordered by first observation within this lesson. In particular
/// an early first observation is evidence even when it did not trigger a toast.
CheckInAlertDecision evaluateCheckInAlert({
  required WemustSignRecord record,
  required int nowMillis,
  int? recordReceivedAtMillis,
  WemustLessonAttendanceSummary? summary,
  List<String> seenIds = const [],
  Set<String> alertedIds = const {},
  WemustSyncSettings settings = const WemustSyncSettings(),
  List<ExamQuietWindow> examWindows = const [],
}) {
  final serverNow = record.currTimestamp > 0
      ? record.currTimestamp + nowMillis - (recordReceivedAtMillis ?? nowMillis)
      : nowMillis;
  if (!record.isActiveAt(serverNow)) {
    return const CheckInAlertDecision(CheckInAlertLevel.none, 0, null);
  }
  final id = record.id!.trim();
  final index = seenIds.indexOf(id);
  final completed = summary?.completedCount ?? 0;
  final previous =
      summary?.teacherResign == true || summary?.zoomLoginTime != null;
  final number = [
    (index < 0 ? seenIds.length : index) + 1,
    completed + 1,
    if (previous) 2,
    summary?.entries.length ?? 0,
  ].reduce(math.max);
  final remaining = record.signEndTimestamp > 0
      ? record.signEndTimestamp - serverNow
      : null;
  final subsequent = number >= 2;
  final due =
      settings.checkInAlertsEnabled &&
      !alertedIds.contains(id) &&
      (subsequent || remaining == null || remaining <= 300000);
  final requestedStrong = subsequent
      ? settings.strongAlertSubsequentCheckIn
      : settings.strongAlertFirstCheckIn;
  final strong =
      requestedStrong &&
      !conflictsWithExam(
        examWindows,
        fireAtMillis: nowMillis,
        durationSeconds: checkInStrongDurationSeconds,
      );
  return CheckInAlertDecision(
    !due
        ? CheckInAlertLevel.none
        : strong
        ? CheckInAlertLevel.strong
        : CheckInAlertLevel.notification,
    number,
    remaining,
  );
}

class AttendanceWindow {
  const AttendanceWindow(this.start, this.end);
  final DateTime start;
  final DateTime end;

  bool contains(DateTime now) => !now.isBefore(start) && now.isBefore(end);
  Map<String, int> toJson() => {
    'start': start.millisecondsSinceEpoch,
    'end': end.millisecondsSinceEpoch,
  };
}

List<AttendanceWindow> attendanceWindows(
  Iterable<CourseSession> sessions, {
  required DateTime now,
}) {
  final lessons =
      sessions
          .where(
            (s) =>
                !s.isExam &&
                s.deletedAt == null &&
                s.endAt.isAfter(now) &&
                s.endAt.isAfter(s.startAt),
          )
          .toList()
        ..sort((a, b) => a.startAt.compareTo(b.startAt));
  final windows = <AttendanceWindow>[];
  for (final lesson in lessons) {
    if (windows.isEmpty || lesson.startAt.isAfter(windows.last.end)) {
      windows.add(AttendanceWindow(lesson.startAt, lesson.endAt));
    } else if (lesson.endAt.isAfter(windows.last.end)) {
      windows.last = AttendanceWindow(windows.last.start, lesson.endAt);
    }
  }
  return windows;
}
