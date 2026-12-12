part of 'app_database.dart';

Future<void> _createSyncSchema(Database database) async {
  await database.execute(
    'CREATE TABLE IF NOT EXISTS sync_metadata ('
    'key TEXT PRIMARY KEY, value TEXT NOT NULL)',
  );
  await database.execute(
    'CREATE TABLE IF NOT EXISTS sync_versions ('
    'entity_type TEXT NOT NULL, entity_id TEXT NOT NULL, '
    'revision INTEGER NOT NULL DEFAULT 0, '
    'PRIMARY KEY(entity_type, entity_id))',
  );
  await database.execute(
    'CREATE TABLE IF NOT EXISTS sync_outbox ('
    'mutation_id TEXT PRIMARY KEY, entity_type TEXT NOT NULL, '
    'entity_id TEXT NOT NULL, operation TEXT NOT NULL, '
    'base_revision INTEGER NOT NULL, schema_version INTEGER NOT NULL, '
    'payload TEXT NOT NULL, created_at TEXT NOT NULL, '
    'UNIQUE(entity_type, entity_id))',
  );
  await database.execute(
    'CREATE TABLE IF NOT EXISTS sync_conflict_history ('
    'id INTEGER PRIMARY KEY AUTOINCREMENT, mutation_id TEXT NOT NULL UNIQUE, '
    'entity_type TEXT NOT NULL, entity_id TEXT NOT NULL, '
    'local_mutation TEXT NOT NULL, remote_entity TEXT NOT NULL, '
    'created_at TEXT NOT NULL, resolved_at TEXT)',
  );
  await database.execute(
    'CREATE INDEX IF NOT EXISTS idx_sync_conflict_history_time '
    'ON sync_conflict_history(created_at)',
  );
  await database.execute(
    'CREATE TABLE IF NOT EXISTS sync_conflicts ('
    'id TEXT PRIMARY KEY, entity_type TEXT NOT NULL, entity_id TEXT NOT NULL, '
    'local_mutation TEXT NOT NULL, remote_entity TEXT NOT NULL, '
    'created_at TEXT NOT NULL, '
    'UNIQUE(entity_type, entity_id))',
  );
  await database.execute(
    'CREATE INDEX IF NOT EXISTS idx_sync_outbox_created '
    'ON sync_outbox(created_at)',
  );
}

SyncMutation _mutationFromRow(Map<String, Object?> row) {
  final type = SyncEntityType.values.byName(row['entity_type'] as String);
  final operation = SyncOperation.values.byName(row['operation'] as String);
  return SyncMutation(
    mutationId: row['mutation_id'] as String,
    operation: operation,
    baseRevision: row['base_revision'] as int,
    entity: SyncEntity(
      type: type,
      id: row['entity_id'] as String,
      schemaVersion: row['schema_version'] as int,
      deleted: operation == SyncOperation.delete,
      payload: Map<String, dynamic>.from(
        jsonDecode(row['payload'] as String) as Map,
      ),
    ),
  );
}

({String? where, List<Object?>? args}) _pendingSyncMutationFilter(
  List<String>? entityTypes,
  List<String>? settingGroups,
) {
  if (entityTypes == null && settingGroups == null) {
    return (where: null, args: null);
  }
  final clauses = <String>[];
  final args = <Object?>[];
  if (entityTypes != null && entityTypes.isNotEmpty) {
    final placeholders = List.filled(entityTypes.length, '?').join(',');
    clauses.add('entity_type IN ($placeholders)');
    args.addAll(entityTypes);
  }
  if (settingGroups != null && settingGroups.isNotEmpty) {
    final placeholders = List.filled(settingGroups.length, '?').join(',');
    clauses.add('(entity_type = ? AND entity_id IN ($placeholders))');
    args.addAll([SyncEntityType.settingGroup.name, ...settingGroups]);
  }
  return (
    where: clauses.isEmpty ? '0 = 1' : clauses.join(' OR '),
    args: args.isEmpty ? null : args,
  );
}

SyncConflict _conflictFromRow(Map<String, Object?> row) => SyncConflict(
  id: row['id'] as String,
  local: SyncMutation.fromJson(
    jsonDecode(row['local_mutation'] as String) as Map<String, dynamic>,
  ),
  remote: SyncEntity.fromJson(
    jsonDecode(row['remote_entity'] as String) as Map<String, dynamic>,
  ),
  createdAt: DateTime.parse(row['created_at'] as String),
);

