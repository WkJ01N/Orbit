import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/services/wemust_credential_store.dart';
import 'package:orbit/services/wemust_schedule_sync_service.dart';
import 'package:orbit/services/wemust_timetable_client.dart';

final wemustClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

final wemustConnectivityCheckProvider =
    Provider<Future<List<ConnectivityResult>> Function()>(
      (ref) =>
          () => Connectivity().checkConnectivity(),
    );

final wemustCredentialStoreProvider = Provider<WemustCredentialStore>(
  (ref) => FlutterWemustCredentialStore(now: ref.watch(wemustClockProvider)),
);

final wemustTimetableClientProvider = Provider<WemustTimetableClient>((ref) {
  final client = WemustTimetableClient();
  ref.onDispose(client.close);
  return client;
});

final wemustScheduleSyncServiceProvider = Provider<WemustScheduleSyncService>((
  ref,
) {
  return WemustScheduleSyncService(
    credentialStore: ref.watch(wemustCredentialStoreProvider),
    client: ref.watch(wemustTimetableClientProvider),
    repository: ref.watch(scheduleRepositoryProvider),
    now: ref.watch(wemustClockProvider),
  );
});

final wemustSyncProvider =
    AsyncNotifierProvider<WemustSyncNotifier, WemustSyncState>(
      WemustSyncNotifier.new,
    );

class WemustSyncState {
  const WemustSyncState({
    required this.settings,
    this.isSignedIn = false,
    this.isSyncing = false,
    this.lastError,
    this.lastErrorWasManual = false,
    this.reminderFailures = 0,
  });

  final WemustSyncSettings settings;
  final bool isSignedIn;
  final bool isSyncing;
  final WemustClientException? lastError;
  final bool lastErrorWasManual;
  final int reminderFailures;
}

class WemustSyncNotifier extends AsyncNotifier<WemustSyncState> {
  Future<void> _tail = Future.value();
  Future<void>? _signOut;
  bool _syncPending = false;
  bool _disposed = false;

  @override
  Future<WemustSyncState> build() async {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    final store = ref.read(wemustCredentialStoreProvider);
    final settings = await ref
        .read(settingsServiceProvider)
        .loadWemustSyncSettings();
    final credentials = await store.readCredentials();
    final student = credentials == null
        ? null
        : await store.readStudentIdentity();
    return WemustSyncState(
      settings: settings.copyWith(
        studentName: student?.studentName,
        studentNo: student?.studentNo ?? credentials?.username.trim(),
      ),
      isSignedIn: credentials != null,
    );
  }

  Future<void> signInAndImport({
    required String username,
    required String password,
    String? termCode,
  }) => _startSync(
    manual: true,
    termCode: termCode,
    credentials: (username: username, password: password),
  );

  Future<void> syncNow({bool manual = true, String? termCode}) async {
    try {
      await _startSync(manual: manual, termCode: termCode);
    } catch (_) {
      if (manual) rethrow;
      // Background failures are surfaced through the notifier state.
    }
  }

  Future<void> maybeAutoSync() => syncNow(manual: false);

  Future<void> _startSync({
    required bool manual,
    String? termCode,
    ({String username, String password})? credentials,
  }) async {
    if (_syncPending || _signOut != null || _disposed) return;
    _syncPending = true;
    try {
      await _enqueue(() async {
        final current = await future;
        if (_signOut != null || _disposed) return;
        if (credentials == null && !current.isSignedIn) return;

        final clock = ref.read(wemustClockProvider);
        if (!manual && !await _autoSyncAllowed(current.settings, clock())) {
          return;
        }
        if (_signOut != null || _disposed) return;
        await _performSync(
          current,
          clock(),
          termCode,
          credentials,
          manual: manual,
        );
      });
    } finally {
      _syncPending = false;
    }
  }

  Future<bool> _autoSyncAllowed(
    WemustSyncSettings settings,
    DateTime now,
  ) async {
    final interval = settings.autoUpdateInterval.duration;
    if (interval == null || settings.autoUpdatePausedReason != null) {
      return false;
    }
    final lastChecked = settings.lastCheckedAt;
    if (lastChecked != null && now.difference(lastChecked) < interval) {
      return false;
    }

    final List<ConnectivityResult> connections;
    try {
      connections = await ref.read(wemustConnectivityCheckProvider)();
    } catch (_) {
      return false;
    }
    if (settings.wifiOnly) {
      return connections.contains(ConnectivityResult.wifi) ||
          connections.contains(ConnectivityResult.ethernet);
    }
    return connections.any(
      (connection) => connection != ConnectivityResult.none,
    );
  }

