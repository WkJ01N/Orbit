import 'package:flutter/foundation.dart';
import 'package:orbit/data/repositories/schedule_repository.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/services/cloud_sync_queue.dart';
import 'package:orbit/services/wemust_credential_store.dart';
import 'package:orbit/services/wemust_lesson_mapper.dart';
import 'package:orbit/services/wemust_timetable_client.dart';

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

/// Computes a change set for one WeMUST term from the active local schedule.
WemustIncrementalSyncPlan planWemustIncrementalSync({
  required String termCode,
  required List<CourseSession> fetched,
  required List<CourseSession> existing,
  required DateTime syncedAt,
}) {
  final source = wemustSourceForTerm(termCode);
  final existingById = {for (final session in existing) session.id: session};
  final owned = existing.where((s) => !s.isExam && s.sourceFile == source);
  final fetchedById = <String, CourseSession>{
    for (final session in fetched)
      if (!session.isExam && session.sourceFile == source) session.id: session,
  };
  final upsert = <String, CourseSession>{};
  final addedByMeeting = <_MeetingKey, List<CourseSession>>{};
  var added = 0;
  var updated = 0;
  var imported = 0;
  for (final incoming in fetchedById.values) {
    final old = existingById[incoming.id];
    // Session IDs omit both the source and the term. Keep manual courses
    // and other terms independent, while still upgrading matching imports.
    if (old != null &&
        (old.isExam ||
            (old.sourceFile?.trim().isEmpty ?? true) ||
            (isWemustSource(old.sourceFile) && old.sourceFile != source))) {
      continue;
    }
    imported++;
    if (old == null) {
      added++;
      upsert[incoming.id] = incoming;
      (addedByMeeting[_meetingKey(incoming)] ??= []).add(incoming);
    } else if (_hasLessonChanges(old, incoming)) {
      updated++;
      upsert[incoming.id] = _mergeLesson(old, incoming);
    }
  }

  // A snapshot containing only collisions is no more authoritative than
  // an empty snapshot for removing a previously imported term.
  if (imported == 0 && owned.isNotEmpty) {
    throw const WemustClientException(
      WemustAuthErrorCode.unexpectedResponse,
      'WeMUST 未返回可导入课程，已保留此前导入的课程。',
    );
  }

  final deleteIds = <String>[];
  final removedByMeeting = <_MeetingKey, List<CourseSession>>{};
  for (final old in owned) {
    if (fetchedById.containsKey(old.id)) continue;
    deleteIds.add(old.id);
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
CourseSession _mergeLesson(CourseSession old, CourseSession incoming) =>
    old.copyWith(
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
    );

bool _hasLessonChanges(CourseSession old, CourseSession incoming) =>
    old.courseName != incoming.courseName ||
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
  WemustTermFetchResult lessons,
});

class WemustScheduleSyncService {
  WemustScheduleSyncService({
    required this._credentialStore,
    required this._client,
    required this._repository,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final WemustCredentialStore _credentialStore;
  final WemustTimetableClient _client;
  final ScheduleRepository _repository;
  final DateTime Function() _now;

  Future<WemustSignInResult> signInAndImport({
    required String username,
    required String password,
    required WemustSyncSettings settings,
    required bool preferEnglish,
    String? overrideTerm,
  }) async {
    Future<String> login() =>
        _client.loginAndFetchToken(username: username, password: password);

    final fetched = await _downloadWithRetry(
      token: await login(),
      selectedTerm: overrideTerm ?? settings.selectedTerm,
      refreshToken: login,
    );
    return WemustSignInResult(
      syncResult: await _apply(fetched.download, preferEnglish),
      token: fetched.token,
    );
  }

  Future<WemustScheduleSyncResult> sync({
    required WemustSyncSettings settings,
    required bool preferEnglish,
    String? overrideTerm,
  }) async {
    final token = await _credentialStore.readCachedToken() ?? await _login();
    final fetched = await _downloadWithRetry(
      token: token,
      selectedTerm: overrideTerm ?? settings.selectedTerm,
      refreshToken: _login,
      invalidateToken: _credentialStore.clearToken,
    );
    return _apply(fetched.download, preferEnglish);
  }

  Future<String> _login() async {
    final credentials = await _credentialStore.readCredentials();
    if (credentials == null) {
      throw const WemustClientException(
        WemustAuthErrorCode.missingCredentials,
        '请输入学号和密码。',
      );
    }
    final token = await _client.loginAndFetchToken(
      username: credentials.username,
      password: credentials.password,
    );
    await _credentialStore.saveToken(token);
    return token;
  }

  Future<({String token, _Download download})> _downloadWithRetry({
    required String token,
    required String? selectedTerm,
    required Future<String> Function() refreshToken,
    Future<void> Function()? invalidateToken,
  }) async {
    var activeToken = token;
    for (var retried = false; ; retried = true) {
      try {
        return (
          token: activeToken,
          download: await _download(activeToken, selectedTerm),
        );
      } on WemustClientException catch (error) {
        if (error.code != WemustAuthErrorCode.tokenExpired) rethrow;
        await invalidateToken?.call();
        if (retried) rethrow;
        activeToken = await refreshToken();
      }
    }
  }

  Future<_Download> _download(String token, String? selectedTerm) async {
    final terms = await _client.fetchTerms(token);
    final termCode = selectedTerm ?? pickCurrentTermCode(terms, _now());
    if (termCode == null) {
      throw const WemustClientException(
        WemustAuthErrorCode.unexpectedResponse,
        '未取得 WeMUST 学期。',
      );
    }
    final range = await _client.resolveTermDateRange(token, termCode);
    final lessons = await _client.fetchTermLessons(
      token: token,
      termCode: termCode,
      start: range.start,
      end: range.end,
    );
    return (termCode: termCode, terms: terms, lessons: lessons);
  }

  Future<WemustScheduleSyncResult> _apply(
    _Download fetched,
    bool preferEnglish,
  ) => serializeSyncChanges(() async {
    // The date endpoint can overlap neighboring terms. Filter before mapping
    // so an adjacent term cannot win the mapper's session ID deduplication.
    final sameTerm = fetched.lessons.lessons.where((lesson) {
      final termCode = lesson['termCode']?.toString().trim();
      return termCode == null ||
          termCode.isEmpty ||
          termCode == fetched.termCode;
    });
    final sessions = mapWemustLessonsToSessions(
      sameTerm.toList(),
      termCode: fetched.termCode,
      preferEnglish: preferEnglish,
      onMalformedLesson: () => throw const WemustClientException(
        WemustAuthErrorCode.unexpectedResponse,
        'WeMUST 课程时间无效，已停止同步。',
      ),
    );
    final plan = planWemustIncrementalSync(
      termCode: fetched.termCode,
      fetched: sessions,
      existing: await _repository.getAllSessions(),
      syncedAt: _now(),
    );
    if (plan.summary.hasChanges) {
      await _repository.applyWemustIncrementalSync(
        deleteIds: plan.deleteIds,
        upsert: plan.upsert,
        identityChanges: plan.identityChanges,
      );
    }
    return WemustScheduleSyncResult(
      summary: plan.summary,
      terms: List.unmodifiable(fetched.terms),
      studentName: fetched.lessons.studentName,
      studentNo: fetched.lessons.studentNumber,
      identityChanges: plan.identityChanges,
    );
  });
}
