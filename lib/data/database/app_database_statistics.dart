part of 'app_database.dart';

Future<void> _createStatisticsSchema(DatabaseExecutor db) async {
  await db.execute(
    'CREATE TABLE IF NOT EXISTS statistics_records (owner TEXT NOT NULL, id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(owner,id))',
  );
  await db.execute(
    'CREATE TABLE IF NOT EXISTS statistics_sources (id TEXT PRIMARY KEY, owner TEXT NOT NULL)',
  );
  final columns = (await db.rawQuery(
    'PRAGMA table_info(deadlines)',
  )).map((r) => r['name']).toSet();
  if (!columns.contains('counts_toward_statistics')) {
    await db.execute(
      'ALTER TABLE deadlines ADD COLUMN counts_toward_statistics INTEGER NOT NULL DEFAULT 1',
    );
  }
  if (!columns.contains('batch_id')) {
    await db.execute('ALTER TABLE deadlines ADD COLUMN batch_id TEXT');
  }
}

extension StatisticsDatabase on AppDatabase {
  Future<String> _statisticsOwner(
    DatabaseExecutor db, {
    bool includeBound = false,
  }) async {
    final rows = await db.query(
      'sync_metadata',
      columns: ['value'],
      where: includeBound ? 'key IN (?, ?)' : 'key=?',
      whereArgs: ['active_account_uid', if (includeBound) 'bound_account_uid'],
      orderBy: 'key',
      limit: 1,
    );
    return rows.isEmpty ? 'guest' : rows.first['value'] as String;
  }

  /// Shows the cached history of this device while signed out. An explicit
  /// owner restricts the read to that owner for account synchronization.
  /// Initial merge can request the device's full history with [allOwners].
  Future<List<Map<String, dynamic>>> statisticsRecords({
    String? owner,
    bool allOwners = false,
  }) async {
    final rows = await _statisticRows(owner: owner, allOwners: allOwners);
    final records = _mergeStatisticRows(rows, skipInvalid: true);
    return [
      for (final entry in records.entries)
        if (_readableStatistic(entry.value)) {...entry.value, 'id': entry.key},
    ];
  }

  // A partial sync payload must not make OrbitStatistics cast null for an
  // entire term. Keep the original payload in SQLite for later reconciliation.
  bool _readableStatistic(Map<String, dynamic> value) {
    final kind = value['kind'];
    if (kind == 'day') return value['date'] is String;
    if (kind != 'course' && kind != 'exam') return true;
    if (value['semesterId'] != null && value['semesterId'] is! String) {
      return false;
    }
    if (value['endAt'] != null && value['endAt'] is! String) return false;
    if (kind == 'exam') {
      return (value['minutes'] == null || value['minutes'] is int) &&
          (value['semester'] == null || value['semester'] is String);
    }
    return value['minutes'] is int &&
        value['courseKey'] is String &&
        value['name'] is String &&
        value['semester'] is String;
  }

  Map<String, dynamic>? _decodeStatistic(Object? raw) {
    if (raw is! String) return null;
    try {
      final value = jsonDecode(raw);
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }

  // Select the account, records and (for a sync snapshot) revisions together.
  // A sign-in or a pull between separate reads must not splice two snapshots.
  Future<List<Map<String, Object?>>> _statisticRows({
    required String? owner,
    required bool allOwners,
    bool forSync = false,
  }) {
    const active =
        "(SELECT value FROM sync_metadata WHERE key='active_account_uid')";
    final filter = switch ((allOwners, owner, forSync)) {
      (true, _, _) => '',
      (_, String _, _) => 'WHERE r.owner=?',
      (_, null, true) => "WHERE r.owner=COALESCE($active, 'guest')",
      (_, null, false) => 'WHERE r.owner=COALESCE($active, r.owner)',
    };
    return _db.rawQuery(
      'SELECT r.id, r.payload ${forSync ? ', v.revision' : ''} '
      'FROM statistics_records r '
      '${forSync ? "LEFT JOIN sync_versions v ON v.entity_type='statistic' AND v.entity_id=r.id " : ''}'
      '$filter ORDER BY r.owner',
      [if (!allOwners && owner != null) owner],
    );
  }

  Map<String, Map<String, dynamic>> _mergeStatisticRows(
    Iterable<Map<String, Object?>> rows, {
    bool skipInvalid = false,
  }) {
    final records = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final id = row['id'] as String;
      final value = _decodeStatistic(row['payload']);
      if (value == null) {
        if (skipInvalid) continue;
        // A destructive owner transfer must roll back, preserving the row.
        throw const FormatException('Invalid statistics payload');
      }
      records[id] = _mergeStatisticValues(records[id], value);
    }
    return records;
  }

