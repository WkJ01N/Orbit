import 'dart:async';
import 'dart:convert';

import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/portable_settings.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/sync_content.dart';
import 'package:orbit/services/account_sync_service.dart';
import 'package:orbit/services/cloud_sync_queue.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/settings_sync_codec.dart';
import 'package:orbit/services/sync_scope_service.dart';
import 'package:orbit/services/webdav_client.dart';
import 'package:orbit/services/webdav_sync_backend.dart';

class ScheduleSyncCoordinator {
  ScheduleSyncCoordinator({
    SettingsService? settings,
    SyncScopeService? scope,
    required AppDatabase database,
    required SyncBackend backend,
    required Future<ImportConfiguration> Function() loadConfiguration,
    required Future<void> Function(ImportConfiguration) saveConfiguration,
    required Future<void> Function() onCoursesChanged,
  }) : this._(
         database,
         backend,
         loadConfiguration,
         saveConfiguration,
         onCoursesChanged,
         settings,
         scope,
       );

  ScheduleSyncCoordinator._(
    this._database,
    this._backend,
    this._loadConfiguration,
    this._saveConfiguration,
    this._onCoursesChanged,
    this._settings,
    this._scope,
  );

  final AppDatabase _database;
  final SyncBackend _backend;
  final Future<ImportConfiguration> Function() _loadConfiguration;
  final Future<void> Function(ImportConfiguration) _saveConfiguration;
  final Future<void> Function() _onCoursesChanged;
  final SettingsService? _settings;
  final SyncScopeService? _scope;
  static const _deferredColorBackfillKey = '_deferredColorBackfill';
  final _operations = SyncOperationQueue();
  Future<SyncStatus>? _running;

  Future<T> _exclusive<T>(Future<T> Function() operation) {
    // A sync requested after a merge/restore must observe its results.
    _running = null;
    return _operations.run(operation);
  }

  Future<SyncSelection?> _loadSelection(
    String uid, {
    bool refresh = false,
  }) async {
    final scope = _scope;
    if (scope == null) return null;
    scope.accountUid = uid;
    if (refresh) await scope.refresh();
    return scope.safeSelection();
  }

  static bool _isSettingGroup(SyncCategory category) =>
      category.index >= 5 && category != SyncCategory.statistics;

  static bool _allows(SyncSelection? selection, SyncEntity entity) {
    if (selection == null) return true;
    final category = SyncSelection.categoryFor(entity);
    return category != null &&
        selection.enabled.contains(category) &&
        (entity.type != SyncEntityType.settingGroup ||
            _isSettingGroup(category));
  }

  static ({List<String>? entityTypes, List<String>? settingGroups})
  _outboxFilter(SyncSelection? selection) => (
    entityTypes: selection == null
        ? null
        : [
            for (final type in SyncEntityType.values)
              if (type != SyncEntityType.settingGroup &&
                  selection.allows(SyncEntity(type: type, id: '', payload: {})))
                type.name,
          ],
    settingGroups: selection?.enabled
        .where(_isSettingGroup)
        .map((c) => c.name)
        .toList(),
  );

  Future<SyncStatus> status() async {
    final account = await _database.activeSyncAccount();
    if (account == null) {
      return const SyncStatus(phase: SyncPhase.disabled);
    }
    final filter = _outboxFilter(await _loadSelection(account.uid));
    return SyncStatus(
      phase: SyncPhase.idle,
      account: account,
      pendingCount: await _database.pendingSyncMutationCount(
        entityTypes: filter.entityTypes,
        settingGroups: filter.settingGroups,
      ),
      conflictCount: await _database.syncConflictCount(),
      lastSyncedAt: await _database.lastSyncAt(account.uid),
    );
  }

  Future<InitialSyncPreview> previewInitialMerge(SyncAccount account) =>
      _exclusive(() => _previewInitialMerge(account));

