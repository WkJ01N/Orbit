import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/services/cloud_sync_queue.dart';
import 'package:orbit/services/moodle_deadline_client.dart';
import 'package:orbit/services/moodle_deadline_sync_service.dart';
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

final moodleDeadlineClientProvider = Provider<MoodleDeadlineClient>((ref) {
  final client = MoodleDeadlineClient(now: ref.watch(wemustClockProvider));
  ref.onDispose(client.close);
  return client;
});

final moodleDeadlineSyncServiceProvider = Provider<MoodleDeadlineSyncService>(
  (ref) => MoodleDeadlineSyncService(
    credentialStore: ref.watch(wemustCredentialStoreProvider),
    client: ref.watch(moodleDeadlineClientProvider),
    database: ref.watch(appDatabaseProvider),
    now: ref.watch(wemustClockProvider),
  ),
);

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
    this.isMoodleSyncing = false,
    this.moodleLastError,
    this.moodleLastErrorWasManual = false,
  });

  static const _unchanged = Object();

  final WemustSyncSettings settings;
  final bool isSignedIn;
  final bool isSyncing;
  final WemustClientException? lastError;
  final bool lastErrorWasManual;
  final int reminderFailures;
  final bool isMoodleSyncing;
  final WemustClientException? moodleLastError;
  final bool moodleLastErrorWasManual;

  WemustSyncState _copyWith({
    WemustSyncSettings? settings,
    bool? isSignedIn,
    bool? isSyncing,
    Object? lastError = _unchanged,
    bool? lastErrorWasManual,
    int? reminderFailures,
    bool? isMoodleSyncing,
    Object? moodleLastError = _unchanged,
    bool? moodleLastErrorWasManual,
  }) => WemustSyncState(
    settings: settings ?? this.settings,
    isSignedIn: isSignedIn ?? this.isSignedIn,
    isSyncing: isSyncing ?? this.isSyncing,
    lastError: identical(lastError, _unchanged)
        ? this.lastError
        : lastError as WemustClientException?,
    lastErrorWasManual: lastErrorWasManual ?? this.lastErrorWasManual,
    reminderFailures: reminderFailures ?? this.reminderFailures,
    isMoodleSyncing: isMoodleSyncing ?? this.isMoodleSyncing,
    moodleLastError: identical(moodleLastError, _unchanged)
        ? this.moodleLastError
        : moodleLastError as WemustClientException?,
    moodleLastErrorWasManual:
        moodleLastErrorWasManual ?? this.moodleLastErrorWasManual,
  );
}

class _SyncRequest {
  _SyncRequest(this.termCode);

  final String? termCode;
  bool manualSchedule = false;
  bool manualMoodle = false;
  bool get manual => manualSchedule || manualMoodle;
  late final Future<void> done;

  void join({required bool manual, required bool moodleOnly}) {
    if (!manual) return;
    if (moodleOnly) {
      manualMoodle = true;
    } else {
      manualSchedule = true;
    }
  }
}

class WemustSyncNotifier extends AsyncNotifier<WemustSyncState> {
  final _operations = SyncOperationQueue();
  Future<void>? _signOut;
  _SyncRequest? _pending;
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

  Future<void> syncNow({bool manual = true, String? termCode}) =>
      _startSync(manual: manual, termCode: termCode);

  Future<void> syncMoodleOnly({bool manual = true}) =>
      _startSync(manual: manual, moodleOnly: true);

  Future<void> maybeAutoSync() => syncNow(manual: false);

  Future<void> _startSync({
    required bool manual,
    bool moodleOnly = false,
    String? termCode,
    ({String username, String password})? credentials,
  }) async {
    if (_signOut != null || _disposed) return;
    final pending = _pending;
    if (pending != null &&
        credentials == null &&
        (termCode == null || termCode == pending.termCode)) {
      // Await the actual refresh. A manual request can arrive while an
      // automatic check is still waiting on the network policy.
      pending.join(manual: manual, moodleOnly: moodleOnly);
      return _waitForSync(pending, manual);
    }
    final request = _SyncRequest(termCode)
      ..join(manual: manual, moodleOnly: moodleOnly);
    _pending = request;
    request.done = _operations
        .run(() async {
          if (_signOut != null || _disposed) return;
          final current = await future;
          if (_signOut != null || _disposed) return;
          if (credentials == null && !current.isSignedIn) return;
          final settings = current.settings;
          if (moodleOnly && !settings.moodleSyncEnabled) return;

          final clock = ref.read(wemustClockProvider);
          if (!(moodleOnly ? request.manual : request.manualSchedule)) {
            final allowed = await _autoSyncAllowed(
              settings,
              clock(),
              moodleOnly
                  ? settings.moodleLastCheckedAt
                  : settings.lastCheckedAt,
            );
            if (!allowed && !request.manualSchedule) {
              // Pulling just the deadlines never overrides a Wi-Fi-only
              // policy or cooldown for a background timetable download.
              if (!request.manualMoodle || !settings.moodleSyncEnabled) return;
              moodleOnly = true;
            }
          }
          if (_signOut != null || _disposed) return;
          if (moodleOnly) {
            await _performMoodleSync(current, clock(), request: request);
          } else {
            await _performSync(
              current,
              clock(),
              termCode,
              credentials,
              request: request,
            );
          }
        })
        .whenComplete(() {
          if (identical(_pending, request)) _pending = null;
        });
    return _waitForSync(request, manual);
  }

