import 'course_session.dart';

enum WemustAttendanceKind { active, completed, missed, none }

enum WemustCompletedSubType { signed, resigned, teacherResigned, zoomSigned }

/// A mapped meeting plus the transient COES identity, never persisted.
class WemustLesson {
  const WemustLesson({
    required this.id,
    required this.session,
    this.courseEnName = '',
    this.signing = false,
  });

  final int id;
  final CourseSession session;
  final String courseEnName;
  final bool signing;

  DateTime get lessonDate => session.date;
  DateTime get lessonStartTime => session.startAt;
  DateTime get lessonEndTime => session.endAt;
  String get courseName => session.courseName;
  String get courseCode => session.courseCode;
  String get classCode => session.section;
  String get classroomCode => session.room;
  String get teacherName => session.teachers.join(', ');
}

WemustCompletedSubType? _completion(String status) =>
    switch (status.trim().toUpperCase()) {
      'SIGNED' => WemustCompletedSubType.signed,
      'RESIGN' => WemustCompletedSubType.resigned,
      _ => null,
    };

class WemustSignRecord {
  const WemustSignRecord({
    this.id,
    this.lessonId,
    this.status = '',
    this.currTimestamp = 0,
    this.signStartTimestamp = 0,
    this.signEndTimestamp = 0,
    this.signTime,
    this.resignTime,
    this.room = '',
  });

  final String? id;
  final int? lessonId;
  final String status;
  final int currTimestamp;
  final int signStartTimestamp;
  final int signEndTimestamp;
  final DateTime? signTime;
  final DateTime? resignTime;
  final String room;

  bool get isPendingSign =>
      !const {
        '',
        '-1',
        '0',
        'null',
        'none',
      }.contains(id?.trim().toLowerCase() ?? '') &&
      status.trim().toUpperCase() == 'NOT';

  WemustCompletedSubType? get completion => _completion(status);

  bool isActiveAt(int serverNowMs) =>
      isPendingSign &&
      (signEndTimestamp <= 0 || serverNowMs < signEndTimestamp);
}

class WemustSignHistoryEntry {
  const WemustSignHistoryEntry({
    required this.status,
    this.signTime,
    this.resignTime,
    this.remark,
  });

  final String status;
  final DateTime? signTime;
  final DateTime? resignTime;
  final String? remark;

  WemustCompletedSubType? get completion => _completion(status);
  bool get isCompleted => completion != null;
  bool get isUnsigned => status.trim().toUpperCase() == 'NOT';
  DateTime? get effectiveTime => completion == WemustCompletedSubType.resigned
      ? resignTime ?? signTime
      : signTime;
}

class WemustLessonAttendanceSummary {
  const WemustLessonAttendanceSummary({
    required this.lessonId,
    this.entries = const [],
    this.zoomLoginTime,
    this.zoomLogoutTime,
    this.teacherResign = false,
  });

  final int lessonId;
  final List<WemustSignHistoryEntry> entries;
  final DateTime? zoomLoginTime;
  final DateTime? zoomLogoutTime;
  final bool teacherResign;

  int get completedCount => entries.where((entry) => entry.isCompleted).length;
  int get totalCount => entries.length;
}

class WemustSessionAttendance {
  const WemustSessionAttendance._({
    required this.kind,
    required this.lessonId,
    required this.record,
    required this.summary,
    required this.completedSubType,
    required this.completedCount,
    required this.totalCount,
    required this.latestSignedTime,
    required this.serverOffsetMs,
    required this.updatedAt,
  });

  final WemustAttendanceKind kind;
  final int? lessonId;
  final WemustSignRecord? record;
  final WemustLessonAttendanceSummary? summary;
  final WemustCompletedSubType? completedSubType;
  final int completedCount;
  final int totalCount;
  final DateTime? latestSignedTime;
  final int serverOffsetMs;
  final DateTime updatedAt;

  Duration remainingDuration(DateTime localNow) {
    final end = record?.signEndTimestamp ?? 0;
    if (kind != WemustAttendanceKind.active || end <= 0) return Duration.zero;
    final ms = end - (localNow.millisecondsSinceEpoch + serverOffsetMs);
    return ms > 0 ? Duration(milliseconds: ms) : Duration.zero;
  }
}

/// The clock sample belongs to the live response. A slow history request
/// between that response and [nowMillis] must not extend the sign window.
WemustSessionAttendance resolveWemustAttendance({
  required int nowMillis,
  int? recordReceivedAtMillis,
  WemustSignRecord? record,
  WemustLessonAttendanceSummary? summary,
}) {
  final serverTime = record?.currTimestamp ?? 0;
  final offset = serverTime > 0
      ? serverTime - (recordReceivedAtMillis ?? nowMillis)
      : 0;
  final active = record?.isActiveAt(nowMillis + offset) ?? false;
  final entries = summary?.entries ?? const <WemustSignHistoryEntry>[];

  WemustCompletedSubType? type;
  DateTime? latest;
  void completed(WemustCompletedSubType source, DateTime? time) {
    if (latest == null || (time != null && !time.isBefore(latest!))) {
      type = source;
      latest = time;
    }
  }

  for (final entry in entries) {
    if (entry.completion case final source?) {
      completed(source, entry.effectiveTime);
    }
  }
  if (record?.completion case final source?) {
    completed(
      source,
      source == WemustCompletedSubType.resigned
          ? record!.resignTime ?? record.signTime
          : record!.signTime,
    );
  }
  if (summary?.teacherResign == true) {
    type ??= WemustCompletedSubType.teacherResigned;
  }
  if (summary?.zoomLoginTime case final login?) {
    type ??= WemustCompletedSubType.zoomSigned;
    if (latest == null || login.isAfter(latest!)) latest = login;
  }

  final WemustAttendanceKind kind;
  if (active) {
    kind = WemustAttendanceKind.active;
  } else if (type != null) {
    kind = WemustAttendanceKind.completed;
  } else if (entries.isNotEmpty && entries.every((entry) => entry.isUnsigned)) {
    kind = WemustAttendanceKind.missed;
  } else {
    kind = WemustAttendanceKind.none;
  }
  // A live result, a teacher override and Zoom may describe the same roll
  // call as a history row. Only history can establish multiple completions.
  final count = summary?.completedCount ?? 0;
  final completedCount = count == 0 && type != null ? 1 : count;
  return WemustSessionAttendance._(
    kind: kind,
    lessonId: summary?.lessonId ?? record?.lessonId,
    record: record,
    summary: summary,
    completedSubType: type,
    completedCount: completedCount,
    totalCount: entries.isEmpty ? completedCount : entries.length,
    latestSignedTime: latest,
    serverOffsetMs: offset,
    updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMillis),
  );
}