  Future<InitialSyncPreview> _previewInitialMerge(SyncAccount account) async {
    if (!_backend.configured) {
      throw const AccountSyncException('webdav_not_configured');
    }
    _requireBackendAccount(account.uid);
    final sameAccount = await _database.boundSyncAccountUid() == account.uid;
    final selection = await _loadSelection(account.uid, refresh: true);
    if (sameAccount) await _captureSettingsChanges(account.uid, selection);
    await _database.refreshStatistics();
    final local = (await _localEntities(
      includeLinkedChanges: sameAccount,
      allStatisticsOwners: true,
    )).where((entity) => _allows(selection, entity)).toList();
    final remote = (await _backend.snapshot())
        .where((entity) => _allows(selection, entity))
        .toList();
    final localByKey = {for (final item in local) _key(item): item};
    final remoteByKey = {for (final item in remote) _key(item): item};
    final localOnly = <SyncEntity>[];
    final remoteOnly = <SyncEntity>[];
    final identical = <SyncEntity>[];
    final conflicts = <SyncConflict>[];
    for (final entry in localByKey.entries) {
      final remoteEntity = remoteByKey[entry.key];
      if (remoteEntity == null) {
        localOnly.add(entry.value);
      } else if (entry.value.deleted == remoteEntity.deleted &&
          (remoteEntity.deleted ||
              canonicalSyncPayload(entry.value.payload) ==
                  canonicalSyncPayload(remoteEntity.payload))) {
        identical.add(remoteEntity);
      } else {
        final mutation = SyncMutation(
          mutationId: 'initial:${entry.key}',
          entity: entry.value,
          operation: entry.value.deleted
              ? SyncOperation.delete
              : SyncOperation.upsert,
          baseRevision: remoteEntity.revision,
        );
        conflicts.add(
          SyncConflict(
            id: mutation.mutationId,
            local: mutation,
            remote: remoteEntity,
            createdAt: DateTime.now(),
          ),
        );
      }
    }
    for (final entry in remoteByKey.entries) {
      if (!entry.value.deleted && !localByKey.containsKey(entry.key)) {
        remoteOnly.add(entry.value);
      }
    }
    return _MergePreview(
      uid: account.uid,
      selection: selection,
      linked: sameAccount,
      localOnly: localOnly,
      remoteOnly: remoteOnly,
      identical: identical,
      conflicts: conflicts,
    );
  }

  /// Binding a sync account always adopts local statistics. The legacy
  /// [mergeGuestStatistics] option is retained for existing callers.
  Future<void> confirmInitialMerge({
    required SyncAccount account,
    required InitialSyncPreview preview,
    required Map<String, bool> useLocalForConflict,
    bool mergeGuestStatistics = false,
    bool resetState = true,
    bool synchronizeAfter = true,
  }) => _exclusive(() async {
    if (preview.conflicts.any(
      (conflict) => !useLocalForConflict.containsKey(conflict.id),
    )) {
      throw const AccountSyncException('unresolved_conflicts');
    }
    final changed = await serializeSyncChanges(
      () => _merge(account, preview, useLocalForConflict, resetState),
    );
    if (changed) await _onCoursesChanged();
    if (synchronizeAfter) await _synchronize();
  });

  Future<bool> _merge(
    SyncAccount account,
    InitialSyncPreview preview,
    Map<String, bool> useLocalForConflict,
    bool resetState,
  ) async {
    _requireBackendAccount(account.uid);
    if (preview is _MergePreview) {
      if (preview.uid != account.uid) {
        throw const AccountSyncException('invalid_account');
      }
      await _checkReviewedChanges(preview);
    }
    if (resetState) {
      await _database.setActiveSyncAccount(account, resetState: true);
      await _database.mergeGuestStatistics(account.uid);
    } else {
      await _requireActive(account.uid);
    }
    var coursesChanged = false;
    for (final entity in preview.localOnly) {
      await _database.enqueueSyncEntity(
        entity,
        operation: entity.deleted ? SyncOperation.delete : SyncOperation.upsert,
      );
    }
    for (final entity in preview.remoteOnly) {
      coursesChanged |= await _applyRemote(entity, accountUid: account.uid);
    }
    for (final entity in preview.identical) {
      coursesChanged |= await _applyRemote(entity, accountUid: account.uid);
    }
    for (final conflict in preview.conflicts) {
      if (useLocalForConflict[conflict.id] == true) {
        await _database.storeSyncConflicts([conflict]);
        await _database.resolveSyncConflict(conflict, useLocal: true);
      } else {
        await _database.discardPendingSyncEntity(conflict.remote);
        coursesChanged |= await _applyRemote(
          conflict.remote,
          accountUid: account.uid,
        );
      }
    }
    if (resetState && _scope != null) {
      await _scope.markApplied(await _scope.selection());
    }
    return coursesChanged;
  }

