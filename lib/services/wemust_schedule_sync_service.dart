import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:orbit/data/repositories/schedule_repository.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/services/cloud_sync_queue.dart';
import 'package:orbit/services/must_cas_client.dart' show SchoolSyncRequest;
import 'package:orbit/services/secure_key_value_store.dart';
import 'package:orbit/services/semester_service.dart';
import 'package:orbit/services/term_code.dart' show termCodeRange;
import 'package:orbit/services/wemust_credential_store.dart';
import 'package:orbit/services/wemust_lesson_mapper.dart';
import 'package:orbit/services/wemust_timetable_client.dart';
import 'package:uuid/uuid.dart';

enum WemustRemovalChoice { keep, replace }

typedef WemustRemovalPrompt =
    Future<WemustRemovalChoice?> Function(int removed, int replaced);

class WemustImportCancelled implements Exception {
  const WemustImportCancelled();
}

class WemustIncrementalSyncPlan {
  const WemustIncrementalSyncPlan({
    required this.summary,
    required this.upsert,
    required this.deleteIds,
    required this.identityChanges,
  });

  final WemustSyncSummary summary;
  final List<CourseSession> upsert;
  final List<String> deleteIds;
  final Map<String, String> identityChanges;
}

bool _belongsToTerm(String? source, String termSource) =>
    source == termSource || source?.startsWith('$termSource:') == true;

/// Computes a change set for one WeMUST term from the active local schedule.
WemustIncrementalSyncPlan planWemustIncrementalSync({
  required String termCode,
  required List<CourseSession> fetched,
  required List<CourseSession> existing,
  required DateTime syncedAt,
  String? owner,
  Set<String> replaceIds = const {},
  bool coursesComplete = true,
  bool examsComplete = true,
  WemustExamDiagnostics? examDiagnostics,
}) {
  final termSource = wemustSourceForTerm(termCode);
  final source = owner == null ? termSource : '$termSource:$owner';
  final existingById = {for (final session in existing) session.id: session};
  final owned = existing.where((s) => s.sourceFile == source);
  // Even a reviewed replacement must never touch a manual or foreign import.
  final replacements = {
    for (final id in replaceIds)
      if (_belongsToTerm(existingById[id]?.sourceFile, termSource) &&
          existingById[id]?.sourceFile != source)
        id,
  };
  final fetchedById = <String, CourseSession>{
    for (final session in fetched)
      if (session.sourceFile == termSource &&
          (session.semester.trim().isEmpty ||
              session.semester.trim() == termCode))
        session.id: owner == null
            ? session
            : session.copyWith(sourceFile: source),
  };
  final upsert = <String, CourseSession>{};
  final addedByMeeting = <_MeetingKey, List<CourseSession>>{};
  var added = 0;
  var updated = 0;
  var imported = 0;
  for (final incoming in fetchedById.values) {
    final old = existingById[incoming.id];
    if (old != null && old.kind != incoming.kind) continue;
    // Never migrate notes, aliases or recurrence metadata across accounts.
    if (old != null && replacements.contains(incoming.id)) {
      imported++;
      updated++;
      upsert[incoming.id] = old.sourceFile == termSource
          ? _mergeLesson(old, incoming)
          : incoming;
      continue;
    }
    // Only courses can upgrade a matching Excel import. Exam IDs are stable
    // across reschedules and may also occur in independently imported files.
    if (old != null &&
        old.sourceFile != source &&
        (old.isExam ||
            (old.sourceFile?.trim().isEmpty ?? true) ||
            isWemustSource(old.sourceFile))) {
      continue;
    }
    imported++;
    if (old == null) {
      added++;
      upsert[incoming.id] = incoming;
      if (!incoming.isExam) {
        (addedByMeeting[_meetingKey(incoming)] ??= []).add(incoming);
      }
    } else {
      final merged = _mergeLesson(
        old,
        incoming,
        coursesComplete: coursesComplete,
      );
      if (!_hasLessonChanges(old, merged)) continue;
      updated++;
      upsert[incoming.id] = merged;
    }
  }

  // A snapshot containing only collisions is no more authoritative than
  // an empty snapshot for removing a previously imported term.
  if (imported == 0 && (owned.isNotEmpty || replacements.isNotEmpty)) {
    throw const WemustClientException(
      WemustAuthErrorCode.unexpectedResponse,
      'WeMUST 未返回可导入的课程或考试，已保留原课表。',
    );
  }

  final deleteIds = <String>[];
  final removedByMeeting = <_MeetingKey, List<CourseSession>>{};
  for (final old in existing) {
    if (old.sourceFile != source && !replacements.contains(old.id)) continue;
    if (fetchedById.containsKey(old.id)) continue;
    if (old.isExam ? !examsComplete : !coursesComplete) continue;
    deleteIds.add(old.id);
    if (old.isExam || old.sourceFile != source) continue;
    (removedByMeeting[_meetingKey(old)] ??= []).add(old);
  }

  final identityChanges = <String, String>{};
  for (final entry in removedByMeeting.entries) {
    final candidates = addedByMeeting[entry.key];
    if (entry.value.length != 1 || candidates?.length != 1) continue;
    final old = entry.value.single;
    final incoming = candidates!.single;
    identityChanges[old.id] = incoming.id;
    upsert[incoming.id] = _mergeLesson(old, incoming);
  }

  return WemustIncrementalSyncPlan(
    summary: WemustSyncSummary(
      termCode: termCode,
      examDiagnostics: examDiagnostics,
      added: added,
      updated: updated,
      removed: deleteIds.length,
      total: imported,
      syncedAt: syncedAt,
    ),
    upsert: List.unmodifiable(upsert.values),
    deleteIds: List.unmodifiable(deleteIds),
    identityChanges: Map.unmodifiable(identityChanges),
  );
}

