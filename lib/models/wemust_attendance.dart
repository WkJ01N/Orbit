import 'course_session.dart';

enum WemustAttendanceKind { active, completed, partial, missed, none }

enum WemustCompletedSubType { signed, resigned, teacherResigned, zoomSigned }

enum WemustAttendanceBatchScope { week, term, allTerms }

class WemustAttendanceBatchProgress {
  const WemustAttendanceBatchProgress({
    required this.scope,
    required this.total,
    this.processed = 0,
    this.completedCount = 0,
    this.partialCount = 0,
    this.missedCount = 0,
    this.noneCount = 0,
    this.failedCount = 0,
    this.running = true,
    this.cancelled = false,
    this.cacheSaved = true,
  });

  final WemustAttendanceBatchScope scope;
  final int total;
  final int processed;
  final int completedCount;
  final int partialCount;
  final int missedCount;
  final int noneCount;
  final int failedCount;
  final bool running;
  final bool cancelled;
  final bool cacheSaved;
  int get activeCount =>
      processed -
      completedCount -
      partialCount -
      missedCount -
      noneCount -
      failedCount;

  WemustAttendanceBatchProgress advance(WemustAttendanceKind? result) =>
      WemustAttendanceBatchProgress(
        scope: scope,
        total: total,
        processed: processed + 1,
        completedCount:
            completedCount + (result == WemustAttendanceKind.completed ? 1 : 0),
        partialCount:
            partialCount + (result == WemustAttendanceKind.partial ? 1 : 0),
        missedCount:
            missedCount + (result == WemustAttendanceKind.missed ? 1 : 0),
        noneCount: noneCount + (result == WemustAttendanceKind.none ? 1 : 0),
        failedCount: failedCount + (result == null ? 1 : 0),
      );

  WemustAttendanceBatchProgress finish({
    bool cancelled = false,
    bool cacheSaved = true,
  }) => WemustAttendanceBatchProgress(
    scope: scope,
    total: total,
    processed: processed,
    completedCount: completedCount,
    partialCount: partialCount,
    missedCount: missedCount,
    noneCount: noneCount,
    failedCount: failedCount,
    running: false,
    cancelled: cancelled,
    cacheSaved: cacheSaved,
  );
}