  Future<void> _checkReviewedChanges(_MergePreview preview) async {
    // A school import can finish while the user is reviewing conflicts.
    // Revalidate before clearing the outbox or applying any reviewed version.
    final expected = {
      for (final entity in [
        ...preview.localOnly,
        ...preview.identical,
        for (final conflict in preview.conflicts) conflict.local.entity,
      ])
        if (entity.type != SyncEntityType.statistic) _key(entity): entity,
    };
    final current = await _localEntities(includeLinkedChanges: preview.linked);
    for (final entity in current) {
      if (entity.type == SyncEntityType.statistic ||
          !_allows(preview.selection, entity)) {
        continue;
      }
      final reviewed = expected.remove(_key(entity));
      if (reviewed == null ||
          reviewed.deleted != entity.deleted ||
          (!entity.deleted &&
              canonicalSyncPayload(reviewed.payload) !=
                  canonicalSyncPayload(entity.payload))) {
        throw const AccountSyncException('stale_sync_preview');
      }
    }
    if (expected.isNotEmpty) {
      throw const AccountSyncException('stale_sync_preview');
    }
  }

  Future<SyncStatus> synchronize() {
    final existing = _running;
    if (existing != null) return existing;
    late final Future<SyncStatus> run;
    run = _operations.run(() => _synchronize()).whenComplete(() {
      if (identical(_running, run)) _running = null;
    });
    return _running = run;
  }

  void _requireBackendAccount(String uid) {
    final backend = _backend;
    if (backend is WebDavSyncBackend && !backend.belongsTo(uid)) {
      throw const AccountSyncException('invalid_account');
    }
  }

  Future<void> _requireActive(String uid) async {
    if ((await _database.activeSyncAccount())?.uid != uid) {
      throw const AccountSyncException('invalid_account');
    }
  }

  static void _validatePush(List<SyncMutation> batch, SyncPushResult pushed) {
    final sent = {for (final m in batch) m.mutationId: _key(m.entity)};
    if (pushed.accepted.isEmpty && pushed.conflicts.isEmpty) {
      throw const AccountSyncException('invalid_sync_response');
    }
    for (final ack in pushed.accepted.entries) {
      if (sent.remove(ack.key) == null || ack.value <= 0) {
        throw const AccountSyncException('invalid_sync_response');
      }
    }
    for (final conflict in pushed.conflicts) {
      final key = sent.remove(conflict.local.mutationId);
      if (key != _key(conflict.local.entity) || key != _key(conflict.remote)) {
        throw const AccountSyncException('invalid_sync_response');
      }
    }
  }

