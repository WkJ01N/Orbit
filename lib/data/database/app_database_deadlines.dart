part of 'app_database.dart';

Future<void> _createDeadlineSchema(Database database) async {
  await database.execute(
    'CREATE TABLE IF NOT EXISTS deadlines ('
    'id TEXT PRIMARY KEY, subject TEXT NOT NULL, title TEXT NOT NULL, '
    'due_at TEXT NOT NULL, lead_minutes TEXT NOT NULL, course_key TEXT, '
    'completed_at TEXT, deleted_at TEXT)',
  );
  await database.execute(
    'CREATE INDEX IF NOT EXISTS idx_deadlines_due '
    'ON deadlines(due_at) WHERE deleted_at IS NULL',
  );
  await database.execute(
    'CREATE TABLE IF NOT EXISTS deadline_notification_ids ('
    'id INTEGER PRIMARY KEY AUTOINCREMENT, deadline_id TEXT NOT NULL, '
    'lead_minutes INTEGER NOT NULL, UNIQUE(deadline_id, lead_minutes))',
  );
}

Future<void> _createDeadlineStrongSchema(Database database) async {
  final columns = (await database.rawQuery(
    'PRAGMA table_info(deadlines)',
  )).map((row) => row['name']).toSet();
  for (final entry in {
    'strong_reminder_enabled': 'INTEGER NOT NULL DEFAULT 0',
    'strong_lead_minutes': 'TEXT',
    'disabled_reminder_lead_minutes': "TEXT NOT NULL DEFAULT '[]'",
  }.entries) {
    if (!columns.contains(entry.key)) {
      await database.execute(
        'ALTER TABLE deadlines ADD COLUMN ${entry.key} ${entry.value}',
      );
    }
  }
}

SyncEntity _buildDeadlineEntity(Deadline value, {int revision = 0}) =>
    SyncEntity(
      type: SyncEntityType.deadline,
      id: value.id,
      revision: revision,
      payload: value.toSyncPayload(),
      deleted: value.deleted,
    );

mixin _AppDatabaseDeadlinesMixin on _AppDatabaseBase {
  Future<List<Deadline>> getDeadlines({bool includeDeleted = false}) async =>
      decodeDeadlineRows(
        await _db.query(
          'deadlines',
          where: includeDeleted ? null : 'deleted_at IS NULL',
          orderBy: 'due_at ASC',
        ),
      );

  Future<Deadline?> getDeadlineById(String id) async {
    final rows = await _db.query(
      'deadlines',
      where: 'id=? AND deleted_at IS NULL',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : Deadline.fromMap(rows.first);
  }

  Future<void> saveDeadline(Deadline value) => saveDeadlines([value]);

  Future<void> saveDeadlines(List<Deadline> values) async {
    await _db.transaction((txn) async {
      for (final value in values) {
        await txn.insert(
          'deadlines',
          value.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await AppDatabase._queueSyncEntity(
          txn,
          _buildDeadlineEntity(value),
          value.deleted ? SyncOperation.delete : SyncOperation.upsert,
        );
        if (!value.deleted && value.completed && value.countsTowardStatistics) {
          await _self._recordCompletedDeadlineStatistic(
            txn,
            value,
            await _self._statisticsOwner(txn, includeBound: true),
            offline: await _self._statisticsOwner(txn) == 'guest',
          );
        }
      }
    });
    _syncChanges.add(null);
  }

  /// Update only selected reminder slots using fresh rows in one transaction.
  Future<void> disableDeadlineReminders(
    Map<String, Set<int>> selections, {
    DateTime? now,
  }) async {
    final at = now ?? DateTime.now();
    await _db.transaction((txn) async {
      for (final entry in selections.entries) {
        final rows = await txn.query(
          'deadlines',
          where: 'id=? AND deleted_at IS NULL',
          whereArgs: [entry.key],
          limit: 1,
        );
        if (rows.isEmpty) continue;
        final value = Deadline.fromMap(rows.first);
        if (value.completed || value.archived) continue;
        final disabled = value.disabledReminderLeadMinutes.toSet();
        disabled.addAll(
          value.leadMinutes.where(
            (m) =>
                entry.value.contains(m) &&
                value.dueAt.subtract(Duration(minutes: m)).isAfter(at),
          ),
        );
        final next = value.copyWith(
          disabledReminderLeadMinutes: disabled.toList()..sort(),
        );
        await txn.update(
          'deadlines',
          next.toMap(),
          where: 'id=?',
          whereArgs: [value.id],
        );
        await AppDatabase._queueSyncEntity(
          txn,
          _buildDeadlineEntity(next),
          SyncOperation.upsert,
        );
      }
    });
    _syncChanges.add(null);
  }

  Future<void> deleteDeadline(Deadline value) async {
    final deleted = value.copyWith(deletedAt: DateTime.now());
    await _db.transaction((txn) async {
      await txn.insert(
        'deadlines',
        deleted.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await AppDatabase._queueSyncEntity(
        txn,
        _buildDeadlineEntity(deleted),
        SyncOperation.delete,
      );
    });
    _syncChanges.add(null);
  }

  Future<Map<String, int>> reserveDeadlineNotificationIds(
    List<Deadline> values,
  ) async {
    if (values.isEmpty) return {};
    final result = <String, int>{};
    await _db.transaction((txn) async {
      // INSERT OR IGNORE still advances sqlite_sequence on every replan.
      // Read existing reservations once and allocate only new slots.
      final existing = {
        for (final row in await txn.query('deadline_notification_ids'))
          (row['deadline_id'], row['lead_minutes']): row['id'] as int,
      };
      for (final deadline in values) {
        for (final minutes in deadline.leadMinutes.toSet()) {
          final key = (deadline.id, minutes);
          final id = existing[key] ??= await txn.insert(
            'deadline_notification_ids',
            {'deadline_id': deadline.id, 'lead_minutes': minutes},
          );
          result['${deadline.id}|$minutes'] = 4000000 + id;
        }
      }
    });
    return result;
  }

  Future<List<SyncEntity>> localDeadlineSyncEntities({
    bool includeDeleted = false,
  }) async {
    final rows = await _db.rawQuery(
      'SELECT d.*, v.revision FROM deadlines d '
      'LEFT JOIN sync_versions v ON v.entity_type=? AND v.entity_id=d.id '
      '${includeDeleted ? '' : 'WHERE d.deleted_at IS NULL '}'
      'ORDER BY d.due_at',
      [SyncEntityType.deadline.name],
    );
    final deadlines = await decodeDeadlineRows(rows);
    return [
      for (var i = 0; i < deadlines.length; i++)
        _buildDeadlineEntity(
          deadlines[i],
          revision: rows[i]['revision'] as int? ?? 0,
        ),
    ];
  }

  Future<List<String>> getAutoArchivableDeadlineIds(
    DateTime completedBefore,
  ) async {
    final rows = await _db.query(
      'deadlines',
      columns: ['id'],
      where:
          'deleted_at IS NULL AND archived_at IS NULL AND auto_archive_paused = 0 '
          'AND completed_at IS NOT NULL AND completed_at <= ?',
      whereArgs: [completedBefore.toUtc().toIso8601String()],
    );
    return [for (final row in rows) row['id'] as String];
  }
}
