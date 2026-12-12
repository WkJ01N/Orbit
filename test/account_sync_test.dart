import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/statistics.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/services/account_sync_service.dart';
import 'package:orbit/services/cloud_sync_queue.dart';
import 'package:orbit/services/schedule_sync_coordinator.dart';
import 'package:orbit/services/secure_key_value_store.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/webdav_client.dart';
import 'package:orbit/services/webdav_credential_store.dart';
import 'package:orbit/services/webdav_sync_backend.dart';
import 'package:orbit/services/wemust_credential_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

CourseSession _session({
  String id = 'course-1',
  String room = 'A101',
  int year = 2026,
}) {
  final date = DateTime(year, 9, 21);
  return CourseSession(
    id: id,
    classType: 'Lecture',
    room: room,
    date: date,
    weekday: date.weekday,
    courseName: 'Mathematics',
    courseCode: 'MATH101',
    section: 'A',
    startAt: DateTime(year, 9, 21, 8),
    endAt: DateTime(year, 9, 21, 9, 40),
    teachers: const ['Teacher'],
    faculty: 'Science',
    semester: '2026',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late AppDatabase database;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('orbit_sync_');
    database = await AppDatabase.open(directory.path);
  });

  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  group('coordinator ordering and failure recovery', () {
    const account = SyncAccount(uid: 'local-fixture', email: '');
    late _MemoryBackend backend;
    late ScheduleSyncCoordinator coordinator;
    setUp(() async {
      await database.setActiveSyncAccount(account);
      backend = _MemoryBackend();
      coordinator = ScheduleSyncCoordinator(
        database: database,
        backend: backend,
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {},
      );
    });

    test(
      'a concurrent import survives a pull and drains without another trigger',
      () async {
        final download = Completer<SyncPullResult>();
        final started = Completer<void>();
        backend.onPull = (cursor) {
          started.complete();
          return download.future;
        };
        final first = coordinator.synchronize();
        final joined = coordinator.synchronize();
        await started.future;
        final editing = Completer<void>();
        final release = Completer<void>();
        final imported = serializeSyncChanges(() async {
          editing.complete();
          await release.future;
          await database.upsertSessions([_session(room: 'Local import')]);
        });
        await editing.future;
        download.complete(
          const SyncPullResult(
            cursor: 3,
            entities: [
              SyncEntity(
                type: SyncEntityType.courseSession,
                id: 'course-1',
                revision: 3,
                deleted: true,
                payload: {},
              ),
            ],
          ),
        );
        await Future<void>.delayed(Duration.zero);
        release.complete();
        await imported;
        final statuses = await Future.wait([first, joined]);
        expect(statuses.map((s) => s.phase), everyElement(SyncPhase.idle));
        expect(statuses.map((s) => s.pendingCount), everyElement(0));
        expect(backend.pullCursors, [0]);
        expect(
          backend.pushedMutations.single.entity.payload['room'],
          'Local import',
        );
        expect(backend.pushedMutations.single.baseRevision, 0);
        expect(
          (await database.getSessionById('course-1'))?.room,
          'Local import',
        );
        expect(await database.syncCursor(account.uid), 3);
      },
    );

    test(
      'restore, queued synchronization and cursor commits stay ordered',
      () async {
        final started = Completer<void>();
        final release = Completer<void>();
        backend.onPull = (cursor) async {
          if (backend.pullCursors.length == 1) {
            started.complete();
            await release.future;
          }
          return SyncPullResult(cursor: cursor + 1);
        };
        final first = coordinator.synchronize();
        await started.future;
        final restore = coordinator.pullRestoredSnapshot();
        final after = coordinator.synchronize();
        release.complete();
        await Future.wait([first, restore, after]);
        expect(backend.pullCursors, [0, 1, 2]);
        expect(await database.syncCursor(account.uid), 3);
      },
    );

    test(
      'a previous WebDAV backend cannot receive the new binding outbox',
      () async {
        final transport = _StatisticsDavTransport();
        final stale = ScheduleSyncCoordinator(
          database: database,
          backend: WebDavSyncBackend(
            client: WebDavClient(transport: transport),
            credentials: const WebDavCredentials(
              config: WebDavConfig(
                serverUrl: 'https://old.example/',
                username: 'old',
              ),
              password: 'fixture',
            ),
          ),
          loadConfiguration: () async => const ImportConfiguration(),
          saveConfiguration: (_) async {},
          onCoursesChanged: () async {},
        );
        await database.upsertSessions([_session()]);
        expect((await stale.synchronize()).message, 'invalid_account');
        expect((await stale.pullRestoredSnapshot()).message, 'invalid_account');
        expect(transport.writes, 0);
        expect(await database.pendingSyncMutationCount(), 1);
      },
    );

    test(
      'an import during review invalidates the preview before outbox reset',
      () async {
        await database.upsertSessions([_session(room: 'Before')]);
        final preview = await coordinator.previewInitialMerge(account);
        await database.upsertSessions([_session(room: 'New local room')]);
        final before = await database.pendingSyncMutations();
        await expectLater(
          coordinator.confirmInitialMerge(
            account: account,
            preview: preview,
            useLocalForConflict: const {},
          ),
          throwsA(
            isA<AccountSyncException>().having(
              (error) => error.code,
              'code',
              'stale_sync_preview',
            ),
          ),
        );
        expect(
          (await database.pendingSyncMutations()).map((m) => m.mutationId),
          before.map((m) => m.mutationId),
        );
        expect(backend.pushedMutations, isEmpty);
        expect((await coordinator.synchronize()).pendingCount, 0);
        expect(
          backend.pushedMutations
              .singleWhere((m) => m.entity.id == 'course-1')
              .entity
              .payload['room'],
          'New local room',
        );
      },
    );

    test('a late response cannot apply rows to another account', () async {
      backend.onPull = (cursor) async {
        await database.setActiveSyncAccount(
          const SyncAccount(uid: 'other', email: ''),
        );
        return SyncPullResult(
          cursor: 1,
          entities: [
            SyncEntity(
              type: SyncEntityType.courseSession,
              id: 'course-1',
              revision: 1,
              payload: courseSessionSyncPayload(_session()),
            ),
          ],
        );
      };
      expect((await coordinator.synchronize()).message, 'invalid_account');
      expect(await database.getSessionById('course-1'), isNull);
      expect(await database.syncCursor(account.uid), 0);
    });

    test(
      'unknown acknowledgements cannot remove unsent work or spin',
      () async {
        await database.upsertSessions([_session()]);
        backend.onPush = (batch, cursor) async {
          if (backend.pushBatchSizes.length > 1) throw StateError('loop');
          await database.upsertSessions([_session(id: 'next')]);
          final other = (await database.pendingSyncMutations()).singleWhere(
            (m) => m.entity.id == 'next',
          );
          return SyncPushResult(cursor: 1, accepted: {other.mutationId: 1});
        };
        final failed = await coordinator.synchronize();
        expect(failed.message, 'invalid_sync_response');
        expect(failed.pendingCount, 2);
        expect(backend.pushBatchSizes, [1]);
        backend.onPush = null;
        expect((await coordinator.synchronize()).pendingCount, 0);
      },
    );

    test(
      'cycling cursors leave the checkpoint intact and release the queue',
      () async {
        backend.onPull = (cursor) async {
          if (backend.pullCursors.length > 3) throw StateError('loop');
          return SyncPullResult(cursor: cursor == 1 ? 2 : 1, hasMore: true);
        };
        expect(
          (await coordinator.synchronize()).message,
          'invalid_sync_response',
        );
        expect(backend.pullCursors, [0, 1, 2]);
        expect(await database.syncCursor(account.uid), 0);
        backend.onPull = (cursor) async =>
            SyncPullResult(cursor: cursor, hasMore: true);
        expect(
          (await coordinator.pullRestoredSnapshot()).message,
          'invalid_sync_response',
        );
        backend.onPull = null;
        expect((await coordinator.synchronize()).phase, SyncPhase.idle);
      },
    );

    test(
      'unclassified failures never enter status or poison future syncs',
      () async {
        backend.onPull = (_) async => throw StateError('private fixture value');
        final failure = await coordinator.synchronize();
        expect(failure.phase, SyncPhase.error);
        expect(failure.message, 'webdav_sync_failed');
        backend.onPull = null;
        expect((await coordinator.synchronize()).phase, SyncPhase.idle);
      },
    );
  });

  test('WebDAV account identity persists with the local binding', () async {
    const config = WebDavConfig(
      serverUrl: 'https://files.example/dav/',
      username: 'sync-user',
    );
    final account = config.toSyncAccount();
    await database.setActiveSyncAccount(account);

    final restored = await database.activeSyncAccount();
    expect(restored?.uid, account.uid);
    expect(restored?.email, 'sync-user');
    expect(restored?.username, 'files.example');
    expect(await database.boundSyncAccountUid(), account.uid);
  });

  test('local writes queue and coalesce only while signed in', () async {
    await database.upsertSessions([_session()]);
    expect(await database.pendingSyncMutationCount(), 0);

    await database.setActiveSyncAccount(
      const SyncAccount(uid: 'user-1', email: 'one@example.com'),
    );
    await database.updateSession(_session(room: 'A102'));
    await database.updateSession(_session(room: 'A103'));

    var pending = await database.pendingSyncMutations(
      entityTypes: [SyncEntityType.courseSession.name],
    );
    expect(pending, hasLength(1));
    expect(pending.single.baseRevision, 0);
    expect(pending.single.entity.payload['room'], 'A103');

    await database.deleteSessionById('course-1');
    pending = (await database.pendingSyncMutations(
      entityTypes: [SyncEntityType.courseSession.name],
    )).where((m) => m.entity.type == SyncEntityType.courseSession).toList();
    expect(pending, hasLength(1));
    expect(pending.single.operation, SyncOperation.delete);
  });

  test(
    'outbox count matches upload scope and cleanup preserves other types',
    () async {
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'user-1', email: 'one@example.com'),
      );
      for (final (type, id) in [
        (SyncEntityType.statistic, 'display'),
        (SyncEntityType.settingGroup, 'appearance'),
        (SyncEntityType.settingGroup, 'display'),
        (SyncEntityType.settingGroup, 'strong'),
      ]) {
        await database.enqueueSyncEntity(
          SyncEntity(type: type, id: id, payload: {}),
        );
      }

      const groups = ['appearance'];
      final types = [SyncEntityType.statistic.name];
      final allowed = await database.pendingSyncMutations(
        entityTypes: types,
        settingGroups: groups,
      );
      expect(
        allowed.map((mutation) => mutation.entity.id),
        unorderedEquals(['appearance', 'display']),
      );
      expect(
        await database.pendingSyncMutationCount(
          entityTypes: types,
          settingGroups: groups,
        ),
        allowed.length,
      );
      expect(await database.pendingSyncMutationCount(entityTypes: types), 1);
      expect(await database.pendingSyncMutationCount(settingGroups: groups), 1);
      expect(await database.pendingSyncMutationCount(settingGroups: []), 0);
      expect(await database.pendingSyncMutations(entityTypes: []), isEmpty);
      expect(await database.pendingSyncMutationCount(), 4);

      await database.clearDisabledSettingGroupMutations([]);
      expect(await database.pendingSyncMutationCount(), 4);
      await database.clearDisabledSettingGroupMutations(['display', 'strong']);
      expect(await database.pendingSyncMutationCount(), allowed.length);
      expect(
        (await database.pendingSyncMutations()).map(
          (mutation) => mutation.mutationId,
        ),
        unorderedEquals(allowed.map((mutation) => mutation.mutationId)),
      );
    },
  );

  test(
    'remote changes do not echo and next edit uses cloud revision',
    () async {
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'user-1', email: 'one@example.com'),
      );
      await database.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.courseSession,
          id: 'course-1',
          payload: courseSessionSyncPayload(_session(room: 'Cloud')),
          revision: 7,
        ),
      ]);
      expect(await database.pendingSyncMutationCount(), 0);
      expect((await database.getSessionById('course-1'))!.room, 'Cloud');

      await database.updateSession(_session(room: 'Local'));
      final pending = await database.pendingSyncMutations(
        entityTypes: [SyncEntityType.courseSession.name],
      );
      expect(pending.single.baseRevision, 7);
    },
  );

  test(
    'an edit made during upload advances to the accepted revision',
    () async {
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'user-1', email: 'one@example.com'),
      );
      await database.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.courseSession,
          id: 'course-1',
          payload: courseSessionSyncPayload(_session(room: 'Cloud')),
          revision: 7,
        ),
      ]);

      await database.updateSession(_session(room: 'First edit'));
      final sent = await database.pendingSyncMutations(
        entityTypes: [SyncEntityType.courseSession.name],
      );
      await database.updateSession(_session(room: 'Second edit'));
      await database.acknowledgeSyncMutations({
        sent.single.mutationId: 8,
      }, sent: sent);

      final pending = await database.pendingSyncMutations(
        entityTypes: [SyncEntityType.courseSession.name],
      );
      expect(pending, hasLength(1));
      expect(pending.single.entity.payload['room'], 'Second edit');
      expect(pending.single.baseRevision, 8);
    },
  );

  test('a server conflict leaves only the conflict record', () async {
    await database.setActiveSyncAccount(
      const SyncAccount(uid: 'user-1', email: 'one@example.com'),
    );
    await database.upsertSessions([_session()]);
    final mutation = (await database.pendingSyncMutations(
      entityTypes: [SyncEntityType.courseSession.name],
    )).single;

    await database.storeSyncConflicts([
      SyncConflict(
        id: 'conflict-1',
        local: mutation,
        remote: SyncEntity(
          type: SyncEntityType.courseSession,
          id: 'course-1',
          payload: courseSessionSyncPayload(_session(room: 'Cloud')),
          revision: 3,
        ),
        createdAt: DateTime.utc(2026, 9, 18),
      ),
    ]);

    expect(await database.pendingSyncMutationCount(), 0);
    expect(await database.syncConflictCount(), 1);
  });

  test(
    'switching accounts cannot upload the previous account outbox',
    () async {
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'user-1', email: 'one@example.com'),
      );
      await database.upsertSessions([_session()]);
      expect(await database.pendingSyncMutationCount(), 1);

      await database.setActiveSyncAccount(null);
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'user-2', email: 'two@example.com'),
      );
      expect(await database.pendingSyncMutationCount(), 0);
    },
  );

  test('sync pulls from the old cursor after pushing local changes', () async {
    await database.setActiveSyncAccount(
      const SyncAccount(uid: 'user-1', email: 'one@example.com'),
    );
    await database.upsertSessions([_session()]);
    final backend = _MemoryBackend(
      pulled: SyncEntity(
        type: SyncEntityType.courseSession,
        id: 'remote-course',
        payload: courseSessionSyncPayload(_session(id: 'remote-course')),
        revision: 1,
      ),
    );
    var refreshes = 0;
    final coordinator = ScheduleSyncCoordinator(
      database: database,
      backend: backend,
      loadConfiguration: () async => const ImportConfiguration(),
      saveConfiguration: (_) async {},
      onCoursesChanged: () async {
        refreshes++;
      },
    );

    final status = await coordinator.synchronize();

    expect(backend.pullCursors, [0]);
    expect(status.pendingCount, 0);
    expect(await database.getSessionById('remote-course'), isNotNull);
    expect(refreshes, 1);
  });

  test('sync drains more than one server-sized upload batch', () async {
    await database.setActiveSyncAccount(
      const SyncAccount(uid: 'user-1', email: 'one@example.com'),
    );
    await database.upsertSessions([
      for (var index = 0; index < 101; index++) _session(id: 'course-$index'),
    ]);
    final backend = _MemoryBackend();
    final coordinator = ScheduleSyncCoordinator(
      database: database,
      backend: backend,
      loadConfiguration: () async => const ImportConfiguration(),
      saveConfiguration: (_) async {},
      onCoursesChanged: () async {},
    );

    final status = await coordinator.synchronize();

    expect(backend.pushBatchSizes, [100, 1]);
    expect(status.pendingCount, 0);
  });

  test('optimized sync exchanges upload and download in one call', () async {
    await database.setActiveSyncAccount(
      const SyncAccount(uid: 'user-1', email: 'one@example.com'),
    );
    await database.upsertSessions([_session()]);
    final backend = _OptimizedMemoryBackend(
      pulled: SyncEntity(
        type: SyncEntityType.courseSession,
        id: 'remote-course',
        payload: courseSessionSyncPayload(_session(id: 'remote-course')),
        revision: 1,
      ),
    );
    final coordinator = ScheduleSyncCoordinator(
      database: database,
      backend: backend,
      loadConfiguration: () async => const ImportConfiguration(),
      saveConfiguration: (_) async {},
      onCoursesChanged: () async {},
    );

    final status = await coordinator.synchronize();

    expect(backend.exchangeCursors, [0]);
    expect(backend.pullCursors, isEmpty);
    expect(status.pendingCount, 0);
    expect(await database.getSessionById('remote-course'), isNotNull);
  });

  test(
    'bulk keeps over 100 local conflicts in one optimized exchange',
    () async {
      final sessions = [
        for (var i = 0; i < 125; i++) _session(id: 'course-$i', room: 'Local'),
      ];
      await database.upsertSessions(sessions);
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'user-1', email: 'one@example.com'),
      );
      final conflicts = [
        for (final session in sessions)
          _upsertConflict(
            local: SyncEntity(
              type: SyncEntityType.courseSession,
              id: session.id,
              payload: courseSessionSyncPayload(session),
            ),
            remote: SyncEntity(
              type: SyncEntityType.courseSession,
              id: session.id,
              revision: 4,
              payload: courseSessionSyncPayload(
                _session(id: session.id, room: 'Cloud'),
              ),
            ),
          ),
      ];
      await database.storeSyncConflicts(conflicts);
      await database.updateSession(
        _session(id: 'course-0', room: 'Newer edit'),
      );
      await database.upsertSessions([_session(id: 'unrelated')]);
      final backend = _OptimizedMemoryBackend();
      final coordinator = ScheduleSyncCoordinator(
        database: database,
        backend: backend,
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {},
      );

      final status = await coordinator.resolveAllConflicts(conflicts, true);

      expect(backend.exchangeCursors, [0]);
      expect(backend.pushBatchSizes, hasLength(1));
      expect(
        backend.pushedMutations.where(
          (mutation) => mutation.entity.type == SyncEntityType.courseSession,
        ),
        hasLength(126),
      );
      expect(backend.pullCursors, isEmpty);
      expect(status.phase, SyncPhase.idle);
      expect(status.conflictCount, 0);
      expect(status.pendingCount, 0);
      final rebased = backend.pushedMutations.singleWhere(
        (mutation) => mutation.entity.id == 'course-0',
      );
      expect(rebased.baseRevision, 4);
      expect(rebased.entity.payload['room'], 'Newer edit');
      expect(
        (await database.syncConflictHistory(
          limit: 126,
        )).where((entry) => entry['resolved_at'] != null),
        hasLength(125),
      );
    },
  );

  test(
    'bulk adopts current cloud versions and leaves stale selections alone',
    () async {
      await database.upsertSessions([_session(room: 'Local')]);
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'user-1', email: 'one@example.com'),
      );
      SyncConflict courseConflict(String label, int revision) =>
          _upsertConflict(
            local: SyncEntity(
              type: SyncEntityType.courseSession,
              id: 'course-1',
              payload: courseSessionSyncPayload(_session(room: 'Local')),
            ),
            remote: SyncEntity(
              type: SyncEntityType.courseSession,
              id: 'course-1',
              revision: revision,
              payload: courseSessionSyncPayload(_session(room: label)),
            ),
          );
      final stale = courseConflict('Previous revision', 4);
      final newer = courseConflict('Latest revision', 5);
      final importConflicts = [
        for (final id in ['fall', 'spring'])
          _upsertConflict(
            local: SyncEntity(
              type: SyncEntityType.semesterPlan,
              id: id,
              payload: {},
            ),
            remote: SyncEntity(
              type: SyncEntityType.semesterPlan,
              id: id,
              revision: 6,
              payload: SemesterPlan(
                id: id,
                name: id,
                firstWeekMonday: DateTime(2026, 9, 21),
              ).toJson(),
            ),
          ),
      ];
      await database.storeSyncConflicts([stale, ...importConflicts]);
      await database.storeSyncConflicts([newer]);
      final backend = _OptimizedMemoryBackend();
      var configuration = const ImportConfiguration();
      var configurationWrites = 0;
      var refreshes = 0;
      final coordinator = ScheduleSyncCoordinator(
        database: database,
        backend: backend,
        loadConfiguration: () async => configuration,
        saveConfiguration: (value) async {
          configurationWrites++;
          configuration = value;
        },
        onCoursesChanged: () async => refreshes++,
      );

      final status = await coordinator.resolveAllConflicts([
        stale,
        ...importConflicts,
      ], false);

      expect(backend.pullCursors, [0]);
      expect(backend.exchangeCursors, isEmpty);
      expect(status.pendingCount, 0);
      expect(status.conflictCount, 1);
      expect((await database.syncConflicts()).single.remote.revision, 5);
      expect((await database.getSessionById('course-1'))?.room, 'Local');
      expect(configuration.semesters.map((semester) => semester.id), [
        'fall',
        'spring',
      ]);
      expect(configurationWrites, 1);
      expect(refreshes, 1);
    },
  );

  test('initial merge discards a stale pre-logout upload', () async {
    final local = _session(room: 'Same');
    await database.setActiveSyncAccount(
      const SyncAccount(uid: 'user-1', email: 'one@example.com'),
    );
    await database.upsertSessions([local]);
    await database.setActiveSyncAccount(null);
    expect(await database.pendingSyncMutationCount(), 1);
    final backend = _MemoryBackend(
      snapshotValues: [
        SyncEntity(
          type: SyncEntityType.courseSession,
          id: local.id,
          payload: courseSessionSyncPayload(local),
          revision: 5,
        ),
      ],
    );
    final coordinator = ScheduleSyncCoordinator(
      database: database,
      backend: backend,
      loadConfiguration: () async => const ImportConfiguration(),
      saveConfiguration: (_) async {},
      onCoursesChanged: () async {},
    );
    const account = SyncAccount(uid: 'user-1', email: 'one@example.com');

    final preview = await coordinator.previewInitialMerge(account);
    expect(preview.identical, hasLength(1));
    await coordinator.confirmInitialMerge(
      account: account,
      preview: preview,
      useLocalForConflict: const {},
    );

    expect(backend.pushedMutations.map((mutation) => mutation.entity.type), [
      SyncEntityType.statistic,
    ]);
    expect(await database.pendingSyncMutationCount(), 0);
  });

  test(
    'an offline deletion after sign-out becomes an explicit conflict',
    () async {
      final cloud = _session(room: 'Cloud');
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'user-1', email: 'one@example.com'),
      );
      await database.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.courseSession,
          id: cloud.id,
          payload: courseSessionSyncPayload(cloud),
          revision: 3,
        ),
      ]);
      await database.setActiveSyncAccount(null);
      await database.deleteSessionById(cloud.id);
      expect(
        (await database.pendingSyncMutations(
          entityTypes: [SyncEntityType.courseSession.name],
        )).single.operation,
        SyncOperation.delete,
      );
      final backend = _MemoryBackend(
        snapshotValues: [
          SyncEntity(
            type: SyncEntityType.courseSession,
            id: cloud.id,
            payload: courseSessionSyncPayload(cloud),
            revision: 3,
          ),
        ],
      );
      final coordinator = ScheduleSyncCoordinator(
        database: database,
        backend: backend,
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {},
      );
      const account = SyncAccount(uid: 'user-1', email: 'one@example.com');

      final preview = await coordinator.previewInitialMerge(account);

      expect(preview.conflicts, hasLength(1));
      expect(preview.conflicts.single.local.operation, SyncOperation.delete);
      await coordinator.confirmInitialMerge(
        account: account,
        preview: preview,
        useLocalForConflict: {preview.conflicts.single.id: true},
      );
      expect(backend.pushedOperations, contains(SyncOperation.delete));
      expect(await database.getSessionById(cloud.id), isNull);
    },
  );

  test(
    'deleting an account binding stops tracking its local changes',
    () async {
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'user-1', email: 'one@example.com'),
      );
      await database.setActiveSyncAccount(null, clearBinding: true);

      await database.upsertSessions([_session()]);

      expect(await database.boundSyncAccountUid(), isNull);
      expect(await database.pendingSyncMutationCount(), 0);
    },
  );

  test('initial merge rejects unresolved choices', () async {
    final coordinator = ScheduleSyncCoordinator(
      database: database,
      backend: _MemoryBackend(),
      loadConfiguration: () async => const ImportConfiguration(),
      saveConfiguration: (_) async {},
      onCoursesChanged: () async {},
    );
    final local = SyncEntity(
      type: SyncEntityType.courseSession,
      id: 'course-1',
      payload: courseSessionSyncPayload(_session()),
    );
    final conflict = SyncConflict(
      id: 'choice-1',
      local: SyncMutation(
        mutationId: 'mutation-1',
        entity: local,
        operation: SyncOperation.upsert,
        baseRevision: 2,
      ),
      remote: SyncEntity(
        type: SyncEntityType.courseSession,
        id: 'course-1',
        payload: courseSessionSyncPayload(_session(room: 'Cloud')),
        revision: 2,
      ),
      createdAt: DateTime.utc(2026, 9, 18),
    );

    expect(
      () => coordinator.confirmInitialMerge(
        account: const SyncAccount(uid: 'user-1', email: 'one@example.com'),
        preview: InitialSyncPreview(conflicts: [conflict]),
        useLocalForConflict: const {},
      ),
      throwsA(
        isA<AccountSyncException>().having(
          (error) => error.code,
          'code',
          'unresolved_conflicts',
        ),
      ),
    );
  });

  test('import configuration changes enter the sync queue', () async {
    await database.setActiveSyncAccount(
      const SyncAccount(uid: 'user-1', email: 'one@example.com'),
    );
    await database.setActiveSyncAccount(null);
    final after = ImportConfiguration(
      semesters: [
        SemesterPlan(
          id: 'semester-1',
          name: 'Autumn',
          firstWeekMonday: DateTime(2026, 9, 7),
        ),
      ],
    );

    await ScheduleSyncCoordinator.enqueueConfigurationChange(
      database,
      const ImportConfiguration(),
      after,
    );

    final pending = await database.pendingSyncMutations();
    expect(pending, hasLength(1));
    expect(pending.single.entity.type, SyncEntityType.semesterPlan);
    expect(pending.single.entity.payload['name'], 'Autumn');
  });

  test(
    'initial merge requires a choice for edit versus cloud deletion',
    () async {
      await database.upsertSessions([_session()]);
      final backend = _MemoryBackend(
        snapshotValues: [
          const SyncEntity(
            type: SyncEntityType.courseSession,
            id: 'course-1',
            payload: {},
            revision: 4,
            deleted: true,
          ),
        ],
      );
      final coordinator = ScheduleSyncCoordinator(
        database: database,
        backend: backend,
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {},
      );

      final preview = await coordinator.previewInitialMerge(
        const SyncAccount(uid: 'user-1', email: 'one@example.com'),
      );

      expect(preview.localOnly.single.type, SyncEntityType.statistic);
      expect(preview.conflicts, hasLength(1));
      expect(preview.conflicts.single.remote.deleted, isTrue);
    },
  );
  test(
    'a permanently rejected entity is parked instead of wedging the queue',
    () async {
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'user-1', email: 'one@example.com'),
      );
      await database.upsertSessions([
        _session(id: 'course-ok'),
        _session(id: 'course-poisoned'),
      ]);
      expect(await database.pendingSyncMutationCount(), 2);

      final coordinator = ScheduleSyncCoordinator(
        database: database,
        backend: _BisectingBackend(poisoned: 'course-poisoned'),
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {},
      );

      final status = await coordinator.synchronize();

      expect(status.phase, SyncPhase.idle);
      expect(await database.pendingSyncMutationCount(), 0);
      final conflicts = await database.syncConflicts();
      expect(conflicts, hasLength(1));
      expect(conflicts.single.local.entity.id, 'course-poisoned');
      expect(conflicts.single.id, contains('sync_item_too_large'));
    },
  );
  test('conflicts keep a history of every edit they replaced', () async {
    SyncMutation mutation(String suffix) => SyncMutation(
      mutationId: 'mut-$suffix',
      entity: SyncEntity(
        type: SyncEntityType.courseSession,
        id: 'course-shared',
        payload: {'courseName': 'Mathematics $suffix'},
      ),
      operation: SyncOperation.upsert,
      baseRevision: 1,
    );

    SyncConflict conflict(String suffix, int hour) => SyncConflict(
      id: 'conflict-$suffix',
      local: mutation(suffix),
      remote: SyncEntity(
        type: SyncEntityType.courseSession,
        id: 'course-shared',
        payload: {'courseName': 'Cloud'},
        revision: 2,
      ),
      createdAt: DateTime.utc(2026, 10, 1, hour),
    );

    await database.storeSyncConflicts([conflict('first', 8)]);
    await database.storeSyncConflicts([conflict('second', 9)]);

    // The list above keeps one row per entity; the history keeps both edits.
    expect(await database.syncConflictCount(), 1);
    final history = await database.syncConflictHistory();
    expect(history, hasLength(2));
    expect(history.first['mutation_id'], 'mut-second');
    expect(history.every((row) => row['resolved_at'] == null), isTrue);

    await database.resolveSyncConflict(conflict('second', 9), useLocal: true);

    final after = await database.syncConflictHistory();
    final resolved = after.firstWhere(
      (row) => row['mutation_id'] == 'mut-second',
    );
    final pending = after.firstWhere(
      (row) => row['mutation_id'] == 'mut-first',
    );
    expect(resolved['resolved_at'], isNotNull);
    expect(pending['resolved_at'], isNull);
  });

  test(
    'WebDAV authorization failures keep local data and the binding',
    () async {
      const stored = SyncAccount(uid: 'user-1', email: 'one@example.com');
      await database.setActiveSyncAccount(stored);
      await database.applyRemoteEntities([
        const SyncEntity(
          type: SyncEntityType.statistic,
          id: 'day|2026-09-21',
          payload: {
            'kind': 'day',
            'date': '2026-09-21',
            'updatedAt': '2026-09-21T08:00:00Z',
          },
        ),
      ]);
      final backend = _MemoryBackend(
        pullError: const WebDavException(
          WebDavErrorCode.unauthorized,
          'HTTP 401',
          statusCode: 401,
        ),
      );
      final coordinator = ScheduleSyncCoordinator(
        database: database,
        backend: backend,
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {},
      );
      final status = await coordinator.synchronize();
      expect(backend.pullCursors, [0]);
      expect(status.phase, SyncPhase.error);
      expect(status.message, 'unauthorized');
      expect(status.account?.uid, stored.uid);
      expect((await database.activeSyncAccount())?.uid, stored.uid);
      expect(await database.boundSyncAccountUid(), stored.uid);
      expect(
        (await database.statisticsRecords()).single['id'],
        'day|2026-09-21',
      );
    },
  );

  test('sync never exports WebDAV, WeMUST, or Moodle credentials', () async {
    SharedPreferences.setMockInitialValues({});
    const webDav = WebDavCredentials(
      config: WebDavConfig(
        serverUrl: 'https://files.example/dav/',
        username: 'sync',
      ),
      password: 'webdav-private-password',
    );
    const weMustPassword = 'wemust-private-password';
    const moodleToken = 'moodle-private-token';
    final storage = _MemorySecureStore();
    await WebDavCredentialStore(storage: storage).saveCredentials(webDav);
    final weMust = FlutterWemustCredentialStore(storage: storage);
    await weMust.saveCredentials('student', weMustPassword);
    await weMust.saveMoodleToken(moodleToken);
    await database.setActiveSyncAccount(webDav.config.toSyncAccount());
    await database.upsertSessions([_session()]);
    final settings = SettingsService();
    final backend = _MemoryBackend();
    final coordinator = ScheduleSyncCoordinator(
      database: database,
      settings: settings,
      backend: backend,
      loadConfiguration: settings.loadImportConfiguration,
      saveConfiguration: settings.saveImportConfiguration,
      onCoursesChanged: () async {},
    );

    expect((await coordinator.synchronize()).phase, SyncPhase.idle);
    expect(
      backend.pushedMutations.map((m) => m.entity.type),
      containsAll([SyncEntityType.courseSession, SyncEntityType.settingGroup]),
    );
    final outgoing = jsonEncode(
      backend.pushedMutations.map((m) => m.toJson()).toList(),
    );
    for (final secret in [webDav.password, weMustPassword, moodleToken]) {
      expect(storage.values.values, contains(secret));
      expect(outgoing, isNot(contains(secret)));
    }
  });

  test(
    'WebDAV carries healed legacy and guest statistics to another device',
    () async {
      const legacy = SyncAccount(uid: 'legacy_cloudbase_uid', email: 'legacy');
      const credentials = WebDavCredentials(
        config: WebDavConfig(
          serverUrl: 'https://files.example/dav/',
          username: 'account_1',
        ),
        password: 'app-password',
      );
      final account = credentials.config.toSyncAccount();
      final time = DateTime.utc(2024, 9, 21);
      final transport = _StatisticsDavTransport();
      WebDavSyncBackend backend() => WebDavSyncBackend(
        client: WebDavClient(transport: transport),
        credentials: credentials,
      );
      CourseSession lesson(String id) =>
          _session(id: id, year: 2024).copyWith(courseName: id, courseCode: id);
      Deadline deadline(String id) => Deadline(
        id: id,
        subject: 'Mathematics',
        title: id,
        dueAt: time,
        completedAt: time,
        leadMinutes: const [],
      );

      await database.setActiveSyncAccount(legacy);
      await database.upsertSessions([
        lesson('legacy-lesson'),
        lesson('excluded-lesson'),
      ]);
      await database.deleteSessionById(
        'excluded-lesson',
        deleteStatistics: true,
      );
      await database.saveDeadline(deadline('legacy-deadline'));
      await database.setActiveSyncAccount(null, clearBinding: true);
      await database.upsertSessions([lesson('guest-lesson')]);
      await database.saveDeadline(deadline('guest-deadline'));

      final deviceABackend = backend();
      final deviceA = ScheduleSyncCoordinator(
        database: database,
        backend: deviceABackend,
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: database.refreshStatistics,
      );
      const excludedId = 'course|excluded-lesson';
      const initialIds = {
        'course|legacy-lesson',
        'course|guest-lesson',
        excludedId,
        'ddl|legacy-deadline',
        'ddl|guest-deadline',
      };
      final preview = await deviceA.previewInitialMerge(account);
      expect(
        preview.localOnly
            .where((entity) => entity.type == SyncEntityType.statistic)
            .map((entity) => entity.id),
        unorderedEquals(initialIds),
      );
      await deviceA.confirmInitialMerge(
        account: account,
        preview: preview,
        useLocalForConflict: const {},
      );
      expect(await database.statisticsRecords(owner: legacy.uid), isEmpty);
      expect(await database.statisticsRecords(owner: 'guest'), isEmpty);
      final initialStatistics = {
        for (final record in await database.statisticsRecords())
          record['id'] as String: record,
      };
      expect(initialStatistics.keys, unorderedEquals(initialIds));
      expect(initialStatistics[excludedId]!['excluded'], isTrue);
      expect(
        (await deviceABackend.snapshot())
            .where((entity) => entity.type == SyncEntityType.statistic)
            .map((entity) => entity.id),
        unorderedEquals(initialIds),
      );

      // Reproduce a database that is already bound but has stranded history
      // and an ended lesson whose source was claimed without a record.
      const recoveredIds = {
        'course|historical-lesson',
        'course|claimed-lesson',
        'ddl|historical-deadline',
      };
      await _withRawSyncDatabase(
        database,
        (raw) => raw.transaction((txn) async {
          Future<void> addHistory(
            String id,
            String owner,
            Map<String, dynamic> record,
          ) => txn.insert('statistics_records', {
            'id': id,
            'owner': owner,
            'payload': jsonEncode({...record}..remove('id')),
          });

          await addHistory('course|historical-lesson', legacy.uid, {
            ...initialStatistics['course|legacy-lesson']!,
            'name': 'Historical lesson',
            'courseKey': 'historical-lesson',
          });
          await addHistory('ddl|historical-deadline', 'guest', {
            ...initialStatistics['ddl|guest-deadline']!,
            'name': 'Historical deadline',
          });
          await addHistory(
            'course|guest-lesson',
            legacy.uid,
            initialStatistics['course|guest-lesson']!,
          );
          await addHistory(
            excludedId,
            'guest',
            {
              ...initialStatistics[excludedId]!,
              'updatedAt': time.toIso8601String(),
            }..remove('excluded'),
          );
          await txn.insert('course_sessions', lesson('claimed-lesson').toMap());
          await txn.insert('statistics_sources', {
            'id': 'course|claimed-lesson',
            'owner': legacy.uid,
          });
          await txn.update(
            'statistics_sources',
            {'owner': 'guest'},
            where: 'id=?',
            whereArgs: ['course|guest-lesson'],
          );
        }),
      );

      await database.refreshStatistics();
      final queued = await database.pendingSyncMutations();
      expect(
        queued.map((mutation) => mutation.entity.id),
        unorderedEquals(recoveredIds),
      );
      expect(
        queued.map((mutation) => mutation.entity.type),
        everyElement(SyncEntityType.statistic),
      );
      await database.refreshStatistics();
      expect(
        (await database.pendingSyncMutations()).map(
          (mutation) => mutation.mutationId,
        ),
        unorderedEquals(queued.map((mutation) => mutation.mutationId)),
      );
      final synced = await deviceA.synchronize();
      expect(synced.phase, SyncPhase.idle, reason: synced.message);
      expect(synced.pendingCount, 0);
      expect(synced.conflictCount, 0);
      expect(await database.statisticsRecords(owner: legacy.uid), isEmpty);
      expect(await database.statisticsRecords(owner: 'guest'), isEmpty);
      final healed = await database.statisticsRecords();
      final stats = OrbitStatistics(records: healed);
      expect(
        healed.map((record) => record['id']),
        unorderedEquals({...initialIds, ...recoveredIds}),
      );
      expect(stats.attendedSessions, 4);
      expect(stats.learnedCourses, hasLength(4));
      expect(stats.completedDeadlines, 3);
      expect(
        healed.singleWhere((record) => record['id'] == excludedId)['excluded'],
        isTrue,
      );
      final writes = transport.writes;
      await database.refreshStatistics();
      expect((await deviceA.synchronize()).pendingCount, 0);
      expect(transport.writes, writes);

      final deviceBDirectory = await directory.createTemp('device-b-');
      final deviceBDatabase = await AppDatabase.open(deviceBDirectory.path);
      addTearDown(deviceBDatabase.close);
      await _withRawSyncDatabase(
        deviceBDatabase,
        (raw) => raw.transaction((txn) async {
          for (final id in ['course|guest-lesson', 'ddl|legacy-deadline']) {
            await txn.insert('statistics_sources', {
              'id': id,
              'owner': 'guest',
            });
          }
        }),
      );
      await deviceBDatabase.setActiveSyncAccount(account);
      var refreshes = 0;
      final deviceB = ScheduleSyncCoordinator(
        database: deviceBDatabase,
        backend: backend(),
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {
          refreshes++;
          final claims = await _withRawSyncDatabase(
            deviceBDatabase,
            (raw) => raw.query('statistics_sources'),
          );
          expect(
            claims.map((claim) => claim['owner']),
            everyElement(account.uid),
          );
          await deviceBDatabase.refreshStatistics();
        },
      );
      final pulled = await deviceB.synchronize();
      expect(pulled.phase, SyncPhase.idle, reason: pulled.message);
      expect(refreshes, 1);
      final pulledRecords = await deviceBDatabase.statisticsRecords();
      expect(pulledRecords, unorderedEquals(healed));
      expect(
        OrbitStatistics(records: pulledRecords).attendedSessions,
        stats.attendedSessions,
      );
      expect(
        OrbitStatistics(records: pulledRecords).completedDeadlines,
        stats.completedDeadlines,
      );
      expect(pulled.pendingCount, 0);
      expect(transport.writes, writes);
    },
  );

  test(
    'pulling a restored snapshot replaces local data before uploads',
    () async {
      const account = SyncAccount(uid: 'webdav:restored', email: 'sync');
      await database.setActiveSyncAccount(account);
      await database.setSyncCursor(account.uid, 3);
      await database.upsertSessions([
        _session(room: 'Pending edit'),
        _session(id: 'local-only'),
      ]);
      await database.saveDeadline(
        Deadline(
          id: 'ddl-1',
          title: 'Pending deadline',
          subject: 'Mathematics',
          dueAt: DateTime(2026, 9, 21),
          leadMinutes: const [],
        ),
      );
      await database.applyRemoteEntities([
        const SyncEntity(
          type: SyncEntityType.statistic,
          id: 'day|2026-09-21',
          revision: 2,
          payload: {
            'kind': 'day',
            'date': '2026-09-21',
            'updatedAt': '2026-09-21T10:00:00Z',
            'duration': 90,
          },
        ),
        const SyncEntity(
          type: SyncEntityType.statistic,
          id: 'day|2026-09-22',
          revision: 3,
          payload: {
            'kind': 'day',
            'date': '2026-09-22',
            'updatedAt': '2026-09-22T10:00:00Z',
          },
        ),
      ], accountUid: account.uid);
      final backend = _RestoredMemoryBackend([
        SyncEntity(
          type: SyncEntityType.courseSession,
          id: 'course-1',
          revision: 4,
          payload: courseSessionSyncPayload(_session(room: 'Snapshot room')),
        ),
        const SyncEntity(
          type: SyncEntityType.deadline,
          id: 'ddl-1',
          payload: {},
          revision: 5,
          deleted: true,
        ),
        const SyncEntity(
          type: SyncEntityType.statistic,
          id: 'day|2026-09-21',
          revision: 6,
          payload: {
            'kind': 'day',
            'date': '2026-09-21',
            'updatedAt': '2026-09-21T08:00:00Z',
            'duration': 45,
          },
        ),
        const SyncEntity(
          type: SyncEntityType.statistic,
          id: 'day|2026-09-22',
          payload: {},
          revision: 7,
          deleted: true,
        ),
      ]);
      var refreshes = 0;
      final coordinator = ScheduleSyncCoordinator(
        database: database,
        backend: backend,
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {
          refreshes++;
        },
      );

      expect((await coordinator.pullRestoredSnapshot()).phase, SyncPhase.idle);
      expect(backend.pullCursors, [3, 4]);
      expect(backend.pushedMutations, isEmpty);
      expect(await database.syncCursor(account.uid), 7);
      expect(refreshes, 1);
      expect(
        (await database.localCourseSyncEntities())
            .singleWhere((item) => item.id == 'course-1')
            .payload['room'],
        'Snapshot room',
      );
      expect(await database.getDeadlineById('ddl-1'), isNull);
      expect(
        (await database.statisticsRecords(
          owner: account.uid,
        )).single['duration'],
        45,
      );
      expect(
        (await database.pendingSyncMutations()).map(
          (mutation) => mutation.entity.id,
        ),
        ['local-only'],
      );
    },
  );

  test(
    'applyRemoteEntities targets explicit accountUid and does not leak statistics into guest',
    () async {
      await database.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.statistic,
          id: 'day|2026-09-21',
          payload: {
            'kind': 'day',
            'date': '2026-09-21',
            'updatedAt': '2026-09-21T08:00:00Z',
          },
        ),
      ], accountUid: 'user-1');

      expect(await database.statisticsRecords(owner: 'guest'), isEmpty);
      expect(
        (await database.statisticsRecords(owner: 'user-1')).single['id'],
        'day|2026-09-21',
      );
    },
  );
}

