import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/settings/sync_content_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/auto_sync_settings.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/sync_content.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/import_providers.dart';
import 'package:orbit/providers/reminder_providers.dart'
    show settingsServiceProvider;
import 'package:orbit/services/account_sync_service.dart';
import 'package:orbit/services/schedule_sync_coordinator.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/settings_sync_codec.dart';
import 'package:orbit/services/sync_scope_service.dart';
import 'package:orbit/services/webdav_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _credentials = WebDavCredentials(
  config: WebDavConfig(serverUrl: 'https://example.org/dav/', username: 'test'),
  password: 'fixture',
);
final _account = _credentials.config.toSyncAccount();
const _snapshot = 'orbit-snapshot-20261209-153000.json';

CourseSession _course(String id, String note) => CourseSession(
  id: id,
  classType: 'lecture',
  room: '101',
  date: DateTime(2026, 10, 5),
  weekday: 1,
  courseName: 'Maths',
  courseCode: 'M1',
  section: 'A',
  startAt: DateTime(2026, 10, 5, 8),
  endAt: DateTime(2026, 10, 5, 9),
  teachers: const [],
  faculty: '',
  semester: '2026',
  note: note,
);

SyncEntity _cloud(String id, int revision, [String note = 'remote']) =>
    SyncEntity(
      type: SyncEntityType.courseSession,
      id: id,
      revision: revision,
      payload: courseSessionSyncPayload(_course(id, note)),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  late Directory directory;
  late AppDatabase db;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('orbit_wave2_');
    db = await AppDatabase.open(directory.path);
    await db.setActiveSyncAccount(_account);
  });
  tearDown(() async {
    await db.close();
    await directory.delete(recursive: true);
  });
  Future<void> reopen() async {
    await db.close();
    db = await AppDatabase.open(directory.path);
  }

  ScheduleSyncCoordinator coordinator(
    SyncBackend backend, {
    Future<void> Function(ImportConfiguration)? save,
    Future<ImportConfiguration> Function()? load,
  }) => ScheduleSyncCoordinator(
    database: db,
    backend: backend,
    loadConfiguration: load ?? () async => const ImportConfiguration(),
    saveConfiguration: save ?? (_) async {},
    onCoursesChanged: () async {},
  );

  for (final bulk in [false, true]) {
    test(
      'D05 ${bulk ? 'bulk' : 'single'} remote decision cannot consume an unseen edit',
      () async {
        await db.upsertSessions([
          _course('one', 'A'),
          if (bulk) _course('two', 'old'),
        ]);
        final reviewed = [
          for (final mutation in await db.pendingSyncMutations())
            SyncConflict(
              id: mutation.mutationId,
              local: mutation,
              remote: _cloud(mutation.entity.id, 5),
              createdAt: DateTime.now(),
            ),
        ];
        await db.storeSyncConflicts(reviewed);
        await db.upsertSessions([_course('one', 'B')]);
        final unseen = (await db.pendingSyncMutations()).single;
        final backend = _Pages(
          (cursor) async => SyncPullResult(cursor: cursor),
        );
        final sync = coordinator(backend);
        final result = bulk
            ? await sync.resolveAllConflicts(reviewed, false)
            : await sync.resolveConflict(reviewed.single, false);

        expect(result.phase, SyncPhase.idle);
        expect(result.staleConflicts.map((c) => c.local.entity.id), ['one']);
        expect((await db.getSessionById('one'))?.note, 'B');
        if (bulk) expect((await db.getSessionById('two'))?.note, 'remote');
        final current = (await db.syncConflicts()).single;
        expect(current.local.mutationId, unseen.mutationId);
        expect(current.local.entity.payload['note'], 'B');
        expect(current.remote.revision, 5);
        expect(
          (await db.pendingSyncMutations()).single.mutationId,
          unseen.mutationId,
        );
        final history = await db.syncConflictHistory();
        final reads = backend.cursors.length;
        final repeated = await sync.resolveAllConflicts(reviewed, false);
        expect(repeated.staleConflicts, reviewed);
        expect(backend.cursors, hasLength(reads));
        expect(await db.syncConflictHistory(), history);
        expect(backend.pushes, 0);
        expect(
          (await sync.resolveConflict(current, false)).staleConflicts,
          isEmpty,
        );
        expect((await db.getSessionById('one'))?.note, 'remote');
        expect(await db.pendingSyncMutations(), isEmpty);
        expect(await db.syncConflicts(), isEmpty);
      },
    );
  }

  test(
    'D05 a newer remote revision supersedes the open review before cursor advance',
    () async {
      await db.upsertSessions([_course('one', 'A')]);
      final old = SyncConflict(
        id: 'review',
        local: (await db.pendingSyncMutations()).single,
        remote: _cloud('one', 2),
        createdAt: DateTime.now(),
      );
      await db.storeSyncConflicts([old]);
      await db.upsertSessions([_course('one', 'B')]);
      final sync = coordinator(
        _Pages(
          (cursor) async =>
              SyncPullResult(cursor: 3, entities: [_cloud('one', 3, 'R2')]),
        ),
      );
      expect((await sync.synchronize()).phase, SyncPhase.idle);
      expect((await sync.resolveConflict(old, false)).staleConflicts, [old]);
      final updated = (await db.syncConflicts()).single;
      expect(updated.local.entity.payload['note'], 'B');
      expect(updated.remote.payload['note'], 'R2');
      await sync.resolveConflict(updated, false);
      expect((await db.getSessionById('one'))?.note, 'R2');
    },
  );

  test(
    'D05 a settings edit before the debounce is reviewed instead of overwritten',
    () async {
      final settings = SettingsService();
      await settings.saveThemeMode(ThemeMode.light);
      final original = SettingsSyncCodec.groups(
        await settings.exportPortableSettings(),
      )['appearance']!;
      await settings.saveLocalJson('sync_settings_${_account.uid}', {
        'appearance': canonicalSyncPayload(original),
      });
      final conflict = SyncConflict(
        id: 'theme',
        local: SyncMutation(
          mutationId: 'theme',
          operation: SyncOperation.upsert,
          baseRevision: 1,
          entity: SyncEntity(
            type: SyncEntityType.settingGroup,
            id: 'appearance',
            payload: original,
          ),
        ),
        remote: SyncEntity(
          type: SyncEntityType.settingGroup,
          id: 'appearance',
          revision: 2,
          payload: {...original, 'themeMode': 'system'},
        ),
        createdAt: DateTime.now(),
      );
      await db.storeSyncConflicts([conflict]);
      await settings.saveThemeMode(ThemeMode.dark);
      final sync = ScheduleSyncCoordinator(
        database: db,
        backend: _Pages((cursor) async => SyncPullResult(cursor: cursor)),
        settings: settings,
        loadConfiguration: settings.loadImportConfiguration,
        saveConfiguration: settings.saveImportConfiguration,
        onCoursesChanged: () async {},
      );
      expect((await sync.resolveConflict(conflict, false)).staleConflicts, [
        conflict,
      ]);
      expect(await settings.loadThemeMode(), ThemeMode.dark);
      expect(
        (await db.pendingSyncMutations()).single.entity.payload['themeMode'],
        'dark',
      );
      expect(
        (await db.syncConflicts()).single.local.entity.payload['themeMode'],
        'dark',
      );
    },
  );

  test(
    'D06 freezes SQLite before waiting for the preference baseline',
    () async {
      await db.upsertSessions([_course('one', 'A')]);
      final reading = Completer<void>();
      final release = Completer<ImportConfiguration>();
      final sync = coordinator(
        _Pages(
          (_) async => SyncPullResult(cursor: 1, entities: [_cloud('one', 1)]),
        ),
        load: () {
          reading.complete();
          return release.future;
        },
      );
      final restore = sync.pullRestoredSnapshot();
      await reading.future;
      await db.upsertSessions([_course('one', 'B')]);
      release.complete(const ImportConfiguration());
      expect((await restore).phase, SyncPhase.idle);
      expect((await db.getSessionById('one'))?.note, 'B');
      expect(
        (await db.syncConflicts()).single.local.entity.payload['note'],
        'B',
      );
    },
  );

  test(
    'D06 page commit, edit during GET, failure and edits before restart',
    () async {
      await db.upsertSessions([
        _course('first', 'A'),
        _course('race', 'A'),
        _course('second', 'A'),
      ]);
      final started = Completer<void>();
      final release = Completer<void>();
      final backend = _Pages((cursor) async {
        if (cursor != 0) throw const SocketException('lost second page');
        started.complete();
        await release.future;
        return SyncPullResult(
          cursor: 2,
          hasMore: true,
          entities: [_cloud('first', 1), _cloud('race', 2)],
        );
      });
      final running = coordinator(backend).pullRestoredSnapshot();
      await started.future;
      await db.updateSession(_course('race', 'B'));
      release.complete();
      expect((await running).phase, SyncPhase.offline);
      expect(backend.cursors, [0, 2]);
      expect(await db.syncCursor(_account.uid), 2);
      expect((await db.syncRestore(_account.uid))?.cursor, 2);
      expect((await db.getSessionById('first'))?.note, 'remote');
      expect((await db.getSessionById('race'))?.note, 'B');
      expect(
        (await db.syncConflicts()).single.local.entity.payload['note'],
        'B',
      );

      await db.updateSession(_course('first', 'after page one'));
      await db.updateSession(_course('second', 'before retry'));
      final generations = {
        for (final m in await db.pendingSyncMutations())
          m.entity.id: m.mutationId,
      };
      await reopen();
      final retry = _Pages(
        (cursor) async =>
            SyncPullResult(cursor: 3, entities: [_cloud('second', 3)]),
      );
      // Ordinary synchronization must finish an interrupted restore first.
      final status = await coordinator(retry).synchronize();
      expect(status.phase, SyncPhase.idle, reason: status.message);
      expect(retry.cursors, [2]);
      expect(retry.pushes, 0);
      expect(await db.syncRestore(_account.uid), isNull);
      expect(await db.syncCursor(_account.uid), 3);
      expect((await db.getSessionById('first'))?.note, 'after page one');
      expect((await db.getSessionById('second'))?.note, 'before retry');
      expect(
        (await db.syncConflicts()).map((c) => c.remote.id),
        unorderedEquals(['race', 'second']),
      );
      expect({
        for (final m in await db.pendingSyncMutations())
          m.entity.id: m.mutationId,
      }, generations);
    },
  );

  test(
    'D06 failed preference write rolls back SQLite and retries against the original baseline',
    () async {
      await db.upsertSessions([_course('one', 'A')]);
      final semester = SemesterPlan(
        id: 's',
        name: 'Fall',
        firstWeekMonday: DateTime(2026, 9, 7),
      );
      final backend = _Pages(
        (_) async => SyncPullResult(
          cursor: 2,
          entities: [
            _cloud('one', 1),
            SyncEntity(
              type: SyncEntityType.semesterPlan,
              id: 's',
              revision: 2,
              payload: semester.toJson(),
            ),
          ],
        ),
      );
      var prefs = const ImportConfiguration();
      final failed = await coordinator(
        backend,
        save: (value) async {
          prefs = value;
          throw StateError('interrupted after external write');
        },
      ).pullRestoredSnapshot();
      expect(failed.phase, SyncPhase.error);
      expect((await db.getSessionById('one'))?.note, 'A');
      expect(await db.syncCursor(_account.uid), 0);
      expect((await db.syncRestore(_account.uid))?.cursor, 0);
      await db.updateSession(_course('one', 'B'));
      await reopen();
      final success = await coordinator(
        backend,
        load: () async => prefs,
        save: (value) async => prefs = value,
      ).pullRestoredSnapshot();
      expect(success.phase, SyncPhase.idle, reason: success.message);
      expect(backend.cursors, [0, 0]);
      expect(prefs.semesters.single.name, 'Fall');
      expect(
        (await db.syncConflicts()).single.local.entity.payload['note'],
        'B',
      );
      expect((await db.getSessionById('one'))?.note, 'B');
      expect(await db.syncCursor(_account.uid), 2);
    },
  );

  test(
    'D06/S02 a resumed restore cannot acknowledge a category skipped on page one',
    () async {
      final settings = SettingsService();
      final policies = _PolicyStore()
        ..policy = SyncScopePolicy(
          mode: SyncScopeMode.shared,
          selection: SyncSelection.defaults.toggle(
            SyncCategory.semesters,
            false,
          ),
          revision: 1,
        );
      final term = SyncEntity(
        type: SyncEntityType.semesterPlan,
        id: 'fall',
        revision: 1,
        payload: SemesterPlan(
          id: 'fall',
          name: 'Fall',
          firstWeekMonday: DateTime(2026, 9, 7),
        ).toJson(),
      );
      ScheduleSyncCoordinator device(_Pages backend) => ScheduleSyncCoordinator(
        database: db,
        backend: backend,
        scope: policies.scope(settings),
        settings: settings,
        loadConfiguration: settings.loadImportConfiguration,
        saveConfiguration: settings.saveImportConfiguration,
        onCoursesChanged: () async {},
      );
      final first = _Pages((cursor) async {
        if (cursor != 0) throw const SocketException('lost second page');
        return SyncPullResult(cursor: 1, hasMore: true, entities: [term]);
      });
      expect(
        (await device(first).pullRestoredSnapshot()).phase,
        SyncPhase.offline,
      );
      await reopen();
      policies.policy = const SyncScopePolicy(
        mode: SyncScopeMode.shared,
        revision: 2,
      );
      final retry = _Pages((cursor) async => const SyncPullResult(cursor: 2))
        ..snapshotEntities = [term];
      final resumed = device(retry);
      expect((await resumed.synchronize()).phase, SyncPhase.idle);
      expect((await settings.loadImportConfiguration()).semesters, isEmpty);
      expect((await resumed.synchronize()).phase, SyncPhase.idle);
      expect(
        (await settings.loadImportConfiguration()).semesters.single.name,
        'Fall',
      );
      expect(retry.cursors, [1, 2]);
      expect(retry.snapshots, 1);
    },
  );

  test(
    'import-only pull refreshes an open editor and rebases its next edit',
    () async {
      final settings = SettingsService();
      final semester = SemesterPlan(
        id: 'fall',
        name: 'Fall',
        firstWeekMonday: DateTime(2026, 9, 14),
      );
      const periods = PeriodTimePlan(
        id: 'morning',
        name: 'Morning',
        periods: [PeriodTime(number: 1, startMinute: 480, endMinute: 525)],
      );
      const template = ScheduleImportTemplate(
        id: 'custom',
        name: 'Original',
        layout: ImportLayout.legacy,
      );
      final backend = _Pages(
        (_) async => SyncPullResult(
          cursor: 12,
          entities: [
            SyncEntity(
              type: SyncEntityType.semesterPlan,
              id: semester.id,
              revision: 10,
              payload: semester.toJson(),
            ),
            SyncEntity(
              type: SyncEntityType.periodTimePlan,
              id: periods.id,
              revision: 11,
              payload: periods.toJson(),
            ),
            SyncEntity(
              type: SyncEntityType.importTemplate,
              id: template.id,
              revision: 12,
              payload: template.toJson(),
            ),
          ],
        ),
      );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsServiceProvider.overrideWithValue(settings),
          syncBackendProvider.overrideWithValue(backend),
          accountSyncProvider.overrideWith(_IdleAccountSync.new),
          syncScopeServiceProvider.overrideWithValue(
            SyncScopeService(
              settings,
              loadPolicy: () async => const SyncScopePolicy(),
              savePolicy: (value) async => value,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final editor = container.read(importConfigurationProvider.notifier);
      expect(
        (await container.read(importConfigurationProvider.future)).semesters,
        isEmpty,
      );
      final status = await container
          .read(scheduleSyncCoordinatorProvider)
          .synchronize();
      expect(status.phase, SyncPhase.idle);
      expect(await db.syncCursor(_account.uid), 12);
      expect(container.read(importConfigurationRefreshProvider), 1);
      final refreshed = await container.read(
        importConfigurationProvider.future,
      );
      expect(refreshed.semesters.single.id, semester.id);
      expect(refreshed.periodTimes.single.id, periods.id);
      expect(refreshed.templates.single.name, template.name);

      // Another writer commits after the last refresh, before the editor saves.
      final adjacent = SemesterPlan(
        id: 'spring',
        name: 'Spring',
        firstWeekMonday: DateTime(2027, 1, 4),
      );
      await Future.wait([
        SettingsService().updateImportConfiguration(
          (c) => c.copy(semesters: [...c.semesters, adjacent]),
        ),
        editor.saveChange(
          (c) => c.copy(templates: [c.templates.single.copy(name: 'Edited')]),
        ),
      ]);
      final persisted = await SettingsService().loadImportConfiguration();
      expect(persisted.semesters.map((s) => s.id), [semester.id, adjacent.id]);
      expect(persisted.periodTimes.single.toJson(), periods.toJson());
      expect(persisted.templates.single.name, 'Edited');
      final pending = (await db.pendingSyncMutations()).single;
      expect(pending.entity.type, SyncEntityType.importTemplate);
      expect(pending.entity.payload['name'], 'Edited');
      expect(pending.baseRevision, 12);
    },
  );

  group('shared category reconciliation', () {
    late SettingsService settings;
    late _Pages backend;
    late _PolicyStore policies;
    late SyncScopeService scope;
    late ScheduleSyncCoordinator coordinator;
    late int refreshes;
    final disabled = SyncSelection.defaults.toggle(
      SyncCategory.semesters,
      false,
    );
    SemesterPlan term(String name) => SemesterPlan(
      id: 'term',
      name: name,
      firstWeekMonday: DateTime(2026, 1, 5),
    );
    final cloud = SyncEntity(
      type: SyncEntityType.semesterPlan,
      id: 'term',
      payload: term('Cloud').toJson(),
      revision: 10,
    );

    ScheduleSyncCoordinator createCoordinator(SyncScopeService service) =>
        ScheduleSyncCoordinator(
          database: db,
          backend: backend,
          settings: settings,
          scope: service,
          loadConfiguration: settings.loadImportConfiguration,
          saveConfiguration: settings.saveImportConfiguration,
          onCoursesChanged: () async => refreshes++,
        );

    setUp(() async {
      settings = SettingsService();
      policies = _PolicyStore()
        ..policy = SyncScopePolicy(
          mode: SyncScopeMode.shared,
          selection: disabled,
          revision: 1,
        );
      scope = policies.scope(settings);
      backend = _Pages(
        (cursor) async =>
            SyncPullResult(cursor: 20, entities: cursor < 10 ? [cloud] : []),
      )..snapshotEntities = [cloud];
      refreshes = 0;
      coordinator = createCoordinator(scope);
      expect((await coordinator.synchronize()).phase, SyncPhase.idle);
      expect(await db.syncCursor(_account.uid), 20);
      expect((await settings.loadImportConfiguration()).semesters, isEmpty);
    });

    test(
      'backfills revision 10 behind cursor 20 after a failed snapshot',
      () async {
        policies.policy = const SyncScopePolicy(
          mode: SyncScopeMode.shared,
          revision: 2,
        );
        backend
          ..failSnapshot = true
          ..snapshotEntities.add(
            const SyncEntity(
              type: SyncEntityType.importTemplate,
              id: 'unrelated',
              revision: 8,
              payload: {},
            ),
          );
        expect((await coordinator.synchronize()).phase, SyncPhase.offline);
        expect(await scope.pendingCategories(), {SyncCategory.semesters});
        expect(await db.syncCursor(_account.uid), 20);
        backend.failSnapshot = false;
        expect((await coordinator.synchronize()).phase, SyncPhase.idle);
        expect(
          (await settings.loadImportConfiguration()).semesters.single.name,
          'Cloud',
        );
        expect(await scope.pendingCategories(), isEmpty);
        final restarted = createCoordinator(policies.scope(SettingsService()));
        expect((await restarted.synchronize()).phase, SyncPhase.idle);
        expect(backend.cursors, [0, 20, 20]);
        expect(backend.snapshots, 2);
        expect(backend.pushes, 0);
        expect(refreshes, 1);
      },
    );

    test(
      'a conflicting category remains pending without holding up others',
      () async {
        policies.policy = SyncScopePolicy(
          mode: SyncScopeMode.shared,
          selection: SyncSelection.defaults.toggle(
            SyncCategory.appearance,
            true,
          ),
          revision: 2,
        );
        backend.snapshotEntities.add(
          const SyncEntity(
            type: SyncEntityType.settingGroup,
            id: 'appearance',
            revision: 9,
            payload: {'locale': 'en'},
          ),
        );
        final local = (await settings.exportPortableSettings()).locale;
        await coordinator.synchronize();
        expect(
          (await settings.loadImportConfiguration()).semesters.single.name,
          'Cloud',
        );
        expect(await scope.pendingCategories(), {SyncCategory.appearance});
        expect(
          (await scope.safeSelection()).enabled,
          SyncSelection.defaults.enabled,
        );
        await createCoordinator(
          policies.scope(SettingsService()),
        ).synchronize();
        expect((await settings.exportPortableSettings()).locale, local);
        expect(backend.pushes, 0);
        expect(await scope.pendingCategories(), {SyncCategory.appearance});
        expect(backend.cursors, [0, 20, 20]);
        expect(refreshes, 1);
      },
    );

    test(
      'replacing a reviewed mutation with an identical edit still invalidates it',
      () async {
        final local = SyncEntity(
          type: SyncEntityType.semesterPlan,
          id: 'term',
          payload: term('Local').toJson(),
        );
        await db.enqueueSyncEntity(local);
        final preview = await coordinator.previewCategories(
          const SyncSelection({SyncCategory.semesters}),
        );
        await db.enqueueSyncEntity(local);
        final pending = (await db.pendingSyncMutations()).single.mutationId;
        await expectLater(
          coordinator.confirmInitialMerge(
            account: _account,
            preview: preview,
            useLocalForConflict: {preview.conflicts.single.id: false},
            resetState: false,
          ),
          throwsA(
            isA<AccountSyncException>().having(
              (e) => e.code,
              'code',
              'stale_sync_preview',
            ),
          ),
        );
        expect((await db.pendingSyncMutations()).single.mutationId, pending);
      },
    );

    test(
      'a changed cloud revision leaves the saved category pending on restart',
      () async {
        await settings.saveImportConfiguration(
          ImportConfiguration(semesters: [term('Local')]),
        );
        final preview = await coordinator.previewCategories(
          const SyncSelection({SyncCategory.semesters}),
        );
        await scope.saveSelection(SyncSelection.defaults);
        backend.snapshotEntities = [
          SyncEntity(
            type: cloud.type,
            id: cloud.id,
            payload: cloud.payload,
            revision: 11,
          ),
        ];
        await expectLater(
          coordinator.confirmInitialMerge(
            account: _account,
            preview: preview,
            useLocalForConflict: {preview.conflicts.single.id: false},
            resetState: false,
          ),
          throwsA(
            isA<AccountSyncException>().having(
              (e) => e.code,
              'code',
              'stale_sync_preview',
            ),
          ),
        );
        final next = policies.scope(SettingsService());
        await createCoordinator(next).synchronize();
        expect(await next.pendingCategories(), {SyncCategory.semesters});
        expect(
          (await settings.loadImportConfiguration()).semesters.single.name,
          'Local',
        );
        expect(backend.pushes, 0);
      },
    );

    testWidgets(
      'popping during the policy PUT still merges the reviewed cloud choice once',
      (tester) async {
        // SQLite work started by the page uses real async I/O while route
        // animation and the Riverpod listener use the widget test clock.
        Future<void> pumpUntil(bool Function() done) async {
          for (var i = 0; i < 300 && !done(); i++) {
            await tester.pump(const Duration(milliseconds: 50));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
          }
          expect(done(), isTrue);
        }

        final io = (await tester.runAsync(() async => Zone.current))!;
        await tester.runAsync(
          () => settings.saveImportConfiguration(
            ImportConfiguration(semesters: [term('Local')]),
          ),
        );
        final gate = Completer<void>();
        policies.saveGate = gate.future;
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              settingsServiceProvider.overrideWithValue(settings),
              syncScopeServiceProvider.overrideWithValue(scope),
              scheduleSyncCoordinatorProvider.overrideWithValue(coordinator),
              accountSyncProvider.overrideWith(() => _ActiveAccount(io)),
            ],
            child: MaterialApp(
              navigatorKey: navigator,
              locale: const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const SizedBox(),
            ),
          ),
        );
        final container = ProviderScope.containerOf(navigator.currentContext!);
        await container.read(accountSyncProvider.future);
        unawaited(
          navigator.currentState!.push<void>(
            MaterialPageRoute(builder: (_) => const SyncContentPage()),
          ),
        );
        await pumpUntil(() => find.text('Semesters').evaluate().isNotEmpty);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Semesters'));
        await tester.tap(find.text('Semesters'));
        await pumpUntil(() => find.text('Use cloud').evaluate().isNotEmpty);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.text('Use cloud'));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.text('Confirm'));
        await pumpUntil(() => policies.saves == 1);
        await tester.pump(const Duration(milliseconds: 500));
        expect(policies.saves, 1);
        expect(refreshes, 0);
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(find.byType(SyncContentPage), findsNothing);
        gate.complete();
        await pumpUntil(
          () =>
              container.read(accountSyncProvider).value?.phase !=
              SyncPhase.syncing,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          container.read(accountSyncProvider).value?.phase,
          SyncPhase.idle,
        );
        await tester.runAsync(() async {
          expect(
            (await settings.loadImportConfiguration()).semesters.single.name,
            'Cloud',
          );
          expect(await scope.pendingCategories(), isEmpty);
          await createCoordinator(
            policies.scope(SettingsService()),
          ).synchronize();
        });
        expect(backend.cursors, [0, 20, 20]);
        expect(policies.saves, 1);
        expect(refreshes, 1);
        expect(backend.pushes, 0);
      },
    );
  });

  ProviderContainer container(_Dav client) {
    return ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        webDavCredentialsProvider.overrideWith(_Credentials.new),
        webDavClientProvider.overrideWithValue(client),
        scheduleSyncCoordinatorProvider.overrideWith(
          (ref) => coordinator(ref.watch(webDavSyncBackendProvider)!),
        ),
      ],
    );
  }

  for (final accepted in [true, false]) {
    test(
      'S04 restart after main PUT with lost verification, applied=$accepted',
      () async {
        final settings = SettingsService();
        await settings.saveAutoSyncSettings(
          const AutoSyncSettings(onStartup: false, onLocalChange: false),
        );
        await db.upsertSessions([_course('one', 'A'), _course('two', 'A')]);
        final client = _Dav(accepted, () async {
          final checkpoint = (await db.syncRestore(_account.uid))!;
          expect(checkpoint.verifying, isTrue);
          expect(checkpoint.intent!['accountUid'], _account.uid);
          expect(checkpoint.intent!['previousEtag'], '"old"');
          expect(checkpoint.intent!['targetSha256'], hasLength(64));
          await db.upsertSessions([_course('one', 'edited during PUT')]);
        });
        final first = container(client);
        await first.read(accountSyncProvider.future);
        await expectLater(
          first
              .read(accountSyncProvider.notifier)
              .restoreSnapshotBackup(_snapshot),
          throwsA(isA<WebDavException>()),
        );
        expect(client.mainWrites, 1);
        expect((await db.syncRestore(_account.uid))?.verifying, isTrue);
        first.dispose();
        await reopen();

        await settings.saveAutoSyncSettings(
          const AutoSyncSettings(onLocalChange: false),
        );
        client.offline = false;
        client.events.clear();
        final second = container(client);
        addTearDown(second.dispose);
        final status = await second.read(accountSyncProvider.future);
        expect(status.phase, SyncPhase.idle, reason: status.message);
        expect(client.events.first, 'GET orbit-sync-v1.json');
        expect(client.events.every((e) => e.startsWith('GET ')), isTrue);
        expect(client.mainWrites, 1);
        expect(await db.syncRestore(_account.uid), isNull);
        expect((await db.getSessionById('one'))?.note, 'edited during PUT');
        expect(
          (await db.getSessionById('two'))?.note,
          accepted ? 'snapshot' : 'A',
        );
        if (accepted) {
          final conflict = (await db.syncConflicts()).single;
          expect(conflict.local.entity.payload['note'], 'edited during PUT');
          expect(conflict.remote.payload['note'], 'snapshot');
          expect(await db.syncCursor(_account.uid), 4);
        } else {
          expect(await db.pendingSyncMutations(), hasLength(2));
          expect(await db.syncCursor(_account.uid), 0);
        }
      },
    );
  }

  test(
    'S04 unknown third version stays paused across startup and manual sync',
    () async {
      final settings = SettingsService();
      await settings.saveAutoSyncSettings(
        const AutoSyncSettings(enabled: false),
      );
      await db.upsertSessions([_course('one', 'A')]);
      final client = _Dav(true, () async {});
      final first = container(client);
      await first.read(accountSyncProvider.future);
      await expectLater(
        first
            .read(accountSyncProvider.notifier)
            .restoreSnapshotBackup(_snapshot),
        throwsA(isA<WebDavException>()),
      );
      first.dispose();
      final intent = (await db.syncRestore(_account.uid))!.intent;
      await reopen();
      client.offline = false;
      client.files['orbit-sync-v1.json'] = _document(
        'third device',
        '"different"',
      );
      client.events.clear();
      await settings.saveAutoSyncSettings(const AutoSyncSettings());
      final second = container(client);
      addTearDown(second.dispose);
      expect(
        (await second.read(accountSyncProvider.future)).phase,
        SyncPhase.error,
      );
      await second.read(accountSyncProvider.notifier).synchronizeNow();
      expect(second.read(accountSyncProvider).requireValue.message, 'conflict');
      expect(client.events, [
        'GET orbit-sync-v1.json',
        'GET orbit-sync-v1.json',
      ]);
      expect((await db.syncRestore(_account.uid))?.intent, intent);
      expect((await db.getSessionById('one'))?.note, 'A');
      expect(await db.pendingSyncMutations(), hasLength(1));
    },
  );
}