// Keep local metadata on a unique move as on an in-place edit. copyWith
// clears the old period index when the meeting moves to a different time.
CourseSession _mergeLesson(
  CourseSession old,
  CourseSession incoming, {
  bool coursesComplete = true,
}) {
  final note = incoming.isExam
      ? mergeWemustExamNote(old.note, incoming.note)
      : old.note;
  return old.copyWith(
    id: incoming.id,
    classType: incoming.classType,
    room: incoming.room,
    date: incoming.date,
    weekday: incoming.weekday,
    courseName: incoming.courseName,
    courseCode: incoming.courseCode,
    section: incoming.section,
    startAt: incoming.startAt,
    endAt: incoming.endAt,
    teachers: incoming.teachers,
    faculty: incoming.faculty,
    semester: incoming.semester,
    sourceFile: incoming.sourceFile,
    autoArchivePaused: old.autoArchivePaused,
    linkedCourseKey: incoming.isExam ? incoming.linkedCourseKey : null,
    clearLinkedCourseKey:
        coursesComplete && incoming.isExam && incoming.linkedCourseKey == null,
    note: note,
    clearNote: note == null,
  );
}

bool _hasLessonChanges(CourseSession old, CourseSession incoming) =>
    old.courseName != incoming.courseName ||
    old.courseCode != incoming.courseCode ||
    old.section != incoming.section ||
    old.linkedCourseKey != incoming.linkedCourseKey ||
    old.note != incoming.note ||
    old.date != incoming.date ||
    old.weekday != incoming.weekday ||
    old.room != incoming.room ||
    old.startAt != incoming.startAt ||
    old.endAt != incoming.endAt ||
    !listEquals(old.teachers, incoming.teachers) ||
    old.faculty != incoming.faculty ||
    old.classType != incoming.classType ||
    old.semester != incoming.semester ||
    old.sourceFile != incoming.sourceFile;

typedef _MeetingKey = (int, int, int, String, String);

_MeetingKey _meetingKey(CourseSession session) => (
  session.date.year,
  session.date.month,
  session.date.day,
  session.courseCode,
  session.section,
);

class WemustScheduleSyncResult {
  const WemustScheduleSyncResult({
    required this.summary,
    required this.terms,
    this.studentName,
    this.studentNo,
    this.identityChanges = const {},
  });

  final WemustSyncSummary summary;
  final List<String> terms;
  final String? studentName;
  final String? studentNo;
  final Map<String, String> identityChanges;
}

