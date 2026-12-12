import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/l10n/app_localizations_en.dart';
import 'package:orbit/models/course_operation.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/notification_copy.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/services/course_color_utils.dart';
import 'package:orbit/services/reminder_alarm_planner.dart';
import 'package:orbit/services/schedule_backup_service.dart';
import 'package:orbit/services/wemust_lesson_mapper.dart';
import 'package:orbit/services/xlsx_exporter.dart';
import 'package:orbit/services/xlsx_parser.dart';

const _exam = <String, dynamic>{
  'examId': 42,
  'examType': 'MIDTERM_EXAM',
  'termCode': 2609,
  'examDate': '2026-10-12',
  'examStartTime': '09:30',
  'examEndTime': '11:00:00',
  'course': {
    'courseName': '计算机科学',
    'courseEnName': 'Computer Science',
    'courseCode': 'CS101',
  },
  'classdata': {'code': 'A'},
  'roomCode': 'R101',
  'classroomCode': 'R102',
  'seatNo': 'A12',
  'type': 'OPEN_BOOK',
  'useToolList': ['CALC', 'ANSWER_BOOK', 'DICTIONARY', 'COMPUTER'],
  'otherRequirement': 'Bring ID',
  'teacherList': [
    {'teacherName': '林老师', 'teacherEnName': 'Dr Lin'},
  ],
};

CourseSession _map(
  Map<String, dynamic> row, {
  bool english = false,
  List<CourseSession> courses = const [],
}) => mapWemustExamsToSessions(
  [row],
  termCode: '2609',
  preferEnglish: english,
  courseSessions: courses,
).single;

