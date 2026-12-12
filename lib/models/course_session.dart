import 'dart:convert';

enum SessionKind { course, exam }

/// Shared by live sessions and historical records for color and icon overrides.
String courseAppearanceKey(String courseCode, String courseName) {
  final code = courseCode.trim();
  return code.isEmpty ? courseName.trim() : code;
}

class CourseSession {
  const CourseSession({
    required this.id,
    required this.classType,
    required this.room,
    required this.date,
    required this.weekday,
    required this.courseName,
    required this.courseCode,
    required this.section,
    required this.startAt,
    required this.endAt,
    required this.teachers,
    required this.faculty,
    required this.semester,
    this.kind = SessionKind.course,
    this.semesterId,
    this.examReminderEnabled = true,
    this.examStrongReminder = true,
    this.examLeadMinutes = 30,
    this.sourceFile,
    this.note,
    this.deletedAt,
    this.recurrenceSeriesId,
    this.recurrenceMeetingId,
    this.archivedAt,
    this.archiveHidden = false,
    this.autoArchivePaused = false,
    this.linkedCourseKey,
    this.startPeriod,
    this.periodTimePlanId,
  });

  final SessionKind kind;
  final String? semesterId;
  final bool examReminderEnabled, examStrongReminder;
  final int examLeadMinutes;
  bool get isExam => kind == SessionKind.exam;
  String get displayName => isExam
      ? "[${classType.isEmpty ? 'Exam' : classType}] $courseName"
      : courseName;
  final String id;
  final String classType;
  final String room;
  final DateTime date;
  final int weekday;
  final String courseName;
  final String courseCode;
  final String section;
  final DateTime startAt;
  final DateTime endAt;
  final List<String> teachers;
  final String faculty;
  final String semester;
  final String? sourceFile;
  final String? note;
  final DateTime? deletedAt;
  final String? recurrenceSeriesId;
  final String? recurrenceMeetingId;
  final DateTime? archivedAt;
  final bool archiveHidden;
  final bool autoArchivePaused;
  final String? linkedCourseKey;
  final int? startPeriod;
  final String? periodTimePlanId;
  bool get archived => archivedAt != null;
  bool get visible => !archived || !archiveHidden;

  static const wemustExamPrefix = 'wemust_exam:';

  static bool isExamId(String id) =>
      id.startsWith('exam|') ||
      (id.startsWith(wemustExamPrefix) && id.length > wemustExamPrefix.length);

  Map<String, dynamic> get featurePayload => {
    'kind': kind.name,
    'semesterId': semesterId,
    if (isExam) ...{
      'examReminderEnabled': examReminderEnabled,
      'examStrongReminder': examStrongReminder,
      'examLeadMinutes': examLeadMinutes,
    },
    'archivedAt': archivedAt?.toUtc().toIso8601String(),
    'archiveHidden': archiveHidden,
    'autoArchivePaused': autoArchivePaused,
    'linkedCourseKey': linkedCourseKey,
    'startPeriod': startPeriod,
    'periodTimePlanId': periodTimePlanId,
  };

  static String buildId({
    required DateTime date,
    required String courseCode,
    required DateTime startAt,
    required String section,
  }) {
    final dateKey =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    final timeKey =
        '${startAt.hour.toString().padLeft(2, '0')}:${startAt.minute.toString().padLeft(2, '0')}';
    return '$dateKey|$courseCode|$section|$timeKey';
  }

  String computeId() {
    if (isExam) return id;
    return buildId(
      date: date,
      courseCode: courseCode,
      startAt: startAt,
      section: section,
    );
  }

  factory CourseSession.fromMap(Map<String, Object?> map) {
    return CourseSession(
      kind: map['kind'] == 'exam' ? SessionKind.exam : SessionKind.course,
      semesterId: map['semester_id'] as String?,
      examReminderEnabled: map['exam_reminder_enabled'] != 0,
      examStrongReminder: map['exam_strong_reminder'] != 0,
      examLeadMinutes: map['exam_lead_minutes'] as int? ?? 30,
      id: map['id'] as String,
      classType: map['class_type'] as String,
      room: map['room'] as String,
      date: DateTime.parse(map['date'] as String),
      weekday: map['weekday'] as int,
      courseName: map['course_name'] as String,
      courseCode: map['course_code'] as String,
      section: map['section'] as String,
      startAt: DateTime.parse(map['start_at'] as String),
      endAt: DateTime.parse(map['end_at'] as String),
      teachers: List<String>.from(
        jsonDecode(map['teachers'] as String) as List<dynamic>,
      ),
      faculty: map['faculty'] as String,
      semester: map['semester'] as String,
      sourceFile: map['source_file'] as String?,
      note: map['note'] as String?,
      deletedAt: map['deleted_at'] == null
          ? null
          : DateTime.parse(map['deleted_at'] as String),
      recurrenceSeriesId: map['recurrence_series_id'] as String?,
      recurrenceMeetingId: map['recurrence_meeting_id'] as String?,
      archivedAt: map['archived_at'] == null
          ? null
          : DateTime.parse(map['archived_at'] as String).toLocal(),
      archiveHidden: map['archive_hidden'] == 1,
      autoArchivePaused: map['auto_archive_paused'] == 1,
      linkedCourseKey: map['linked_course_key'] as String?,
      startPeriod: map['start_period'] as int?,
      periodTimePlanId: map['period_time_plan_id'] as String?,
    );
  }