class _PolicyStore {
  SyncScopePolicy policy = const SyncScopePolicy();
  Future<void>? saveGate;
  int saves = 0;

  Future<SyncScopePolicy> save(SyncScopePolicy requested) async {
    saves++;
    await saveGate;
    return policy = SyncScopePolicy(
      mode: requested.mode,
      selection: requested.selection,
      revision: policy.revision + 1,
    );
  }

  SyncScopeService scope(SettingsService settings) => SyncScopeService(
    settings,
    loadPolicy: () async => policy,
    savePolicy: save,
  )..accountUid = _account.uid;
}

class _ActiveAccount extends AccountSyncNotifier {
  _ActiveAccount(this.io);
  final Zone io;

  @override
  Future<SyncStatus> build() async =>
      SyncStatus(phase: SyncPhase.idle, account: _account);

  @override
  Future<SyncContentState> loadSyncContent() => io.run(super.loadSyncContent);

  @override
  Future<InitialSyncPreview> previewSyncCategory(
    SyncContentState reviewed,
    SyncCategory category,
  ) => io.run(() => super.previewSyncCategory(reviewed, category));

  @override
  Future<SyncContentState> changeSyncCategory(
    SyncContentState reviewed,
    SyncCategory category, {
    required bool enabled,
    required InitialSyncPreview? preview,
    required Map<String, bool> choices,
  }) => io.run(
    () => super.changeSyncCategory(
      reviewed,
      category,
      enabled: enabled,
      preview: preview,
      choices: choices,
    ),
  );
}

