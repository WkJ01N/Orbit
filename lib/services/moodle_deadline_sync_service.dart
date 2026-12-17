import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/moodle_history.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/services/cloud_sync_queue.dart';
import 'package:orbit/services/course_import_identity.dart';
import 'package:orbit/services/moodle_deadline_client.dart';
import 'package:orbit/services/moodle_deadline_mapper.dart';
import 'package:orbit/services/must_cas_client.dart';
import 'package:orbit/services/wemust_credential_store.dart';

class MoodleDeadlineSyncResult {
  const MoodleDeadlineSyncResult({
    required this.summary,
    required this.nextKnownActionableIds,
    this.nextKnownCompletedIds = const [],
    this.addedDeadlines = const [],
    this.removedUnreadIds = const {},
    this.validatedToken,
  });

  final MoodleSyncSummary summary;
  final List<String> nextKnownActionableIds;
  final List<String> nextKnownCompletedIds;
  final List<Deadline> addedDeadlines;
  final Set<String> removedUnreadIds;
  final String? validatedToken;
}

class MoodleDeadlineSyncService {
  MoodleDeadlineSyncService({
    required this._credentialStore,
    required this._client,
    required this._database,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final WemustCredentialStore _credentialStore;
  final MoodleDeadlineClient _client;
  final AppDatabase _database;
  final DateTime Function() _now;

  Future<MoodleDeadlineSyncResult> sync({
    required WemustSyncSettings settings,
    SchoolSyncRequest? request,
    bool history = false,
    MoodleHistoryRun? report,
  }) async {
    final (:fetched, :validatedToken) = await _fetchDeadlines(
      request,
      history,
      settings.moodleKnownActionableIds.toSet(),
      report,
    );
    request?.checkActive();
    if (history) {
      report?.count(MoodleCount.past, fetched.events.length);
      report?.count(
        MoodleCount.embeddedCompletions,
        fetched.events.where((e) => e.completedAt != null).length,
      );
      report?.progress(MoodleHistoryStage.saving);
    }
    final result = await serializeSyncChanges(
      () => _apply(settings, fetched, validatedToken, request, history),
    );
    if (history) {
      report?.count(MoodleCount.added, result.summary.added);
      report?.count(MoodleCount.updated, result.summary.updated);
      report?.count(MoodleCount.markedComplete, result.summary.completed);
    }
    return result;
  }

  Future<MoodleDeadlineSyncResult> _apply(
    WemustSyncSettings settings,
    MoodleDeadlineFetchResult fetched,
    String? validatedToken,
    SchoolSyncRequest? request,
    bool history,
  ) async {
    request?.checkActive();
    final sessions = await _database.getAllSessions();
    final existing = await _database.getDeadlines(includeDeleted: true);
    final now = _now();
    final existingById = {
      for (final deadline in existing)
        if (isMoodleDeadlineId(deadline.id)) deadline.id: deadline,
    };
    final events = {for (final event in fetched.events) event.eventId: event};
    // A deadline can move outside the query window. Keep its last observed
    // status until the action API explicitly reports a change.
    final nextKnownActionable = {
      for (final id in settings.moodleKnownActionableIds)
        if (existingById[moodleDeadlineId(id)]?.deleted == false) id,
    };

    // Remember which server completions were applied. Reopening an item in
    // Orbit must survive the next refresh of an unchanged Moodle submission.
    final seenCompleted = {
      for (final id in settings.moodleKnownCompletedIds)
        if (existingById[id]?.deleted == false) id,
    };
    final toSave = <Deadline>[];
    final added = <Deadline>[];
    final removedUnreadIds = {
      for (final id in settings.recentNewMoodleDeadlineIds)
        if (existingById[id]
            case null || Deadline(deleted: true) || Deadline(completed: true))
          id,
    };
    var updated = 0;
    var completed = 0;
    final handled = <String>{};
    for (final event in events.values) {
      if (history &&
          (!event.isAssignmentDeadline || event.dueAt.isAfter(now))) {
        continue;
      }
      final doneAt = event.completedAt ?? fetched.completions[event.eventId];
      final mapped = mapMoodleEventToNewDeadline(
        event,
        sessions: sessions,
        completedAt: doneAt,
        shiftMidnightDeadlines: settings.shiftMidnightDeadlines,
      );
      final old =
          existingById[mapped.id] ??
          (event.assignmentId == null
              ? null
              : existingById[moodleDeadlineId(
                  'assign:${event.assignmentId}',
                )]) ??
          (event.eventId.startsWith('assign:')
              ? _legacyMatch(existingById.values, mapped)
              : null);
      if (old?.deleted == true ||
          !handled.add(old?.id ?? mapped.id) ||
          (!history && old == null && !event.actionable && doneAt == null)) {
        continue;
      }
      final actionable = fetched.confirmedActionable(event);
      final wasActionable = nextKnownActionable.contains(event.eventId);
      final localId = old?.id ?? mapped.id;
      final newlyCompleted = doneAt != null && seenCompleted.add(localId);
      // A closed or not-yet-open assignment can also be non-actionable.
      // Only explicit completion/submission is evidence for assignments.
      if (doneAt != null || (actionable == false && !event.isAssignment)) {
        nextKnownActionable.remove(event.eventId);
      } else if (!history && actionable == true) {
        nextKnownActionable.add(event.eventId);
        if (!fetched.partial) seenCompleted.remove(localId);
      }
      if (old == null) {
        toSave.add(mapped);
        added.add(mapped);
        if (mapped.completed) completed++;
        continue;
      }

      // Some Moodle views omit the course entirely. Keep a local association
      // until the server provides enough information to replace it.
      final missingCourse =
          event.courseName.trim().isEmpty &&
          event.courseShortName.trim().isEmpty;
      final subject = missingCourse ? old.subject : mapped.subject;
      final courseKey = missingCourse ? old.courseKey : mapped.courseKey;
      final hasRemoteChanges =
          mapped.title != old.title ||
          subject != old.subject ||
          !mapped.dueAt.isAtSameMomentAs(old.dueAt) ||
          courseKey != old.courseKey;
      final shouldComplete =
          !old.completed &&
          (newlyCompleted ||
              (!event.isAssignment && actionable == false && wasActionable));
      if (!hasRemoteChanges && !shouldComplete) continue;

      if (hasRemoteChanges) updated++;
      if (shouldComplete) {
        completed++;
        removedUnreadIds.add(old.id);
      }
      toSave.add(
        Deadline(
          id: old.id,
          subject: subject,
          title: mapped.title,
          dueAt: mapped.dueAt,
          courseKey: courseKey,
          leadMinutes: old.leadMinutes,
          strongReminderEnabled: old.strongReminderEnabled,
          strongLeadMinutes: old.strongLeadMinutes,
          disabledReminderLeadMinutes: old.disabledReminderLeadMinutes,
          archivedAt: old.archivedAt,
          archiveHidden: old.archiveHidden,
          autoArchivePaused: old.autoArchivePaused,
          countsTowardStatistics: old.countsTowardStatistics,
          completedAt: shouldComplete ? doneAt ?? now : old.completedAt,
          batchId: old.batchId,
        ),
      );
    }

    for (final entry in fetched.completions.entries) {
      if (events.containsKey(entry.key) ||
          !nextKnownActionable.contains(entry.key)) {
        continue;
      }
      final old = existingById[moodleDeadlineId(entry.key)];
      if (old == null || old.deleted || !handled.add(old.id)) continue;
      nextKnownActionable.remove(entry.key);
      if (!seenCompleted.add(old.id) || old.completed) continue;
      toSave.add(
        old.copyWith(
          completedAt: entry.value,
          autoArchivePaused: old.autoArchivePaused,
        ),
      );
      removedUnreadIds.add(old.id);
      completed++;
    }
    request?.checkActive();
    if (toSave.isNotEmpty) await _database.saveDeadlines(toSave);
    return MoodleDeadlineSyncResult(
      summary: MoodleSyncSummary(
        isHistory: history,
        partial: fetched.partial,
        added: added.length,
        updated: updated,
        completed: completed,
        total:
            existingById.values.where((deadline) => !deadline.deleted).length +
            added.length,
        syncedAt: now,
      ),
      nextKnownActionableIds: List.unmodifiable(
        nextKnownActionable.toList()..sort(),
      ),
      nextKnownCompletedIds: List.unmodifiable(seenCompleted.toList()..sort()),
      addedDeadlines: List.unmodifiable(added),
      removedUnreadIds: Set.unmodifiable(removedUnreadIds),
      validatedToken: validatedToken,
    );
  }

  Future<({MoodleDeadlineFetchResult fetched, String? validatedToken})>
  _fetchDeadlines(
    SchoolSyncRequest? request,
    bool history,
    Set<String> pending,
    MoodleHistoryRun? report,
  ) async {
    Future<MoodleDeadlineFetchResult> fetch(String token) =>
        _client.fetchDeadlinesWithToken(
          token,
          history: history,
          report: report,
          pendingIds: pending,
          request: request,
        );
    final cached = await _credentialStore.readCachedMoodleToken();
    request?.checkActive();
    if (cached != null && cached.trim().isNotEmpty) {
      try {
        return (fetched: await fetch(cached), validatedToken: cached);
      } on WemustClientException catch (error) {
        if (error.code != WemustAuthErrorCode.tokenExpired) rethrow;
      }
    }

    request?.checkActive();
    await _credentialStore.clearMoodleToken();
    final credentials = await _credentialStore.readCredentials();
    request?.checkActive();
    if (credentials == null) {
      throw const WemustClientException(
        WemustAuthErrorCode.missingCredentials,
        '请输入学号和密码。',
      );
    }

    final String token;
    try {
      token = await _client.loginAndFetchToken(
        username: credentials.username,
        password: credentials.password,
      );
    } on WemustClientException catch (error) {
      request?.checkActive();
      if (error.code != WemustAuthErrorCode.pageStructureChanged &&
          error.code != WemustAuthErrorCode.tokenMissing) {
        rethrow;
      }
      return (
        fetched: await _client.fetchDeadlinesViaWebSession(
          username: credentials.username,
          password: credentials.password,
          history: history,
          report: report,
          request: request,
        ),
        validatedToken: null,
      );
    }

    request?.checkActive();
    final fetched = await fetch(token);
    request?.checkActive();
    await _credentialStore.saveMoodleToken(token);
    return (fetched: fetched, validatedToken: token);
  }
}

// Only needed when the server omits the original calendar id. Do not merge
// two assignments with the same name or match a user-created DDL.
Deadline? _legacyMatch(Iterable<Deadline> existing, Deadline mapped) {
  final subject = courseSearchKey(mapped.subject);
  final matches = existing.where(
    (d) =>
        d.dueAt.isAtSameMomentAs(mapped.dueAt) &&
        (d.title == mapped.title ||
            d.title == '${mapped.title} is due' ||
            d.title == '${mapped.title} due') &&
        RegExp(r'^moodle:\d+$').hasMatch(d.id) &&
        courseSearchKey(deadlineCourseLabel(d)) == subject,
  );
  return matches.length == 1 ? matches.single : null;
}
