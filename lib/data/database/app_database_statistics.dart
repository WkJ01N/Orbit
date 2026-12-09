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
  Future<List<Map<String, dynamic>>> statisticsRecords({String? owner}) async {
    final active = owner ?? await _statisticsOwner(_db);
    final offline = owner == null && active == 'guest';
    final rows = await _db.query(
      'statistics_records',
      where: offline ? null : 'owner=?',
      whereArgs: offline ? null : [active],
    );
    final records = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final id = row['id'] as String;
      records[id] = _mergeStatisticValues(
        records[id],
        Map<String, dynamic>.from(jsonDecode(row['payload'] as String) as Map),
      );
    }
    return [
      for (final entry in records.entries) {...entry.value, 'id': entry.key},
    ];
  }

  Future<bool> hasGuestStatistics() async =>
      (await statisticsRecords(owner: 'guest')).isNotEmpty;

  Future<bool> _writeStatistic(
    DatabaseExecutor txn,
    String owner,
    String id,
    Map<String, dynamic> payload, {
    bool queue = true,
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
    final next = {...payload}..remove('id');
    final comparable = {...?old}..remove('updatedAt');
    final desired = {...next}..remove('updatedAt');
    final same =
        canonicalSyncPayload(comparable) == canonicalSyncPayload(desired);
    // Keep a newer merge timestamp even when its fields are unchanged. Otherwise
    // an older restoration could subsequently resurrect an excluded record.
    if (same &&
        (queue ||
            next['updatedAt'] == null ||
            DateTime.parse(
                  next['updatedAt'] as String,
                ).compareTo(DateTime.parse(old!['updatedAt'] as String)) <=
                0)) {
      return false;
    }
    next['updatedAt'] ??= DateTime.now().toUtc().toIso8601String();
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

  Future<String?> _claimStatistic(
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
      if (owner != 'guest' && existingOwner == 'guest') {
        final owned = await txn.query(
          'statistics_records',
          columns: ['id'],
          where: 'owner=? AND id=?',
          whereArgs: [owner, id],
          limit: 1,
        );
        if (owned.isNotEmpty) {
          await txn.update(
            'statistics_sources',
            {'owner': owner},
            where: 'id=?',
            whereArgs: [id],
          );
          return owner;
        }
      }
      final previous = await txn.query(
        'statistics_records',
        where: 'owner=? AND id=?',
        whereArgs: [existingOwner, id],
      );
      if (id.startsWith('course|') || id.startsWith('exam|')) {
        if (previous.isEmpty && existingOwner == 'guest' && owner != 'guest') {
          await txn.update(
            'statistics_sources',
            {'owner': owner},
            where: 'id=?',
            whereArgs: [id],
          );
          return owner;
        }
        if (previous.isNotEmpty) {
          final old = Map<String, dynamic>.from(
            jsonDecode(previous.first['payload'] as String) as Map,
          );
          if (old['counted'] != true) {
            await txn.update(
              'statistics_sources',
              {'owner': owner},
              where: 'id=?',
              whereArgs: [id],
            );
            return owner;
          }
        }
      }
      return null;
    }
    await txn.insert('statistics_sources', {'id': id, 'owner': owner});
    return owner;
  }

  Future<void> refreshStatistics({
    DateTime? now,
    bool recordActivity = false,
  }) async {
    final at = now ?? DateTime.now();
    var changed = false;
    await _db.transaction((txn) async {
      final offline = await _statisticsOwner(txn) == 'guest';
      final owner = await _statisticsOwner(txn, includeBound: true);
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
                  .map((row) => jsonDecode(row['payload'] as String) as Map)
                  .where((row) => row['excluded'] != true)
                  .map((row) => row['date'] as String)
                  .toList()
                ..sort();
          changed |= await _writeStatistic(txn, owner, 'profile', {
            'kind': 'profile',
            'firstUsedDate': dates.first,
            'firstUsedDateAutomatic': true,
          });
        }
      }
      final aliases = {
        for (final r in await txn.query('reminder_session_alias'))
          r['session_id']: r['stable_id'],
      };
      final activeSources = <String>{};
      for (final row in await txn.query(
        'course_sessions',
        where: 'deleted_at IS NULL',
      )) {
        final s = CourseSession.fromMap(row);
        final id = '${s.isExam ? 'exam' : 'course'}|${aliases[s.id] ?? s.id}';
        activeSources.add(id);
        final sourceOwner = await _claimStatistic(
          txn,
          id,
          owner,
          offline: offline,
        );
        if (sourceOwner == null) continue;
        final previous = await txn.query(
          'statistics_records',
          where: 'owner=? AND id=?',
          whereArgs: [sourceOwner, id],
        );
        final old = previous.isEmpty
            ? <String, dynamic>{}
            : Map<String, dynamic>.from(
                jsonDecode(previous.first['payload'] as String) as Map,
              );
        if (old['excluded'] == true) continue;
        // Freeze completed lessons; editing their identity must not count them twice.
        final semester = SemesterService().resolve(
          name: s.semester,
          id: s.semesterId,
          at: s.startAt,
        )!;
        if (old['counted'] == true) {
          if (old['semesterId'] == null || old['withdrawn'] == true) {
            changed |= await _writeStatistic(txn, sourceOwner, id, {
              ...old
                ..remove('updatedAt')
                ..remove('withdrawn'),
              'semesterId': old['semesterId'] ?? semester.id,
            });
          }
          continue;
        }
        changed |= await _writeStatistic(txn, sourceOwner, id, {
          'kind': s.isExam ? 'exam' : 'course',
          'semesterId': semester.id,
          'name': s.courseName,
          'semester': s.semester,
          'courseKey': '${s.semester}|${s.courseCode}|${s.courseName}',
          'minutes': s.endAt.difference(s.startAt).inMinutes.clamp(0, 1440),
          'counted': !s.endAt.isAfter(at),
          'startAt': s.startAt.toUtc().toIso8601String(),
          'endAt': s.endAt.toUtc().toIso8601String(),
        });
      }
      // Old clients only send course deletions. Retire their pending lesson
      // snapshots too, so absent future lessons cannot block course completion.
      for (final row in await txn.query(
        'statistics_records',
        where:
            "${offline ? '' : 'owner=? AND '}(id LIKE 'course|%' OR id LIKE 'exam|%')",
        whereArgs: offline ? null : [owner],
      )) {
        final value = Map<String, dynamic>.from(
          jsonDecode(row['payload'] as String) as Map,
        );
        if (value['counted'] != true &&
            !activeSources.contains(row['id']) &&
            value['withdrawn'] != true) {
          value.remove('updatedAt');
          changed |= await _writeStatistic(
            txn,
            row['owner'] as String,
            row['id'] as String,
            {...value, 'withdrawn': true},
          );
        }
      }
      for (final row in await txn.query(
        'deadlines',
        where:
            'deleted_at IS NULL AND completed_at IS NOT NULL AND counts_toward_statistics=1',
      )) {
        changed |= await _recordCompletedDeadlineStatistic(
          txn,
          Deadline.fromMap(row),
          owner,
          offline: offline,
        );
      }
    });
    if (changed) _syncChanges.add(null);
  }

  Future<bool> _recordCompletedDeadlineStatistic(
    DatabaseExecutor txn,
    Deadline deadline,
    String owner, {
    required bool offline,
  }) async {
    final id = 'ddl|${deadline.id}';
    final sourceOwner = await _claimStatistic(txn, id, owner, offline: offline);
    if (sourceOwner == null) return false;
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
        where: 'id=?',
        whereArgs: [id],
      );
      if (rows.isEmpty) continue;
      final session = CourseSession.fromMap(
        rows.first,
      ).copyWith(semesterId: semesterId, semester: name);
      await txn.update(
        'course_sessions',
        {'semester_id': semesterId, 'semester': name},
        where: 'id=?',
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
            (end == null || at.isBefore(end.add(const Duration(days: 1))));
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
  ) async {
    final owner = await _statisticsOwner(txn);
    final offline = owner == 'guest';
    for (final source in ids) {
      final aliases = await txn.query(
        'reminder_session_alias',
        where: 'session_id=?',
        whereArgs: [source],
      );
      final id =
          '${source.startsWith('exam|') ? 'exam' : 'course'}|${aliases.isEmpty ? source : aliases.first['stable_id']}';
      final rows = await txn.query(
        'statistics_records',
        where: offline ? 'id=?' : 'owner=? AND id=?',
        whereArgs: [if (!offline) owner, id],
      );
      for (final row in rows) {
        final value = Map<String, dynamic>.from(
          jsonDecode(row['payload'] as String) as Map,
        )..remove('updatedAt');
        if (excluded) {
          value['excluded'] = true;
        } else {
          value.remove('excluded');
          value.remove('withdrawn');
        }
        await _writeStatistic(txn, row['owner'] as String, id, value);
      }
    }
  }

  Future<void> _withdrawPendingStatistics(
    DatabaseExecutor txn,
    Iterable<String> ids,
  ) async {
    final owner = await _statisticsOwner(txn);
    final offline = owner == 'guest';
    for (final source in ids) {
      final alias = await txn.query(
        'reminder_session_alias',
        where: 'session_id=?',
        whereArgs: [source],
      );
      final id =
          '${source.startsWith('exam|') ? 'exam' : 'course'}|${alias.isEmpty ? source : alias.first['stable_id']}';
      final rows = await txn.query(
        'statistics_records',
        where: offline ? 'id=?' : 'owner=? AND id=?',
        whereArgs: [if (!offline) owner, id],
      );
      for (final row in rows) {
        final value = Map<String, dynamic>.from(
          jsonDecode(row['payload'] as String) as Map,
        );
        if (value['counted'] != true) {
          value.remove('updatedAt');
          await _writeStatistic(txn, row['owner'] as String, id, {
            ...value,
            'withdrawn': true,
          });
        }
      }
    }
  }

  Future<void> mergeGuestStatistics(String uid) async {
    await _db.transaction((txn) async {
      for (final row in await txn.query(
        'statistics_records',
        where: 'owner=?',
        whereArgs: ['guest'],
      )) {
        final id = row['id'] as String;
        final value = Map<String, dynamic>.from(
          jsonDecode(row['payload'] as String) as Map,
        );
        await _mergeStatistic(txn, uid, id, value);
        await txn.update(
          'statistics_sources',
          {'owner': uid},
          where: 'id=? AND owner=?',
          whereArgs: [id, 'guest'],
        );
      }
      await txn.delete(
        'statistics_records',
        where: 'owner=?',
        whereArgs: ['guest'],
      );
      for (final row in await txn.query(
        'statistics_records',
        where: 'owner=?',
        whereArgs: [uid],
      )) {
        await AppDatabase._queueSyncEntity(
          txn,
          SyncEntity(
            type: SyncEntityType.statistic,
            id: row['id'] as String,
            payload: Map<String, dynamic>.from(
              jsonDecode(row['payload'] as String) as Map,
            ),
          ),
          SyncOperation.upsert,
        );
      }
    });
    _syncChanges.add(null);
  }

  Future<void> _mergeStatistic(
    DatabaseExecutor txn,
    String owner,
    String id,
    Map<String, dynamic> incoming,
  ) async {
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
      queue: false,
    );
  }

  Map<String, dynamic> _mergeStatisticValues(
    Map<String, dynamic>? old,
    Map<String, dynamic> incoming,
  ) {
    var value = incoming;
    if (old != null && old.isNotEmpty) {
      final comparison = DateTime.parse(
        incoming['updatedAt'] as String,
      ).compareTo(DateTime.parse(old['updatedAt'] as String));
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
            old['firstUsedDate'] as String,
            incoming['firstUsedDate'] as String,
          ]..sort();
          value = {...value, 'firstUsedDate': dates.first};
        }
      }
    }
    return value;
  }

  Future<List<SyncEntity>> localStatisticsSyncEntities({String? owner}) async {
    owner ??= await _statisticsOwner(_db);
    final revisions = await _syncRevisionMap();
    return [
      for (final r in await statisticsRecords(owner: owner))
        SyncEntity(
          type: SyncEntityType.statistic,
          id: r['id'] as String,
          payload: {...r}..remove('id'),
          revision: revisions['statistic|${r['id']}'] ?? 0,
        ),
    ];
  }
}