  Future<void> _performSync(
    WemustSyncState current,
    DateTime checkedAt,
    String? termCode,
    ({String username, String password})? credentials, {
    required bool manual,
  }) async {
    final settingsService = ref.read(settingsServiceProvider);
    final store = ref.read(wemustCredentialStoreProvider);
    final service = ref.read(wemustScheduleSyncServiceProvider);
    final preferEnglish = ref.read(localeProvider).languageCode == 'en';
    var settings = current.settings.copyWith(lastCheckedAt: checkedAt);
    var signedIn = current.isSignedIn;
    state = AsyncData(
      WemustSyncState(
        settings: settings,
        isSignedIn: signedIn,
        isSyncing: true,
      ),
    );

    try {
      await settingsService.saveWemustSyncSettings(settings);
      if (_disposed) return;
      final WemustScheduleSyncResult result;
      String? validatedToken;
      var reminderFailures = 0;
      if (credentials == null) {
        result = await service.sync(
          settings: settings,
          preferEnglish: preferEnglish,
          overrideTerm: termCode,
        );
      } else {
        final signedInImport = await service.signInAndImport(
          username: credentials.username,
          password: credentials.password,
          settings: settings,
          preferEnglish: preferEnglish,
          overrideTerm: termCode,
        );
        result = signedInImport.syncResult;
        validatedToken = signedInImport.token;
      }

      final studentName =
          result.studentName ??
          (credentials == null ? settings.studentName : null);
      final studentNo =
          result.studentNo ??
          (credentials?.username.trim() ?? settings.studentNo);
      try {
        if (credentials != null) {
          signedIn = false;
          await store.saveCredentials(
            credentials.username,
            credentials.password,
          );
          signedIn = true;
          await store.saveToken(validatedToken!);
        }
        if (studentName != settings.studentName ||
            studentNo != settings.studentNo ||
            credentials != null) {
          await store.saveStudentIdentity(
            studentName: studentName,
            studentNo: studentNo,
          );
        }
        final summary = result.summary;
        settings = settings.copyWith(
          availableTerms: result.terms,
          autoUpdatePausedReason: credentials == null
              ? settings.autoUpdatePausedReason
              : null,
          lastUpdatedAt: summary.hasChanges
              ? summary.syncedAt
              : settings.lastUpdatedAt,
          lastSummary: summary,
          studentName: studentName,
          studentNo: studentNo,
        );
        await settingsService.saveWemustSyncSettings(settings);
      } finally {
        if (result.summary.hasChanges && !_disposed) {
          reminderFailures = await _refreshSchedule(result.identityChanges);
        }
      }
      if (!_disposed) {
        state = AsyncData(
          WemustSyncState(
            settings: settings,
            isSignedIn: signedIn,
            reminderFailures: reminderFailures,
          ),
        );
      }
    } catch (error) {
      // Storage and plugin errors can contain input values. Only expose errors
      // classified by the WeMUST client or a generic local failure.
      final failure = error is WemustClientException
          ? error
          : const WemustClientException(
              WemustAuthErrorCode.unexpectedResponse,
              '无法完成 WeMUST 课表同步。',
            );
      final reason = switch (failure.code) {
        WemustAuthErrorCode.invalidCredentials => 'invalid_credentials',
        WemustAuthErrorCode.accountLocked => 'account_locked',
        WemustAuthErrorCode.captchaRequired => 'captcha_required',
        _ => null,
      };
      if (reason != null) {
        settings = settings.copyWith(autoUpdatePausedReason: reason);
      }
      if (!_disposed) {
        state = AsyncData(
          WemustSyncState(
            settings: settings,
            isSignedIn: signedIn,
            lastError: failure,
            lastErrorWasManual: manual,
          ),
        );
      }
      if (reason != null) {
        try {
          await settingsService.saveWemustSyncSettings(settings);
        } catch (_) {
          throw const WemustClientException(
            WemustAuthErrorCode.unexpectedResponse,
            '无法保存 WeMUST 自动更新暂停状态。',
          );
        }
      }
      throw failure;
    }
  }

  Future<int> _refreshSchedule(Map<String, String> identityChanges) {
    if (identityChanges.isNotEmpty) {
      ref.read(scheduleIdentityChangesProvider.notifier).state =
          identityChanges;
    }
    ref.read(scheduleRefreshProvider.notifier).state++;
    // The repository transaction also publishes its queued Orbit cloud changes.
    return ref.read(reminderSettingsProvider.notifier).resyncReminders();
  }

  Future<void> updateSettings(
    WemustSyncSettings Function(WemustSyncSettings) update,
  ) => _enqueue(() async {
    final current = await future;
    if (_disposed) return;
    final next = update(current.settings);
    await ref.read(settingsServiceProvider).saveWemustSyncSettings(next);
    if (!_disposed) {
      state = AsyncData(
        WemustSyncState(
          settings: next,
          isSignedIn: current.isSignedIn,
          lastError: current.lastError,
          lastErrorWasManual: current.lastErrorWasManual,
          reminderFailures: current.reminderFailures,
        ),
      );
    }
  });

  Future<void> signOut() {
    final pending = _signOut;
    if (pending != null) return pending;
    final operation = _enqueue(() async {
      final current = await future;
      if (_disposed) return;
      final settingsService = ref.read(settingsServiceProvider);
      await ref.read(wemustCredentialStoreProvider).clearAll();
      final next = WemustSyncSettings(
        autoUpdateInterval: current.settings.autoUpdateInterval,
        wifiOnly: current.settings.wifiOnly,
      );
      if (!_disposed) state = AsyncData(WemustSyncState(settings: next));
      await settingsService.saveWemustSyncSettings(next);
    });
    _signOut = operation.whenComplete(() => _signOut = null);
    return _signOut!;
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final operation = _tail.then((_) => action());
    _tail = operation.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return operation;
  }
}