DateTime? _cachedTime(Object? value) =>
    value is int ? DateTime.fromMillisecondsSinceEpoch(value) : null;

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
    this.open = true,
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
  final bool open;
  final int? lessonId;
  final String status;
  final int currTimestamp;
  final int signStartTimestamp;
  final int signEndTimestamp;
  final DateTime? signTime;
  final DateTime? resignTime;
  final String room;

  bool get isPendingSign =>
      open &&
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

  // Free-form remarks can contain personal details.
  Map<String, dynamic> toJson() => {
    'status': switch (status.trim().toUpperCase()) {
      'SIGNED' => 'SIGNED',
      'RESIGN' => 'RESIGN',
      'NOT' => 'NOT',
      _ => 'UNKNOWN',
    },
    if (signTime != null) 'signTime': signTime!.millisecondsSinceEpoch,
    if (resignTime != null) 'resignTime': resignTime!.millisecondsSinceEpoch,
  };

  factory WemustSignHistoryEntry.fromJson(Map<String, dynamic> json) =>
      WemustSignHistoryEntry(
        status: json['status'] as String,
        signTime: _cachedTime(json['signTime']),
        resignTime: _cachedTime(json['resignTime']),
      );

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

  Map<String, dynamic> toJson() => {
    'lessonId': lessonId,
    'entries': [for (final entry in entries) entry.toJson()],
    if (zoomLoginTime != null)
      'zoomLoginTime': zoomLoginTime!.millisecondsSinceEpoch,
    if (zoomLogoutTime != null)
      'zoomLogoutTime': zoomLogoutTime!.millisecondsSinceEpoch,
    if (teacherResign) 'teacherResign': true,
  };

  factory WemustLessonAttendanceSummary.fromJson(Map<String, dynamic> json) =>
      WemustLessonAttendanceSummary(
        lessonId: json['lessonId'] as int,
        entries: List.unmodifiable([
          for (final entry in json['entries'] as List? ?? const [])
            WemustSignHistoryEntry.fromJson(entry as Map<String, dynamic>),
        ]),
        zoomLoginTime: _cachedTime(json['zoomLoginTime']),
        zoomLogoutTime: _cachedTime(json['zoomLogoutTime']),
        teacherResign: json['teacherResign'] == true,
      );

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

  // Keep the evidence for a completed live sign if history has not caught
  // up yet. Only a fresh server response can reopen a live check-in.
  Map<String, dynamic> toJson() => {
    'updatedAt': updatedAt.millisecondsSinceEpoch,
    if (lessonId != null) 'lessonId': lessonId,
    if (summary != null) 'summary': summary!.toJson(),
    if (totalCount > 0 && (summary?.entries.isEmpty ?? true)) ...{
      'completedCount': completedCount,
      'totalCount': totalCount,
      if (completedSubType == WemustCompletedSubType.teacherResigned)
        'teacherResign': true,
      if (latestSignedTime != null)
        'latestSignedTime': latestSignedTime!.millisecondsSinceEpoch,
    },
    if (record?.completion != null)
      'completion': WemustSignHistoryEntry(
        status: record!.status,
        signTime: record!.signTime,
        resignTime: record!.resignTime,
      ).toJson(),
  };

  factory WemustSessionAttendance.fromJson(Map<String, dynamic> json) {
    final summary = json['summary'];
    final completion = json['completion'];
    final signed = completion is Map<String, dynamic>
        ? WemustSignHistoryEntry.fromJson(completion)
        : null;
    // Version 1 normally stores history, not the derived status. For older
    // count-only snapshots retain the counts without inventing history rows.
    final history = summary is Map<String, dynamic>
        ? WemustLessonAttendanceSummary.fromJson(summary)
        : null;
    final count =
        json['completedCount'] ??
        (summary is Map ? summary['completedCount'] : null);
    final total =
        json['totalCount'] ?? (summary is Map ? summary['totalCount'] : null);
    final teacher =
        history?.teacherResign == true || json['teacherResign'] == true;
    if ((history?.entries.isEmpty ?? true) &&
        count is int &&
        total is int &&
        total > 0 &&
        count >= 0 &&
        count <= total &&
        signed == null &&
        history?.zoomLoginTime == null) {
      return WemustSessionAttendance._(
        kind: _historyKind(count, total, teacher),
        lessonId: history?.lessonId ?? json['lessonId'] as int?,
        record: null,
        summary: history,
        completedSubType: teacher
            ? WemustCompletedSubType.teacherResigned
            : count > 0
            ? WemustCompletedSubType.signed
            : null,
        completedCount: count,
        totalCount: total,
        latestSignedTime: _cachedTime(json['latestSignedTime']),
        serverOffsetMs: 0,
        updatedAt: _cachedTime(json['updatedAt'])!,
      );
    }
    return resolveWemustAttendance(
      nowMillis: json['updatedAt'] as int,
      summary: history,
      record: signed?.isCompleted == true
          ? WemustSignRecord(
              lessonId: json['lessonId'] as int?,
              status: signed!.status,
              signTime: signed.signTime,
              resignTime: signed.resignTime,
            )
          : null,
    );
  }

  Duration remainingDuration(DateTime localNow) {
    final end = record?.signEndTimestamp ?? 0;
    if (kind != WemustAttendanceKind.active || end <= 0) return Duration.zero;
    final ms = end - (localNow.millisecondsSinceEpoch + serverOffsetMs);
    return ms > 0 ? Duration(milliseconds: ms) : Duration.zero;
  }
}

WemustAttendanceKind _historyKind(int completed, int total, bool teacher) {
  if (teacher || (total > 0 && completed >= total)) {
    return WemustAttendanceKind.completed;
  }
  if (completed > 0) return WemustAttendanceKind.partial;
  return total > 0 ? WemustAttendanceKind.missed : WemustAttendanceKind.none;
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

  // A live result, a teacher override and Zoom may describe the same roll
  // call as a history row. Only history can establish multiple completions.
  final count = summary?.completedCount ?? 0;
  final completedCount = count == 0 && type != null ? 1 : count;
  final totalCount = entries.isEmpty ? completedCount : entries.length;
  return WemustSessionAttendance._(
    kind: active
        ? WemustAttendanceKind.active
        : _historyKind(
            completedCount,
            totalCount,
            summary?.teacherResign == true,
          ),
    lessonId: summary?.lessonId ?? record?.lessonId,
    record: record,
    summary: summary,
    completedSubType: type,
    completedCount: completedCount,
    totalCount: totalCount,
    latestSignedTime: latest,
    serverOffsetMs: offset,
    updatedAt: DateTime.fromMillisecondsSinceEpoch(nowMillis),
  );
}