  Future<SyncStatus> _synchronize({bool batchConflicts = false}) async {
    final account = await _database.activeSyncAccount();
    if (account == null) {
      return const SyncStatus(phase: SyncPhase.disabled);
    }
    if (!_backend.configured) {
      return (await status()).copyWith(
        phase: SyncPhase.error,
        message: 'webdav_not_configured',
      );
    }
    try {
      _requireBackendAccount(account.uid);
      final selection = await _loadSelection(account.uid, refresh: true);
      await _requireActive(account.uid);
      final filter = _outboxFilter(selection);
      var coursesChanged = await _backfillCourseIcons(account.uid, selection);
      await _captureSettingsChanges(account.uid, selection);
      var cursor = await _database.syncCursor(account.uid);
      final pages = _PullPages();
      var hasMore = true;
      const normalBatchSize = 100;
      var batchSize = normalBatchSize;
      if (batchConflicts && _backend is OptimizedSyncBackend) {
        // WebDAV writes the whole document per exchange. Send all the queued
        // decisions together, including settings changes captured above.
        final queued = await _database.pendingSyncMutationCount(
          entityTypes: filter.entityTypes,
          settingGroups: filter.settingGroups,
        );
        if (queued > batchSize) batchSize = queued;
      }

      Future<void> applyPull(
        SyncPullResult pulled,
      ) => serializeSyncChanges(() async {
        await _requireActive(account.uid);
        pages.check(cursor, pulled);
        // A local import can finish during GET, or be waiting in the next
        // upload batch. Leave its row intact for normal conflict handling.
        final protected = {
          for (final conflict in await _database.syncConflicts())
            _key(conflict.remote),
          if (pulled.entities.isNotEmpty)
            for (final mutation in await _database.pendingSyncMutations(
              limit: 0x7fffffff,
              entityTypes: filter.entityTypes,
              settingGroups: filter.settingGroups,
            ))
              _key(mutation.entity),
        };
        for (final entity in pulled.entities) {
          if (!_allows(selection, entity) || protected.contains(_key(entity))) {
            continue;
          }
          coursesChanged |= await _applyRemote(entity, accountUid: account.uid);
        }
        cursor = pulled.cursor;
        hasMore = pulled.hasMore;
      });

      Future<void> pushBatch(List<SyncMutation> batch) async {
        final SyncPushResult pushed;
        SyncPullResult? pulled;
        try {
          final backend = _backend;
          if (backend is OptimizedSyncBackend) {
            final exchanged = await (backend as OptimizedSyncBackend).exchange(
              batch,
              cursor,
            );
            pushed = exchanged.push;
            pulled = exchanged.pull;
          } else {
            pushed = await backend.push(batch, cursor);
          }
        } on AccountSyncException catch (error) {
          // One oversized or malformed entity must not wedge the queue: bisect
          // until it is alone, then park it so every other change still syncs.
          if (!error.quarantinesEntity) rethrow;
          await _requireActive(account.uid);
          if (batch.length == 1) {
            await _database.quarantineSyncMutation(batch.single, error.code);
            return;
          }
          final middle = batch.length ~/ 2;
          await pushBatch(batch.sublist(0, middle));
          await pushBatch(batch.sublist(middle));
          return;
        }
        _validatePush(batch, pushed);
        await _requireActive(account.uid);
        await _database.acknowledgeSyncMutations(pushed.accepted, sent: batch);
        await _database.storeSyncConflicts(pushed.conflicts);
        if (pulled != null) await applyPull(pulled);
      }

      while (true) {
        await _requireActive(account.uid);
        final pending = await _database.pendingSyncMutations(
          limit: batchSize,
          entityTypes: filter.entityTypes,
          settingGroups: filter.settingGroups,
        );
        if (pending.isNotEmpty) {
          await pushBatch(pending);
          batchSize = normalBatchSize;
        } else if (hasMore) {
          await applyPull(await _backend.pull(cursor));
        } else {
          break;
        }
      }
      // The applied set tracks which categories this device has reconciled.
      // Refresh it after a clean cycle, otherwise a category enabled by another
      // device in shared mode would stay 'pending' forever.
      if (_scope != null && selection != null) {
        final applied = await _scope.appliedSelection();
        if (applied.enabled.length != selection.enabled.length ||
            !applied.enabled.containsAll(selection.enabled)) {
          await _scope.markApplied(selection);
        }
      }
      await _database.setSyncCursor(account.uid, cursor);
      final now = DateTime.now();
      await _database.setLastSyncAt(account.uid, now);
      if (coursesChanged) await _onCoursesChanged();
      return SyncStatus(
        phase: SyncPhase.idle,
        account: account,
        pendingCount: await _database.pendingSyncMutationCount(
          entityTypes: filter.entityTypes,
          settingGroups: filter.settingGroups,
        ),
        conflictCount: await _database.syncConflictCount(),
        lastSyncedAt: now,
      );
    } catch (error) {
      return _failed(error);
    }
  }

  /// Replays the restored remote revisions before any local uploads can run.
  Future<SyncStatus> pullRestoredSnapshot() =>
      _exclusive(_pullRestoredSnapshot);