  Future<void> _waitForSync(_SyncRequest request, bool manual) async {
    try {
      await request.done;
    } catch (_) {
      if (manual) rethrow;
      // Background failures are surfaced through the notifier state.
    }
  }

  Future<bool> _autoSyncAllowed(
    WemustSyncSettings settings,
    DateTime now,
    DateTime? lastChecked,
  ) async {
    final interval = settings.autoUpdateInterval.duration;
    if (interval == null || settings.autoUpdatePausedReason != null) {
      return false;
    }
    if (lastChecked != null && now.difference(lastChecked) < interval) {
      return false;
    }

    final List<ConnectivityResult> connections;
    try {
      connections = await ref
          .read(wemustConnectivityCheckProvider)()
          .timeout(const Duration(seconds: 10));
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
    required _SyncRequest request,
  }) async {
    final settingsService = ref.read(settingsServiceProvider);
    final store = ref.read(wemustCredentialStoreProvider);
    final service = ref.read(wemustScheduleSyncServiceProvider);
    final preferEnglish = ref.read(localeProvider).languageCode == 'en';
    var settings = current.settings.copyWith(lastCheckedAt: checkedAt);
    var signedIn = current.isSignedIn;
    var scheduleChanged = false;
    var active = current._copyWith(
      settings: settings,
      isSyncing: true,
      lastError: null,
      lastErrorWasManual: false,
    );
    state = AsyncData(active);

    try {
      await settingsService.saveWemustSyncSettings(settings);
      if (_disposed) return;
      final WemustScheduleSyncResult result;
      String? validatedToken;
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
          final oldUsername = (await store.readCredentials())?.username.trim();
          if (oldUsername != credentials.username.trim()) {
            // Remembered events belong to the account that returned them.
            settings = settings.copyWith(
              moodleLastCheckedAt: null,
              moodleLastUpdatedAt: null,
              moodleLastSummary: null,
              moodleKnownActionableIds: const [],
            );
            active = active._copyWith(
              moodleLastError: null,
              moodleLastErrorWasManual: false,
            );
            await settingsService.saveWemustSyncSettings(settings);
          }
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
          scheduleChanged = true;
          _refreshSchedule(result.identityChanges);
        }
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
      final reason = _pauseReason(failure.code);
      if (reason != null) {
        settings = settings.copyWith(autoUpdatePausedReason: reason);
      }
      final failed = active._copyWith(
        settings: settings,
        isSignedIn: signedIn,
        lastError: failure,
        lastErrorWasManual: request.manualSchedule,
      );
      if (!_disposed) state = AsyncData(failed);
      try {
        if (reason != null) {
          await settingsService.saveWemustSyncSettings(settings);
        }
      } catch (_) {
        throw _pauseSaveFailure;
      } finally {
        await _finishSync(failed, scheduleChanged: scheduleChanged);
      }
      throw failure;
    }