class _IdleAccountSync extends AccountSyncNotifier {
  @override
  Future<SyncStatus> build() async => const SyncStatus();
}

class _Pages implements SyncBackend {
  _Pages(this.read);
  final Future<SyncPullResult> Function(int) read;
  final cursors = <int>[];
  int pushes = 0;
  List<SyncEntity> snapshotEntities = [];
  bool failSnapshot = false;
  int snapshots = 0;
  @override
  bool get configured => true;
  @override
  Future<SyncPullResult> pull(int cursor, {int limit = 200}) {
    cursors.add(cursor);
    return read(cursor);
  }

  @override
  Future<SyncPushResult> push(List<SyncMutation> mutations, int cursor) async {
    pushes++;
    throw StateError('Unreviewed upload');
  }

  @override
  Future<List<SyncEntity>> snapshot() async {
    snapshots++;
    if (failSnapshot) throw const SocketException('offline');
    return snapshotEntities;
  }

  @override
  Future<void> deleteAccountData() => throw UnimplementedError();
}

class _Credentials extends WebDavCredentialsNotifier {
  @override
  Future<WebDavCredentials?> build() async => _credentials;
}

WebDavGetResult _document(String note, String etag) => WebDavGetResult(
  etag: etag,
  bytes: utf8.encode(
    jsonEncode({
      'schemaVersion': 1,
      'updatedAt': '2026-12-09T15:30:00Z',
      'cursor': 2,
      'entities': {
        'courseSession|one': _cloud('one', 1, note).toJson(),
        'courseSession|two': _cloud('two', 2, note).toJson(),
      },
    }),
  ),
);

