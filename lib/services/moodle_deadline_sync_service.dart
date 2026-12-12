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
    this.addedDeadlines = const [],
    this.removedUnreadIds = const {},
    this.validatedToken,
  });

  final MoodleSyncSummary summary;
  final List<String> nextKnownActionableIds;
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
  }) async {
    final (:fetched, :validatedToken) = await _fetchDeadlines(request);
    request?.checkActive();
    return serializeSyncChanges(
      () => _apply(settings, fetched, validatedToken, request),
    );
  }

  Future<MoodleDeadlineSyncResult> _apply(
    WemustSyncSettings settings,
    MoodleDeadlineFetchResult fetched,
    String? validatedToken,
    SchoolSyncRequest? request,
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
    for (final event in events.values) {
      final old = existingById[moodleDeadlineId(event.eventId)];
      if (old?.deleted == true || (old == null && !event.actionable)) {
        continue;
      }
      final actionable = fetched.confirmedActionable(event);
      final wasActionable = nextKnownActionable.contains(event.eventId);
      if (actionable == true) {
        nextKnownActionable.add(event.eventId);
      } else if (actionable == false) {
        nextKnownActionable.remove(event.eventId);
      }
      final mapped = mapMoodleEventToNewDeadline(
        event,
        sessions: sessions,
        shiftMidnightDeadlines: settings.shiftMidnightDeadlines,
      );
      if (old == null) {
        toSave.add(mapped);
        added.add(mapped);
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
          actionable == false && wasActionable && !old.completed;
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
          completedAt: shouldComplete ? now : old.completedAt,
          batchId: old.batchId,
        ),
      );
    }

    request?.checkActive();
    if (toSave.isNotEmpty) await _database.saveDeadlines(toSave);
    return MoodleDeadlineSyncResult(
      summary: MoodleSyncSummary(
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
      addedDeadlines: List.unmodifiable(added),
      removedUnreadIds: Set.unmodifiable(removedUnreadIds),
      validatedToken: validatedToken,
    );
  }

  Future<({MoodleDeadlineFetchResult fetched, String? validatedToken})>
  _fetchDeadlines(SchoolSyncRequest? request) async {
    final cached = await _credentialStore.readCachedMoodleToken();
    request?.checkActive();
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
        ),
        validatedToken: null,
      );
    }

    request?.checkActive();
    final fetched = await _client.fetchDeadlinesWithToken(token);
    request?.checkActive();
    await _credentialStore.saveMoodleToken(token);
    return (fetched: fetched, validatedToken: token);
  }
}
