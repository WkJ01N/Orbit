import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/auto_sync_settings.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/providers/archive_providers.dart';
import 'package:orbit/providers/course_color_providers.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/providers/statistics_providers.dart';
import 'package:orbit/services/account_sync_service.dart';
import 'package:orbit/services/schedule_sync_coordinator.dart';
import 'package:orbit/services/sync_scope_service.dart';
import 'package:orbit/services/webdav_client.dart';
import 'package:orbit/services/webdav_credential_store.dart';
import 'package:orbit/services/webdav_sync_backend.dart';

final webDavCredentialStoreProvider = Provider(
  (ref) => WebDavCredentialStore(),
);
final webDavClientProvider = Provider((ref) => WebDavClient());

final webDavAccountServiceProvider = Provider(
  (ref) => WebDavAccountService(
    credentialStore: ref.watch(webDavCredentialStoreProvider),
    client: ref.watch(webDavClientProvider),
  ),
);

final webDavCredentialsProvider =
    AsyncNotifierProvider<WebDavCredentialsNotifier, WebDavCredentials?>(
      WebDavCredentialsNotifier.new,
    );

class WebDavCredentialsNotifier extends AsyncNotifier<WebDavCredentials?> {
  @override
  Future<WebDavCredentials?> build() =>
      ref.watch(webDavAccountServiceProvider).restoreCredentials();

  void _replace(WebDavCredentials? credentials) =>
      state = AsyncData(credentials);
}

final webDavSyncBackendProvider = Provider<WebDavSyncBackend?>((ref) {
  final credentials = ref.watch(webDavCredentialsProvider).valueOrNull;
  if (credentials == null) return null;
  return WebDavSyncBackend(
    client: ref.watch(webDavClientProvider),
    credentials: credentials,
  );
});

final syncBackendProvider = Provider<SyncBackend?>(
  (ref) => ref.watch(webDavSyncBackendProvider),
);

const _notConfigured = AccountSyncException('webdav_not_configured');

final syncScopeServiceProvider = Provider((ref) {
  final backend = ref.watch(webDavSyncBackendProvider);
  return SyncScopeService(
    ref.watch(settingsServiceProvider),
    loadPolicy: () async {
      if (backend == null) throw _notConfigured;
      return backend.loadSyncPolicy();
    },
    savePolicy: (policy) async {
      if (backend == null) throw _notConfigured;
      return backend.saveSyncPolicy(policy);
    },
  );
});

final importConfigurationRefreshProvider = StateProvider<int>((ref) => 0);

final autoSyncSettingsProvider =
    AsyncNotifierProvider<AutoSyncSettingsNotifier, AutoSyncSettings>(
      AutoSyncSettingsNotifier.new,
    );

final accountSyncConnectivityProvider =
    Provider<Future<List<ConnectivityResult>> Function()>(
      (ref) => Connectivity().checkConnectivity,
    );

class AutoSyncSettingsNotifier extends AsyncNotifier<AutoSyncSettings> {
  @override
  Future<AutoSyncSettings> build() =>
      ref.read(settingsServiceProvider).loadAutoSyncSettings();

  Future<void> save(AutoSyncSettings value) async {
    final previous = state;
    state = AsyncData(value);
    try {
      await ref.read(settingsServiceProvider).saveAutoSyncSettings(value);
    } catch (error, stack) {
      state = previous;
      Error.throwWithStackTrace(error, stack);
    }
  }
}

final _portableSettingsProviders = <ProviderBase<Object?>>[
  reminderSettingsProvider,
  localeProvider,
  themeColorProvider,
  themeModeProvider,
  themeStyleProvider,
  courseColorOverridesProvider,
  courseIconOverridesProvider,
  automaticCourseColorIdsProvider,
  colorSchemeProvider,
  multicolorSettingsProvider,
  scheduleDisplaySettingsProvider,
  archiveSettingsProvider,
  gridDefaultWeekModeProvider,
  weekStartDayProvider,
  gridDensityProvider,
];