Future<T> _withRawSyncDatabase<T>(
  AppDatabase database,
  Future<T> Function(Database) action,
) async {
  final raw = await databaseFactory.openDatabase(
    database.path,
    options: OpenDatabaseOptions(singleInstance: false),
  );
  try {
    return await action(raw);
  } finally {
    await raw.close();
  }
}

class _StatisticsDavTransport implements WebDavHttpTransport {
  List<int>? _document;
  int writes = 0;
  String get _etag => '"$writes"';

  @override
  Future<WebDavHttpResponse> send(WebDavHttpRequest request) async {
    switch (request.method) {
      case 'GET':
        final document = _document;
        if (document == null) return const WebDavHttpResponse(statusCode: 404);
        if (request.headers['If-None-Match'] == _etag) {
          return const WebDavHttpResponse(statusCode: 304);
        }
        return WebDavHttpResponse(
          statusCode: 200,
          headers: {'ETag': _etag},
          body: document,
        );
      case 'MKCOL':
        return const WebDavHttpResponse(statusCode: 201);
      case 'PUT':
        final matches = _document == null
            ? request.headers['If-None-Match'] == '*'
            : request.headers['If-Match'] == _etag;
        if (!matches) return const WebDavHttpResponse(statusCode: 412);
        _document = request.body;
        writes++;
        return WebDavHttpResponse(statusCode: 201, headers: {'ETag': _etag});
      default:
        throw StateError('Unexpected WebDAV request ${request.method}');
    }
  }
}