class _Dav extends WebDavClient {
  _Dav(this.accepted, this.beforeMainWrite);
  final bool accepted;
  final Future<void> Function() beforeMainWrite;
  bool offline = false;
  int mainWrites = 0;
  final events = <String>[];
  final files = {
    'orbit-sync-v1.json': _document('previous', '"old"'),
    'snapshots/$_snapshot': _document('snapshot', '"snapshot"'),
  };

  @override
  Future<WebDavGetResult?> getFile(
    WebDavCredentials creds,
    String relativeFile, {
    String? ifNoneMatch,
  }) async {
    events.add('GET $relativeFile');
    if (offline) {
      throw const WebDavException(WebDavErrorCode.networkError, 'offline');
    }
    return files[relativeFile];
  }

  @override
  Future<void> ensureDirectory(
    WebDavCredentials creds,
    List<String> segments,
  ) async {
    events.add('MKCOL');
  }

  @override
  Future<List<WebDavDirectoryEntry>> listDirectory(
    WebDavCredentials creds,
    String relativeDir,
  ) async => [];

  @override
  Future<String?> putFile(
    WebDavCredentials creds,
    String relativeFile,
    List<int> bytes, {
    String contentType = 'application/octet-stream',
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    events.add('PUT $relativeFile');
    if (relativeFile == 'orbit-sync-v1.json') {
      mainWrites++;
      await beforeMainWrite();
      offline = true;
      if (!accepted) {
        throw const WebDavException(WebDavErrorCode.networkError, 'lost PUT');
      }
    }
    files[relativeFile] = WebDavGetResult(bytes: bytes, etag: '"new"');
    return '"new"';
  }
}
