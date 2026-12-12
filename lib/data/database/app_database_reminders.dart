part of 'app_database.dart';

/// Session IDs already contain separators. Escape the rule component so a
/// restored rule containing "|" cannot share another rule's schedule row.
String customReminderDeliveryKey(ReminderAlarmSpec spec) =>
    '${Uri.encodeComponent(spec.ruleId!)}|${spec.sessionId}|${spec.sendIndex}';

Future<void> _createStrongSchema(Database database) async {
  await database.execute(
    'CREATE TABLE IF NOT EXISTS strong_reminder_sessions (id TEXT PRIMARY KEY, expires_at INTEGER NOT NULL, state TEXT NOT NULL)',
  );
  await database.execute(
    'CREATE INDEX IF NOT EXISTS idx_strong_session_expiry ON strong_reminder_sessions(expires_at)',
  );
}

Future<void> _createReminderSchema(Database database) async {
  await database.execute(
    'CREATE TABLE IF NOT EXISTS reminder_series_membership(session_id TEXT NOT NULL, series_key TEXT NOT NULL, PRIMARY KEY(session_id,series_key))',
  );
  await database.execute(
    'CREATE TABLE IF NOT EXISTS reminder_session_alias(session_id TEXT PRIMARY KEY, stable_id TEXT NOT NULL)',
  );
  await database.execute(
    'CREATE TABLE IF NOT EXISTS reminder_delivery ('
    'rule_id TEXT NOT NULL, session_id TEXT NOT NULL, acknowledged INTEGER NOT NULL DEFAULT 0, '
    'processed_index INTEGER NOT NULL DEFAULT 0, catchup_index INTEGER NOT NULL DEFAULT 0, '
    'PRIMARY KEY(rule_id, session_id))',
  );
  await database.execute(
    'CREATE TABLE IF NOT EXISTS reminder_schedule ('
    'id INTEGER PRIMARY KEY AUTOINCREMENT, delivery_key TEXT NOT NULL UNIQUE, '
    'rule_id TEXT NOT NULL, session_id TEXT NOT NULL, send_index INTEGER NOT NULL, '
    'fire_at INTEGER NOT NULL, spec TEXT NOT NULL, queued INTEGER NOT NULL DEFAULT 0)',
  );
  await database.execute(
    'CREATE INDEX IF NOT EXISTS idx_reminder_schedule_time ON reminder_schedule(fire_at)',
  );
}

