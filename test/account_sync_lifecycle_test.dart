import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/auto_sync_settings.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/notification_copy.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/sync_content.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/services/account_errors.dart';
import 'package:orbit/services/reminder_scheduler.dart';
import 'package:orbit/services/schedule_sync_coordinator.dart';
import 'package:orbit/services/secure_key_value_store.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/webdav_client.dart';
import 'package:orbit/services/webdav_credential_store.dart';
import 'package:orbit/services/webdav_sync_backend.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _credentials = WebDavCredentials(
  config: WebDavConfig(
    serverUrl: 'https://dav.example.com/dav/',
    username: 'device-user',
  ),
  password: 'local-secret',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase database;
  late _RecordingDav client;
  late WebDavCredentialStore store;
  late List<ConnectivityResult> connectivity;
  late _RecordingCoordinator coordinator;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final directory = await Directory.systemTemp.createTemp(
      'orbit_dav_session',
    );
    addTearDown(() => directory.delete(recursive: true));
    database = await AppDatabase.open(directory.path);
    addTearDown(database.close);
    client = _RecordingDav();
    store = WebDavCredentialStore(storage: _MemoryStore());
    connectivity = [ConnectivityResult.wifi];
    coordinator = _RecordingCoordinator(database, client);
  });

  ProviderContainer container({SettingsService? settings}) {
    final providers = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        webDavCredentialStoreProvider.overrideWithValue(store),
        webDavClientProvider.overrideWithValue(client),
        scheduleSyncCoordinatorProvider.overrideWithValue(coordinator),
        accountSyncConnectivityProvider.overrideWithValue(
          () async => connectivity,
        ),
        reminderSchedulerProvider.overrideWithValue(_SilentReminders()),
        if (settings != null)
          settingsServiceProvider.overrideWithValue(settings),
      ],
    );
    addTearDown(providers.dispose);
    return providers;
  }

  test(
    'without saved credentials, the legacy binding stays inactive',
    () async {
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'legacy', email: 'old@example.com'),
      );
      final providers = container();

      expect(
        (await providers.read(accountSyncProvider.future)).phase,
        SyncPhase.disabled,
      );
      expect(await database.activeSyncAccount(), isNull);
      expect(await database.boundSyncAccountUid(), 'legacy');
      expect(providers.read(webDavSyncBackendProvider), isNull);
      expect(client.events, isEmpty);
    },
  );

  test(
    'startup honors unmetered preference and syncs when Wi-Fi returns',
    () async {
      final account = _credentials.config.toSyncAccount();
      await store.saveCredentials(_credentials);
      await database.setActiveSyncAccount(account);
      await database.setActiveSyncAccount(null);
      await SettingsService().saveAutoSyncSettings(
        const AutoSyncSettings(networkPolicy: SyncNetworkPolicy.unmetered),
      );
      connectivity = [ConnectivityResult.mobile];
      final providers = container();

      final restored = await providers.read(accountSyncProvider.future);
      expect(restored.account?.uid, account.uid);
      expect(coordinator.syncs, 0);
      expect((await database.activeSyncAccount())?.uid, account.uid);
      final notifier = providers.read(accountSyncProvider.notifier);
      await notifier.triggerSync(SyncTrigger.appResume);
      expect(coordinator.syncs, 0);

      connectivity = [ConnectivityResult.wifi];
      await notifier.triggerSync(SyncTrigger.networkRestored);
      expect(coordinator.syncs, 1);
    },
  );

  test(
    'startup-only sync queues reclaimed statistics before syncing',
    () async {
      const historic = SyncEntity(
        type: SyncEntityType.statistic,
        id: 'course|historic',
        payload: {
          'kind': 'course',
          'counted': true,
          'updatedAt': '2025-02-01T00:00:00Z',
        },
      );
      await database.applyRemoteEntities([historic], accountUid: 'guest');
      await store.saveCredentials(_credentials);
      final account = _credentials.config.toSyncAccount();
      await database.setActiveSyncAccount(account, resetState: true);
      await database.setActiveSyncAccount(null);
      await SettingsService().saveAutoSyncSettings(
        const AutoSyncSettings(
          onAppResume: false,
          onLocalChange: false,
          onNetworkRestored: false,
        ),
      );

      final providers = container();
      final restored = await providers.read(accountSyncProvider.future);

      expect(coordinator.syncs, 1);
      expect(restored.pendingCount, 1);
      expect(
        (await database.pendingSyncMutations()).single.entity.id,
        historic.id,
      );
      expect(await database.statisticsRecords(owner: 'guest'), isEmpty);
    },
  );

  test(
    'connecting a new path backs up remote data before initial merge',
    () async {
      final account = _credentials.config.toSyncAccount();
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'previous', email: 'old@example.com'),
      );
      final providers = container();
      await providers.read(accountSyncProvider.future);
      final notifier = providers.read(accountSyncProvider.notifier);

      final preview = (await notifier.connectWebDav(_credentials))!;
      expect((await store.readCredentials())?.config.accountUid, account.uid);
      expect(
        providers.read(accountSyncProvider).value?.phase,
        SyncPhase.needsInitialMerge,
      );
      expect(await database.activeSyncAccount(), isNull);
      expect(await database.boundSyncAccountUid(), 'previous');
      await notifier.synchronizeNow();
      expect(coordinator.syncs, 0);

      await notifier.confirmInitialMerge(preview, {});
      expect(
        client.events,
        containsAllInOrder(['test', 'mkdir:', 'preview', 'backup', 'merge']),
      );
      expect((await database.activeSyncAccount())?.uid, account.uid);
      expect(coordinator.syncs, 1);
    },
  );

  test('snapshot restore completes before the pull-only sync starts', () async {
    await store.saveCredentials(_credentials);
    await database.setActiveSyncAccount(_credentials.config.toSyncAccount());
    await SettingsService().saveAutoSyncSettings(
      const AutoSyncSettings(enabled: false),
    );
    final providers = container();
    await providers.read(accountSyncProvider.future);
    final notifier = providers.read(accountSyncProvider.notifier);

    await notifier.restoreSnapshotBackup('orbit-snapshot-20261209-153000.json');

    expect(client.events, containsAllInOrder(['backup', 'restore', 'pull']));
    expect(coordinator.syncs, 0);
    expect(providers.read(accountSyncProvider).value?.phase, SyncPhase.idle);
  });

  test(
    'a failed restore pull is retried before normal sync after restart',
    () async {
      await store.saveCredentials(_credentials);
      await database.setActiveSyncAccount(_credentials.config.toSyncAccount());
      final settings = SettingsService();
      await settings.saveAutoSyncSettings(
        const AutoSyncSettings(onStartup: false),
      );
      final beforeRestart = container();
      await beforeRestart.read(accountSyncProvider.future);
      coordinator.failRestorePull = true;

      await expectLater(
        beforeRestart
            .read(accountSyncProvider.notifier)
            .restoreSnapshotBackup('orbit-snapshot-20261209-153000.json'),
        throwsA(isA<AccountSyncException>()),
      );

      await settings.saveAutoSyncSettings(const AutoSyncSettings());
      coordinator.failRestorePull = false;
      final afterRestart = container();
      final restored = await afterRestart.read(accountSyncProvider.future);
      expect(restored.phase, SyncPhase.idle);
      expect(client.events.where((event) => event == 'pull'), hasLength(2));
      expect(coordinator.syncs, 0);

      await afterRestart.read(accountSyncProvider.notifier).synchronizeNow();
      expect(coordinator.syncs, 1);
    },
  );

  test('bulk decisions wait for a pending restored snapshot to pull', () async {
    final account = _credentials.config.toSyncAccount();
    await store.saveCredentials(_credentials);
    await database.setActiveSyncAccount(account);
    final settings = SettingsService();
    await settings.saveAutoSyncSettings(const AutoSyncSettings(enabled: false));
    await settings.saveLocalJson('webdav_restore_pull_${account.uid}', {
      'pending': true,
    });
    final conflicts = [
      for (final id in ['one', 'two'])
        SyncConflict(
          id: id,
          local: SyncMutation(
            mutationId: id,
            entity: SyncEntity(
              type: SyncEntityType.semesterPlan,
              id: id,
              payload: {},
            ),
            operation: SyncOperation.upsert,
            baseRevision: 1,
          ),
          remote: SyncEntity(
            type: SyncEntityType.semesterPlan,
            id: id,
            payload: {},
            revision: 2,
          ),
          createdAt: DateTime.now(),
        ),
    ];
    await database.storeSyncConflicts(conflicts);
    final providers = container();
    await providers.read(accountSyncProvider.future);

    final status = await providers
        .read(accountSyncProvider.notifier)
        .resolveAllConflicts(conflicts, true);

    expect(client.events, ['pull']);
    expect(coordinator.syncs, 0);
    expect(status.conflictCount, 2);
    expect(await database.pendingSyncMutationCount(), 0);
  });

  test('reminder reload waits for a concurrent local settings save', () async {
    final settings = _HeldReminderSettings();
    final providers = container(settings: settings);
    await providers.read(reminderSettingsProvider.future);
    final reminders = providers.read(reminderSettingsProvider.notifier);

    final saving = reminders.updateLeadMinutes(30);
    await settings.saveStarted.future;
    final reloading = reminders.reloadAfterSync();
    await Future<void>.value();
    expect(providers.read(reminderSettingsProvider).value?.leadMinutes, 30);
    settings.releaseSave.complete();
    await Future.wait([saving, reloading]);
    expect(providers.read(reminderSettingsProvider).value?.leadMinutes, 30);

    settings.stored = const ReminderSettings(leadMinutes: 45);
    await reminders.reloadAfterSync();
    expect(providers.read(reminderSettingsProvider).value?.leadMinutes, 45);
  });

  test(
    'disconnect waits for in-flight sync, clears credentials and keeps binding',
    () async {
      final account = _credentials.config.toSyncAccount();
      await store.saveCredentials(_credentials);
      await database.setActiveSyncAccount(account);
      await SettingsService().saveAutoSyncSettings(
        const AutoSyncSettings(enabled: false),
      );
      final providers = container();
      await providers.read(accountSyncProvider.future);
      final notifier = providers.read(accountSyncProvider.notifier);
      coordinator.syncBarrier = Completer<void>();
      final syncing = notifier.synchronizeNow();
      await coordinator.syncStarted.future;

      final disconnecting = notifier.disconnectWebDav();
      expect(await store.readCredentials(), isNotNull);
      coordinator.syncBarrier!.complete();
      await syncing;
      await disconnecting;

      expect(await store.readCredentials(), isNull);
      expect(await database.activeSyncAccount(), isNull);
      expect(await database.boundSyncAccountUid(), account.uid);
      expect(
        providers.read(accountSyncProvider).value?.phase,
        SyncPhase.disabled,
      );
      expect(providers.read(webDavSyncBackendProvider), isNull);
    },
  );
}

