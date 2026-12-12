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

enum DeadlineEditConflict implements Exception { deleted, changed }

/// A draft for an existing deadline. Only its changes may be persisted.
/// Plain Deadline values remain the input for creation and imports.
final class DeadlineEdit extends Deadline {
  DeadlineEdit.fields(Deadline original, Deadline draft)
    : this._(original, draft, false);

  DeadlineEdit.toggleCompletion(Deadline original, DateTime now)
    : this._(
        original,
        original.copyWith(
          completedAt: original.completed ? null : now,
          clearCompleted: original.completed,
          clearArchived: original.completed,
        ),
        true,
      );

  DeadlineEdit._(this.original, Deadline draft, this._completionOnly)
    : super(
        id: original.id,
        title: draft.title,
        subject: draft.subject,
        courseKey: draft.courseKey,
        dueAt: draft.dueAt,
        leadMinutes: draft.leadMinutes,
        strongReminderEnabled: draft.strongReminderEnabled,
        strongLeadMinutes: draft.strongLeadMinutes,
        disabledReminderLeadMinutes: draft.disabledReminderLeadMinutes,
        completedAt: draft.completedAt,
        archivedAt: draft.archivedAt,
        archiveHidden: draft.archiveHidden,
        autoArchivePaused: draft.autoArchivePaused,
        batchId: original.batchId,
        countsTowardStatistics: original.countsTowardStatistics,
      ) {
    if (original.id != draft.id || original.deleted || draft.deleted) {
      throw ArgumentError('Expected the same active deadline');
    }
  }

  final Deadline original;
  final bool _completionOnly;

  Map<String, Object?> _changes(Deadline current) {
    final before = original.toMap();
    final latest = current.toMap();
    final draft = toMap();
    final changes = <String, Object?>{};
    void merge(String column) {
      if (draft[column] == before[column] || draft[column] == latest[column]) {
        return;
      }
      if (latest[column] != before[column]) throw DeadlineEditConflict.changed;
      changes[column] = draft[column];
    }

    if (_completionOnly) {
      if (before['completed_at'] != latest['completed_at']) {
        throw DeadlineEditConflict.changed;
      }
      merge('completed_at');
      // Keep the existing reopen and re-completion transitions, but never
      // clear archive or reminder changes made since the sheet was opened.
      if (completed) {
        merge('auto_archive_paused');
      } else {
        if (before['archived_at'] != latest['archived_at'] ||
            original.archiveHidden != current.archiveHidden) {
          throw DeadlineEditConflict.changed;
        }
        merge('archived_at');
        merge('archive_hidden');
        merge('disabled_reminder_lead_minutes');
      }
      return changes;
    }

    for (final column in [
      'subject',
      'course_key',
      'title',
      'due_at',
      'strong_reminder_enabled',
    ]) {
      merge(column);
    }
    // The form sorts slots and expands implicit strong defaults. Compare
    // choices per minute to keep unrelated changes and the original encoding.
    ({bool strong, bool disabled})? slot(Deadline value, int minutes) =>
        value.leadMinutes.contains(minutes)
        ? (
            strong: value.effectiveStrongLeadMinutes.contains(minutes),
            disabled: value.disabledReminderLeadMinutes.contains(minutes),
          )
        : null;
    final leads = current.leadMinutes.toSet();
    final strong = current.effectiveStrongLeadMinutes.toSet();
    final disabled = current.disabledReminderLeadMinutes.toSet();
    var changedSlots = false;
    for (final m in {...original.leadMinutes, ...leadMinutes}) {
      final old = slot(original, m);
      final next = slot(this, m);
      final live = slot(current, m);
      if (next == old || next == live) continue;
      if (live != old && (old == null || live == null || next == null)) {
        throw DeadlineEditConflict.changed;
      }
      changedSlots = true;
      if (next == null) {
        leads.remove(m);
        strong.remove(m);
        disabled.remove(m);
      } else {
        leads.add(m);
        if (next.strong != old?.strong) {
          next.strong ? strong.add(m) : strong.remove(m);
        }
        if (next.disabled != old?.disabled) {
          next.disabled ? disabled.add(m) : disabled.remove(m);
        }
      }
    }
    if (!changedSlots) return changes;
    if (leads.isEmpty || leads.length > 8) throw DeadlineEditConflict.changed;
    void mergeSlots(String column, List<int> live, Set<int> next) {
      if (live.length == next.length && next.containsAll(live)) return;
      changes[column] = jsonEncode(
        next.toList()..sort((a, b) => b.compareTo(a)),
      );
    }

    mergeSlots('lead_minutes', current.leadMinutes, leads);
    mergeSlots(
      'strong_lead_minutes',
      current.strongLeadMinutes ??
          leads.where((m) => m > 0 && m <= 180).toList(),
      strong,
    );
    mergeSlots(
      'disabled_reminder_lead_minutes',
      current.disabledReminderLeadMinutes,
      disabled,
    );
    return changes;
  }
}

mixin _AppDatabaseDeadlinesMixin on _AppDatabaseBase {
  Future<List<Deadline>> getDeadlines({bool includeDeleted = false}) async =>
      decodeDeadlineRows(
        await _db.query(
          'deadlines',
          where: includeDeleted ? null : 'deleted_at IS NULL',
          orderBy: 'due_at ASC',
        ),
      );

  Future<Deadline?> getDeadlineById(String id) => _activeDeadline(_db, id);

  Future<Deadline?> _activeDeadline(DatabaseExecutor db, String id) async {
    final rows = await db.query(
      'deadlines',
      where: 'id=? AND deleted_at IS NULL',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : Deadline.fromMap(rows.first);
  }

  Future<void> saveDeadline(Deadline value) => saveDeadlines([value]);

  Future<void> saveDeadlines(List<Deadline> values) async {
    final changed = await _db.transaction((txn) async {
      var changed = false;
      for (final draft in values) {
        final Deadline value;
        if (draft is DeadlineEdit) {
          final current = await _activeDeadline(txn, draft.id);
          if (current == null) throw DeadlineEditConflict.deleted;
          final changes = draft._changes(current);
          if (changes.isEmpty) continue;
          await txn.update(
            'deadlines',
            changes,
            where: 'id=? AND deleted_at IS NULL',
            whereArgs: [draft.id],
          );
          value = Deadline.fromMap({...current.toMap(), ...changes});
        } else {
          value = draft;
          // An import may have read an active DDL before the user deleted it.
          // Only an explicit restore may replace a tombstone.
          if (!value.deleted) {
            final deleted = await txn.query(
              'deadlines',
              columns: ['id'],
              where: 'id=? AND deleted_at IS NOT NULL',
              whereArgs: [value.id],
            );
            if (deleted.isNotEmpty) throw DeadlineEditConflict.deleted;
          }
          await txn.insert(
            'deadlines',
            value.toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        changed = true;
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
      return changed;
    });
    if (changed) _syncChanges.add(null);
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
    await _db.transaction((txn) async {
      final current = await _activeDeadline(txn, value.id);
      if (current == null) throw DeadlineEditConflict.deleted;
      final deleted = current.copyWith(deletedAt: DateTime.now());
      await txn.update(
        'deadlines',
        {'deleted_at': deleted.deletedAt!.toUtc().toIso8601String()},
        where: 'id=? AND deleted_at IS NULL',
        whereArgs: [value.id],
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