  Map<String, Object?> toMap() {
    return {
      'kind': kind.name,
      'semester_id': semesterId,
      'exam_reminder_enabled': examReminderEnabled ? 1 : 0,
      'exam_strong_reminder': examStrongReminder ? 1 : 0,
      'exam_lead_minutes': examLeadMinutes,
      'id': id,
      'class_type': classType,
      'room': room,
      'date': _dateKey(date),
      'weekday': weekday,
      'course_name': courseName,
      'course_code': courseCode,
      'section': section,
      'start_at': startAt.toIso8601String(),
      'end_at': endAt.toIso8601String(),
      'teachers': jsonEncode(teachers),
      'faculty': faculty,
      'semester': semester,
      'source_file': sourceFile,
      'note': note,
      'deleted_at': deletedAt?.toIso8601String(),
      'recurrence_series_id': recurrenceSeriesId,
      'recurrence_meeting_id': recurrenceMeetingId,
      'archived_at': archivedAt?.toUtc().toIso8601String(),
      'archive_hidden': archiveHidden ? 1 : 0,
      'auto_archive_paused': autoArchivePaused ? 1 : 0,
      'linked_course_key': linkedCourseKey,
      'start_period': startPeriod,
      'period_time_plan_id': periodTimePlanId,
    };
  }

  CourseSession copyWith({
    SessionKind? kind,
    String? semesterId,
    bool? examReminderEnabled,
    bool? examStrongReminder,
    int? examLeadMinutes,
    String? id,
    String? classType,
    String? room,
    DateTime? date,
    int? weekday,
    String? courseName,
    String? courseCode,
    String? section,
    DateTime? startAt,
    DateTime? endAt,
    List<String>? teachers,
    String? faculty,
    String? semester,
    String? sourceFile,
    String? note,
    bool clearNote = false,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    String? recurrenceSeriesId,
    String? recurrenceMeetingId,
    bool clearRecurrenceSeriesId = false,
    bool clearRecurrenceMeetingId = false,
    DateTime? archivedAt,
    bool clearArchived = false,
    bool? archiveHidden,
    bool? autoArchivePaused,
    String? linkedCourseKey,
    bool clearLinkedCourseKey = false,
    int? startPeriod,
    String? periodTimePlanId,
  }) {
    return CourseSession(
      kind: kind ?? this.kind,
      semesterId: semesterId ?? this.semesterId,
      examReminderEnabled: examReminderEnabled ?? this.examReminderEnabled,
      examStrongReminder: examStrongReminder ?? this.examStrongReminder,
      examLeadMinutes: examLeadMinutes ?? this.examLeadMinutes,
      archivedAt: clearArchived ? null : archivedAt ?? this.archivedAt,
      archiveHidden: clearArchived
          ? false
          : archiveHidden ?? this.archiveHidden,
      autoArchivePaused:
          autoArchivePaused ??
          (endAt != null && endAt != this.endAt
              ? false
              : this.autoArchivePaused),
      linkedCourseKey: clearLinkedCourseKey
          ? null
          : linkedCourseKey ?? this.linkedCourseKey,
      startPeriod:
          startPeriod ??
          (startAt != null &&
                  (startAt.hour != this.startAt.hour ||
                      startAt.minute != this.startAt.minute)
              ? null
              : this.startPeriod),
      periodTimePlanId: periodTimePlanId ?? this.periodTimePlanId,
      id: id ?? this.id,
      classType: classType ?? this.classType,
      room: room ?? this.room,
      date: date ?? this.date,
      weekday: weekday ?? this.weekday,
      courseName: courseName ?? this.courseName,
      courseCode: courseCode ?? this.courseCode,
      section: section ?? this.section,
      startAt: startAt ?? this.startAt,
      endAt: endAt ?? this.endAt,
      teachers: teachers ?? this.teachers,
      faculty: faculty ?? this.faculty,
      semester: semester ?? this.semester,
      sourceFile: sourceFile ?? this.sourceFile,
      note: clearNote ? null : (note ?? this.note),
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      recurrenceSeriesId: clearRecurrenceSeriesId
          ? null
          : (recurrenceSeriesId ?? this.recurrenceSeriesId),
      recurrenceMeetingId: clearRecurrenceMeetingId
          ? null
          : (recurrenceMeetingId ?? this.recurrenceMeetingId),
    );
  }

  static String _dateKey(DateTime value) {
    return '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
  }
}