  Future<SyncStatus> _pullRestoredSnapshot() async {
    final account = await _database.activeSyncAccount();
    if (account == null) throw const AccountSyncException('invalid_account');
    try {
      _requireBackendAccount(account.uid);
      final selection = await _loadSelection(account.uid, refresh: true);
      var cursor = await _database.syncCursor(account.uid);
      final pages = _PullPages();
      bool hasMore;
      do {
        final page = await _backend.pull(cursor);
        pages.check(cursor, page);
        await serializeSyncChanges(() async {
          await _requireActive(account.uid);
          for (final entity in page.entities.where(
            (e) => _allows(selection, e),
          )) {
            await _applyRemote(entity, accountUid: account.uid, restored: true);
          }
        });
        cursor = page.cursor;
        hasMore = page.hasMore;
      } while (hasMore);
      if (selection != null) await _scope?.markApplied(selection);
      await _database.setSyncCursor(account.uid, cursor);
      await _database.setLastSyncAt(account.uid, DateTime.now());
      await _onCoursesChanged();
      return status();
    } catch (error) {
      return _failed(error);
    }
  }

  Future<SyncStatus> _failed(Object error) async => (await status()).copyWith(
    phase: isAccountNetworkError(error) ? SyncPhase.offline : SyncPhase.error,
    message: switch (error) {
      AccountSyncException() => error.code,
      WebDavException() => error.code.name,
      _ => 'webdav_sync_failed',
    },
  );

  static Future<void> enqueueConfigurationChange(
    AppDatabase database,
    ImportConfiguration before,
    ImportConfiguration after,
  ) async {
    final old = {
      for (final entity in _configurationEntities(before)) _key(entity): entity,
    };
    final next = {
      for (final entity in _configurationEntities(after)) _key(entity): entity,
    };
    for (final entry in next.entries) {
      if (canonicalSyncPayload(old[entry.key]?.payload ?? const {}) !=
          canonicalSyncPayload(entry.value.payload)) {
        await database.enqueueSyncEntity(entry.value);
      }
    }
    for (final entry in old.entries) {
      if (!next.containsKey(entry.key)) {
        await database.enqueueSyncEntity(
          SyncEntity(
            type: entry.value.type,
            id: entry.value.id,
            payload: entry.value.payload,
            deleted: true,
          ),
          operation: SyncOperation.delete,
        );
      }
    }
  }

  Future<void> resolveConflict(SyncConflict conflict, bool useLocal) =>
      _exclusive(() async {
        await _resolveConflictDecisions([conflict], useLocal);
      });

  Future<SyncStatus> resolveAllConflicts(
    List<SyncConflict> conflicts,
    bool useLocal,
  ) => _exclusive(() async {
    final resolved = await _resolveConflictDecisions(conflicts, useLocal);
    if (resolved == 0) return status();
    return _synchronize(batchConflicts: resolved > 1);
  });

  Future<int> _resolveConflictDecisions(
    List<SyncConflict> conflicts,
    bool useLocal,
  ) async {
    final uid = (await _database.activeSyncAccount())?.uid;
    if (uid == null) throw const AccountSyncException('invalid_account');
    _requireBackendAccount(uid);
    final resolved = await serializeSyncChanges(
      () => _database.resolveSyncConflicts(
        conflicts,
        useLocal: useLocal,
        accountUid: uid,
        saveRemotePreferences: (entities) =>
            _saveRemotePreferences(entities, accountUid: uid),
      ),
    );
    if (!useLocal && resolved > 0) await _onCoursesChanged();
    return resolved;
  }