final scheduleSyncCoordinatorProvider = Provider<ScheduleSyncCoordinator>((
  ref,
) {
  final backend = ref.watch(syncBackendProvider);
  if (backend == null) throw _notConfigured;
  final settings = ref.watch(settingsServiceProvider);
  return ScheduleSyncCoordinator(
    settings: settings,
    scope: ref.watch(syncScopeServiceProvider),
    database: ref.watch(appDatabaseProvider),
    backend: backend,
    loadConfiguration: settings.loadImportConfiguration,
    saveConfiguration: settings.saveImportConfiguration,
    onCoursesChanged: () async {
      ref.read(scheduleRefreshProvider.notifier).state++;
      ref.read(deadlinesRefreshProvider.notifier).state++;
      ref.read(importConfigurationRefreshProvider.notifier).state++;
      for (final provider in _portableSettingsProviders) {
        if (provider != reminderSettingsProvider) ref.invalidate(provider);
      }
      ref.invalidate(effectiveReminderSettingsProvider);
      await Future.wait([
        ref.read(statisticsSnapshotProvider.notifier).refresh(reconcile: true),
        ref.read(reminderSettingsProvider.notifier).reloadAfterSync(),
      ]);
    },
  );
});

final accountSyncProvider =
    AsyncNotifierProvider<AccountSyncNotifier, SyncStatus>(
      AccountSyncNotifier.new,
    );

class AccountSyncNotifier extends AsyncNotifier<SyncStatus> {
  Future<void> _actions = Future.value();
  Timer? _debounce;
  Future<void>? _syncRun;
  bool _syncQueued = false;
  bool _suppressLocalTrigger = false;
  bool _listening = false;
  bool _disposed = false;
  int _accountChanges = 0;

