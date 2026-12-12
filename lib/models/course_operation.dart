import 'package:flutter/foundation.dart' show mapEquals;
import 'package:orbit/models/course_session.dart';

enum SessionNoteStatus { saved, deleted, conflict }

typedef SessionNoteResult = ({SessionNoteStatus status, String? currentNote});

enum CourseOperationScope { single, fromSelected, all }

enum RecurringCourseEditScope {
  single,
  meetingFromSelected,
  meetingAll,
  courseCommon,
}

final class CourseSeriesKey {
  const CourseSeriesKey(this.value);

  factory CourseSeriesKey.fromSession(CourseSession session) {
    if (session.isExam) return CourseSeriesKey('exam|${session.id}');
    if (session.linkedCourseKey != null) {
      return CourseSeriesKey(session.linkedCourseKey!);
    }
    final recurrenceSeriesId = session.recurrenceSeriesId;
    if (recurrenceSeriesId != null && recurrenceSeriesId.isNotEmpty) {
      return CourseSeriesKey('recurrence:$recurrenceSeriesId');
    }
    final code = _normalize(session.courseCode);
    final section = _normalize(session.section);
    final identity = code.isNotEmpty && !code.startsWith('manual|')
        ? 'code:$code'
        : 'name:${_normalize(session.courseName)}';
    return CourseSeriesKey('$identity|section:$section');
  }

  final String value;

  @override
  bool operator ==(Object other) =>
      other is CourseSeriesKey && other.value == value;

  @override
  int get hashCode => value.hashCode;

  static String _normalize(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
}

enum CourseEditConflict implements Exception { invalidTime, overlap, stale }

bool courseTimesOverlap(CourseSession a, CourseSession b) =>
    a.kind == b.kind &&
    a.startAt.isBefore(b.endAt) &&
    b.startAt.isBefore(a.endAt);

/// The rows the user reviewed, including external conflicts they may overwrite.
/// A collision between two targets can never be confirmed as an overwrite.
final class CourseOperationPreview {
  CourseOperationPreview({
    required List<CourseSession> targets,
    required List<CourseSession> updated,
    required List<CourseSession> conflicts,
  }) : targets = List.unmodifiable(targets),
       updated = List.unmodifiable(updated),
       conflicts = List.unmodifiable(conflicts) {
    _validateTargets();
  }

  final List<CourseSession> targets;
  final List<CourseSession> updated;
  final List<CourseSession> conflicts;

  int get targetCount => targets.length;
  int get conflictCount => conflicts.length;
  DateTime get firstDate => targets.first.date;
  DateTime get lastDate => targets.last.date;
  Map<String, String> get identityChanges => {
    for (var i = 0; i < targets.length; i++) targets[i].id: updated[i].id,
  };

  void _validateTargets() {
    if (targets.isEmpty || updated.length != targets.length) {
      throw CourseEditConflict.stale;
    }
    final newIds = updated.map((s) => s.id);
    if (newIds.toSet().length != targets.length) {
      throw CourseEditConflict.overlap;
    }
    final sorted = updated.toList()
      ..sort((a, b) => a.startAt.compareTo(b.startAt));
    final last = <SessionKind, CourseSession>{};
    for (final row in sorted) {
      if (!row.endAt.isAfter(row.startAt)) throw CourseEditConflict.invalidTime;
      final previous = last[row.kind];
      if (previous != null && courseTimesOverlap(previous, row)) {
        throw CourseEditConflict.overlap;
      }
      last[row.kind] = row;
    }
  }

  /// Called under the writer lock, before touching aliases, statistics or rows.
  void validateAgainst(Iterable<CourseSession> active) {
    _validateTargets();
    final expected = {
      for (final s in [...targets, ...conflicts]) s.id: s,
    };
    for (final row in active) {
      final original = expected.remove(row.id);
      if (original != null) {
        if (!mapEquals(row.toMap(), original.toMap())) {
          throw CourseEditConflict.stale;
        }
      } else if (updated.any(
        (s) => s.id == row.id || courseTimesOverlap(s, row),
      )) {
        throw CourseEditConflict.stale;
      }
    }
    if (expected.isNotEmpty) throw CourseEditConflict.stale;
  }
}

class CourseOperationResult {
  const CourseOperationResult({
    required this.affectedCount,
    this.conflictCount = 0,
    this.identityChanges = const {},
  });

  final int affectedCount;
  final int conflictCount;
  final Map<String, String> identityChanges;
}

enum RestoreSkipReason { timeConflict, stableIdentity, unavailable }

class RestoreDeletedResult {
  RestoreDeletedResult({
    required this.restored,
    required Map<String, RestoreSkipReason> skippedById,
  }) : skippedById = Map.unmodifiable(skippedById);

  final int restored;
  final Map<String, RestoreSkipReason> skippedById;
  int get skipped => skippedById.length;
}