Future<void> _queueCourseMutationImpl(
  Transaction txn,
  CourseSession session,
  SyncOperation operation,
) async {
  final aliases = await txn.query(
    'reminder_session_alias',
    where: 'session_id=?',
    whereArgs: [session.id],
  );
  await _queueSyncEntityImpl(
    txn,
    SyncEntity(
      type: SyncEntityType.courseSession,
      id: session.id,
      payload: {
        ...courseSessionSyncPayload(session),
        if (aliases.isNotEmpty)
          'statisticsSourceId': aliases.first['stable_id'],
      },
      deleted: operation == SyncOperation.delete,
    ),
    operation,
  );
}

Future<void> _queueSyncEntityImpl(
  DatabaseExecutor txn,
  SyncEntity entity,
  SyncOperation operation, {
  int? baseRevision,
}) async {
  final account = await txn.query(
    'sync_metadata',
    columns: ['value'],
    where: 'key IN (?, ?)',
    whereArgs: ['active_account_uid', 'bound_account_uid'],
    limit: 1,
  );
  if (account.isEmpty) return;
  final pending = await txn.query(
    'sync_outbox',
    where: 'entity_type = ? AND entity_id = ?',
    whereArgs: [entity.type.name, entity.id],
    limit: 1,
  );
  var revision = baseRevision;
  revision ??= pending.isEmpty ? null : pending.first['base_revision'] as int;
  if (revision == null) {
    final rows = await txn.query(
      'sync_versions',
      columns: ['revision'],
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: [entity.type.name, entity.id],
      limit: 1,
    );
    revision = rows.isEmpty ? 0 : rows.first['revision'] as int;
  }
  if (pending.isNotEmpty) {
    await txn.delete(
      'sync_outbox',
      where: 'mutation_id = ?',
      whereArgs: [pending.first['mutation_id']],
    );
  }
  await txn.insert('sync_outbox', {
    'mutation_id': AppDatabase._uuid.v4(),
    'entity_type': entity.type.name,
    'entity_id': entity.id,
    'operation': operation.name,
    'base_revision': revision,
    'schema_version': entity.schemaVersion,
    'payload': jsonEncode(entity.payload),
    'created_at': DateTime.now().toUtc().toIso8601String(),
  });
}

/// Persisted before the network write. Only keys that have an outstanding
/// local generation need an entry. A missing key means no mutation/conflict.
class SyncRestoreCheckpoint {
  SyncRestoreCheckpoint._(this._data);

  final Map<String, dynamic> _data;
  String get uid => _data['uid'] as String;
  String get id => _data['id'] as String;
  int get cursor => _data['cursor'] as int;
  bool get preparing => _data['phase'] == 'preparing';
  bool get verifying => _data['phase'] == 'verifying';
  bool get complete => _data['phase'] == 'complete';
  Map<String, dynamic>? get intent => _data['intent'] as Map<String, dynamic>?;
  Map<String, dynamic>? get selection =>
      _data['selection'] as Map<String, dynamic>?;
  String? preferenceHash(String key) =>
      (_data['preferences'] as Map)[key] as String?;
}

String _conflictGeneration(SyncConflict conflict) => jsonEncode([
  conflict.id,
  conflict.local.mutationId,
  conflict.remote.revision,
]);