Future<void> _rememberReminderIdentityImpl(
  Transaction txn,
  String oldId,
  CourseSession session,
) async {
  final previous = await txn.query(
    'reminder_session_alias',
    where: 'session_id=?',
    whereArgs: [oldId],
  );
  final stable = previous.isEmpty
      ? oldId
      : previous.first['stable_id'] as String;
  await txn.insert('reminder_session_alias', {
    'session_id': session.id,
    'stable_id': stable,
  }, conflictAlgorithm: ConflictAlgorithm.replace);
  final old = await txn.query(
    AppDatabase._tableName,
    where: 'id=?',
    whereArgs: [oldId],
  );
  final series = {
    CourseSeriesKey.fromSession(session).value,
    if (old.isNotEmpty)
      CourseSeriesKey.fromSession(CourseSession.fromMap(old.first)).value,
  };
  for (final key in series) {
    await txn.insert('reminder_series_membership', {
      'session_id': stable,
      'series_key': key,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }
}

mixin _AppDatabaseRemindersMixin on _AppDatabaseBase {
  Future<void> saveStrongSession(
    String id,
    int expiry,
    Map<String, dynamic> state,
  ) async {
    await _db.insert('strong_reminder_sessions', {
      'id': id,
      'expires_at': expiry,
      'state': jsonEncode(state),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<Map<String, dynamic>>> strongSessions() async {
    final result = <Map<String, dynamic>>[];
    for (final row in await _db.query(
      'strong_reminder_sessions',
      columns: ['state'],
      orderBy: 'expires_at DESC',
    )) {
      final raw = row['state'];
      if (raw is! String) continue;
      try {
        final state = jsonDecode(raw);
        if (state is Map<String, dynamic>) result.add(state);
      } on FormatException {
        // A corrupt cached snapshot must not hide other sessions.
      }
    }
    return result;
  }

  Future<void> pruneStrongSessions(int before) async => _db.delete(
    'strong_reminder_sessions',
    where: 'expires_at < ?',
    whereArgs: [before],
  );

  Future<Map<String, List<String>>> reminderSeriesMemberships() async {
    final result = <String, List<String>>{};
    for (final row in await _db.query('reminder_series_membership')) {
      result
          .putIfAbsent(row['session_id'] as String, () => [])
          .add(row['series_key'] as String);
    }
    return result;
  }

  Future<void> markCatchUpQueued(
    String ruleId,
    String sessionId,
    int index,
  ) => _db.transaction((txn) async {
    await txn.rawInsert(
      'INSERT OR IGNORE INTO reminder_delivery(rule_id,session_id) VALUES(?,?)',
      [ruleId, sessionId],
    );
    await txn.rawUpdate(
      'UPDATE reminder_delivery SET catchup_index=MAX(catchup_index,?) WHERE rule_id=? AND session_id=?',
      [index, ruleId, sessionId],
    );
  });

  @override
  Future<Map<String, String>> reminderSessionAliases() async => {
    for (final row in await _db.query('reminder_session_alias'))
      row['session_id'] as String: row['stable_id'] as String,
  };

  Future<void> clearReminderHistory() => _db.transaction((txn) async {
    await txn.delete('reminder_delivery');
    await txn.delete('reminder_schedule');
  });

  Future<void> _clearReminderHistoryForRules(
    Transaction txn,
    Set<String> ruleIds,
  ) async {
    // Backup IDs are user data. Never let them address system ledgers.
    final ids = ruleIds.difference(const {'@deadline', '@builtin'}).toList();
    // Stay below SQLite's variable limit even for a large imported rule set.
    for (var start = 0; start < ids.length; start += 500) {
      final chunk = ids.sublist(start, (start + 500).clamp(0, ids.length));
      final where = 'rule_id IN (${List.filled(chunk.length, '?').join(',')})';
      for (final table in ['reminder_delivery', 'reminder_schedule']) {
        await txn.delete(table, where: where, whereArgs: chunk);
      }
    }
  }

  Future<List<Map<String, Object?>>> reminderDeliveryStates() =>
      _db.query('reminder_delivery');

  Future<void> acknowledgeReminder(String ruleId, String sessionId) async {
    await acknowledgeReminderAndGetAlarmIds(ruleId, sessionId);
  }

  /// Return exactly the custom alarm IDs removed by this acknowledgement.
  Future<List<int>> acknowledgeReminderAndGetAlarmIds(
    String ruleId,
    String sessionId,
  ) => _db.transaction((txn) async {
    final rows = await txn.query(
      'reminder_schedule',
      columns: ['id'],
      where: 'rule_id=? AND session_id=?',
      whereArgs: [ruleId, sessionId],
    );
    await txn.rawInsert(
      'INSERT OR IGNORE INTO reminder_delivery(rule_id,session_id) VALUES(?,?)',
      [ruleId, sessionId],
    );
    await txn.rawUpdate(
      'UPDATE reminder_delivery SET acknowledged=1 WHERE rule_id=? AND session_id=?',
      [ruleId, sessionId],
    );
    await txn.delete(
      'reminder_schedule',
      where: 'rule_id=? AND session_id=?',
      whereArgs: [ruleId, sessionId],
    );
    return [for (final row in rows) 3000000 + (row['id'] as int)];
  });

  Future<void> markReminderProcessed(
    String ruleId,
    String sessionId,
    int index, {
    bool catchUp = false,
  }) async {
    await _db.transaction((txn) async {
      // Older callers identify a deadline by its stable delivery key. Bind
      // their receipt to the occurrence currently stored in this transaction.
      if (ruleId == '@deadline') {
        final rows = await txn.query(
          'reminder_schedule',
          columns: ['session_id'],
          where: 'delivery_key=? AND rule_id=?',
          whereArgs: [sessionId, ruleId],
        );
        sessionId = rows.firstOrNull?['session_id'] as String? ?? sessionId;
      }
      await txn.rawInsert(
        'INSERT OR IGNORE INTO reminder_delivery(rule_id,session_id) VALUES(?,?)',
        [ruleId, sessionId],
      );
      await txn.rawUpdate(
        'UPDATE reminder_delivery SET processed_index=MAX(processed_index,?),catchup_index=MAX(catchup_index,?) WHERE rule_id=? AND session_id=?',
        [index, catchUp ? index : 0, ruleId, sessionId],
      );
    });
  }

  @override
  Future<List<Map<String, Object?>>> reminderSchedules() =>
      _db.query('reminder_schedule', orderBy: 'fire_at');

  Future<Set<String>> storeWindowsBuiltinSchedules(
    List<ReminderAlarmSpec> specs,
  ) => _db.transaction((txn) async {
    final existing = {
      for (final row in await txn.query(
        'reminder_schedule',
        columns: ['delivery_key'],
        where: 'rule_id=?',
        whereArgs: ['@builtin'],
      ))
        row['delivery_key'] as String,
    };
    final keys = <String>{};
    final batch = txn.batch();
    for (final spec in specs) {
      final key = '@builtin|${spec.notificationId}';
      if (!keys.add(key)) continue;
      final values = <String, Object?>{
        'delivery_key': key,
        'rule_id': '@builtin',
        'session_id': spec.payload,
        'send_index': 0,
        'fire_at': spec.fireAt.millisecondsSinceEpoch,
        'spec': jsonEncode(spec.toJson()),
      };
      if (existing.contains(key)) {
        batch.update(
          'reminder_schedule',
          values,
          where: 'delivery_key=?',
          whereArgs: [key],
        );
      } else {
        batch.insert('reminder_schedule', values);
      }
    }
    await batch.commit(noResult: true);
    return keys;
  });

  /// Keep a stable slot per lead time, but scope the native receipt to its
  /// original instant. Moving a deadline creates a new occurrence even after
  /// the previous schedule row was delivered and deleted.
  Future<Set<String>> storeDeadlineSchedules(List<ReminderAlarmSpec> specs) =>
      _db.transaction((txn) async {
        final existing = {
          for (final row in await txn.query(
            'reminder_schedule',
            columns: ['delivery_key'],
            where: 'rule_id=?',
            whereArgs: ['@deadline'],
          ))
            row['delivery_key'] as String,
        };
        final keys = <String>{};
        final batch = txn.batch();
        for (final spec in specs) {
          final key = '@deadline|${spec.deadlineId}|${spec.leadMinutes}';
          if (!keys.add(key)) continue;
          final original = (spec.originalFireAt ?? spec.fireAt).toUtc();
          final values = <String, Object?>{
            'delivery_key': key,
            'rule_id': '@deadline',
            'session_id': '$key|${original.millisecondsSinceEpoch}',
            'send_index': 1,
            'fire_at': original.millisecondsSinceEpoch,
            'spec': jsonEncode({
              ...spec.toJson(),
              'fireAt': spec.fireAt.toUtc().toIso8601String(),
              'originalFireAt': original.toIso8601String(),
            }),
          };
          if (existing.contains(key)) {
            batch.update(
              'reminder_schedule',
              values,
              where: 'delivery_key=?',
              whereArgs: [key],
            );
          } else {
            batch.insert('reminder_schedule', values);
          }
        }
        await batch.commit(noResult: true);
        return keys;
      });

  /// Deadline alarms whose fire time has passed without a delivery receipt.
  Future<List<Map<String, Object?>>> missedDeadlineSchedules(
    DateTime now, {
    Duration window = const Duration(hours: 24),
  }) => _db.rawQuery(
    'SELECT s.* FROM reminder_schedule s '
    'LEFT JOIN reminder_delivery d ON s.rule_id = d.rule_id AND s.session_id = d.session_id '
    'WHERE s.rule_id = ? AND s.fire_at <= ? AND s.fire_at >= ? '
    'AND COALESCE(d.acknowledged, 0) = 0 '
    'AND COALESCE(d.processed_index, 0) < s.send_index '
    'ORDER BY s.fire_at',
    [
      '@deadline',
      now.millisecondsSinceEpoch,
      now.subtract(window).millisecondsSinceEpoch,
    ],
  );

  Future<void> markQueuedReminders(Set<int> ids) async {
    await _db.transaction((txn) async {
      final batch = txn.batch();
      // Builtins and DDLs own their notification IDs. Only custom reminders
      // derive them from the ledger's AUTOINCREMENT primary key.
      for (final row in await txn.rawQuery(
        "SELECT id, queued, CASE WHEN rule_id IN ('@builtin', '@deadline') "
        'THEN spec END AS external_spec FROM reminder_schedule',
      )) {
        int? notificationId;
        if (row['external_spec'] case final String raw) {
          try {
            final spec = jsonDecode(raw);
            if (spec is Map && spec['notificationId'] is int) {
              notificationId = spec['notificationId'] as int;
            }
          } on FormatException {
            // The malformed row cannot represent a queued notification.
          }
        } else {
          notificationId = 3000000 + (row['id'] as int);
        }
        final queued = ids.contains(notificationId) ? 1 : 0;
        if (row['queued'] == queued) continue;
        batch.update(
          'reminder_schedule',
          {'queued': queued},
          where: 'id=?',
          whereArgs: [row['id']],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<ReminderAlarmSpec>> materializeReminderSchedules(
    List<ReminderAlarmSpec> specs, {
    Map<String, Object?> Function(ReminderAlarmSpec)? timeMetadata,
  }) => _db.transaction((txn) async {
    if (specs.isEmpty) return <ReminderAlarmSpec>[];
    // An acknowledgement or a native delivery may have won the race since
    // planning. Never resurrect processed rows from a stale Dart snapshot.
    final deliveries = {
      for (final row in await txn.query(
        'reminder_delivery',
        where: "rule_id != '@deadline'",
      ))
        (row['rule_id'], row['session_id']): row,
    };
    final rows = {
      for (final row in await txn.query(
        'reminder_schedule',
        columns: ['id', 'delivery_key', 'spec'],
        where: "rule_id NOT IN ('@builtin', '@deadline')",
      ))
        row['delivery_key'] as String: row,
    };
    final result = <ReminderAlarmSpec>[];
    final seen = <String>{};
    final batch = txn.batch();
    for (final spec in specs) {
      final delivery = deliveries[(spec.ruleId, spec.sessionId)];
      if (delivery?['acknowledged'] == 1 ||
          (delivery?['processed_index'] as int? ?? 0) >= spec.sendIndex) {
        continue;
      }
      final key = customReminderDeliveryKey(spec);
      if (!seen.add(key)) continue;
      final old = rows[key];
      final rowId =
          old?['id'] as int? ??
          await txn.insert('reminder_schedule', {
            'delivery_key': key,
            'rule_id': spec.ruleId,
            'session_id': spec.sessionId,
            'send_index': spec.sendIndex,
            'fire_at': spec.fireAt.millisecondsSinceEpoch,
            'spec': jsonEncode(spec.toJson()),
          });
      final id = 3000000 + rowId;
      final stored = ReminderAlarmSpec.fromJson({
        ...spec.toJson(),
        'alarmId': id,
        'notificationId': id,
        // A local timestamp alone cannot identify the second hour of a DST
        // fold. Native callers also persist their wall-clock scheduling rule.
        if (timeMetadata != null) ...{
          'fireAt': spec.fireAt.toUtc().toIso8601String(),
          'originalFireAt': spec.originalFireAt?.toUtc().toIso8601String(),
        },
      });
      final json = jsonEncode({
        ...stored.toJson(),
        ...?timeMetadata?.call(spec),
      });
      if (old?['spec'] != json) {
        batch.update(
          'reminder_schedule',
          {
            'rule_id': spec.ruleId,
            'session_id': spec.sessionId,
            'spec': json,
            'fire_at': spec.fireAt.millisecondsSinceEpoch,
          },
          where: 'id=?',
          whereArgs: [rowId],
        );
      }
      result.add(stored);
    }
    await batch.commit(noResult: true);
    return result;
  });

  Future<void> updateReminderSchedule(int id, String spec) async {
    final value = jsonDecode(spec) as Map<String, dynamic>;
    final instant = value['deadlineId'] == null
        ? value['fireAt']
        : value['originalFireAt'] ?? value['fireAt'];
    await _db.update(
      'reminder_schedule',
      {
        'spec': spec,
        'fire_at': DateTime.parse(instant as String).millisecondsSinceEpoch,
      },
      where: 'id=?',
      whereArgs: [id],
    );
  }

  Future<int> putReminderSchedule(Map<String, Object?> row) =>
      _db.transaction((txn) async {
        await txn.insert(
          'reminder_schedule',
          row,
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        return (await txn.query(
              'reminder_schedule',
              columns: ['id'],
              where: 'delivery_key=?',
              whereArgs: [row['delivery_key']],
            )).first['id']
            as int;
      });

  Future<void> pruneReminderSchedules(Set<String> keys) =>
      _db.transaction((txn) async {
        if (keys.isEmpty) {
          await txn.delete('reminder_schedule');
          return;
        }
        final rows = await txn.query(
          'reminder_schedule',
          columns: ['id', 'delivery_key'],
        );
        final batch = txn.batch();
        for (final row in rows) {
          if (!keys.contains(row['delivery_key'])) {
            batch.delete(
              'reminder_schedule',
              where: 'id=?',
              whereArgs: [row['id']],
            );
          }
        }
        await batch.commit(noResult: true);
      });
}
