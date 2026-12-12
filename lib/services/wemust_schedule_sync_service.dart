import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:orbit/data/repositories/schedule_repository.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/services/cloud_sync_queue.dart';
import 'package:orbit/services/must_cas_client.dart' show SchoolSyncRequest;
import 'package:orbit/services/secure_key_value_store.dart';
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

/// Computes a change set for one WeMUST term from the active local schedule.
WemustIncrementalSyncPlan planWemustIncrementalSync({
  required String termCode,
  required List<CourseSession> fetched,
  required List<CourseSession> existing,
  required DateTime syncedAt,
  String? owner,
  Set<String> replaceIds = const {},
}) {
  final termSource = wemustSourceForTerm(termCode);
  final source = owner == null ? termSource : '$termSource:$owner';
  final existingById = {for (final session in existing) session.id: session};
  final owned = existing.where((s) => !s.isExam && s.sourceFile == source);
  final fetchedById = <String, CourseSession>{
    for (final session in fetched)
      if (!session.isExam && session.sourceFile == termSource)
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
    // Never migrate notes, aliases or recurrence metadata across accounts.
    if (replaceIds.contains(incoming.id)) {
      imported++;
      updated++;
      upsert[incoming.id] = old != null && old.sourceFile == termSource
          ? _mergeLesson(old, incoming)
          : incoming;
      continue;
    }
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
  if (imported == 0 && (owned.isNotEmpty || replaceIds.isNotEmpty)) {
    throw const WemustClientException(
      WemustAuthErrorCode.unexpectedResponse,
      'WeMUST 未返回可导入课程，已保留此前导入的课程。',
    );
  }

  final deleteIds = replaceIds
      .where((id) => !fetchedById.containsKey(id))
      .toList();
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
    final termCode = selectedTerm ?? pickCurrentTermCode(terms, _now());
    if (termCode == null) {
      throw const WemustClientException(
        WemustAuthErrorCode.unexpectedResponse,
        '未取得 WeMUST 学期。',
      );
    }
    final range = await _client.resolveTermDateRange(token, termCode);
    request?.checkActive();
    final lessons = await _client.fetchTermLessons(
      token: token,
      termCode: termCode,
      start: range.start,
      end: range.end,
    );
    request?.checkActive();
    return (termCode: termCode, terms: terms, lessons: lessons);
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
    final numbers = {
      if (fetched.lessons.studentNumber case final number?) number.trim(),
      for (final lesson in fetched.lessons.lessons)
        if (lesson['currUserno'] case final String number) number.trim(),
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
    final source = wemustSourceForTerm(fetched.termCode);
    final key = 'orbit.wemust.import_owner.${fetched.termCode}';
    // This proof stays in secure storage across sign-out. Only a random
    // per-term UUID goes into the schedule, never a hash of the student ID.
    String proof(String id) => sha256
        .convert(utf8.encode(jsonEncode([id, username.trim(), studentNo])))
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
          (row) =>
              !row.isExam &&
              (row.sourceFile == source ||
                  row.sourceFile?.startsWith('$source:') == true),
        );
        // Kept rows remain independent on subsequent updates. A lost secure
        // record or a restored schedule cannot grant permission to delete.
        final hasOwned = term.any((row) => row.sourceFile == '$source:$id');
        final affected = {
          if (!hasOwned)
            for (final row in term) row.id: row.sourceFile,
        };
        final approved = mapEquals(reviewed, affected);
        final plan = planWemustIncrementalSync(
          termCode: fetched.termCode,
          fetched: sessions,
          existing: existing,
          syncedAt: _now(),
          owner: id,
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
          studentName: fetched.lessons.studentName,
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