class _MemoryStore implements SecureKeyValueStore {
  final _values = <String, String>{};

  @override
  Future<void> delete(String key) async => _values.remove(key);

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;
}

class _RecordingDav extends WebDavClient {
  final events = <String>[];
  final _written = <String, WebDavGetResult>{};

  @override
  Future<void> testConnection(WebDavCredentials credentials) async {
    events.add('test');
  }

  @override
  Future<void> ensureDirectory(
    WebDavCredentials credentials,
    List<String> segments,
  ) async {
    events.add('mkdir:${segments.join('/')}');
  }

  @override
  Future<WebDavGetResult?> getFile(
    WebDavCredentials credentials,
    String relativeFile, {
    String? ifNoneMatch,
  }) async =>
      _written[relativeFile] ??
      WebDavGetResult(
        bytes: utf8.encode(
          jsonEncode({
            'schemaVersion': 1,
            'cursor': 1,
            'updatedAt': '2026-12-09T15:30:00.000Z',
            'policy': const SyncScopePolicy().toJson(),
            'entities': {
              'courseSession|remote': const SyncEntity(
                type: SyncEntityType.courseSession,
                id: 'remote',
                payload: {'id': 'remote'},
                revision: 1,
              ).toJson(),
            },
          }),
        ),
        etag: '"existing"',
      );

