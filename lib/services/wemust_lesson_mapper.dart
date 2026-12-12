import '../models/course_operation.dart';
import '../models/course_session.dart';
import 'course_import_identity.dart';

const kWemustSourcePrefix = 'wemust:';

String wemustSourceForTerm(String termCode) => '$kWemustSourcePrefix$termCode';

bool isWemustSource(String? sourceFile) =>
    sourceFile?.startsWith(kWemustSourcePrefix) ?? false;

final _lessonDateFormat = RegExp(r'^\d{4}-\d{2}-\d{2}$');
final _lessonTimeFormat = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)(?::([0-5]\d))?$');
final _teacherSeparators = RegExp(r'[,，、]');

bool isWemustCancelled(Map<String, dynamic> row) {
  final status = _text(row['status']).toUpperCase();
  return status.contains('CANCEL') || status.contains('DELETE');
}

List<CourseSession> mapWemustLessonsToSessions(
  List<Map<String, dynamic>> rawLessons, {
  required String termCode,
  required bool preferEnglish,
  void Function()? onMalformedLesson,
}) {
  final sessions = <CourseSession>[];
  final seenIds = <String>{};
  for (final lesson in rawLessons) {
    if (isWemustCancelled(lesson)) continue;

    final times = _sessionTimes(lesson, 'lesson');
    if (times == null) {
      onMalformedLesson?.call();
      continue;
    }
    final (:date, :startAt, :endAt) = times;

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

String? wemustExamId(Map<String, dynamic> exam) {
  final id = _firstText([exam['id'], exam['examId']]);
  return id.isEmpty ? null : id;
}

String _examField(Map<String, dynamic> exam, String key) {
  final course = exam['course'];
  final section = exam['classdata'];
  return _firstText([
    exam[key],
    if (course is Map) course[key],
    if (section is Map) section[key],
    if (section is Map && key == 'classCode') section['code'],
  ]);
}

String _examType(Map<String, dynamic> exam) {
  final type = _firstText([exam['examType'], exam['type']]).toUpperCase();
  // The details endpoint uses "type" for the book policy instead.
  return type == 'OPEN_BOOK' || type == 'CLOSED_BOOK' ? '' : type;
}

/// Window deduplication and mapping must agree across language and room changes.
String wemustExamKey(Map<String, dynamic> exam) {
  final id = wemustExamId(exam);
  if (id != null) return id;
  final code = _examField(exam, 'courseCode');
  final time = _text(exam['examStartTime']);
  return [
    _text(exam['examDate']),
    code.isNotEmpty
        ? code
        : _firstText([
            _examField(exam, 'courseName'),
            _examField(exam, 'courseEnName'),
          ]),
    _examField(exam, 'classCode'),
    time.endsWith(':00') && time.length == 8 ? time.substring(0, 5) : time,
    _examType(exam),
  ].join('|');
}

List<CourseSession> mapWemustExamsToSessions(
  List<Map<String, dynamic>> rawExams, {
  required String termCode,
  required bool preferEnglish,
  List<CourseSession> courseSessions = const [],
  void Function()? onMalformedExam,
}) {
  final sessions = <CourseSession>[];
  final seen = <String>{};
  for (final exam in rawExams) {
    if (isWemustCancelled(exam)) continue;
    final times = _sessionTimes(exam, 'exam');
    if (times == null) {
      onMalformedExam?.call();
      continue;
    }
    final (:date, :startAt, :endAt) = times;

    final id = '${CourseSession.wemustExamPrefix}${wemustExamKey(exam)}';
    if (!seen.add(id)) continue;
    final semester = _firstText([exam['termCode'], termCode]);
    final code = _examField(exam, 'courseCode');
    final section = _examField(exam, 'classCode');
    final course = _matchingCourse(courseSessions, semester, code, section);
    final name = _firstText([
      _examField(exam, preferEnglish ? 'courseEnName' : 'courseName'),
      _examField(exam, preferEnglish ? 'courseName' : 'courseEnName'),
      course?.courseName,
      code,
    ]);
    final classType = switch (_examType(exam)) {
      'MIDTERM_EXAM' => preferEnglish ? 'Midterm' : '期中考试',
      'FINAL_EXAM' => preferEnglish ? 'Final' : '期末考试',
      'MAKEUP_EXAM' => preferEnglish ? 'Makeup' : '补考',
      _ => preferEnglish ? 'Exam' : '考试',
    };
    sessions.add(
      CourseSession(
        kind: SessionKind.exam,
        id: id,
        classType: classType,
        room: _firstText([exam['roomCode'], exam['classroomCode']]),
        date: date,
        weekday: date.weekday,
        courseName: name,
        courseCode: course?.courseCode ?? code,
        section: section.isEmpty ? course?.section ?? '' : section,
        startAt: startAt,
        endAt: endAt,
        teachers: _lessonTeachers(exam, preferEnglish: preferEnglish),
        faculty: course?.faculty ?? '',
        semester: semester,
        sourceFile: wemustSourceForTerm(semester),
        linkedCourseKey: course == null
            ? null
            : CourseSeriesKey.fromSession(course).value,
        note: _examNote(exam, preferEnglish),
      ),
    );
  }
  return sessions;
}

CourseSession? _matchingCourse(
  List<CourseSession> sessions,
  String semester,
  String code,
  String section,
) {
  if (code.isEmpty) return null;
  // Repeated meetings of one course are a single candidate.
  final candidates = <CourseSeriesKey, CourseSession>{};
  for (final session in sessions) {
    if (session.isExam ||
        session.deletedAt != null ||
        session.semester != semester ||
        session.courseCode.trim().toUpperCase() != code.toUpperCase()) {
      continue;
    }
    candidates[CourseSeriesKey.fromSession(session)] = session;
  }
  if (candidates.length == 1) return candidates.values.single;
  if (section.isEmpty) return null;
  return candidates.values
      .where((s) => s.section.trim().toUpperCase() == section.toUpperCase())
      .singleOrNull;
}

const _examNoteStart = '[WeMUST]';
const _examNoteEnd = '[/WeMUST]';

String? _examNote(Map<String, dynamic> exam, bool english) {
  final seat = _text(exam['seatNo']);
  final format = switch (_text(exam['type']).toUpperCase()) {
    'OPEN_BOOK' => english ? 'Open book' : '开卷',
    'CLOSED_BOOK' => english ? 'Closed book' : '闭卷',
    _ => '',
  };
  final tools = <String>{};
  final rawTools = exam['useToolList'];
  if (rawTools is List) {
    for (final tool in rawTools) {
      final code = _text(tool);
      if (code.isEmpty) continue;
      tools.add(switch (code.toUpperCase()) {
        'CALC' => english ? 'Calculator' : '计算器',
        'ANSWER_BOOK' => english ? 'Answer booklet' : '答题本',
        'DICTIONARY' => english ? 'Dictionary' : '词典',
        'COMPUTER' => english ? 'Computer' : '电脑',
        _ => code,
      });
    }
  }
  final requirement = _text(exam['otherRequirement']);
  final lines = [
    if (seat.isNotEmpty) english ? 'Seat number: $seat' : '座位号：$seat',
    if (format.isNotEmpty) english ? 'Format: $format' : '考试形式：$format',
    if (tools.isNotEmpty)
      english
          ? 'Allowed tools: ${tools.join(', ')}'
          : '允许工具：${tools.join('、')}',
    if (!const {'', 'none', '无', '無'}.contains(requirement.toLowerCase()))
      english ? 'Other requirements: $requirement' : '其他要求：$requirement',
  ];
  if (lines.isEmpty) return null;
  return [_examNoteStart, ...lines, _examNoteEnd].join('\n');
}

/// Only replace a complete, delimited block. An edited or missing marker
/// leaves the existing text intact, including notes before and after it.
String? mergeWemustExamNote(String? existing, String? official) {
  if (existing == null || existing.isEmpty) return official;
  final end = existing.indexOf(_examNoteEnd);
  final start = end < 0 ? -1 : existing.lastIndexOf(_examNoteStart, end);
  if (start < 0) {
    return official == null ? existing : '$official\n\n$existing';
  }
  var after = end + _examNoteEnd.length;
  // Remove our separator too, so clearing and restoring details cannot
  // accumulate blank lines before the personal note.
  if (official == null && start == 0 && existing.startsWith('\n\n', after)) {
    after += 2;
  }
  final note = existing.replaceRange(start, after, official ?? '');
  return note.trim().isEmpty ? null : note;
}

String _text(Object? value) =>
    value is String || value is num ? value.toString().trim() : '';

String _firstText(List<Object?> values) {
  for (final value in values) {
    final text = _text(value);
    if (text.isNotEmpty) return text;
  }
  return '';
}

({DateTime date, DateTime startAt, DateTime endAt})? _sessionTimes(
  Map<String, dynamic> row,
  String prefix,
) {
  final date = _parseLessonDate(_text(row['${prefix}Date']));
  if (date == null) return null;
  final startAt = _parseLessonTime(date, _text(row['${prefix}StartTime']));
  final endAt = _parseLessonTime(date, _text(row['${prefix}EndTime']));
  if (startAt == null || endAt == null || !endAt.isAfter(startAt)) return null;
  return (date: date, startAt: startAt, endAt: endAt);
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
  final teacherList = lesson['lessonTeacherVOList'] ?? lesson['teacherList'];
  if (teacherList is List) {
    for (final teacher in teacherList) {
      if (teacher is String && teacher.trim().isNotEmpty) {
        teachers.add(teacher.trim());
      }
      if (teacher is! Map) continue;
      final name = _firstText([
        if (preferEnglish) ...[teacher['teacherEnName'], teacher['enName']],
        teacher['name'],
        teacher['teacherName'],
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