    if (_disposed) return;
    final timetable = active._copyWith(
      settings: settings,
      isSignedIn: signedIn,
    );
    if (settings.moodleSyncEnabled && _signOut == null) {
      await _performMoodleSync(
        timetable,
        ref.read(wemustClockProvider)(),
        request: request,
        scheduleChanged: scheduleChanged,
      );
    } else {
      await _finishSync(timetable, scheduleChanged: scheduleChanged);
    }
  }

  Future<void> _performMoodleSync(
    WemustSyncState current,
    DateTime checkedAt, {
    required _SyncRequest request,
    bool scheduleChanged = false,
  }) async {
    final settingsService = ref.read(settingsServiceProvider);
    var settings = current.settings.copyWith(moodleLastCheckedAt: checkedAt);
    final active = current._copyWith(
      settings: settings,
      isMoodleSyncing: true,
      moodleLastError: null,
      moodleLastErrorWasManual: false,
    );
    state = AsyncData(active);

    var deadlinesChanged = false;
    WemustClientException? failure;
    var pauseSaveFailed = false;
    try {
      await settingsService.saveWemustSyncSettings(settings);
      if (_disposed) return;
      if (_signOut == null) {
        final result = await ref
            .read(moodleDeadlineSyncServiceProvider)
            .sync(settings: settings);
        final summary = result.summary;
        deadlinesChanged = summary.hasChanges;
        settings = settings.copyWith(
          moodleLastSummary: summary,
          moodleLastUpdatedAt: deadlinesChanged
              ? summary.syncedAt
              : settings.moodleLastUpdatedAt,
          moodleKnownActionableIds: result.nextKnownActionableIds,
        );
        await settingsService.saveWemustSyncSettings(settings);
      }
    } catch (error) {
      failure = error is WemustClientException
          ? error
          : const WemustClientException(
              WemustAuthErrorCode.unexpectedResponse,
              '无法完成 Moodle 截止事项同步。',
            );
      final reason = _pauseReason(failure.code);
      if (reason != null) {
        settings = settings.copyWith(autoUpdatePausedReason: reason);
        if (!_disposed) {
          state = AsyncData(
            active._copyWith(
              settings: settings,
              moodleLastError: failure,
              moodleLastErrorWasManual: request.manual,
            ),
          );
        }
        try {
          await settingsService.saveWemustSyncSettings(settings);
        } catch (_) {
          pauseSaveFailed = true;
        }
      }
    }

    await _finishSync(
      active._copyWith(
        settings: settings,
        moodleLastError: failure,
        moodleLastErrorWasManual: failure != null && request.manual,
      ),
      scheduleChanged: scheduleChanged,
      deadlinesChanged: deadlinesChanged,
    );
    // An error from the second service must not turn a successful timetable
    // import into a failure. Moodle-only callers can handle the error directly.
    if (request.manual && !current.isSyncing && failure != null) {
      throw pauseSaveFailed ? _pauseSaveFailure : failure;
    }
  }

  void _refreshSchedule(Map<String, String> identityChanges) {
    if (identityChanges.isNotEmpty) {
      ref.read(scheduleIdentityChangesProvider.notifier).state =
          identityChanges;
    }
    ref.read(scheduleRefreshProvider.notifier).state++;
  }

  Future<void> _finishSync(
    WemustSyncState result, {
    required bool scheduleChanged,
    bool deadlinesChanged = false,
  }) async {
    if (_disposed) return;
    var failures = result.reminderFailures;
    try {
      if (deadlinesChanged) ref.read(deadlinesRefreshProvider.notifier).state++;
      if (scheduleChanged || deadlinesChanged || failures > 0) {
        failures = await ref
            .read(reminderSettingsProvider.notifier)
            .resyncReminders();
      }
    } catch (_) {
      // The import already committed. Report a refresh failure without
      // exposing platform exceptions or leaving either busy flag set.
      if (failures == 0) failures = 1;
    }
    if (!_disposed) {
      state = AsyncData(
        result._copyWith(
          isSyncing: false,
          isMoodleSyncing: false,
          reminderFailures: failures,
        ),
      );
    }
  }

  Future<void> updateSettings(
    WemustSyncSettings Function(WemustSyncSettings) update,
  ) => _operations.run(() async {
    final current = await future;
    if (_disposed) return;
    final next = update(current.settings);
    await ref.read(settingsServiceProvider).saveWemustSyncSettings(next);
    if (!_disposed) {
      state = AsyncData(current._copyWith(settings: next));
    }
  });

  Future<void> signOut() {
    final pending = _signOut;
    if (pending != null) return pending;
    final operation = _operations.run(() async {
      final current = await future;
      if (_disposed) return;
      final settingsService = ref.read(settingsServiceProvider);
      final store = ref.read(wemustCredentialStoreProvider);
      var incomplete = false;
      try {
        await store.clearAll();
      } catch (_) {
        // Keep the retry action available if the original login still
        // exists. Never display an identity after credentials were removed.
        if (await store.readCredentials() != null) rethrow;
        incomplete = true;
      }
      final next = WemustSyncSettings(
        autoUpdateInterval: current.settings.autoUpdateInterval,
        wifiOnly: current.settings.wifiOnly,
        hideStudentIdentity: current.settings.hideStudentIdentity,
        moodleSyncEnabled: current.settings.moodleSyncEnabled,
        shiftMidnightDeadlines: current.settings.shiftMidnightDeadlines,
      );
      if (!_disposed) state = AsyncData(WemustSyncState(settings: next));
      await settingsService.saveWemustSyncSettings(next);
      if (incomplete) throw StateError('Incomplete WeMUST sign-out.');
    });
    _signOut = operation.whenComplete(() => _signOut = null);
    return _signOut!;
  }
}

String? _pauseReason(WemustAuthErrorCode code) => switch (code) {
  WemustAuthErrorCode.invalidCredentials => 'invalid_credentials',
  WemustAuthErrorCode.accountLocked => 'account_locked',
  WemustAuthErrorCode.captchaRequired => 'captcha_required',
  _ => null,
};

const _pauseSaveFailure = WemustClientException(
  WemustAuthErrorCode.unexpectedResponse,
  '无法保存 WeMUST 自动更新暂停状态。',
);