class WemustSignInResult {
  const WemustSignInResult({required this.syncResult, required this.token});

  final WemustScheduleSyncResult syncResult;
  final String token;
}

typedef _Download = ({
  String termCode,
  List<String> terms,
  ({DateTime start, DateTime end}) range,
  WemustTermFetchResult timetable,
});

class WemustScheduleSyncService {
  WemustScheduleSyncService({
    required this._credentialStore,
    required this._client,
    required this._repository,
    SecureKeyValueStore? ownershipStorage,
    DateTime Function()? now,
  }) : _ownershipStorage = ownershipStorage ?? FlutterSecureKeyValueStore(),
       _now = now ?? DateTime.now;

  final WemustCredentialStore _credentialStore;
  final WemustTimetableClient _client;
  final ScheduleRepository _repository;
  final SecureKeyValueStore _ownershipStorage;
  final DateTime Function() _now;

  Future<WemustSignInResult> signInAndImport({
    required String username,
    required String password,
    required WemustSyncSettings settings,
    required bool preferEnglish,
    String? overrideTerm,
    SchoolSyncRequest? request,
    WemustRemovalPrompt? confirmRemoval,
    Future<void> Function(WemustSignInResult)? beforeCommit,
  }) async {
    Future<String> login() {
      request?.checkActive();
      return _client.loginAndFetchToken(username: username, password: password);
    }

    final fetched = await _downloadWithRetry(
      token: await login(),
      selectedTerm: overrideTerm ?? settings.selectedTerm,
      refreshToken: login,
      request: request,
    );
    final result = await _apply(
      fetched.download,
      preferEnglish,
      username: username,
      request: request,
      confirmRemoval: confirmRemoval,
      beforeCommit: (result) async {
        await beforeCommit?.call(
          WemustSignInResult(syncResult: result, token: fetched.token),
        );
      },
    );
    return WemustSignInResult(syncResult: result, token: fetched.token);
  }

  Future<WemustScheduleSyncResult> sync({
    required WemustSyncSettings settings,
    required bool preferEnglish,
    String? overrideTerm,
    SchoolSyncRequest? request,
    WemustRemovalPrompt? confirmRemoval,
  }) async {
    final credentials = await _credentialStore.readCredentials();
    if (credentials == null) {
      throw const WemustClientException(
        WemustAuthErrorCode.missingCredentials,
        '请输入学号和密码。',
      );
    }
    Future<String> login() async {
      request?.checkActive();
      final token = await _client.loginAndFetchToken(
        username: credentials.username,
        password: credentials.password,
      );
      request?.checkActive();
      await _credentialStore.saveToken(token);
      return token;
    }

    final token = await _credentialStore.readCachedToken() ?? await login();
    final fetched = await _downloadWithRetry(
      token: token,
      selectedTerm: overrideTerm ?? settings.selectedTerm,
      refreshToken: login,
      invalidateToken: _credentialStore.clearToken,
      request: request,
    );
    return _apply(
      fetched.download,
      preferEnglish,
      username: credentials.username,
      expectedStudentNo:
          (await _credentialStore.readStudentIdentity())?.studentNo,
      request: request,
      confirmRemoval: confirmRemoval,
      beforeCommit: (result) async {
        final number = result.studentNo ?? settings.studentNo;
        final name = result.studentName ?? settings.studentName;
        if (name != settings.studentName || number != settings.studentNo) {
          await _credentialStore.saveStudentIdentity(
            studentName: name,
            studentNo: number,
          );
        }
      },
    );
  }

  Future<({String token, _Download download})> _downloadWithRetry({
    required String token,
    required String? selectedTerm,
    required Future<String> Function() refreshToken,
    Future<void> Function()? invalidateToken,
    SchoolSyncRequest? request,
  }) async {
    var activeToken = token;
    for (var retried = false; ; retried = true) {
      try {
        return (
          token: activeToken,
          download: await _download(activeToken, selectedTerm, request),
        );
      } on WemustClientException catch (error) {
        if (error.code != WemustAuthErrorCode.tokenExpired) rethrow;
        request?.checkActive();
        await invalidateToken?.call();
        if (retried) rethrow;
        activeToken = await refreshToken();
      }
    }
  }