  @override
  Future<SyncStatus> build() {
    _listening = false;
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _debounce?.cancel();
      _syncQueued = false;
    });
    return _serialize(_restore);
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _actions.then((_) => operation());
    _actions = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<T> _changeAccount<T>(Future<T> Function() operation) {
    _accountChanges++;
    _debounce?.cancel();
    _syncQueued = false;
    return _serialize(operation).whenComplete(() => _accountChanges--);
  }

  Future<SyncStatus> _restore() async {
    var current = const SyncStatus();
    try {
      final credentials = await (ref.read(webDavCredentialsProvider).hasError
          ? ref.refresh(webDavCredentialsProvider.future)
          : ref.read(webDavCredentialsProvider.future));
      if (_disposed) return const SyncStatus();
      final database = ref.read(appDatabaseProvider);
      if (credentials == null) {
        if (await database.activeSyncAccount() != null) {
          await database.setActiveSyncAccount(null);
        }
        return const SyncStatus();
      }
      final account = credentials.config.toSyncAccount();
      current = SyncStatus(
        phase: SyncPhase.needsInitialMerge,
        account: account,
      );
      current = await _activateIfBound(account);
      if (!_disposed && current.phase != SyncPhase.needsInitialMerge) {
        _listenForChanges();
        if (await _allowsSync(SyncTrigger.startup)) {
          _suppressLocalTrigger = true;
          try {
            await database.refreshStatistics();
            return await _synchronizeAccount(account);
          } finally {
            _suppressLocalTrigger = false;
          }
        }
      }
      return current;
    } catch (error) {
      final failed = _failedStatus(current, error);
      return current.phase == SyncPhase.needsInitialMerge
          ? failed.copyWith(phase: SyncPhase.needsInitialMerge)
          : failed;
    }
  }

  Future<SyncStatus> _activateIfBound(SyncAccount account) async {
    final database = ref.read(appDatabaseProvider);
    final bound = await database.boundSyncAccountUid();
    if (bound != account.uid) {
      await database.setActiveSyncAccount(null);
      return SyncStatus(phase: SyncPhase.needsInitialMerge, account: account);
    }
    await database.setActiveSyncAccount(account);
    return ref.read(scheduleSyncCoordinatorProvider).status();
  }

  void _listenForChanges() {
    if (_listening || _disposed) return;
    _listening = true;
    for (final provider in _portableSettingsProviders) {
      ref.listen(provider, (previous, next) {
        if (previous != next &&
            (previous is! AsyncValue || previous.hasValue)) {
          scheduleSync();
        }
      });
    }
    final changes = ref.read(appDatabaseProvider).syncChanges.listen((_) {
      scheduleSync();
    });
    ref.onDispose(() => unawaited(changes.cancel()));
  }

  Future<void> testWebDavConnection(WebDavCredentials credentials) =>
      ref.read(webDavAccountServiceProvider).testConnection(credentials);

  Future<InitialSyncPreview?> connectWebDav(WebDavCredentials credentials) =>
      _changeAccount(() async {
        final account = await ref
            .read(webDavAccountServiceProvider)
            .connect(credentials);
        state = AsyncData(
          SyncStatus(phase: SyncPhase.needsInitialMerge, account: account),
        );
        _publishCredentials(credentials);
        final connected = await _activateIfBound(account);
        state = AsyncData(connected);
        if (connected.phase != SyncPhase.needsInitialMerge) {
          _listenForChanges();
          return null;
        }
        return ref
            .read(scheduleSyncCoordinatorProvider)
            .previewInitialMerge(account);
      });

  Future<void> disconnectWebDav() => _changeAccount(() async {
    await ref.read(webDavAccountServiceProvider).disconnect();
    _publishCredentials(null);
    state = const AsyncData(SyncStatus());
    await ref.read(appDatabaseProvider).setActiveSyncAccount(null);
  });

  void _publishCredentials(WebDavCredentials? credentials) {
    ref.read(webDavCredentialsProvider.notifier)._replace(credentials);
    ref.invalidate(webDavSyncBackendProvider);
  }

  Future<InitialSyncPreview> previewInitialMerge() => _serialize(() {
    final account = _requireAccount();
    return ref
        .read(scheduleSyncCoordinatorProvider)
        .previewInitialMerge(account);
  });

  Future<void> confirmInitialMerge(
    InitialSyncPreview preview,
    Map<String, bool> conflictChoices, {
    bool mergeGuestStatistics = false,
  }) => _changeAccount(() async {
    final pending = state.valueOrNull;
    if (pending?.phase != SyncPhase.needsInitialMerge) {
      throw const AccountSyncException('invalid_account');
    }
    final account = _requireAccount();
    if (preview.conflicts.any(
      (item) => !conflictChoices.containsKey(item.id),
    )) {
      throw const AccountSyncException('unresolved_conflicts');
    }
    state = AsyncData(pending!.copyWith(phase: SyncPhase.syncing));
    try {
      await _requireBackend().createSnapshotBackupIfExists();
      final coordinator = ref.read(scheduleSyncCoordinatorProvider);
      await coordinator.confirmInitialMerge(
        account: account,
        preview: preview,
        useLocalForConflict: conflictChoices,
        mergeGuestStatistics: mergeGuestStatistics,
        synchronizeAfter: false,
      );
      state = AsyncData(await coordinator.synchronize());
      ref.read(importConfigurationRefreshProvider.notifier).state++;
      _listenForChanges();
    } catch (_) {
      state = AsyncData(pending);
      rethrow;
    }
  });

  Future<void> synchronizeNow() => triggerSync(SyncTrigger.manual);

  Future<void> triggerSync(SyncTrigger trigger) async {
    if (!await _allowsSync(trigger) || !_readyToSync) return;
    if (trigger == SyncTrigger.localChange) {
      scheduleSync();
    } else {
      await _enqueueSync();
    }
  }

  Future<bool> _allowsSync(SyncTrigger trigger) async {
    final settings = await ref
        .read(settingsServiceProvider)
        .loadAutoSyncSettings();
    if (!settings.allows(trigger)) return false;
    if (trigger == SyncTrigger.manual ||
        settings.networkPolicy == SyncNetworkPolicy.any) {
      return true;
    }
    try {
      final networks = await ref.read(accountSyncConnectivityProvider)();
      return networks.contains(ConnectivityResult.wifi) ||
          networks.contains(ConnectivityResult.ethernet);
    } catch (_) {
      return false;
    }
  }

  bool get _readyToSync {
    if (_disposed || _accountChanges > 0) return false;
    final current = state.valueOrNull;
    return current?.account != null &&
        current?.phase != SyncPhase.needsInitialMerge;
  }

  void scheduleSync() {
    if (_suppressLocalTrigger || !_readyToSync) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 2), () {
      unawaited(_syncAfterLocalChange());
    });
  }

  Future<void> _syncAfterLocalChange() async {
    if (_readyToSync && await _allowsSync(SyncTrigger.localChange)) {
      await _enqueueSync();
    }
  }

  Future<void> _enqueueSync() {
    final running = _syncRun;
    if (running != null) {
      _syncQueued = true;
      return running;
    }
    late final Future<void> run;
    run =
        _serialize(() async {
          do {
            _syncQueued = false;
            if (_readyToSync) await _performSync();
          } while (_syncQueued && _readyToSync);
        }).whenComplete(() {
          if (identical(_syncRun, run)) _syncRun = null;
        });
    return _syncRun = run;
  }

  Future<void> _performSync() async {
    final current = state.valueOrNull!;
    state = AsyncData(current.copyWith(phase: SyncPhase.syncing));
    _suppressLocalTrigger = true;
    try {
      final synchronized = await _synchronizeAccount(current.account!);
      if (!_disposed) state = AsyncData(synchronized);
    } catch (error) {
      if (!_disposed) state = AsyncData(_failedStatus(current, error));
    } finally {
      _suppressLocalTrigger = false;
    }
  }

  Future<List<SyncConflict>> conflicts() =>
      ref.read(appDatabaseProvider).syncConflicts();

  Future<void> resolveConflict(SyncConflict conflict, bool useLocal) async {
    await resolveAllConflicts([conflict], useLocal);
  }

  Future<SyncStatus> resolveAllConflicts(
    List<SyncConflict> conflicts,
    bool useLocal,
  ) => _serialize(() async {
    if (!_readyToSync) throw const AccountSyncException('invalid_account');
    final current = state.valueOrNull!;
    _debounce?.cancel();
    _suppressLocalTrigger = true;
    state = AsyncData(current.copyWith(phase: SyncPhase.syncing));
    try {
      final account = current.account!;
      // A restored snapshot may replace the very conflict versions the user
      // was reviewing. Finish that pull first so the list can be refreshed.
      final resolved = await _hasPendingRestoredPull(account)
          ? await _finishRestoredPull(account)
          : await ref
                .read(scheduleSyncCoordinatorProvider)
                .resolveAllConflicts(conflicts, useLocal);
      if (!_disposed) state = AsyncData(resolved);
      return resolved;
    } catch (error) {
      if (!_disposed) state = AsyncData(_failedStatus(current, error));
      rethrow;
    } finally {
      _suppressLocalTrigger = false;
    }
  });

  Future<WebDavSnapshotInfo> createSnapshotBackup() =>
      _serialize(() => _requireBackend().createSnapshotBackup());

  Future<List<WebDavSnapshotInfo>> listSnapshotBackups() =>
      _serialize(() => _requireBackend().listSnapshotBackups());

  Future<void> restoreSnapshotBackup(String fileName) =>
      _changeAccount(() async {
        final current = state.valueOrNull;
        if (current?.account == null ||
            current?.phase == SyncPhase.needsInitialMerge) {
          throw const AccountSyncException('invalid_account');
        }
        state = AsyncData(current!.copyWith(phase: SyncPhase.syncing));
        try {
          await _requireBackend().restoreSnapshotBackup(fileName);
          final account = current.account!;
          await ref.read(settingsServiceProvider).saveLocalJson(
            _restoreKey(account.uid),
            {'pending': true},
          );
          final synchronized = await _finishRestoredPull(account);
          state = AsyncData(synchronized);
          if (synchronized.phase != SyncPhase.idle) {
            throw AccountSyncException(
              synchronized.message ?? 'webdav_restore_pull_failed',
            );
          }
          ref.read(importConfigurationRefreshProvider.notifier).state++;
        } catch (error) {
          state = AsyncData(_failedStatus(current, error));
          rethrow;
        }
      });

  static String _restoreKey(String uid) => 'webdav_restore_pull_$uid';

  Future<bool> _hasPendingRestoredPull(SyncAccount account) async {
    final pending = await ref
        .read(settingsServiceProvider)
        .loadLocalJson(_restoreKey(account.uid));
    return pending['pending'] == true;
  }

  Future<SyncStatus> _synchronizeAccount(SyncAccount account) async {
    if (await _hasPendingRestoredPull(account)) {
      return _finishRestoredPull(account);
    }
    return ref.read(scheduleSyncCoordinatorProvider).synchronize();
  }

  Future<SyncStatus> _finishRestoredPull(SyncAccount account) async {
    final pulled = await ref
        .read(scheduleSyncCoordinatorProvider)
        .pullRestoredSnapshot();
    if (pulled.phase == SyncPhase.idle) {
      await ref
          .read(settingsServiceProvider)
          .saveLocalJson(_restoreKey(account.uid), {});
    }
    return pulled;
  }

  SyncAccount _requireAccount() =>
      state.valueOrNull?.account ??
      (throw const AccountSyncException('invalid_account'));

  WebDavSyncBackend _requireBackend() =>
      ref.read(webDavSyncBackendProvider) ?? (throw _notConfigured);

  SyncStatus _failedStatus(SyncStatus current, Object error) =>
      current.copyWith(
        phase: isAccountNetworkError(error)
            ? SyncPhase.offline
            : SyncPhase.error,
        message: switch (error) {
          AccountSyncException(:final code) => code,
          WebDavException(:final code) => code.name,
          _ => 'webdav_sync_failed',
        },
      );
}