  @override
  Future<List<WebDavDirectoryEntry>> listDirectory(
    WebDavCredentials credentials,
    String relativeDir,
  ) async => const [];

  @override
  Future<String?> putFile(
    WebDavCredentials credentials,
    String relativeFile,
    List<int> bytes, {
    String contentType = 'application/octet-stream',
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    events.add(relativeFile.startsWith('snapshots/') ? 'backup' : 'restore');
    _written[relativeFile] = WebDavGetResult(
      bytes: List.of(bytes),
      etag: '"updated"',
    );
    return '"updated"';
  }
}

class _RecordingCoordinator extends ScheduleSyncCoordinator {
  _RecordingCoordinator(this._database, this._client)
    : super(
        database: _database,
        backend: WebDavSyncBackend(client: _client, credentials: _credentials),
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {},
      );

  final AppDatabase _database;
  final _RecordingDav _client;
  final syncStarted = Completer<void>();
  Completer<void>? syncBarrier;
  int syncs = 0;
  bool failRestorePull = false;

  @override
  Future<InitialSyncPreview> previewInitialMerge(SyncAccount account) async {
    _client.events.add('preview');
    return const InitialSyncPreview();
  }

  @override
  Future<void> confirmInitialMerge({
    required SyncAccount account,
    required InitialSyncPreview preview,
    required Map<String, bool> useLocalForConflict,
    bool mergeGuestStatistics = false,
    bool resetState = true,
    bool synchronizeAfter = true,
  }) async {
    _client.events.add('merge');
    await _database.setActiveSyncAccount(account);
  }

  @override
  Future<SyncStatus> synchronize() async {
    syncs++;
    if (!syncStarted.isCompleted) syncStarted.complete();
    await syncBarrier?.future;
    return status();
  }

  @override
  Future<SyncStatus> pullRestoredSnapshot() async {
    _client.events.add('pull');
    final current = await status();
    return failRestorePull
        ? current.copyWith(phase: SyncPhase.offline, message: 'networkError')
        : current;
  }
}

class _HeldReminderSettings extends SettingsService {
  final saveStarted = Completer<void>();
  final releaseSave = Completer<void>();
  ReminderSettings stored = const ReminderSettings();

  @override
  Future<ReminderSettings> load() async => stored;

  @override
  Future<void> save(ReminderSettings settings) async {
    saveStarted.complete();
    await releaseSave.future;
    stored = settings;
  }
}

class _SilentReminders extends ReminderScheduler {
  _SilentReminders() : super.forTesting();

  @override
  Future<void> rescheduleAll({
    required List<CourseSession> upcomingSessions,
    required List<CourseSession> allSessions,
    List<Deadline> deadlines = const [],
    required ReminderSettings settings,
    required NotificationCopy copy,
    bool requestPermissions = true,
    List<PeriodTimePlan> periodPlans = const [],
  }) async {}
}
