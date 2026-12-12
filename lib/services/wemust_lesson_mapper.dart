import '../models/course_operation.dart';
import '../models/course_session.dart';
import 'course_import_identity.dart';
import 'term_code.dart';

export 'term_code.dart'
    show kWemustSourcePrefix, wemustSourceForTerm, isWemustSource;

final _dateFormat = RegExp(r'^(\d{4})-(\d{2})-(\d{2})(?:[Tt ].+)?$');
final _clockFormat = RegExp(
  r'^([01]?\d|2[0-3]):([0-5]\d)(?::([0-5]\d)(?:\.\d+)?)?$',
);
final _epochFormat = RegExp(r'^(?:\d{10}|\d{13})(?:\.0+)?$');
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
    final semester = wemustRowTermCode(lesson) ?? termCode;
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

String? wemustRowTermCode(Map<String, dynamic> row) {
  final term = _examField(row, 'termCode');
  return term.isEmpty ? null : term;
}

String _examType(Map<String, dynamic> exam) {
  final type = _firstText([
    exam['planType'],
    exam['examType'],
    exam['type'],
  ]).toUpperCase();
  // The details endpoint uses "type" for the book policy instead.
  return type == 'OPEN_BOOK' || type == 'CLOSED_BOOK' ? '' : type;
}

/// Window deduplication and mapping must agree across language and room changes.
String wemustExamKey(Map<String, dynamic> exam) {
  final id = wemustExamId(exam);
  if (id != null) return id;
  final code = _examField(exam, 'courseCode');
  final date = wemustRowDate(exam, exam: true);
  final start = _timeField(exam, 'exam', 'Start');
  final clock = date == null ? null : _parseLessonTime(date, start);
  final time = clock?.toIso8601String().substring(11, 19) ?? start;
  return [
    date?.toIso8601String().substring(0, 10) ?? _text(exam['examDate']),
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
    final semester = wemustRowTermCode(exam) ?? termCode;
    if (termCode.isNotEmpty && semester != termCode) continue;
    final times = _sessionTimes(exam, 'exam');
    if (times == null) {
      onMalformedExam?.call();
      continue;
    }
    final (:date, :startAt, :endAt) = times;

    final id = '${CourseSession.wemustExamPrefix}${wemustExamKey(exam)}';
    if (!seen.add(id)) continue;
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

final _legacyBlock = RegExp(
  r'^\[WeMUST\]\r?\n([\s\S]*?)^\[/WeMUST\](?=\r?$)',
  multiLine: true,
);
const _officialLine =
    r'(?:座位号：|座位號：|考试形式：|考試形式：|允许工具：|允許工具：|其他要求：|Seat number:|Format:|Allowed tools:|Other requirements:)[^\r\n]*';
final _officialBlock = RegExp(
  '^$_officialLine(?:\\r?\\n$_officialLine)*',
  multiLine: true,
);

// Older local exams may be opened before the next successful sync.
String? visibleExamNote(String? note) => note?.replaceAllMapped(
  _legacyBlock,
  (match) => match[1]!.replaceFirst(RegExp(r'\r?\n$'), ''),
);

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
  // Keep each field on one line so a multiline server value cannot turn
  // into an unrecognizable personal note on the next import.
  return lines
      .map((line) => line.replaceAll(RegExp(r'[\r\n]+'), ' '))
      .join('\n');
}

/// Preserve the original text on both sides, including the user's line endings.
String? mergeWemustExamNote(String? existing, String? official) {
  final replacement = visibleExamNote(official)?.trim() ?? '';
  if (existing == null || existing.isEmpty) {
    return replacement.isEmpty ? null : replacement;
  }
  final match =
      _legacyBlock.firstMatch(existing) ?? _officialBlock.firstMatch(existing);
  if (match == null) {
    return replacement.isEmpty ? existing : '$replacement\n\n$existing';
  }
  if (replacement.isNotEmpty) {
    return existing.replaceRange(match.start, match.end, replacement);
  }
  var before = existing.substring(0, match.start);
  var after = existing.substring(match.end);
  if (after.isEmpty) {
    before = before.replaceFirst(RegExp(r'(\r?\n){1,2}$'), '');
  } else {
    after = after.replaceFirst(
      before.isEmpty ? RegExp(r'^(\r?\n){1,2}') : RegExp(r'^\r?\n'),
      '',
    );
  }
  final note = before + after;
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
  final date = wemustRowDate(row, exam: prefix == 'exam');
  if (date == null) return null;
  final startAt = _parseLessonTime(date, _timeField(row, prefix, 'Start'));
  final endAt = _parseLessonTime(date, _timeField(row, prefix, 'End'));
  if (startAt == null || endAt == null || !endAt.isAfter(startAt)) return null;
  return (date: date, startAt: startAt, endAt: endAt);
}

String _timeField(Map<String, dynamic> row, String prefix, String edge) =>
    _firstText([
      row['$prefix${edge}Time'],
      if (prefix == 'exam') row['lesson${edge}Time'],
      row['${edge.toLowerCase()}Time'],
    ]);

DateTime? wemustRowDate(Map<String, dynamic> row, {required bool exam}) {
  final date = _firstText([
    if (exam) row['examDate'],
    row['lessonDate'],
    row['date'],
  ]);
  return parseWemustDate(
    date.isEmpty && exam ? _timeField(row, 'exam', 'Start') : date,
  );
}

DateTime? _epoch(String value) {
  if (!_epochFormat.hasMatch(value)) return null;
  final digits = value.split('.').first;
  return DateTime.fromMillisecondsSinceEpoch(
    int.parse(digits) * (digits.length == 10 ? 1000 : 1),
  );
}

/// Date-only fields are calendar dates, including ISO midnight with an
/// offset. Epoch values represent instants and use the device's local clock.
DateTime? parseWemustDate(Object? value) {
  final text = _text(value).replaceAll('/', '-');
  final stamp = _epoch(text);
  if (stamp != null) return DateTime(stamp.year, stamp.month, stamp.day);
  final match = _dateFormat.firstMatch(text);
  if (match == null || DateTime.tryParse(text) == null) return null;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final date = DateTime(year, month, day);
  // Reject normalized dates such as February 30.
  return date.month == month && date.day == day ? date : null;
}

DateTime? _parseLessonTime(DateTime date, String value) {
  final match = _clockFormat.firstMatch(value);
  if (match == null) {
    final text = value.replaceAll('/', '-');
    final instant =
        _epoch(value) ??
        (text.length > 10 && parseWemustDate(text) != null
            ? DateTime.tryParse(text)?.toLocal()
            : null);
    if (instant == null) return null;
    return DateTime(
      date.year,
      date.month,
      date.day,
      instant.hour,
      instant.minute,
      instant.second,
    );
  }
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
