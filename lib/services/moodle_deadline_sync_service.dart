import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/services/cloud_sync_queue.dart';
import 'package:orbit/services/moodle_deadline_client.dart';
import 'package:orbit/services/moodle_deadline_mapper.dart';
import 'package:orbit/services/must_cas_client.dart';
import 'package:orbit/services/wemust_credential_store.dart';

class MoodleDeadlineSyncResult {
  const MoodleDeadlineSyncResult({
    required this.summary,
    required this.nextKnownActionableIds,
    this.validatedToken,
  });

  final MoodleSyncSummary summary;
  final List<String> nextKnownActionableIds;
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
  }) async {
    final (:fetched, :validatedToken) = await _fetchDeadlines();
    return serializeSyncChanges(
      () => _apply(settings, fetched, validatedToken),
    );
  }

  Future<MoodleDeadlineSyncResult> _apply(
    WemustSyncSettings settings,
    MoodleDeadlineFetchResult fetched,
    String? validatedToken,
  ) async {
    final sessions = await _database.getAllSessions();
    final existing = await _database.getDeadlines(includeDeleted: true);
    final now = _now();
    final existingById = {
      for (final deadline in existing)
        if (isMoodleDeadlineId(deadline.id)) deadline.id: deadline,
    };
    final events = {for (final event in fetched.events) event.eventId: event};
    final previouslyActionable = settings.moodleKnownActionableIds.toSet();
    final canDetectMissingEvents =
        fetched.usedActionEventsApi && fetched.hasCompleteActionEvents;
    final nextKnownActionable = canDetectMissingEvents
        ? <String>{}
        : {...previouslyActionable};

    final toSave = <Deadline>[];
    var added = 0;
    var updated = 0;
    var completed = 0;
    for (final event in events.values) {
      if (fetched.usedActionEventsApi && event.hasActionStatus) {
        if (event.actionable) {
          nextKnownActionable.add(event.eventId);
        } else {
          nextKnownActionable.remove(event.eventId);
        }
      }

      final old = existingById[moodleDeadlineId(event.eventId)];
      if (old?.deleted == true || (old == null && !event.actionable)) {
        continue;
      }
      final mapped = mapMoodleEventToNewDeadline(
        event,
        sessions: sessions,
        shiftMidnightDeadlines: settings.shiftMidnightDeadlines,
      );
      if (old == null) {
        toSave.add(mapped);
        added++;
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
          fetched.usedActionEventsApi &&
          event.hasActionStatus &&
          !event.actionable &&
          !old.completed &&
          previouslyActionable.contains(event.eventId);
      if (!hasRemoteChanges && !shouldComplete) continue;

      if (hasRemoteChanges) updated++;
      if (shouldComplete) completed++;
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
          completedAt: shouldComplete ? now : old.completedAt,
          batchId: old.batchId,
        ),
      );
    }

    if (canDetectMissingEvents) {
      for (final old in existingById.values) {
        final eventId = old.id.substring(kMoodleDeadlineIdPrefix.length);
        if (old.deleted ||
            old.completed ||
            !previouslyActionable.contains(eventId) ||
            events.containsKey(eventId) ||
            old.dueAt.isBefore(fetched.windowStart) ||
            old.dueAt.isAfter(fetched.windowEnd)) {
          continue;
        }
        toSave.add(
          old.copyWith(
            completedAt: now,
            autoArchivePaused: old.autoArchivePaused,
          ),
        );
        completed++;
      }
    }

    if (toSave.isNotEmpty) await _database.saveDeadlines(toSave);
    return MoodleDeadlineSyncResult(
      summary: MoodleSyncSummary(
        added: added,
        updated: updated,
        completed: completed,
        total:
            existingById.values.where((deadline) => !deadline.deleted).length +
            added,
        syncedAt: now,
      ),
      nextKnownActionableIds: List.unmodifiable(
        nextKnownActionable.toList()..sort(),
      ),
      validatedToken: validatedToken,
    );
  }

  Future<({MoodleDeadlineFetchResult fetched, String? validatedToken})>
  _fetchDeadlines() async {
    final cached = await _credentialStore.readCachedMoodleToken();
    if (cached != null && cached.trim().isNotEmpty) {
      try {
        return (
          fetched: await _client.fetchDeadlinesWithToken(cached),
          validatedToken: cached,
        );
      } on WemustClientException catch (error) {
        if (error.code != WemustAuthErrorCode.tokenExpired) rethrow;
      }
    }

    await _credentialStore.clearMoodleToken();
    final credentials = await _credentialStore.readCredentials();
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
      if (error.code != WemustAuthErrorCode.pageStructureChanged &&
          error.code != WemustAuthErrorCode.tokenMissing) {
        rethrow;
      }
      return (
        fetched: await _client.fetchDeadlinesViaWebSession(
          username: credentials.username,
          password: credentials.password,
        ),
        validatedToken: null,
      );
    }

    final fetched = await _client.fetchDeadlinesWithToken(token);
    await _credentialStore.saveMoodleToken(token);
    return (fetched: fetched, validatedToken: token);
  }
}