class _MemorySecureStore implements SecureKeyValueStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _BisectingBackend extends _MemoryBackend {
  _BisectingBackend({required this.poisoned});

  final String poisoned;

  @override
  Future<SyncPushResult> push(List<SyncMutation> mutations, int cursor) {
    if (mutations.any((mutation) => mutation.entity.id == poisoned)) {
      throw const AccountSyncException('sync_item_too_large');
    }
    return super.push(mutations, cursor);
  }
}

class _MemoryBackend implements SyncBackend {
  _MemoryBackend({this.pulled, this.snapshotValues = const [], this.pullError});

  final SyncEntity? pulled;
  final List<SyncEntity> snapshotValues;
  final Object? pullError;
  Future<SyncPullResult> Function(int)? onPull;
  Future<SyncPushResult> Function(List<SyncMutation>, int)? onPush;
  final List<int> pullCursors = [];
  final List<int> pushBatchSizes = [];
  final List<SyncOperation> pushedOperations = [];
  final List<SyncMutation> pushedMutations = [];
  bool _returned = false;

  @override
  bool get configured => true;

  @override
  Future<void> deleteAccountData() async {}

  @override
  Future<SyncPullResult> pull(int cursor, {int limit = 200}) async {
    pullCursors.add(cursor);
    if (onPull != null) return onPull!(cursor);
    if (pullError case final error?) throw error;
    if (_returned || pulled == null) {
      return SyncPullResult(cursor: cursor);
    }
    _returned = true;
    return SyncPullResult(entities: [pulled!], cursor: 1);
  }

