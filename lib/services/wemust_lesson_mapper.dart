import '../models/course_session.dart';
import 'course_import_identity.dart';

const kWemustSourcePrefix = 'wemust:';

String wemustSourceForTerm(String termCode) => '$kWemustSourcePrefix$termCode';

bool isWemustSource(String? sourceFile) =>
    sourceFile?.startsWith(kWemustSourcePrefix) ?? false;

final _lessonDateFormat = RegExp(r'^\d{4}-\d{2}-\d{2}$');
final _lessonTimeFormat = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)(?::([0-5]\d))?$');
final _teacherSeparators = RegExp(r'[,，、]');

List<CourseSession> mapWemustLessonsToSessions(
  List<Map<String, dynamic>> rawLessons, {
  required String termCode,
  required bool preferEnglish,
  void Function()? onMalformedLesson,
}) {
  final sessions = <CourseSession>[];
  final seenIds = <String>{};
  for (final lesson in rawLessons) {
    final status = _text(lesson['status']).toUpperCase();
    if (status.contains('CANCEL') || status.contains('DELETE')) continue;

    final date = _parseLessonDate(_text(lesson['lessonDate']));
    if (date == null) {
      onMalformedLesson?.call();
      continue;
    }
    final startAt = _parseLessonTime(date, _text(lesson['lessonStartTime']));
    final endAt = _parseLessonTime(date, _text(lesson['lessonEndTime']));
    if (startAt == null || endAt == null || !endAt.isAfter(startAt)) {
      onMalformedLesson?.call();
      continue;
    }

    final section = _text(lesson['classCode']);
    final courseName = _firstText(
      preferEnglish
          ? [lesson['courseEnName'], lesson['courseName']]
          : [lesson['courseName'], lesson['courseEnName']],
    );
    final room = _firstText([
      lesson['classroomCode'],
      lesson[preferEnglish ? 'roomEngDesc' : 'roomChnDesc'],
    ]);
    final teachers = _lessonTeachers(lesson, preferEnglish: preferEnglish);
    final faculty = _firstText([
      if (preferEnglish) lesson['facultyEnName'],
      lesson['facultyName'],
      lesson['facultyCode'],
    ]);
    final semester = _firstText([lesson['termCode'], termCode]);
    final rawCourseCode = _text(lesson['courseCode']);
    final courseCode = rawCourseCode.isNotEmpty
        ? rawCourseCode
        : generatedImportCourseCode(
            courseImportIdentity(courseName, section, teachers, faculty),
          );
    final id = CourseSession.buildId(
      date: date,
      courseCode: courseCode,
      startAt: startAt,
      section: section,
    );
    if (!seenIds.add(id)) continue;

    sessions.add(
      CourseSession(
        id: id,
        classType: _text(lesson['studentOnline']) == 'ONLINE' ? 'ONLINE' : '',
        room: room,
        date: date,
        weekday: date.weekday,
        courseName: courseName,
        courseCode: courseCode,
        section: section,
        startAt: startAt,
        endAt: endAt,
        teachers: teachers,
        faculty: faculty,
        semester: semester,
        sourceFile: wemustSourceForTerm(semester),
      ),
    );
  }
  return sessions;
}

String _text(Object? value) => value is String ? value.trim() : '';

String _firstText(List<Object?> values) {
  for (final value in values) {
    final text = _text(value);
    if (text.isNotEmpty) return text;
  }
  return '';
}

DateTime? _parseLessonDate(String value) {
  if (!_lessonDateFormat.hasMatch(value)) return null;
  final date = DateTime.tryParse(value);
  // DateTime.parse normalizes dates such as February 30 into the next month.
  return date?.toIso8601String().startsWith('${value}T') == true ? date : null;
}

DateTime? _parseLessonTime(DateTime date, String value) {
  final match = _lessonTimeFormat.firstMatch(value);
  if (match == null) return null;
  return DateTime(
    date.year,
    date.month,
    date.day,
    int.parse(match[1]!),
    int.parse(match[2]!),
    int.parse(match[3] ?? '0'),
  );
}

List<String> _lessonTeachers(
  Map<String, dynamic> lesson, {
  required bool preferEnglish,
}) {
  final teachers = <String>{};
  final teacherList = lesson['lessonTeacherVOList'];
  if (teacherList is List) {
    for (final teacher in teacherList.whereType<Map>()) {
      final name = _firstText([
        if (preferEnglish) ...[teacher['teacherEnName'], teacher['enName']],
        teacher['name'],
      ]);
      if (name.isNotEmpty) teachers.add(name);
    }
  }
  if (teachers.isEmpty) {
    final names = _text(
      lesson[preferEnglish ? 'teacherEnName' : 'teacherName'],
    );
    teachers.addAll(
      names
          .split(_teacherSeparators)
          .map((name) => name.trim())
          .where((name) => name.isNotEmpty),
    );
  }
  return teachers.toList();
}