  Future<List<SyncEntity>> _localEntities({
    bool includeLinkedChanges = false,
    bool allStatisticsOwners = false,
  }) async {
    final values = <String, SyncEntity>{};
    for (final entity in [
      ...await _database.localCourseSyncEntities(
        includeDeleted: includeLinkedChanges,
      ),
      ...await _database.localDeadlineSyncEntities(
        includeDeleted: includeLinkedChanges,
      ),
      ...await _database.localStatisticsSyncEntities(
        allOwners: allStatisticsOwners,
      ),
      ..._configurationEntities(await _loadConfiguration()),
      if (_settings != null) ...[
        for (final e in SettingsSyncCodec.groups(
          await _settings.exportPortableSettings(),
        ).entries)
          SyncEntity(
            type: SyncEntityType.settingGroup,
            id: e.key,
            payload: e.value,
          ),
      ],
    ]) {
      values[_key(entity)] = entity;
    }
    if (includeLinkedChanges) {
      for (final mutation in await _database.pendingSyncMutations(
        limit: 100000,
      )) {
        // A queued snapshot can precede the combined history in this preview.
        if (allStatisticsOwners &&
            mutation.entity.type == SyncEntityType.statistic &&
            mutation.operation == SyncOperation.upsert &&
            values.containsKey(_key(mutation.entity))) {
          continue;
        }
        values[_key(mutation.entity)] = SyncEntity(
          type: mutation.entity.type,
          id: mutation.entity.id,
          payload: mutation.entity.payload,
          schemaVersion: mutation.entity.schemaVersion,
          revision: mutation.entity.revision,
          deleted: mutation.operation == SyncOperation.delete,
        );
      }
    }
    return values.values.toList();
  }

  static List<SyncEntity> _configurationEntities(
    ImportConfiguration configuration,
  ) => [
    for (final template in configuration.templates)
      SyncEntity(
        type: SyncEntityType.importTemplate,
        id: template.id,
        payload: template.toJson(),
      ),
    for (final plan in configuration.semesters)
      SyncEntity(
        type: SyncEntityType.semesterPlan,
        id: plan.id,
        payload: plan.toJson(),
      ),
    for (final plan in configuration.periodTimes)
      SyncEntity(
        type: SyncEntityType.periodTimePlan,
        id: plan.id,
        payload: plan.toJson(),
      ),
  ];

  Future<bool> _applyRemote(
    SyncEntity entity, {
    String? accountUid,
    bool restored = false,
  }) async {
    final uid =
        accountUid ??
        (entity.type == SyncEntityType.settingGroup
            ? (await _database.activeSyncAccount())?.uid
            : null);
    await _saveRemotePreferences([entity], accountUid: uid);
    await _database.applyRemoteEntities(
      [entity],
      accountUid: accountUid,
      restored: restored,
    );
    return !_isImportConfiguration(entity.type);
  }

  static bool _isImportConfiguration(SyncEntityType type) => switch (type) {
    SyncEntityType.importTemplate ||
    SyncEntityType.semesterPlan ||
    SyncEntityType.periodTimePlan => true,
    _ => false,
  };

  // Imports and portable settings live outside the sync database. Keep their
  // persistence separate from writing entity revisions and conflict history.
  Future<void> _saveRemotePreferences(
    List<SyncEntity> entities, {
    required String? accountUid,
  }) async {
    ImportConfiguration? next;
    for (final entity in entities) {
      if (entity.type == SyncEntityType.settingGroup) {
        await _saveRemoteSettingGroup(entity, accountUid);
      } else if (_isImportConfiguration(entity.type)) {
        next = _changeImportConfiguration(
          next ?? await _loadConfiguration(),
          entity,
        );
      }
    }
    if (next != null) await _saveConfiguration(next);
  }

  Future<void> _saveRemoteSettingGroup(SyncEntity entity, String? uid) async {
    final settings = _settings;
    if (settings == null || entity.deleted) return;
    var incoming = entity;
    if (entity.id == 'strong') {
      final audio = await SettingsSyncCodec.restoreAudio(entity.payload);
      if (audio.fallback) {
        await settings.saveLocalJson('sync_sound_reselect', {'required': true});
      }
      incoming = SyncEntity(
        type: entity.type,
        id: entity.id,
        revision: entity.revision,
        payload: audio.payload,
      );
    }
    final value = SettingsSyncCodec.merge(
      await settings.exportPortableSettings(),
      incoming,
    );
    await settings.importPortableSettings(value);
    if (uid != null) {
      final hashes = await settings.loadLocalJson('sync_settings_$uid');
      hashes[entity.id] = canonicalSyncPayload(
        SettingsSyncCodec.groups(value)[entity.id] ?? {},
      );
      if (entity.id == 'colors' &&
          entity.payload['courseIconOverrides'] is Map) {
        hashes.remove(_deferredColorBackfillKey);
      }
      await settings.saveLocalJson('sync_settings_$uid', hashes);
    }
  }