  Future<bool> hasGuestStatistics() async => (await _db.rawQuery(
    "SELECT 1 FROM statistics_records WHERE owner='guest' LIMIT 1",
  )).isNotEmpty;

  Future<bool> _writeStatistic(
    DatabaseExecutor txn,
    String owner,
    String id,
    Map<String, dynamic> payload, {
    bool queue = true,
    Map<String, dynamic>? previous,
  }) async {
    var old = previous;
    if (old == null) {
      final rows = await txn.query(
        'statistics_records',
        columns: ['payload'],
        where: 'owner=? AND id=?',
        whereArgs: [owner, id],
      );
      if (rows.isNotEmpty) {
        old =
            jsonDecode(rows.first['payload'] as String) as Map<String, dynamic>;
      }
    }
    final next = {...payload}..remove('id');
    final comparable = {...?old}..remove('updatedAt');
    final desired = {...next}..remove('updatedAt');
    final same =
        old != null &&
        canonicalSyncPayload(comparable) == canonicalSyncPayload(desired);
    // Keep a newer merge timestamp even when its fields are unchanged. Otherwise
    // an older restoration could subsequently resurrect an excluded record.
    final before = DateTime.tryParse('${old?['updatedAt']}');
    final incoming = DateTime.tryParse('${next['updatedAt']}');
    if (same &&
        (incoming == null || (before != null && !incoming.isAfter(before)))) {
      return false;
    }
    if (incoming == null) {
      // Even after the system clock moves back, a local exclusion or restore
      // must win over a stale copy of the same record on the next merge.
      final now = DateTime.now().toUtc();
      next['updatedAt'] =
          (before != null && !now.isAfter(before)
                  ? before.toUtc().add(const Duration(microseconds: 1))
                  : now)
              .toIso8601String();
    }
    await txn.insert('statistics_records', {
      'owner': owner,
      'id': id,
      'payload': jsonEncode(next),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (queue &&
        owner != 'guest' &&
        owner == await _statisticsOwner(txn, includeBound: true)) {
      await AppDatabase._queueSyncEntity(
        txn,
        SyncEntity(type: SyncEntityType.statistic, id: id, payload: next),
        SyncOperation.upsert,
      );
    }
    return true;
  }

  Future<String> _claimStatistic(
    DatabaseExecutor txn,
    String id,
    String owner, {
    required bool offline,
  }) async {
    final rows = await txn.query(
      'statistics_sources',
      where: 'id=?',
      whereArgs: [id],
    );
    if (rows.isNotEmpty) {
      final existingOwner = rows.first['owner'] as String;
      if (existingOwner == owner) return owner;
      // Offline reconciliation updates a claimed source in place.
      if (offline) return existingOwner;
      final previous = await txn.query(
        'statistics_records',
        where: 'owner=? AND id=?',
        whereArgs: [existingOwner, id],
      );
      if (previous.isNotEmpty) {
        await _mergeStatistic(
          txn,
          owner,
          id,
          Map<String, dynamic>.from(
            jsonDecode(previous.single['payload'] as String) as Map,
          ),
          queue: true,
        );
        await txn.delete(
          'statistics_records',
          where: 'owner=? AND id=?',
          whereArgs: [existingOwner, id],
        );
      }
      await txn.update(
        'statistics_sources',
        {'owner': owner},
        where: 'id=?',
        whereArgs: [id],
      );
      return owner;
    }
    await txn.insert('statistics_sources', {'id': id, 'owner': owner});
    return owner;
  }

  Future<void> refreshStatistics({
    DateTime? now,
    bool recordActivity = false,
  }) async {
    final changed = await _db.transaction(
      (txn) => _refreshStatisticsInTransaction(
        txn,
        now: now,
        recordActivity: recordActivity,
      ),
    );
    if (changed) _syncChanges.add(null);
  }

  Future<bool> _refreshStatisticsInTransaction(
    Transaction txn, {
    DateTime? now,
    bool recordActivity = false,
  }) async {
    final at = now ?? DateTime.now();
    var changed = false;
    final offline = await _statisticsOwner(txn) == 'guest';
    final owner = await _statisticsOwner(txn, includeBound: true);
    if (!offline && owner != 'guest') {
      changed |= await _adoptForeignStatistics(txn, owner);
    }
    if (recordActivity) {
      final date = AppDatabase._dateKey(at);
      changed |= await _writeStatistic(txn, owner, 'day|$date', {
        'kind': 'day',
        'date': date,
      });
      final profile = await txn.query(
        'statistics_records',
        where: 'owner=? AND id=?',
        whereArgs: [owner, 'profile'],
      );
      if (profile.isEmpty) {
        final dates =
            (await txn.query(
                  'statistics_records',
                  where: 'owner=? AND id LIKE ?',
                  whereArgs: [owner, 'day|%'],
                ))
                .map((row) => _decodeStatistic(row['payload']))
                .whereType<Map<String, dynamic>>()
                .where((row) => row['excluded'] != true)
                .map((row) => row['date'])
                .whereType<String>()
                .toList()
              ..sort();
        changed |= await _writeStatistic(txn, owner, 'profile', {
          'kind': 'profile',
          'firstUsedDate': dates.firstOrNull ?? date,
          'firstUsedDateAutomatic': true,
        });
      }
    }
    final aliases = {
      for (final r in await txn.query('reminder_session_alias'))
        r['session_id']: r['stable_id'],
    };
    // Read source claims and snapshots once. The old per-session lookups
    // held the SQLite writer lock for thousands of platform round trips.
    final sources = {
      for (final row in await txn.query('statistics_sources'))
        row['id']: row['owner'] as String,
    };
    final courseRecords = await txn.query(
      'statistics_records',
      where:
          "${offline ? '' : 'owner=? AND '}(id LIKE 'course|%' OR id LIKE 'exam|%')",
      whereArgs: offline ? null : [owner],
    );
    final snapshots = {
      for (final row in courseRecords)
        (row['owner'], row['id']): row['payload'] as String,
    };
    final activeSources = <String>{};
    for (final row in await txn.query(
      'course_sessions',
      where: 'deleted_at IS NULL',
    )) {
      final s = CourseSession.fromMap(row);
      final id = '${s.isExam ? 'exam' : 'course'}|${aliases[s.id] ?? s.id}';
      if (!activeSources.add(id)) continue;
      final sourceOwner =
          sources[id] ??
          await _claimStatistic(txn, id, owner, offline: offline);
      final raw = snapshots[(sourceOwner, id)];
      final old = raw == null ? <String, dynamic>{} : _decodeStatistic(raw);
      if (old == null) continue;
      final frozen = old['counted'] == true && _readableStatistic(old);
      if (old['excluded'] == true ||
          (frozen && old['semesterId'] != null && old['withdrawn'] != true)) {
        continue;
      }
      // Freeze completed lessons; editing their identity must not count them twice.
      final semester = SemesterService().resolve(
        name: s.semester,
        id: s.semesterId,
        at: s.startAt,
      )!;
      if (frozen) {
        final repaired =
            {...old, 'semesterId': old['semesterId'] ?? semester.id}
              ..remove('updatedAt')
              ..remove('withdrawn');
        changed |= await _writeStatistic(
          txn,
          sourceOwner,
          id,
          repaired,
          previous: old,
        );
        continue;
      }
      changed |= await _writeStatistic(txn, sourceOwner, id, {
        'kind': s.isExam ? 'exam' : 'course',
        'semesterId': semester.id,
        'name': s.courseName,
        'semester': s.semester,
        'courseKey': '${s.semester}|${s.courseCode}|${s.courseName}',
        'minutes': s.endAt.difference(s.startAt).inMinutes.clamp(0, 1440),
        'counted': old['counted'] == true || !s.endAt.isAfter(at),
        'startAt': s.startAt.toUtc().toIso8601String(),
        'endAt': s.endAt.toUtc().toIso8601String(),
      }, previous: old);
    }
    // Old clients only send course deletions. Retire their pending lesson
    // snapshots too, so absent future lessons cannot block course completion.
    for (final row in courseRecords) {
      if (activeSources.contains(row['id'])) continue;
      final value = _decodeStatistic(row['payload']);
      if (value == null) continue;
      if (value['counted'] != true && value['withdrawn'] != true) {
        value.remove('updatedAt');
        changed |= await _writeStatistic(
          txn,
          row['owner'] as String,
          row['id'] as String,
          {...value, 'withdrawn': true},
        );
      }
    }
    for (final row in await txn.rawQuery(
      'SELECT d.* FROM deadlines d '
      "LEFT JOIN statistics_sources s ON s.id='ddl|' || d.id "
      'LEFT JOIN statistics_records r ON r.owner=s.owner AND r.id=s.id '
      'WHERE d.deleted_at IS NULL AND d.completed_at IS NOT NULL '
      'AND d.counts_toward_statistics=1 AND r.id IS NULL',
    )) {
      changed |= await _recordCompletedDeadlineStatistic(
        txn,
        Deadline.fromMap(row),
        owner,
        offline: offline,
      );
    }
    return changed;
  }

  Future<bool> _recordCompletedDeadlineStatistic(
    DatabaseExecutor txn,
    Deadline deadline,
    String owner, {
    required bool offline,
  }) async {
    final id = 'ddl|${deadline.id}';
    final sourceOwner = await _claimStatistic(txn, id, owner, offline: offline);
    final exists = await txn.query(
      'statistics_records',
      columns: ['id'],
      where: 'owner=? AND id=?',
      whereArgs: [sourceOwner, id],
      limit: 1,
    );
    if (exists.isNotEmpty) return false;
    return _writeStatistic(txn, sourceOwner, id, {
      'kind': 'ddl',
      'name': deadline.title,
      'completedAt': deadline.completedAt!.toUtc().toIso8601String(),
    });
  }

  Future<void> assignSemester(
    List<String> sessionIds,
    String semesterId,
    String name,
  ) async {
    await _db.transaction(
      (txn) => _assignSemesterInTransaction(txn, sessionIds, semesterId, name),
    );
    _syncChanges.add(null);
  }

  Future<void> _assignSemesterInTransaction(
    Transaction txn,
    List<String> sessionIds,
    String semesterId,
    String name,
  ) async {
    final owner = await _statisticsOwner(txn);
    final offline = owner == 'guest';
    for (final id in sessionIds.toSet()) {
      final rows = await txn.query(
        'course_sessions',
        where: 'id=? AND deleted_at IS NULL',
        whereArgs: [id],
      );
      if (rows.isEmpty) continue;
      final session = CourseSession.fromMap(
        rows.first,
      ).copyWith(semesterId: semesterId, semester: name);
      await txn.update(
        'course_sessions',
        {'semester_id': semesterId, 'semester': name},
        where: 'id=? AND deleted_at IS NULL',
        whereArgs: [id],
      );
      await AppDatabase._queueCourseMutation(
        txn,
        session,
        SyncOperation.upsert,
      );
      final alias = await txn.query(
        'reminder_session_alias',
        where: 'session_id=?',
        whereArgs: [id],
      );
      final key =
          '${session.isExam ? 'exam' : 'course'}|${alias.isEmpty ? id : alias.first['stable_id']}';
      final snapshots = await txn.query(
        'statistics_records',
        where: offline ? 'id=?' : 'owner=? AND id=?',
        whereArgs: [if (!offline) owner, key],
      );
      for (final snapshot in snapshots) {
        final value = Map<String, dynamic>.from(
          jsonDecode(snapshot['payload'] as String) as Map,
        )..remove('updatedAt');
        await _writeStatistic(txn, snapshot['owner'] as String, key, {
          ...value,
          'semesterId': semesterId,
          'semester': name,
          if (!session.isExam)
            'courseKey': '$name|${session.courseCode}|${session.courseName}',
        });
      }
    }
  }

  Future<void> renameSemesterStatistics(
    String id,
    String oldName,
    String name, {
    DateTime? start,
    DateTime? end,
  }) async {
    await _db.transaction((txn) async {
      final owner = await _statisticsOwner(txn);
      final offline = owner == 'guest';
      for (final row in await txn.query(
        'statistics_records',
        where: offline ? null : 'owner=?',
        whereArgs: offline ? null : [owner],
      )) {
        final value = Map<String, dynamic>.from(
          jsonDecode(row['payload'] as String) as Map,
        );
        if (value['kind'] != 'course' && value['kind'] != 'exam') continue;
        final at = SemesterService.recordDate(value);
        final sameName =
            SemesterService.normalize(value['semester'] as String? ?? '') ==
            SemesterService.normalize(oldName);
        final inRange =
            at != null &&
            (start == null || !at.isBefore(start)) &&
            (end == null ||
                at.isBefore(DateTime(end.year, end.month, end.day + 1)));
        if (value['semesterId'] != id && !(sameName && inRange)) {
          continue;
        }
        value.remove('updatedAt');
        await _writeStatistic(
          txn,
          row['owner'] as String,
          row['id'] as String,
          {...value, 'semesterId': id, 'semester': name},
        );
      }
    });
    _syncChanges.add(null);
  }

  Future<void> setFirstUsedDate(DateTime date) async {
    final day = DateTime(date.year, date.month, date.day);
    if (day.isAfter(DateTime.now())) {
      throw ArgumentError('Future first-use date');
    }
    await _db.transaction(
      (txn) async => _writeStatistic(
        txn,
        await _statisticsOwner(txn, includeBound: true),
        'profile',
        {'kind': 'profile', 'firstUsedDate': AppDatabase._dateKey(day)},
      ),
    );
    _syncChanges.add(null);
  }

  Future<void> _setCourseStatisticsExcluded(
    DatabaseExecutor txn,
    Iterable<String> ids,
    bool excluded,
  ) => _updateCourseStatistics(txn, ids, excluded: excluded);

  Future<void> _withdrawPendingStatistics(
    DatabaseExecutor txn,
    Iterable<String> ids,
  ) => _updateCourseStatistics(txn, ids);

  Future<void> _updateCourseStatistics(
    DatabaseExecutor txn,
    Iterable<String> ids, {
    bool? excluded,
  }) async {
    final unique = ids.toSet().toList();
    if (unique.isEmpty) return;
    final owner = await _statisticsOwner(txn);
    final offline = owner == 'guest';
    // Imported exams can have arbitrary IDs. Match on kind and stable alias,
    // including tombstones when restoring from trash or purging.
    for (var offset = 0; offset < unique.length; offset += 400) {
      final chunk = unique.skip(offset).take(400).toList();
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await txn.rawQuery(
        'SELECT owner, id, payload FROM statistics_records WHERE '
        "${offline ? '' : 'owner=? AND '}id IN ("
        "SELECT s.kind || '|' || COALESCE(a.stable_id, s.id) "
        'FROM course_sessions s LEFT JOIN reminder_session_alias a '
        'ON s.id=a.session_id WHERE s.id IN ($placeholders))',
        [if (!offline) owner, ...chunk],
      );
      for (final row in rows) {
        final old =
            jsonDecode(row['payload'] as String) as Map<String, dynamic>;
        final value = {...old}..remove('updatedAt');
        if (excluded == null) {
          if (old['counted'] == true) continue;
          value['withdrawn'] = true;
        } else if (excluded) {
          value['excluded'] = true;
        } else {
          value.remove('excluded');
          value.remove('withdrawn');
        }
        await _writeStatistic(
          txn,
          row['owner'] as String,
          row['id'] as String,
          value,
          previous: old,
        );
      }
    }
  }

  Future<void> mergeGuestStatistics(String uid) async {
    final changed = await _db.transaction(
      (txn) => _adoptForeignStatistics(txn, uid),
    );
    if (changed) _syncChanges.add(null);
  }

  Future<bool> _adoptForeignStatistics(
    DatabaseExecutor txn,
    String targetOwner,
  ) async {
    if (targetOwner == 'guest') return false;
    // Read the destination alongside its duplicates so each ID is written and
    // queued once with the complete merged value.
    final rows = await txn.rawQuery(
      '''
      SELECT id, payload FROM statistics_records
      WHERE id IN (SELECT id FROM statistics_records WHERE owner != ?)
      ORDER BY owner
      ''',
      [targetOwner],
    );
    var changed = false;
    for (final entry in _mergeStatisticRows(rows).entries) {
      changed |= await _writeStatistic(
        txn,
        targetOwner,
        entry.key,
        entry.value,
      );
    }
    await txn.update(
      'statistics_sources',
      {'owner': targetOwner},
      where: 'owner != ?',
      whereArgs: [targetOwner],
    );
    if (rows.isNotEmpty) {
      await txn.delete(
        'statistics_records',
        where: 'owner != ?',
        whereArgs: [targetOwner],
      );
    }
    return changed;
  }

  Future<void> _mergeStatistic(
    DatabaseExecutor txn,
    String owner,
    String id,
    Map<String, dynamic> incoming, {
    bool queue = false,
  }) async {
    final rows = await txn.query(
      'statistics_records',
      where: 'owner=? AND id=?',
      whereArgs: [owner, id],
    );
    final old = rows.isEmpty
        ? null
        : Map<String, dynamic>.from(
            jsonDecode(rows.first['payload'] as String) as Map,
          );
    await _writeStatistic(
      txn,
      owner,
      id,
      _mergeStatisticValues(old, incoming),
      queue: queue,
      previous: old,
    );
  }

  Map<String, dynamic> _mergeStatisticValues(
    Map<String, dynamic>? old,
    Map<String, dynamic> incoming,
  ) {
    var value = incoming;
    if (old != null && old.isNotEmpty) {
      final incomingAt = DateTime.tryParse('${incoming['updatedAt']}');
      final oldAt = DateTime.tryParse('${old['updatedAt']}');
      final comparison = incomingAt == null
          ? (oldAt == null ? 0 : -1)
          : (oldAt == null ? 1 : incomingAt.compareTo(oldAt));
      value =
          comparison > 0 ||
              (comparison == 0 &&
                  canonicalSyncPayload(
                        incoming,
                      ).compareTo(canonicalSyncPayload(old)) >
                      0)
          ? incoming
          : old;
      if (value['kind'] == 'course' || value['kind'] == 'exam') {
        value = {
          ...value,
          'counted': old['counted'] == true || incoming['counted'] == true,
        };
      } else if (value['kind'] == 'profile') {
        final oldAutomatic = old['firstUsedDateAutomatic'] == true;
        final incomingAutomatic = incoming['firstUsedDateAutomatic'] == true;
        if (oldAutomatic != incomingAutomatic) {
          value = oldAutomatic ? incoming : old;
        } else if (oldAutomatic) {
          final dates = [
            old['firstUsedDate'],
            incoming['firstUsedDate'],
          ].whereType<String>().toList()..sort();
          if (dates.isNotEmpty) {
            value = {...value, 'firstUsedDate': dates.first};
          }
        }
      }
    }
    return value;
  }

  Future<List<SyncEntity>> localStatisticsSyncEntities({
    String? owner,
    bool allOwners = false,
  }) async {
    final rows = await _statisticRows(
      owner: owner,
      allOwners: allOwners,
      forSync: true,
    );
    final revisions = {for (final row in rows) row['id']: row['revision']};
    return [
      for (final entry in _mergeStatisticRows(rows).entries)
        SyncEntity(
          type: SyncEntityType.statistic,
          id: entry.key,
          payload: {...entry.value}..remove('id'),
          revision: revisions[entry.key] as int? ?? 0,
        ),
    ];
  }
}