void main() {
  test(
    'canonicalizes historical dates, clocks and nested codes before deduplication',
    () {
      final date = DateTime(2026, 10, 12);
      final start = DateTime(2026, 10, 12, 9, 30);
      final end = DateTime(2026, 10, 12, 11);
      final rows = [
        {
          ..._exam,
          'examId': null,
          'termCode': null,
          'classdata': {'code': 'A', 'termCode': 2609},
          'examDate': '2026/10/12',
          'examStartTime': '9:30',
        },
        {
          ..._exam,
          'examId': null,
          'termCode': null,
          'course': {'termCode': '2609', 'courseCode': 'CS101'},
          'examDate': '2026-10-12T00:00:00+08:00',
          'examStartTime': start.toIso8601String(),
          'examEndTime': end.toIso8601String(),
        },
        {
          ..._exam,
          'examId': null,
          'examDate': date.millisecondsSinceEpoch ~/ 1000,
          'examStartTime': start.millisecondsSinceEpoch,
          'examEndTime': end.millisecondsSinceEpoch ~/ 1000,
        },
        {
          ..._exam,
          'examId': null,
          'examDate': null,
          'examStartTime': null,
          'examEndTime': null,
          'lessonDate': '2026/10/12',
          'lessonStartTime': '09:30:00',
          'endTime': '11:00',
        },
      ];
      for (final row in rows) {
        expect(wemustRowTermCode(row), '2609');
        final exam = _map(row);
        expect((exam.date, exam.startAt, exam.endAt), (date, start, end));
        expect(exam.id, 'wemust_exam:2026-10-12|CS101|A|09:30|MIDTERM_EXAM');
      }
      final exams = mapWemustExamsToSessions(
        [
          {
            ...rows.first,
            'id': 99,
            'classdata': {'termCode': '2702'},
          },
          ...rows,
        ],
        termCode: '2609',
        preferEnglish: true,
      );
      expect(exams, hasLength(1));
    },
  );

  test('exam teachers are trimmed and unique in source order', () {
    final row = {
      ..._exam,
      'teacherList': [
        {'teacherName': ' 林老师 ', 'teacherEnName': ' Dr Lin '},
        {'teacherName': '陈老师', 'teacherEnName': 'Dr Chan'},
        {'teacherName': '林老师', 'teacherEnName': 'Dr Lin'},
      ],
    };
    expect(_map(row).teachers, ['林老师', '陈老师']);
    expect(_map(row, english: true).teachers, ['Dr Lin', 'Dr Chan']);
    expect(
      _map({
        ..._exam,
        'teacherList': [],
        'teacherName': ' 林老师，陈老师、林老师',
      }).teachers,
      ['林老师', '陈老师'],
    );
  });

  test('maps localized exam details and default strong reminders', () {
    final exam = _map(_exam);
    expect(exam.id, 'wemust_exam:42');
    expect(exam.kind, SessionKind.exam);
    expect(exam.classType, '期中考试');
    expect(exam.date, DateTime(2026, 10, 12));
    expect(exam.weekday, DateTime.monday);
    expect(exam.startAt, DateTime(2026, 10, 12, 9, 30));
    expect(exam.endAt, DateTime(2026, 10, 12, 11));
    expect(exam.courseCode, 'CS101');
    expect(exam.courseName, '计算机科学');
    expect(exam.section, 'A');
    expect(exam.room, 'R101');
    expect(exam.teachers, ['林老师']);
    expect(exam.sourceFile, 'wemust:2609');
    expect(exam.examReminderEnabled, isTrue);
    expect(exam.examStrongReminder, isTrue);
    expect(exam.examLeadMinutes, 30);
    expect(
      exam.note,
      contains('座位号：A12\n考试形式：开卷\n允许工具：计算器、答题本、词典、电脑\n其他要求：Bring ID'),
    );

    final english = _map({..._exam, 'type': 'CLOSED_BOOK'}, english: true);
    expect(english.classType, 'Midterm');
    expect(english.courseName, 'Computer Science');
    expect(english.teachers, ['Dr Lin']);
    expect(
      english.note,
      contains(
        'Seat number: A12\nFormat: Closed book\n'
        'Allowed tools: Calculator, Answer booklet, Dictionary, Computer\n'
        'Other requirements: Bring ID',
      ),
    );
  });

  test('plans a strong exam reminder without a class or check-in alarm', () {
    final exam = _map(_exam);
    final specs = buildReminderAlarmSpecs(
      upcomingSessions: [exam],
      settings: const ReminderSettings(
        enabled: false,
        checkInReminderEnabled: true,
      ),
      now: DateTime(2026, 10, 12, 8),
      copy: NotificationCopy.fromL10n(AppLocalizationsEn()),
    );
    expect(specs.single.payload, exam.id);
    expect(specs.single.strong.enabled, isTrue);
    expect(specs.single.fireAt, DateTime(2026, 10, 12, 9));
  });

  test('keeps the fallback ID independent of language, seat and room', () {
    final row = {
      ..._exam,
      'examId': null,
      'examType': null,
      'type': 'FINAL_EXAM',
      'roomCode': '',
      'seatNo': null,
      'useToolList': [],
      'otherRequirement': ' NONE ',
    };
    final exam = _map(row);
    expect(exam.id, 'wemust_exam:2026-10-12|CS101|A|09:30|FINAL_EXAM');
    expect(exam.room, 'R102');
    expect(exam.classType, '期末考试');
    expect(exam.note, isNull);
    final changed = _map({
      ...row,
      'roomCode': 'R200',
      'seatNo': 8,
      'otherRequirement': '无',
      'examStartTime': '09:30:00',
    }, english: true);
    expect(changed.id, exam.id);
    expect(changed.note, contains('Seat number: 8'));
    expect(changed.note, isNot(contains('无')));
    expect(changed.classType, 'Final');
    expect(_map({...row, 'type': 'MAKEUP_EXAM'}).classType, '补考');
    expect(
      _map({...row, 'type': 'MAKEUP_EXAM'}, english: true).classType,
      'Makeup',
    );
    expect(_map({...row, 'type': 'CLOSED_BOOK'}).classType, '考试');
    expect(_map({...row, 'type': 'CLOSED_BOOK'}).note, contains('考试形式：闭卷'));
    expect(_map({...row, 'type': null}, english: true).classType, 'Exam');
  });

  test('links only unambiguous course series and shares their appearance', () {
    final courses = mapWemustLessonsToSessions(
      [
        for (final (section, day) in [('A', '08'), ('A', '15'), ('B', '10')])
          {
            'lessonDate': '2026-09-$day',
            'lessonStartTime': '08:30',
            'lessonEndTime': '09:45',
            'courseCode': 'CS101',
            'classCode': section,
            'courseName': 'CS',
          },
      ],
      termCode: '2609',
      preferEnglish: false,
    );
    final exam = _map(_exam, courses: courses);
    expect(
      exam.linkedCourseKey,
      CourseSeriesKey.fromSession(courses.first).value,
    );
    expect(courseColorKey(exam), courseColorKey(courses.first));
    expect(
      automaticCourseColorKey(exam),
      automaticCourseColorKey(courses.first),
    );
    expect(
      CourseSeriesKey.fromSession(exam),
      isNot(CourseSeriesKey.fromSession(courses.first)),
    );
    final noSection = {
      ..._exam,
      'course': null,
      'classdata': {'courseCode': 'cs101'},
    };
    expect(_map(noSection, courses: courses).linkedCourseKey, isNull);
    final unique = _map(noSection, courses: courses.take(2).toList());
    expect(unique.linkedCourseKey, exam.linkedCourseKey);
    expect(unique.courseName, 'CS');
    expect(unique.section, 'A');
    expect(courseColorKey(unique), courseColorKey(courses.first));
  });

  test(
    'ignores cancellations and duplicates, reports invalid active times',
    () {
      var malformed = 0;
      final exams = mapWemustExamsToSessions(
        [
          {'status': 'cancelled'},
          {'status': 'DELETE'},
          {..._exam, 'examDate': '2026-09-31'},
          {..._exam, 'examStartTime': '25:00'},
          {..._exam, 'examEndTime': '09:00'},
          _exam,
          {..._exam, 'id': '42', 'roomCode': 'Duplicate'},
        ],
        termCode: '2609',
        preferEnglish: false,
        onMalformedExam: () => malformed++,
      );
      expect(malformed, 3);
      expect(exams.single.room, 'R101');
    },
  );

  test('removes only the official block and preserves a handwritten note', () {
    final official = _map(_exam).note!;
    expect(official, isNot(contains('WeMUST')));
    expect(mergeWemustExamNote(official, null), isNull);
    final mixed = mergeWemustExamNote('Bring pens', official)!;
    expect(mergeWemustExamNote(mixed, official), mixed);
    expect(mergeWemustExamNote(mixed, null), 'Bring pens');
    expect(
      mergeWemustExamNote('My [WeMUST] note', official),
      endsWith('My [WeMUST] note'),
    );
  });

  test(
    'legacy blocks migrate once, then only consecutive official lines change',
    () {
      const old =
          'Before\r\n[WeMUST]\r\n座位号：A12\r\n考试形式：开卷\r\n[/WeMUST]\r\nAfter\r\nBring ID';
      expect(
        visibleExamNote(old),
        'Before\r\n座位号：A12\r\n考试形式：开卷\r\nAfter\r\nBring ID',
      );
      final updated = mergeWemustExamNote(
        old,
        'Seat number: B16\nFormat: Closed book\nAllowed tools: Calculator\nOther requirements: ID',
      );
      expect(updated, isNot(contains('WeMUST')));
      expect(updated, isNot(contains('A12')));
      expect(
        mergeWemustExamNote(updated, '座位號：C20\n考試形式：閉卷'),
        'Before\r\n座位號：C20\n考試形式：閉卷\r\nAfter\r\nBring ID',
      );
      expect(mergeWemustExamNote(updated, null), 'Before\r\nAfter\r\nBring ID');
      expect(mergeWemustExamNote(old, null), 'Before\r\nAfter\r\nBring ID');
      expect(
        mergeWemustExamNote('Check Seat number: A12\nBring pens', null),
        'Check Seat number: A12\nBring pens',
      );
      expect(mergeWemustExamNote('Bring ID\n\n座位号：A12', ''), 'Bring ID');
      expect(mergeWemustExamNote('Seat number: B16', null), isNull);
      final multiline = _map({
        ..._exam,
        'otherRequirement': 'Bring ID\nand pens',
      }).note;
      expect(mergeWemustExamNote(multiline, null), isNull);
    },
  );

  test('WeMUST IDs round-trip through JSON backups and Excel', () {
    final exam = _map(_exam);
    final backup = ScheduleBackupService();
    final restored = backup.decodeFromJson(backup.encodeToJson([exam])).single;
    expect(restored.toMap(), exam.toMap());
    final imported = XlsxParser()
        .parseBytes(XlsxExporter().exportBytes([exam]), sourceFile: 'exam.xlsx')
        .single;
    expect(imported.id, exam.id);
    expect(imported.isExam, isTrue);
    expect(imported.sourceFile, 'exam.xlsx');
  });
}