  Future<_Download> _download(
    String token,
    String? selectedTerm,
    SchoolSyncRequest? request,
  ) async {
    request?.checkActive();
    final terms = await _client.fetchTerms(token);
    request?.checkActive();
    var termCode = selectedTerm?.trim();
    if (termCode == null || termCode.isEmpty) {
      final sessions = await _repository.getAllSessions();
      request?.checkActive();
      termCode = SemesterService(sessions: sessions).currentCode(terms, _now());
    }
    if (termCode == null || termCodeRange(termCode) == null) {
      throw const WemustClientException(
        WemustAuthErrorCode.unexpectedResponse,
        '未取得 WeMUST 学期。',
      );
    }
    final range = await _client.resolveTermDateRange(token, termCode);
    request?.checkActive();
    final timetable = await _client.fetchTermLessons(
      token: token,
      termCode: termCode,
      start: range.start,
      end: range.end,
      includeCourseExams: true,
    );
    request?.checkActive();
    return (
      termCode: termCode,
      terms: terms,
      range: range,
      timetable: timetable,
    );
  }

  Future<WemustScheduleSyncResult> _apply(
    _Download fetched,
    bool preferEnglish, {
    required String username,
    String? expectedStudentNo,
    required SchoolSyncRequest? request,
    required WemustRemovalPrompt? confirmRemoval,
    required Future<void> Function(WemustScheduleSyncResult) beforeCommit,
  }) async {
    request?.checkActive();
    final timetable = fetched.timetable;
    final numbers = {
      if (timetable.studentNumber case final number?) number.trim(),
      for (final row in timetable.lessons.followedBy(timetable.exams))
        if (row['currUserno'] case final number?) number.toString().trim(),
    }..remove('');
    if (numbers.length > 1) {
      throw const WemustClientException(
        WemustAuthErrorCode.unexpectedResponse,
        'WeMUST 课表身份不一致。',
      );
    }
    final studentNo = numbers.firstOrNull;
    if (expectedStudentNo != null &&
        studentNo != null &&
        studentNo != expectedStudentNo) {
      // A cached session cannot authorize an account switch.
      await _credentialStore.clearToken();
      throw const WemustClientException(
        WemustAuthErrorCode.tokenExpired,
        'WeMUST 课表身份已变更，请重新登录。',
      );
    }
    // The date endpoint can overlap neighboring terms. Filter before mapping
    // so an adjacent term cannot win the mapper's session ID deduplication.
    final natural = termCodeRange(fetched.termCode)!;
    bool sameTerm(Map<String, dynamic> row, {bool exam = false}) {
      final code = wemustRowTermCode(row);
      if (code != null) return code == fetched.termCode;
      // Untagged date-window rows cannot claim a neighboring term's buffer.
      // A missing/invalid date is handled by the mapper's failure policy.
      final date = wemustRowDate(row, exam: exam);
      if (date == null) return true;
      if (date.isBefore(natural.start) || date.isAfter(natural.end)) {
        return false;
      }
      return pickCurrentTermCode([...fetched.terms, fetched.termCode], date) ==
          fetched.termCode;
    }

    final lessons = timetable.lessons.where(sameTerm).toList();
    final courses = mapWemustLessonsToSessions(
      lessons,
      termCode: fetched.termCode,
      preferEnglish: preferEnglish,
      onMalformedLesson: () => throw const WemustClientException(
        WemustAuthErrorCode.unexpectedResponse,
        'WeMUST 课程时间无效，已停止同步。',
      ),
    );
    // A partial list row may be unusable when optional details fail. Still
    // import valid rows, but don't interpret missing exams as withdrawals.
    final matching = timetable.exams
        .where((row) => sameTerm(row, exam: true))
        .toList();
    var invalid = 0;
    final exams = mapWemustExamsToSessions(
      matching,
      termCode: fetched.termCode,
      preferEnglish: preferEnglish,
      courseSessions: courses,
      onMalformedExam: () => invalid++,
    );
    // Archives can omit either list entirely. A supplemental exam is not
    // evidence that the student's previously saved classes were removed.
    final coursesComplete = lessons.isNotEmpty || exams.isEmpty;
    final examsComplete = invalid == 0 && matching.isNotEmpty;
    final diagnostics = WemustExamDiagnostics(
      start: fetched.range.start,
      end: fetched.range.end,
      windows: timetable.windowCount,
      raw: timetable.rawExamCount ?? timetable.exams.length,
      courseRows: timetable.courseExamCount,
      mapped: exams.length,
      filtered: timetable.exams.length - matching.length,
      invalid: invalid,
      detailFailures: timetable.detailFailures,
    );
    final sessions = [...courses, ...exams];
    final source = wemustSourceForTerm(fetched.termCode);
    final key = 'orbit.wemust.import_owner.${fetched.termCode}';
    // This proof stays in secure storage across sign-out. Only a random
    // per-term UUID goes into the schedule, never a hash of the student ID.
    // Exam-only windows may omit currUserno. Use the signed-in identity in
    // that case so the same account can refresh its own rows.
    final ownerNumber = studentNo ?? expectedStudentNo ?? username.trim();
    String proof(String id) => sha256
        .convert(utf8.encode(jsonEncode([id, username.trim(), ownerNumber])))
        .toString();
    Map<String, String?>? reviewed;
    WemustRemovalChoice? choice;
    while (true) {
      final result = await serializeSyncChanges(() async {
        request?.checkActive();
        final saved = await _ownershipStorage.read(key);
        final previousId = saved?.split('|').first;
        final sameOwner =
            previousId != null &&
            Uuid.isValidUUID(fromString: previousId) &&
            saved == '$previousId|${proof(previousId)}';
        final id = sameOwner ? previousId : const Uuid().v4();
        final existing = await _repository.getAllSessions();
        request?.checkActive();
        final term = existing.where(
          (row) => _belongsToTerm(row.sourceFile, source),
        );
        // Kept rows remain independent on subsequent updates. A lost secure
        // record or a restored schedule cannot grant permission to delete.
        final hasOwned = term.any((row) => row.sourceFile == '$source:$id');
        final affected = {
          if (!hasOwned)
            for (final row in term)
              if (row.isExam
                  ? examsComplete || exams.any((e) => e.id == row.id)
                  : coursesComplete)
                row.id: row.sourceFile,
        };
        final approved = mapEquals(reviewed, affected);
        final plan = planWemustIncrementalSync(
          termCode: fetched.termCode,
          fetched: sessions,
          existing: existing,
          syncedAt: _now(),
          owner: id,
          examDiagnostics: diagnostics,
          coursesComplete: coursesComplete,
          examsComplete: examsComplete,
          replaceIds: approved && choice == WemustRemovalChoice.keep
              ? const {}
              : affected.keys.toSet(),
        );
        if (affected.isNotEmpty &&
            !approved &&
            (plan.deleteIds.isNotEmpty ||
                term.any((row) => row.sourceFile != source))) {
          reviewed = affected;
          return null;
        }
        final result = WemustScheduleSyncResult(
          summary: plan.summary,
          terms: List.unmodifiable(fetched.terms),
          studentName: timetable.studentName,
          studentNo: studentNo,
          identityChanges: plan.identityChanges,
        );
        await beforeCommit(result);
        request?.checkActive();
        if (!sameOwner && plan.summary.hasChanges) {
          await _ownershipStorage.write(key, '$id|${proof(id)}');
        }
        request?.checkActive();
        if (plan.summary.hasChanges) {
          await _repository.applyWemustIncrementalSync(
            deleteIds: plan.deleteIds,
            upsert: plan.upsert,
            identityChanges: plan.identityChanges,
          );
        }
        return result;
      });
      if (result != null) return result;
      // Never hold the shared local change queue while showing a dialog.
      request?.checkActive();
      final replaced = sessions
          .where((row) => reviewed!.containsKey(row.id))
          .length;
      choice = await confirmRemoval?.call(
        reviewed!.length - replaced,
        replaced,
      );
      if (choice == null) throw const WemustImportCancelled();
    }
  }
}