  @override
  Future<SyncPushResult> push(List<SyncMutation> mutations, int cursor) async {
    pushBatchSizes.add(mutations.length);
    if (onPush != null) return onPush!(mutations, cursor);
    pushedMutations.addAll(mutations);
    pushedOperations.addAll(mutations.map((mutation) => mutation.operation));
    return SyncPushResult(
      accepted: {for (final mutation in mutations) mutation.mutationId: 10},
      cursor: 10,
    );
  }

  @override
  Future<List<SyncEntity>> snapshot() async => snapshotValues;
}

class _OptimizedMemoryBackend extends _MemoryBackend
    implements OptimizedSyncBackend {
  _OptimizedMemoryBackend({super.pulled});

  final List<int> exchangeCursors = [];

  @override
  Future<SyncExchangeResult> exchange(
    List<SyncMutation> mutations,
    int cursor, {
    int limit = 200,
  }) async {
    exchangeCursors.add(cursor);
    pushBatchSizes.add(mutations.length);
    pushedMutations.addAll(mutations);
    return SyncExchangeResult(
      push: SyncPushResult(
        accepted: {for (final mutation in mutations) mutation.mutationId: 10},
        cursor: 10,
      ),
      pull: SyncPullResult(entities: [?pulled], cursor: 10),
    );
  }
}

SyncConflict _upsertConflict({
  required SyncEntity local,
  required SyncEntity remote,
}) {
  final id = '${local.type.name}:${local.id}';
  return SyncConflict(
    id: id,
    local: SyncMutation(
      mutationId: id,
      entity: local,
      operation: SyncOperation.upsert,
      baseRevision: remote.revision - 1,
    ),
    remote: remote,
    createdAt: DateTime.utc(2026, 9, 21),
  );
}

class _RestoredMemoryBackend extends _MemoryBackend {
  _RestoredMemoryBackend(this.entities);

  final List<SyncEntity> entities;

  @override
  Future<SyncPullResult> pull(int cursor, {int limit = 200}) async {
    pullCursors.add(cursor);
    final unseen = entities.where((item) => item.revision > cursor).toList();
    final page = cursor == 3 ? unseen.take(1).toList() : unseen;
    return SyncPullResult(
      entities: page,
      cursor: page.last.revision,
      hasMore: page.length < unseen.length,
    );
  }
}