  ImportConfiguration _changeImportConfiguration(
    ImportConfiguration current,
    SyncEntity entity,
  ) {
    switch (entity.type) {
      case SyncEntityType.importTemplate:
        final values = [...current.templates]
          ..removeWhere((value) => value.id == entity.id);
        if (!entity.deleted) {
          values.add(ScheduleImportTemplate.fromJson(entity.payload));
        }
        return current.copy(templates: values);
      case SyncEntityType.semesterPlan:
        final values = [...current.semesters]
          ..removeWhere((value) => value.id == entity.id);
        if (!entity.deleted) values.add(SemesterPlan.fromJson(entity.payload));
        return current.copy(semesters: values);
      case SyncEntityType.periodTimePlan:
        final values = [...current.periodTimes]
          ..removeWhere((value) => value.id == entity.id);
        if (!entity.deleted) {
          values.add(PeriodTimePlan.fromJson(entity.payload));
        }
        return current.copy(periodTimes: values);
      case SyncEntityType.statistic:
      case SyncEntityType.courseSession:
      case SyncEntityType.deadline:
      case SyncEntityType.settingGroup:
        throw ArgumentError.value(entity.type, 'type');
    }
  }

  Future<void> captureSettingsChanges(String uid) => _exclusive(
    () async => _captureSettingsChanges(uid, await _loadSelection(uid)),
  );

  Future<void> _captureSettingsChanges(
    String uid,
    SyncSelection? selection,
  ) async {
    final disabledGroups = [
      if (selection != null)
        for (final category in SyncCategory.values)
          if (_isSettingGroup(category) &&
              !selection.enabled.contains(category))
            category.name,
    ];
    final settings = _settings;
    if (settings == null) {
      await _database.clearDisabledSettingGroupMutations(disabledGroups);
      return;
    }
    final key = 'sync_settings_$uid';
    final saved = await settings.loadLocalJson(key);
    var hashesChanged = false;
    final disabledWithHashes = disabledGroups.where(saved.containsKey).toList();
    if (disabledWithHashes.isNotEmpty) {
      // Older clients recorded a hash as soon as they queued a setting. Clear
      // it before dropping the unsent mutation so re-enabling can capture it.
      final stale = await _database.pendingSyncMutations(
        settingGroups: disabledWithHashes,
      );
      for (final mutation in stale) {
        final id = mutation.entity.id;
        final hash = saved.remove(id);
        if (id == 'colors' && _legacyColorsPayload(hash) != null) {
          saved[_deferredColorBackfillKey] = true;
        }
        hashesChanged = true;
      }
    }
    for (final e in SettingsSyncCodec.groups(
      await settings.exportPortableSettings(),
    ).entries) {
      final payload = {...e.value};
      final entity = SyncEntity(
        type: SyncEntityType.settingGroup,
        id: e.key,
        payload: payload,
      );
      if (!_allows(selection, entity)) continue;
      if (e.key == 'colors' && _legacyColorsPayload(saved[e.key]) != null) {
        // Preserve legacy outbox groups until cloud icon choices are backfilled.
        payload.remove('courseIconOverrides');
      }
      final hash = canonicalSyncPayload(payload);
      if (saved[e.key] != hash) {
        await _database.enqueueSyncEntity(entity);
        saved[e.key] = hash;
        hashesChanged = true;
      }
    }
    if (hashesChanged) await settings.saveLocalJson(key, saved);
    await _database.clearDisabledSettingGroupMutations(disabledGroups);
  }

  static Map<String, dynamic>? _legacyColorsPayload(Object? hash) {
    if (hash is! String) return null;
    try {
      final payload = jsonDecode(hash);
      return payload is Map<String, dynamic> &&
              !payload.containsKey('courseIconOverrides')
          ? payload
          : null;
    } on FormatException {
      return null;
    }
  }

