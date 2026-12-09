import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/services/moodle_deadline_client.dart';
import 'package:orbit/services/moodle_deadline_mapper.dart';

final _dueAt = DateTime(2030, 9, 24, 23, 59);

MoodleDeadlineEvent _event({
  String courseName = 'Fixture Course',
  String courseShortName = '',
}) => MoodleDeadlineEvent(
  eventId: 'fixture-3',
  title: 'Submit fixture report',
  courseName: courseName,
  courseShortName: courseShortName,
  dueAt: _dueAt,
  moduleName: 'assign',
  eventType: 'due',
  actionable: true,
);

CourseSession _course({
  String name = 'Fixture Course',
  String code = 'DEMO101',
  String semester = '3009',
  DateTime? startAt,
  DateTime? deletedAt,
  SessionKind kind = SessionKind.course,
}) {
  final start = startAt ?? DateTime(2030, 9, 11, 9);
  final date = DateTime(start.year, start.month, start.day);
  return CourseSession(
    id: CourseSession.buildId(
      date: date,
      courseCode: code,
      startAt: start,
      section: 'A',
    ),
    classType: '',
    room: '',
    date: date,
    weekday: date.weekday,
    courseName: name,
    courseCode: code,
    section: 'A',
    startAt: start,
    endAt: start.add(const Duration(hours: 1)),
    teachers: const [],
    faculty: '',
    semester: semester,
    deletedAt: deletedAt,
    kind: kind,
  );
}

void main() {
  test(
    'creates stable Moodle IDs and retains the title and deadline defaults',
    () {
      final event = _event();
      final first = mapMoodleEventToNewDeadline(event, sessions: []);
      final completedAt = DateTime(2030, 9, 21, 9, 30);
      final completed = mapMoodleEventToNewDeadline(
        event,
        sessions: [],
        completedAt: completedAt,
      );

      expect(kMoodleDeadlineIdPrefix, 'moodle:');
      expect(first.id, 'moodle:fixture-3');
      expect(first.id, moodleDeadlineId(event.eventId));
      expect(completed.id, first.id);
      expect(isMoodleDeadlineId(first.id), isTrue);
      expect(isMoodleDeadlineId('custom:moodle:fixture-3'), isFalse);
      expect(first.title, event.title);
      expect(first.dueAt, _dueAt);
      expect(first.leadMinutes, [1440, 60]);
      expect(first.leadMinutes, kDefaultMoodleDeadlineLeadMinutes);
      expect(first.countsTowardStatistics, isTrue);
      expect(first.courseKey, isNull);
      expect(first.completedAt, isNull);
      expect(first.completed, isFalse);
      expect(completed.completedAt, completedAt);
      expect(completed.completed, isTrue);
    },
  );

  test(
    'code match selects the latest active semester and preserves the exact key',
    () {
      final old = _course(
        name: 'Old Course',
        semester: '3002',
        startAt: DateTime(2030, 2, 3),
      );
      final current = _course(name: 'Current Course', code: 'Demo101');
      final exam = _course(
        semester: '3102',
        startAt: DateTime(2031, 2),
        kind: SessionKind.exam,
      );
      final deleted = _course(
        semester: '3109',
        startAt: DateTime(2031, 9),
        deletedAt: DateTime(2031, 8),
      );
      final exactName = _course(code: 'TEST202B');
      final event = _event(courseShortName: '3009-demo101-A');
      final match = matchMoodleCourse(event, [
        current,
        deleted,
        exam,
        old,
        exactName,
      ]);

      expect(match, (
        courseKey: '3009|Demo101|Current Course',
        subject: 'Current Course',
      ));
      final deadline = mapMoodleEventToNewDeadline(
        event,
        sessions: [old, current],
      );
      expect(deadline.courseKey, match.courseKey);
      expect(deadline.subject, match.subject);
    },
  );

  test(
    'extracts a course code from the full name and accepts a suffix letter',
    () {
      final match = matchMoodleCourse(
        _event(courseName: '[3009] (demo102a) Fixture Course'),
        [_course(code: 'DEMO102A', name: 'Local Course')],
      );

      expect(match, (
        courseKey: '3009|DEMO102A|Local Course',
        subject: 'Local Course',
      ));
    },
  );

  test(
    'normalizes name prefixes, case, and spacing and prefers an exact name',
    () {
      final event = _event(courseName: ' [3009] fIXTURE    Course ');
      final match = matchMoodleCourse(event, [
        _course(name: 'Advanced Fixture Course', code: 'DEMO220'),
        _course(name: 'Fixture Course'),
      ]);

      expect(match, (
        courseKey: '3009|DEMO101|Fixture Course',
        subject: 'Fixture Course',
      ));
    },
  );

  test('only links a substring if it identifies one course, not one class', () {
    final event = _event(courseName: '3009 - Fixture Course');
    final sessions = [
      _course(name: 'Fixture Course Laboratory'),
      _course(
        name: 'Fixture Course Laboratory',
        startAt: DateTime(2030, 9, 18),
      ),
    ];
    expect(matchMoodleCourse(event, sessions), (
      courseKey: '3009|DEMO101|Fixture Course Laboratory',
      subject: 'Fixture Course Laboratory',
    ));
    expect(
      matchMoodleCourse(event, [
        ...sessions,
        _course(code: 'TEST100', name: 'Fixture Course Seminar'),
      ]),
      (courseKey: null, subject: 'Fixture Course'),
    );
  });

  test('returns a clean local subject when no active course matches', () {
    final deleted = _course(deletedAt: DateTime(2030, 9, 10));
    final exam = _course(kind: SessionKind.exam);

    expect(
      matchMoodleCourse(_event(courseName: '3009- Fixture Course '), [
        deleted,
        exam,
      ]),
      (courseKey: null, subject: 'Fixture Course'),
    );
    expect(
      matchMoodleCourse(
        _event(courseName: ' ', courseShortName: ' [3009] Backup Name '),
        [],
      ),
      (courseKey: null, subject: 'Backup Name'),
    );
    expect(matchMoodleCourse(_event(courseName: '   '), []), (
      courseKey: null,
      subject: 'Moodle',
    ));
  });
}
