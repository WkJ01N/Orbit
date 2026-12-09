import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/services/course_import_identity.dart';
import 'package:orbit/services/wemust_lesson_mapper.dart';

const _lesson = <String, dynamic>{
  'id': 1,
  'status': 'ACTIVE',
  'lessonDate': '2030-09-11',
  'lessonStartTime': '09:05:15',
  'lessonEndTime': '10:30',
  'courseCode': ' DEMO101 ',
  'classCode': ' A1 ',
  'courseName': ' 測試課程 ',
  'courseEnName': ' Sample Course ',
  'classroomCode': ' R100 ',
  'roomChnDesc': '測試教室',
  'roomEngDesc': 'Sample Classroom',
  'lessonTeacherVOList': [
    {'name': '甲老師', 'teacherEnName': ' Instructor A '},
    {'name': '甲老師', 'teacherEnName': 'Instructor A'},
    {'name': '乙老師', 'enName': 'Instructor B'},
    {'name': '丙老師'},
  ],
  'teacherName': '備用老師',
  'teacherEnName': 'Fallback Instructor',
  'facultyName': '測試學院',
  'facultyEnName': 'Sample Faculty',
  'facultyCode': 'TEST',
  'termCode': '3009',
  'studentOnline': 'ONLINE',
};

void main() {
  test('maps dates, course fields, and localized teacher names', () {
    final chinese = mapWemustLessonsToSessions(
      [_lesson],
      termCode: '3002',
      preferEnglish: false,
    ).single;
    final english = mapWemustLessonsToSessions(
      [_lesson],
      termCode: '3002',
      preferEnglish: true,
    ).single;

    expect(chinese.date, DateTime(2030, 9, 11));
    expect(chinese.weekday, DateTime.wednesday);
    expect(chinese.startAt, DateTime(2030, 9, 11, 9, 5, 15));
    expect(chinese.endAt, DateTime(2030, 9, 11, 10, 30));
    expect(chinese.courseCode, 'DEMO101');
    expect(chinese.section, 'A1');
    expect(chinese.classType, 'ONLINE');
    expect(chinese.room, 'R100');
    expect(chinese.courseName, '測試課程');
    expect(chinese.faculty, '測試學院');
    expect(chinese.teachers, ['甲老師', '乙老師', '丙老師']);
    expect(english.courseName, 'Sample Course');
    expect(english.faculty, 'Sample Faculty');
    expect(english.teachers, ['Instructor A', 'Instructor B', '丙老師']);

    expect(chinese.semester, '3009');
    expect(chinese.sourceFile, 'wemust:3009');
    expect(chinese.sourceFile, wemustSourceForTerm(chinese.semester));
    expect(isWemustSource(chinese.sourceFile), isTrue);
    expect(isWemustSource('classes.xlsx'), isFalse);
    expect(isWemustSource(null), isFalse);
    expect(chinese.id, '2030-09-11|DEMO101|A1|09:05');
    expect(
      chinese.id,
      CourseSession.buildId(
        date: chinese.date,
        courseCode: chinese.courseCode,
        startAt: chinese.startAt,
        section: chinese.section,
      ),
    );
    expect(english.id, chinese.id);
  });

  test('falls back to alternate names, room descriptions, and import code', () {
    final chineseLesson = {
      ..._lesson,
      'courseName': ' ',
      'classroomCode': null,
      'lessonTeacherVOList': [
        null,
        {'name': ' '},
      ],
      'teacherName': '甲老師，乙老師、甲老師, 丙老師',
      'facultyName': ' ',
      'termCode': '',
      'courseCode': ' ',
    };
    final englishLesson = {
      ..._lesson,
      'courseEnName': null,
      'classroomCode': '',
      'lessonTeacherVOList': [],
      'teacherEnName': 'Instructor A, Instructor B, Instructor A',
      'facultyEnName': '',
    };
    final chinese = mapWemustLessonsToSessions(
      [chineseLesson],
      termCode: '3002',
      preferEnglish: false,
    ).single;
    final english = mapWemustLessonsToSessions(
      [englishLesson],
      termCode: '3002',
      preferEnglish: true,
    ).single;

    expect(chinese.courseName, 'Sample Course');
    expect(chinese.room, '測試教室');
    expect(chinese.teachers, ['甲老師', '乙老師', '丙老師']);
    expect(chinese.faculty, 'TEST');
    expect(chinese.semester, '3002');
    expect(chinese.sourceFile, 'wemust:3002');
    expect(
      chinese.courseCode,
      generatedImportCourseCode(
        courseImportIdentity('Sample Course', 'A1', [
          '甲老師',
          '乙老師',
          '丙老師',
        ], 'TEST'),
      ),
    );
    expect(english.courseName, '測試課程');
    expect(english.room, 'Sample Classroom');
    expect(english.teachers, ['Instructor A', 'Instructor B']);
    expect(english.faculty, '測試學院');
  });

  test('filters cancelled lessons and malformed date or time fields', () {
    final sessions = mapWemustLessonsToSessions(
      [
        {..._lesson, 'status': 'course_cancelled', 'classCode': 'C1'},
        {..._lesson, 'status': 'deleted', 'classCode': 'D1'},
        {..._lesson, 'lessonDate': '2030-09-31'},
        {..._lesson, 'lessonDate': null},
        {..._lesson, 'lessonStartTime': ''},
        {..._lesson, 'lessonEndTime': null},
        {..._lesson, 'lessonStartTime': '08:70'},
        {..._lesson, 'lessonEndTime': '24:00'},
        {..._lesson, 'lessonEndTime': '09:05:15'},
        {..._lesson, 'lessonEndTime': '08:00'},
        _lesson,
      ],
      termCode: '3009',
      preferEnglish: false,
    );

    expect(sessions.single.courseCode, 'DEMO101');
    expect(sessions.single.startAt, DateTime(2030, 9, 11, 9, 5, 15));
    expect(sessions.single.endAt, DateTime(2030, 9, 11, 10, 30));
  });

  test(
    'deduplicates by CourseSession ID while preserving distinct sections',
    () {
      final sessions = mapWemustLessonsToSessions(
        [
          _lesson,
          {..._lesson, 'id': 2, 'lessonEndTime': '11:00'},
          {..._lesson, 'id': 3, 'classCode': 'B2'},
        ],
        termCode: '3009',
        preferEnglish: false,
      );

      expect(sessions.map((session) => session.section), ['A1', 'B2']);
      expect(sessions.first.endAt, DateTime(2030, 9, 11, 10, 30));
    },
  );
}