  Future<bool> _backfillCourseIcons(
    String uid,
    SyncSelection? selection,
  ) async {
    if (_settings == null ||
        (selection != null &&
            !selection.enabled.contains(SyncCategory.colors))) {
      return false;
    }
    final key = 'sync_settings_$uid';
    final hashes = await _settings.loadLocalJson(key);
    final legacy = _legacyColorsPayload(hashes['colors']);
    final deferred = hashes[_deferredColorBackfillKey] == true;
    if (legacy == null && !deferred) return false;

    // A device can already be past the cloud colors revision on its cursor.
    // Read that group's icon map once without replaying unrelated settings.
    final cloud = (await _backend.snapshot())
        .where(
          (entity) =>
              entity.type == SyncEntityType.settingGroup &&
              entity.id == 'colors' &&
              !entity.deleted,
        )
        .firstOrNull;
    final incoming = PortableSettings.parseCourseIconOverrides(
      cloud?.payload['courseIconOverrides'],
    );
    final changed = await _settings.backfillCourseIconOverrides(incoming);
    final pending = (await _database.pendingSyncMutations(
      limit: 1,
      settingGroups: ['colors'],
    )).firstOrNull;
    if (deferred ||
        pending?.entity.payload.containsKey('courseIconOverrides') == false) {
      // Rebuild an outgoing colors mutation after migrating the icon map.
      hashes
        ..remove('colors')
        ..remove(_deferredColorBackfillKey);
    } else {
      hashes['colors'] = canonicalSyncPayload({
        ...?legacy,
        'courseIconOverrides': incoming,
      });
    }
    await _settings.saveLocalJson(key, hashes);
    return changed;
  }

  Future<InitialSyncPreview> previewCategories(SyncSelection target) =>
      _exclusive(() => _previewCategories(target));

  Future<InitialSyncPreview> _previewCategories(SyncSelection target) async {
    final account = await _database.activeSyncAccount();
    if (account == null) throw const AccountSyncException('invalid_account');
    _requireBackendAccount(account.uid);
    await _captureSettingsChanges(
      account.uid,
      await _loadSelection(account.uid),
    );
    // Avoid refreshing policy while previewing a not-yet-enabled range.
    final local = await _localEntities(includeLinkedChanges: true);
    final remote = await _backend.snapshot();
    final byKey = {for (final e in local.where(target.allows)) _key(e): e};
    final clouds = {for (final e in remote.where(target.allows)) _key(e): e};
    final conflicts = <SyncConflict>[];
    final identical = <SyncEntity>[];
    final localOnly = <SyncEntity>[];
    for (final e in byKey.values) {
      final r = clouds[_key(e)];
      if (r == null) {
        localOnly.add(e);
      } else if (r.deleted == e.deleted &&
          canonicalSyncPayload(r.payload) == canonicalSyncPayload(e.payload)) {
        identical.add(r);
      } else {
        conflicts.add(
          SyncConflict(
            id: 'range:${_key(e)}',
            local: SyncMutation(
              mutationId: 'range:${_key(e)}',
              entity: e,
              operation: e.deleted
                  ? SyncOperation.delete
                  : SyncOperation.upsert,
              baseRevision: r.revision,
            ),
            remote: r,
            createdAt: DateTime.now(),
          ),
        );
      }
    }
    return _MergePreview(
      uid: account.uid,
      selection: target,
      linked: true,
      localOnly: localOnly,
      remoteOnly: clouds.values
          .where((r) => !byKey.containsKey(_key(r)))
          .toList(),
      identical: identical,
      conflicts: conflicts,
    );
  }

  static String _key(SyncEntity entity) => '${entity.type.name}|${entity.id}';
}

class _MergePreview extends InitialSyncPreview {
  const _MergePreview({
    required this.uid,
    required this.selection,
    required this.linked,
    required super.localOnly,
    required super.remoteOnly,
    required super.identical,
    required super.conflicts,
  });

  final String uid;
  final SyncSelection? selection;
  final bool linked;
}

class _PullPages {
  final _seen = <int>{};

  void check(int previous, SyncPullResult page) {
    // A reinitialized file can have a lower cursor. Only reject cycles.
    if (page.cursor < 0 ||
        (page.hasMore &&
            (page.cursor == previous || !_seen.add(page.cursor)))) {
      throw const AccountSyncException('invalid_sync_response');
    }
    if (!page.hasMore) _seen.clear();
  }
}
