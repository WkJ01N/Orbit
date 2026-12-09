import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/services/course_import_identity.dart';
import 'package:orbit/services/moodle_deadline_client.dart';

const kMoodleDeadlineIdPrefix = 'moodle:';
const kDefaultMoodleDeadlineLeadMinutes = [1440, 60];

String moodleDeadlineId(String eventId) => '$kMoodleDeadlineIdPrefix$eventId';

bool isMoodleDeadlineId(String id) => id.startsWith(kMoodleDeadlineIdPrefix);

final _courseCode = RegExp(
  r'(?:^|[^A-Za-z0-9])([A-Za-z]{2,6}\d{3,4}[A-Za-z]?)(?=$|[^A-Za-z0-9])',
);
final _termPrefix = RegExp(
  r'^(?:[\[【]\s*\d{4}\s*[\]】]\s*[-–—_:：]?|\d{4}\s*[-–—_:：])\s*',
);

({String? courseKey, String subject}) matchMoodleCourse(
  MoodleDeadlineEvent event,
  List<CourseSession> sessions,
) {
  final courseName = _cleanCourseName(event.courseName);
  final shortName = _cleanCourseName(event.courseShortName);
  final active = sessions.where(
    (session) => !session.isExam && session.deletedAt == null,
  );
  final codes = {
    for (final name in [event.courseShortName, event.courseName])
      for (final match in _courseCode.allMatches(name)) match[1]!.toUpperCase(),
  };
  if (codes.isNotEmpty) {
    final match = _mostRecent(
      active.where(
        (session) => codes.contains(session.courseCode.trim().toUpperCase()),
      ),
    );
    if (match != null) return _linkedCourse(match);
  }

  final names = {
    normalizeImportIdentity(courseName),
    normalizeImportIdentity(shortName),
  }..remove('');
  if (names.isNotEmpty) {
    final exact = <CourseSession>[];
    final partial = <String, CourseSession>{};
    for (final session in active) {
      final name = normalizeImportIdentity(
        _cleanCourseName(session.courseName),
      );
      if (name.isEmpty) continue;
      if (names.contains(name)) {
        exact.add(session);
      } else if (names.any(
        (candidate) => candidate.contains(name) || name.contains(candidate),
      )) {
        // Multiple classes for the same course still represent one possible match.
        partial.putIfAbsent(_courseKey(session), () => session);
      }
    }
    final match =
        _mostRecent(exact) ??
        (partial.length == 1 ? partial.values.single : null);
    if (match != null) return _linkedCourse(match);
  }

  return (
    courseKey: null,
    subject: courseName.isNotEmpty
        ? courseName
        : shortName.isNotEmpty
        ? shortName
        : 'Moodle',
  );
}

Deadline mapMoodleEventToNewDeadline(
  MoodleDeadlineEvent event, {
  required List<CourseSession> sessions,
  DateTime? completedAt,
  bool shiftMidnightDeadlines = false,
}) {
  final course = matchMoodleCourse(event, sessions);
  final localDueAt = event.dueAt.toLocal();
  final dueAt =
      shiftMidnightDeadlines && localDueAt.hour == 0 && localDueAt.minute == 0
      ? localDueAt.subtract(const Duration(minutes: 1))
      : event.dueAt;
  return Deadline(
    id: moodleDeadlineId(event.eventId),
    subject: course.subject,
    title: event.title,
    dueAt: dueAt,
    leadMinutes: kDefaultMoodleDeadlineLeadMinutes,
    courseKey: course.courseKey,
    completedAt: completedAt,
    countsTowardStatistics: true,
  );
}

String _cleanCourseName(String value) =>
    value.trim().replaceFirst(_termPrefix, '').trim();

String _courseKey(CourseSession session) =>
    '${session.semester}|${session.courseCode}|${session.courseName}';

({String courseKey, String subject}) _linkedCourse(CourseSession session) =>
    (courseKey: _courseKey(session), subject: session.courseName);

CourseSession? _mostRecent(Iterable<CourseSession> sessions) {
  CourseSession? latest;
  for (final session in sessions) {
    if (latest == null || session.startAt.isAfter(latest.startAt)) {
      latest = session;
    }
  }
  return latest;
}