mixin _AppDatabaseSyncMixin on _AppDatabaseBase {
  Future<void> setActiveSyncAccount(
    SyncAccount? account, {
    bool resetState = false,
    bool clearBinding = false,
  }) async {
    await _db.transaction((txn) async {
      if (account == null) {
        if (clearBinding) {
          await txn.delete('sync_metadata');
          await txn.delete('sync_outbox');
          await txn.delete('sync_conflicts');
          await txn.delete('sync_versions');
          return;
        }
        await txn.delete(
          'sync_metadata',
          where: 'key IN (?, ?, ?, ?)',
          whereArgs: [
            'active_account_uid',
            'active_account_email',
            'active_account_username',
            'active_account_avatar',
          ],
        );
        return;
      }
      final bound = await txn.query(
        'sync_metadata',
        columns: ['value'],
        where: 'key = ?',
        whereArgs: ['bound_account_uid'],
        limit: 1,
      );
      final boundUid = bound.isEmpty ? null : bound.first['value'] as String;
      if (resetState || (boundUid != null && boundUid != account.uid)) {
        await txn.delete('sync_outbox');
        await txn.delete('sync_conflicts');
        await txn.delete('sync_versions');
      }
      await txn.insert('sync_metadata', {
        'key': 'bound_account_uid',
        'value': account.uid,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.insert('sync_metadata', {
        'key': 'active_account_uid',
        'value': account.uid,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.insert('sync_metadata', {
        'key': 'active_account_email',
        'value': account.email,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (account.username case final username?) {
        await txn.insert('sync_metadata', {
          'key': 'active_account_username',
          'value': username,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      } else {
        await txn.delete(
          'sync_metadata',
          where: 'key = ?',
          whereArgs: ['active_account_username'],
        );
      }
      await txn.delete(
        'sync_metadata',
        where: 'key = ?',
        whereArgs: ['active_account_avatar'],
      );
    });
    _syncChanges.add(null);
  }

  Future<String?> boundSyncAccountUid() async {
    final rows = await _db.query(
      'sync_metadata',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['bound_account_uid'],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  Future<SyncAccount?> activeSyncAccount() async {
    final rows = await _db.query(
      'sync_metadata',
      where: 'key IN (?, ?, ?)',
      whereArgs: [
        'active_account_uid',
        'active_account_email',
        'active_account_username',
      ],
    );
    final values = {for (final row in rows) row['key']: row['value']};
    final uid = values['active_account_uid'] as String?;
    if (uid == null || uid.isEmpty) return null;
    return SyncAccount(
      uid: uid,
      email: values['active_account_email'] as String? ?? '',
      username: values['active_account_username'] as String?,
    );
  }

  Future<int> syncCursor(String uid) async {
    final rows = await _db.query(
      'sync_metadata',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['cursor:$uid'],
      limit: 1,
    );
    return rows.isEmpty ? 0 : int.tryParse(rows.first['value'] as String) ?? 0;
  }

  Future<void> setSyncCursor(String uid, int cursor) => _db.insert(
    'sync_metadata',
    {'key': 'cursor:$uid', 'value': '$cursor'},
    conflictAlgorithm: ConflictAlgorithm.replace,
  );

  Future<SyncRestoreCheckpoint?> syncRestore(String uid) =>
      _readRestore(_db, uid);

  Future<SyncRestoreCheckpoint?> _readRestore(
    DatabaseExecutor db,
    String uid,
  ) async {
    final rows = await db.query(
      'sync_metadata',
      columns: ['value'],
      where: 'key=?',
      whereArgs: ['restore:$uid'],
    );
    if (rows.isEmpty) return null;
    final checkpoint = SyncRestoreCheckpoint._(
      jsonDecode(rows.single['value'] as String) as Map<String, dynamic>,
    );
    if (checkpoint.uid != uid) throw StateError('Invalid restore account');
    return checkpoint;
  }

  Future<SyncRestoreCheckpoint> _writeRestore(
    Transaction txn,
    Map<String, dynamic> data,
  ) async {
    final checkpoint = SyncRestoreCheckpoint._(data);
    await txn.insert('sync_metadata', {
      'key': 'restore:${checkpoint.uid}',
      'value': jsonEncode(data),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return checkpoint;
  }

  Future<void> _checkRestore(
    Transaction txn,
    String uid,
    SyncRestoreCheckpoint? expected,
  ) async {
    final active = await txn.query(
      'sync_metadata',
      where: 'key=? AND value=?',
      whereArgs: ['active_account_uid', uid],
    );
    final current = await _readRestore(txn, uid);
    if (active.isEmpty ||
        current?.id != expected?.id ||
        current?.cursor != expected?.cursor ||
        current?._data['phase'] != expected?._data['phase']) {
      throw StateError('Restore checkpoint changed');
    }
  }

  Future<SyncRestoreCheckpoint> beginSyncRestore(
    String uid, {
    bool protectExisting = false,
  }) => _db.transaction((txn) async {
    await _checkRestore(txn, uid, null);
    final cursors = await txn.query(
      'sync_metadata',
      where: 'key=?',
      whereArgs: ['cursor:$uid'],
    );
    final pending = await txn.query(
      'sync_outbox',
      columns: ['entity_type', 'entity_id', 'mutation_id'],
    );
    final conflicts = await txn.query('sync_conflicts');
    String key(Map<String, Object?> row) =>
        '${row['entity_type']}|${row['entity_id']}';
    return _writeRestore(txn, {
      'uid': uid,
      'id': AppDatabase._uuid.v4(),
      'phase': 'preparing',
      'cursor': cursors.isEmpty
          ? 0
          : int.parse(cursors.single['value'] as String),
      'pending': {
        if (!protectExisting)
          for (final row in pending) key(row): row['mutation_id'],
      },
      'conflicts': {
        if (!protectExisting)
          for (final row in conflicts)
            key(row): _conflictGeneration(_conflictFromRow(row)),
      },
    });
  });

  Future<SyncRestoreCheckpoint> setRestorePreferences(
    SyncRestoreCheckpoint checkpoint,
    Map<String, String> preferences, {
    required bool awaitingPut,
  }) => _db.transaction((txn) async {
    await _checkRestore(txn, checkpoint.uid, checkpoint);
    if (!checkpoint.preparing) throw StateError('Restore already started');
    return _writeRestore(txn, {
      ...checkpoint._data,
      'preferences': preferences,
      'phase': awaitingPut ? 'preparing' : 'pulling',
    });
  });

  Future<SyncRestoreCheckpoint> recordRestoreIntent(
    SyncRestoreCheckpoint checkpoint,
    Map<String, dynamic> intent,
    int previousCursor,
  ) => _db.transaction((txn) async {
    await _checkRestore(txn, checkpoint.uid, checkpoint);
    if (!checkpoint.preparing || intent['accountUid'] != checkpoint.uid) {
      throw StateError('Unexpected restore intent');
    }
    return _writeRestore(txn, {
      ...checkpoint._data,
      'phase': 'verifying',
      'intent': intent,
      'cursor': previousCursor,
    });
  });

  Future<SyncRestoreCheckpoint> confirmRestoreIntent(
    SyncRestoreCheckpoint checkpoint,
  ) => _db.transaction((txn) async {
    await _checkRestore(txn, checkpoint.uid, checkpoint);
    if (!checkpoint.verifying) throw StateError('Missing restore intent');
    return _writeRestore(txn, {...checkpoint._data, 'phase': 'pulling'});
  });

  Future<void> clearSyncRestore(SyncRestoreCheckpoint checkpoint) =>
      _db.transaction((txn) async {
        await _checkRestore(txn, checkpoint.uid, checkpoint);
        await txn.delete(
          'sync_metadata',
          where: 'key=?',
          whereArgs: ['restore:${checkpoint.uid}'],
        );
      });

  Future<DateTime?> lastSyncAt(String uid) async {
    final rows = await _db.query(
      'sync_metadata',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['last_sync:$uid'],
      limit: 1,
    );
    return rows.isEmpty
        ? null
        : DateTime.tryParse(rows.first['value'] as String);
  }

  Future<void> setLastSyncAt(String uid, DateTime value) => _db.insert(
    'sync_metadata',
    {'key': 'last_sync:$uid', 'value': value.toUtc().toIso8601String()},
    conflictAlgorithm: ConflictAlgorithm.replace,
  );

  Future<List<SyncMutation>> pendingSyncMutations({
    int limit = 100,
    List<String>? entityTypes,
    List<String>? settingGroups,
    bool forUpload = false,
  }) async {
    final filter = _pendingSyncMutationFilter(entityTypes, settingGroups);
    final rows = await _db.query(
      'sync_outbox',
      // New edits on conflicted keys remain reviewable, even when a batch
      // resolves other keys and immediately starts another sync.
      where: forUpload
          ? '(${filter.where ?? '1'}) AND NOT EXISTS (SELECT 1 FROM '
                'sync_conflicts c WHERE c.entity_type=sync_outbox.entity_type '
                'AND c.entity_id=sync_outbox.entity_id)'
          : filter.where,
      whereArgs: filter.args,
      orderBy: 'created_at ASC',
      limit: limit,
    );
    return rows.map(_mutationFromRow).toList();
  }

  Future<int> pendingSyncMutationCount({
    List<String>? entityTypes,
    List<String>? settingGroups,
  }) async {
    final filter = _pendingSyncMutationFilter(entityTypes, settingGroups);
    return Sqflite.firstIntValue(
          await _db.query(
            'sync_outbox',
            columns: ['COUNT(*)'],
            where: filter.where,
            whereArgs: filter.args,
          ),
        ) ??
        0;
  }

  Future<void> clearDisabledSettingGroupMutations(
    Iterable<String> disabledGroups,
  ) async {
    if (disabledGroups.isEmpty) return;
    final filter = _pendingSyncMutationFilter(null, disabledGroups.toList());
    await _db.delete(
      'sync_outbox',
      where: filter.where,
      whereArgs: filter.args,
    );
  }

  Future<int> syncConflictCount() async =>
      Sqflite.firstIntValue(
        await _db.rawQuery('SELECT COUNT(*) FROM sync_conflicts'),
      ) ??
      0;

  /// Every edit that lost a race, newest first. The conflict list above is
  /// one row per entity; this keeps the whole sequence.
  Future<List<Map<String, Object?>>> syncConflictHistory({int limit = 100}) =>
      _db.query(
        'sync_conflict_history',
        orderBy: 'created_at DESC, id DESC',
        limit: limit,
      );

  Future<int> syncConflictHistoryCount() async =>
      Sqflite.firstIntValue(
        await _db.rawQuery('SELECT COUNT(*) FROM sync_conflict_history'),
      ) ??
      0;

  Future<List<SyncConflict>> syncConflicts() async {
    final rows = await _db.query('sync_conflicts', orderBy: 'created_at ASC');
    return rows.map(_conflictFromRow).toList();
  }

  Future<void> storeSyncConflicts(List<SyncConflict> conflicts) async {
    await _db.transaction((txn) async {
      for (final conflict in conflicts) {
        await _writeConflict(txn, conflict);
        await txn.delete(
          'sync_outbox',
          where: 'mutation_id = ?',
          whereArgs: [conflict.local.mutationId],
        );
      }
    });
  }

  /// Advancing the pull cursor must not strand a newer remote version behind
  /// an open conflict. Publish the new pair without applying either side.
  Future<void> refreshSyncConflicts(List<SyncEntity> updates) async {
    if (updates.isEmpty) return;
    await _db.transaction((txn) async {
      for (final entity in updates) {
        final key = [entity.type.name, entity.id];
        final rows = await txn.query(
          'sync_conflicts',
          where: 'entity_type=? AND entity_id=?',
          whereArgs: key,
        );
        if (rows.isEmpty) continue;
        final current = _conflictFromRow(rows.single);
        if (entity.revision <= current.remote.revision) continue;
        final pending = await _pendingForKey(txn, key);
        await _writeConflict(
          txn,
          SyncConflict(
            id: pending?.mutationId ?? current.id,
            local: pending ?? current.local,
            remote: entity,
            createdAt: DateTime.now(),
          ),
        );
      }
    });
  }

  Future<void> _writeConflict(Transaction txn, SyncConflict conflict) async {
    await txn.insert('sync_conflicts', {
      'id': conflict.id,
      'entity_type': conflict.local.entity.type.name,
      'entity_id': conflict.local.entity.id,
      'local_mutation': jsonEncode(conflict.local.toJson()),
      'remote_entity': jsonEncode(conflict.remote.toJson()),
      'created_at': conflict.createdAt.toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    // The row above only keeps the newest conflict per entity; the
    // history keeps every edit that never reached the server.
    await txn.insert('sync_conflict_history', {
      'mutation_id': conflict.local.mutationId,
      'entity_type': conflict.local.entity.type.name,
      'entity_id': conflict.local.entity.id,
      'local_mutation': jsonEncode(conflict.local.toJson()),
      'remote_entity': jsonEncode(conflict.remote.toJson()),
      'created_at': conflict.createdAt.toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  /// Parks an outbox mutation that the server will always reject, so the rest
  /// of the queue keeps syncing. The local row itself is untouched; the
  /// conflict entry only records that this single upload was dropped.
  Future<void> quarantineSyncMutation(
    SyncMutation mutation,
    String code,
  ) async {
    await _db.transaction((txn) async {
      await txn.insert('sync_conflicts', {
        'id': 'quarantine:$code:${mutation.mutationId}',
        'entity_type': mutation.entity.type.name,
        'entity_id': mutation.entity.id,
        'local_mutation': jsonEncode(mutation.toJson()),
        'remote_entity': jsonEncode(mutation.entity.toJson()),
        'created_at': DateTime.now().toUtc().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.delete(
        'sync_outbox',
        where: 'mutation_id = ?',
        whereArgs: [mutation.mutationId],
      );
    });
  }

  Future<void> acknowledgeSyncMutations(
    Map<String, int> accepted, {
    List<SyncMutation> sent = const [],
  }) async {
    if (accepted.isEmpty) return;
    final sentById = {
      for (final mutation in sent) mutation.mutationId: mutation,
    };
    await _db.transaction((txn) async {
      for (final entry in accepted.entries) {
        final rows = await txn.query(
          'sync_outbox',
          where: 'mutation_id = ?',
          whereArgs: [entry.key],
          limit: 1,
        );
        final sentMutation = sentById[entry.key];
        if (rows.isEmpty && sentMutation == null) continue;
        final type = rows.isEmpty
            ? sentMutation!.entity.type.name
            : rows.first['entity_type'] as String;
        final entityId = rows.isEmpty
            ? sentMutation!.entity.id
            : rows.first['entity_id'] as String;
        // A retried batch can acknowledge an older upload after a newer pull
        // or push. Do not regress the base revision for subsequent edits.
        await txn.rawInsert(
          'INSERT OR REPLACE INTO sync_versions(entity_type,entity_id,revision) '
          'SELECT ?,?,? WHERE NOT EXISTS (SELECT 1 FROM sync_versions '
          'WHERE entity_type=? AND entity_id=? AND revision>=?)',
          [type, entityId, entry.value, type, entityId, entry.value],
        );
        await txn.delete(
          'sync_outbox',
          where: 'mutation_id = ?',
          whereArgs: [entry.key],
        );
        if (sentMutation != null && entry.value > sentMutation.baseRevision) {
          await txn.rawUpdate(
            'UPDATE sync_outbox SET base_revision = ? '
            'WHERE entity_type = ? AND entity_id = ? AND base_revision = ?',
            [
              entry.value,
              sentMutation.entity.type.name,
              sentMutation.entity.id,
              sentMutation.baseRevision,
            ],
          );
        }
      }
    });
  }

  Future<List<SyncEntity>> localCourseSyncEntities({
    bool includeDeleted = false,
  }) async {
    // Read revisions, aliases and their payloads from one SQLite snapshot.
    final rows = await _db.rawQuery(
      'SELECT s.*, v.revision, a.stable_id FROM course_sessions s '
      'LEFT JOIN sync_versions v ON v.entity_type=? AND v.entity_id=s.id '
      'LEFT JOIN reminder_session_alias a ON a.session_id=s.id '
      '${includeDeleted ? '' : 'WHERE s.deleted_at IS NULL'}',
      [SyncEntityType.courseSession.name],
    );
    return [
      for (final row in rows)
        SyncEntity(
          type: SyncEntityType.courseSession,
          id: row['id'] as String,
          payload: {
            ...courseSessionSyncPayload(CourseSession.fromMap(row)),
            if (row['stable_id'] != null)
              'statisticsSourceId': row['stable_id'],
          },
          revision: row['revision'] as int? ?? 0,
          deleted: row['deleted_at'] != null,
        ),
    ];
  }

  Future<void> enqueueSyncEntity(
    SyncEntity entity, {
    SyncOperation operation = SyncOperation.upsert,
  }) async {
    await _db.transaction(
      (txn) => _queueSyncEntityImpl(txn, entity, operation),
    );
    _syncChanges.add(null);
  }

  Future<bool> discardPendingSyncEntity(
    SyncEntity entity, {
    required String? expectedMutationId,
  }) => _db.transaction((txn) async {
    final key = [entity.type.name, entity.id];
    final pending = await _pendingForKey(txn, key);
    if (pending?.mutationId != expectedMutationId) return false;
    if (pending != null) await _deleteMutation(txn, pending.mutationId);
    await txn.delete(
      'sync_conflicts',
      where: 'entity_type=? AND entity_id=?',
      whereArgs: key,
    );
    return true;
  });

  Future<SyncMutation?> _pendingForKey(
    Transaction txn,
    List<String> key,
  ) async {
    final rows = await txn.query(
      'sync_outbox',
      where: 'entity_type=? AND entity_id=?',
      whereArgs: key,
    );
    return rows.isEmpty ? null : _mutationFromRow(rows.single);
  }

  Future<int> _deleteMutation(Transaction txn, String id) =>
      txn.delete('sync_outbox', where: 'mutation_id=?', whereArgs: [id]);

  Future<void> applyRemoteEntities(
    List<SyncEntity> entities, {
    String? accountUid,
  }) => _db.transaction(
    (txn) async => _applyRemoteEntities(
      txn,
      entities,
      owner: accountUid ?? await _self._statisticsOwner(txn),
      restored: false,
    ),
  );

  Future<SyncRestoreCheckpoint> applyRestoredPage(
    SyncRestoreCheckpoint checkpoint,
    List<SyncEntity> entities, {
    required int cursor,
    required bool hasMore,
    required Map<String, dynamic>? selection,
    required Map<String, SyncEntity> preferenceEdits,
    required Future<void> Function(List<SyncEntity>) saveRemotePreferences,
  }) => _db.transaction((txn) async {
    final uid = checkpoint.uid;
    await _checkRestore(txn, uid, checkpoint);
    if (checkpoint._data['phase'] != 'pulling') {
      throw StateError('Restore has not been verified');
    }
    final replace = <SyncEntity>[];
    for (final entity in entities) {
      final key = [entity.type.name, entity.id];
      final name = key.join('|');
      final oldId = (checkpoint._data['pending'] as Map)[name];
      final oldConflict = (checkpoint._data['conflicts'] as Map)[name];
      final pending = await _pendingForKey(txn, key);
      final rows = await txn.query(
        'sync_conflicts',
        where: 'entity_type=? AND entity_id=?',
        whereArgs: key,
      );
      final conflict = rows.isEmpty ? null : _conflictFromRow(rows.single);
      final generation = conflict == null
          ? null
          : _conflictGeneration(conflict);
      final edit = preferenceEdits[name];
      if (pending?.mutationId != oldId ||
          generation != oldConflict ||
          edit != null) {
        // The same user confirmation cannot authorize discarding a later
        // edit. Portable settings may have changed before outbox capture.
        final draft = pending?.mutationId != oldId && pending != null
            ? pending
            : edit != null
            ? SyncMutation(
                mutationId: AppDatabase._uuid.v4(),
                operation: edit.deleted
                    ? SyncOperation.delete
                    : SyncOperation.upsert,
                baseRevision: entity.revision,
                entity: edit,
              )
            : conflict?.local ?? pending;
        if (draft != null) {
          if (edit != null && pending != null && pending.mutationId == oldId) {
            await _deleteMutation(txn, pending.mutationId);
          }
          await _writeConflict(
            txn,
            SyncConflict(
              id: draft.mutationId,
              local: draft,
              remote: entity,
              createdAt: DateTime.now(),
            ),
          );
        }
        continue;
      }
      if (pending != null) await _deleteMutation(txn, pending.mutationId);
      if (conflict != null) {
        await txn.delete(
          'sync_conflicts',
          where: 'id=?',
          whereArgs: [conflict.id],
        );
        await txn.update(
          'sync_conflict_history',
          {'resolved_at': DateTime.now().toUtc().toIso8601String()},
          where: 'mutation_id=? AND resolved_at IS NULL',
          whereArgs: [conflict.local.mutationId],
        );
      }
      replace.add(entity);
    }
    await _applyRemoteEntities(txn, replace, owner: uid, restored: true);
    // Preference updates are idempotent by entity ID. On failure SQLite
    // rolls the page back and the same baseline guards the next attempt.
    await saveRemotePreferences(replace);
    await txn.insert('sync_metadata', {
      'key': 'cursor:$uid',
      'value': '$cursor',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return _writeRestore(txn, {
      ...checkpoint._data,
      'cursor': cursor,
      'selection': selection,
      'phase': hasMore ? 'pulling' : 'complete',
    });
  });

  Future<void> _applyRemoteEntities(
    Transaction txn,
    Iterable<SyncEntity> entities, {
    required String owner,
    required bool restored,
  }) async {
    for (final entity in entities) {
      if (!restored &&
          entity.revision > 0 &&
          (entity.type == SyncEntityType.courseSession ||
              entity.type == SyncEntityType.statistic ||
              entity.type == SyncEntityType.deadline)) {
        // A pull can echo a just-accepted upload after another edit has
        // replaced it in the outbox. Leave that edit for the next push and
        // its normal conflict handling, even if the echo carries a tombstone.
        final key = [entity.type.name, entity.id];
        final stale = await txn.rawQuery(
          'SELECT 1 FROM sync_outbox WHERE entity_type=? AND entity_id=? '
          'AND base_revision>=? '
          'UNION ALL SELECT 1 FROM sync_versions '
          'WHERE entity_type=? AND entity_id=? AND revision>? LIMIT 1',
          [...key, entity.revision, ...key, entity.revision],
        );
        if (stale.isNotEmpty) continue;
      }
      if (entity.type == SyncEntityType.courseSession) {
        if (entity.payload['statisticsSourceId'] is String) {
          await txn.insert('reminder_session_alias', {
            'session_id': entity.id,
            'stable_id': entity.payload['statisticsSourceId'],
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (entity.deleted) {
          await txn.update(
            AppDatabase._tableName,
            {'deleted_at': DateTime.now().toIso8601String()},
            where: 'id = ?',
            whereArgs: [entity.id],
          );
        } else {
          await txn.insert(
            AppDatabase._tableName,
            courseSessionFromSyncPayload(entity.payload).toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          if (owner != 'guest') {
            final stableId = entity.payload['statisticsSourceId'] is String
                ? entity.payload['statisticsSourceId'] as String
                : entity.id;
            final sourceId =
                '${entity.payload['kind'] == 'exam' ? 'exam' : 'course'}|$stableId';
            await txn.insert('statistics_sources', {
              'id': sourceId,
              'owner': owner,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }
      } else if (entity.type == SyncEntityType.statistic) {
        if (entity.deleted) {
          await txn.delete(
            'statistics_records',
            where: 'owner=? AND id=?',
            whereArgs: [owner, entity.id],
          );
        } else if (restored) {
          await _self._writeStatistic(
            txn,
            owner,
            entity.id,
            entity.payload,
            queue: false,
          );
        } else {
          await _self._mergeStatistic(txn, owner, entity.id, entity.payload);
        }
        if (!entity.deleted &&
            owner != 'guest' &&
            (entity.id.startsWith('course|') ||
                entity.id.startsWith('exam|') ||
                entity.id.startsWith('ddl|'))) {
          await txn.insert('statistics_sources', {
            'id': entity.id,
            'owner': owner,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      } else if (entity.type == SyncEntityType.deadline) {
        if (entity.deleted) {
          final changed = await txn.update(
            'deadlines',
            {'deleted_at': DateTime.now().toUtc().toIso8601String()},
            where: 'id=?',
            whereArgs: [entity.id],
          );
          if (changed == 0) {
            await txn.insert('deadlines', {
              'id': entity.id,
              'subject': '',
              'title': '',
              'due_at': DateTime.fromMillisecondsSinceEpoch(
                0,
                isUtc: true,
              ).toIso8601String(),
              'lead_minutes': '[]',
              'deleted_at': DateTime.now().toUtc().toIso8601String(),
            });
          }
        } else {
          await txn.insert(
            'deadlines',
            Deadline.fromSyncPayload(entity.payload).toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          if (owner != 'guest') {
            await txn.insert('statistics_sources', {
              'id': 'ddl|${entity.id}',
              'owner': owner,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }
      }
      await txn.insert('sync_versions', {
        'entity_type': entity.type.name,
        'entity_id': entity.id,
        'revision': entity.revision,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<({int resolved, List<SyncConflict> stale})> resolveSyncConflict(
    SyncConflict conflict, {
    required bool useLocal,
  }) => resolveSyncConflicts([conflict], useLocal: useLocal);

  /// Applies the selected decisions in one transaction. The callback may save
  /// preferences outside SQLite before a remote decision is marked resolved.
  Future<({int resolved, List<SyncConflict> stale})> resolveSyncConflicts(
    List<SyncConflict> conflicts, {
    required bool useLocal,
    String? accountUid,
    Future<void> Function(List<SyncEntity>)? saveRemotePreferences,
  }) async {
    if (conflicts.isEmpty) return (resolved: 0, stale: const <SyncConflict>[]);
    final requested = {for (final conflict in conflicts) conflict.id: conflict};
    final stale = {...requested};
    final count = await _db.transaction((txn) async {
      if (accountUid != null) {
        final accounts = await txn.query(
          'sync_metadata',
          columns: ['value'],
          where: 'key = ?',
          whereArgs: ['active_account_uid'],
        );
        if (accounts.firstOrNull?['value'] != accountUid) return 0;
      }
      final selected = <SyncConflict>[];
      for (final conflict in requested.values) {
        final rows = await txn.query(
          'sync_conflicts',
          where: 'id = ?',
          whereArgs: [conflict.id],
          limit: 1,
        );
        if (rows.isEmpty) continue;
        final current = _conflictFromRow(rows.single);
        if (current.local.mutationId != conflict.local.mutationId ||
            current.remote.revision != conflict.remote.revision) {
          continue;
        }
        if (!useLocal) {
          final entity = current.local.entity;
          final pending = await _pendingForKey(txn, [
            entity.type.name,
            entity.id,
          ]);
          if (pending != null &&
              pending.mutationId != current.local.mutationId) {
            // Promote the new draft for review without consuming its outbox
            // row. Repeating the old decision no longer matches this row.
            await _writeConflict(
              txn,
              SyncConflict(
                id: pending.mutationId,
                local: pending,
                remote: current.remote,
                createdAt: DateTime.now(),
              ),
            );
            continue;
          }
        }
        selected.add(current);
        stale.remove(conflict.id);
      }
      if (selected.isEmpty) return 0;

      final resolvedAt = DateTime.now().toUtc().toIso8601String();
      for (final conflict in selected) {
        final local = conflict.local;
        final entity = local.entity;
        final key = [entity.type.name, entity.id];
        final revision = conflict.remote.revision;
        if (useLocal) {
          await txn.insert('sync_versions', {
            'entity_type': entity.type.name,
            'entity_id': entity.id,
            'revision': revision,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
          // A user may have edited the local item again since the conflict.
          // Rebase that edit instead of replacing it with the older draft.
          final rebased = await txn.update(
            'sync_outbox',
            {'base_revision': revision},
            where: 'entity_type=? AND entity_id=?',
            whereArgs: key,
          );
          if (rebased == 0) {
            await _queueSyncEntityImpl(
              txn,
              entity,
              local.operation,
              baseRevision: revision,
            );
          }
        } else {
          await _deleteMutation(txn, local.mutationId);
        }
        await txn.delete(
          'sync_conflicts',
          where: 'id = ?',
          whereArgs: [conflict.id],
        );
        await txn.update(
          'sync_conflict_history',
          {'resolved_at': resolvedAt},
          where: 'mutation_id = ?',
          whereArgs: [local.mutationId],
        );
      }
      if (!useLocal) {
        final entities = selected.map((conflict) => conflict.remote).toList();
        await _applyRemoteEntities(
          txn,
          entities,
          owner: accountUid ?? await _self._statisticsOwner(txn),
          restored: false,
        );
        await saveRemotePreferences?.call(entities);
      }
      return selected.length;
    });
    if (count > 0) _syncChanges.add(null);
    return (resolved: count, stale: stale.values.toList(growable: false));
  }
}
