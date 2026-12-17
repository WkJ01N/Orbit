import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/moodle_history.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/services/cloud_sync_queue.dart';
import 'package:orbit/services/moodle_deadline_client.dart';
import 'package:orbit/services/moodle_deadline_sync_service.dart';
import 'package:orbit/services/must_cas_client.dart' show SchoolSyncRequest;
import 'package:orbit/services/secure_key_value_store.dart';
import 'package:orbit/services/wemust_attendance_cache.dart';
import 'package:orbit/services/wemust_checkin_alerts.dart';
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

final wemustOwnershipStorageProvider = Provider<SecureKeyValueStore>(
  (ref) => FlutterSecureKeyValueStore(),
);

final wemustAttendanceCacheProvider = Provider<WemustAttendanceCache>(
  (ref) =>
      WemustAttendanceCache(storage: ref.watch(wemustOwnershipStorageProvider)),
);

final wemustCheckInAlertsProvider = Provider<WemustCheckInAlerts>(
  (ref) =>
      WemustCheckInAlerts(storage: ref.watch(wemustOwnershipStorageProvider)),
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
    ownershipStorage: ref.watch(wemustOwnershipStorageProvider),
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

// Keep per-assignment progress local to the settings panel. Avoid rebuilding
// every widget watching the account while a large backfill is running.
final moodleHistoryProgressProvider = StateProvider<MoodleHistoryProgress?>(
  (_) => null,
);

final wemustSyncProvider =
    AsyncNotifierProvider<WemustSyncNotifier, WemustSyncState>(
      WemustSyncNotifier.new,
    );

/// An in-memory event for one successful sync. Only the unread IDs persist.
typedef MoodleDeadlineBatch = ({List<Deadline> deadlines, bool automatic});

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
    this.moodleBatch,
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
  final MoodleDeadlineBatch? moodleBatch;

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
    MoodleDeadlineBatch? moodleBatch,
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
    moodleBatch: moodleBatch,
  );
}

class _SyncRequest extends SchoolSyncRequest {
  _SyncRequest(this.termCode, {this.history = false});

  final String? termCode;
  final bool history;
  WemustRemovalPrompt? confirmRemoval;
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
  static const _retryKey = 'wemust_reminder_retry_v1';
  final _operations = SyncOperationQueue();
  Future<void>? _signOut;
  _SyncRequest? _pending;
  _SyncRequest? _running;
  bool _reminderRetryPending = false;
  bool _disposed = false;

  @override
  Future<WemustSyncState> build() async {
    _disposed = false;
    // Subscribe to committed DDL snapshots only while there is something to
    // reconcile. This also handles edits, deletes and restores outside Moodle.
    ProviderSubscription<AsyncValue<List<Deadline>>>? subscription;
    listenSelf((_, value) {
      final sync = value.valueOrNull;
      if (sync == null ||
          !sync.isSignedIn ||
          sync.settings.recentNewMoodleDeadlineIds.isEmpty) {
        subscription?.close();
        subscription = null;
      } else {
        subscription ??= ref.listen(deadlinesProvider, (_, snapshot) {
          if (snapshot.isLoading || snapshot.hasError || !snapshot.hasValue) {
            return;
          }
          final pending =
              state.valueOrNull?.settings.recentNewMoodleDeadlineIds;
          if (pending == null || pending.isEmpty) return;
          final visible = {
            for (final d in snapshot.requireValue)
              if (!d.deleted && !d.completed) d.id,
          };
          final stale = pending.toSet().difference(visible);
          if (stale.isNotEmpty) {
            unawaited(markMoodleDeadlinesRead(stale).catchError((Object _) {}));
          }
        }, fireImmediately: true);
      }
    });
    ref.onDispose(() {
      _disposed = true;
      _running?.cancel();
      _pending?.cancel();
    });
    final store = ref.read(wemustCredentialStoreProvider);
    final service = ref.read(settingsServiceProvider);
    final settings = await service.loadWemustSyncSettings();
    final retry = await service.loadLocalJson(_retryKey);
    _reminderRetryPending = retry['pending'] == true;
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
      reminderFailures: _reminderRetryPending ? 1 : 0,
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

  Future<void> syncMoodleHistory() =>
      _startSync(manual: true, moodleOnly: true, history: true);

  Future<void> maybeAutoSync() => syncNow(manual: false);

  /// Acknowledge just the displayed items, even if a new batch arrives while
  /// this operation is queued behind an in-flight sync.
  Future<void> markMoodleDeadlinesRead(Set<String> ids) async {
    // A notification can open details during a cold start.
    final sync = state.valueOrNull ?? await future;
    if (_disposed || !sync.isSignedIn) return;
    final owner = sync.settings.studentNo;
    await updateSettings((settings) {
      final pending = settings.recentNewMoodleDeadlineIds;
      if (settings.studentNo != owner || !pending.any(ids.contains)) {
        return settings;
      }
      return settings.copyWith(
        recentNewMoodleDeadlineIds: pending
            .where((id) => !ids.contains(id))
            .toList(),
      );
    });
  }

  /// Bind the dialog only to the request started (or joined) by this tap.
  /// A background sync without a dialog can never approve removals.
  Future<void> withRemovalPrompt(
    WemustRemovalPrompt prompt,
    Future<void> Function() start,
  ) {
    final operation = start();
    _pending?.confirmRemoval = prompt;
    return operation;
  }

  Future<void> _startSync({
    required bool manual,
    bool moodleOnly = false,
    bool history = false,
    String? termCode,
    ({String username, String password})? credentials,
  }) async {
    if (_signOut != null || _disposed) return;
    final pending = _pending;
    if (pending != null &&
        history == pending.history &&
        credentials == null &&
        (termCode == null || termCode == pending.termCode)) {
      // Await the actual refresh. A manual request can arrive while an
      // automatic check is still waiting on the network policy.
      pending.join(manual: manual, moodleOnly: moodleOnly);
      return _waitForSync(pending, manual);
    }
    final request = _SyncRequest(termCode, history: history)
      ..join(manual: manual, moodleOnly: moodleOnly);
    _pending = request;
    request.done = _operations
        .run(() async {
          if (_signOut != null || _disposed || request.isCancelled) return;
          _running = request;
          final current = await future;
          if (_signOut != null || _disposed) return;
          if (credentials == null && !current.isSignedIn) return;
          final settings = current.settings;
          if (moodleOnly && !settings.moodleSyncEnabled) return;

          final clock = ref.read(wemustClockProvider);
          if (!(moodleOnly ? request.manual : request.manualSchedule)) {
            final allowed = await request.waitFor(
              _autoSyncAllowed(
                settings,
                clock(),
                moodleOnly
                    ? settings.moodleLastCheckedAt
                    : settings.lastCheckedAt,
              ),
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
          if (request.history && !_disposed && identical(_running, request)) {
            ref.read(moodleHistoryProgressProvider.notifier).state = null;
          }
          if (identical(_running, request)) _running = null;
          if (identical(_pending, request)) _pending = null;
        });
    return _waitForSync(request, manual);
  }

  Future<void> _waitForSync(_SyncRequest request, bool manual) async {
    try {
      await request.done;
    } catch (_) {
      if (manual && !request.isCancelled) rethrow;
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
      if (_disposed || request.isCancelled) return;
      final WemustScheduleSyncResult result;
      Future<WemustRemovalChoice?> confirm(int removed, int replaced) async =>
          request.confirmRemoval?.call(removed, replaced);
      if (credentials == null) {
        result = await request.waitFor(
          service.sync(
            settings: settings,
            preferEnglish: preferEnglish,
            overrideTerm: termCode,
            request: request,
            confirmRemoval: confirm,
          ),
        );
      } else {
        final previous = await store.readCredentials();
        final previousIdentity = await store.readStudentIdentity();
        request.checkActive();
        var startedSaving = false;
        try {
          final signedInImport = await request.waitFor(
            service.signInAndImport(
              username: credentials.username,
              password: credentials.password,
              settings: settings,
              preferEnglish: preferEnglish,
              overrideTerm: termCode,
              request: request,
              confirmRemoval: confirm,
              beforeCommit: (validated) async {
                request.checkActive();
                final student = validated.syncResult;
                final number = student.studentNo ?? credentials.username.trim();
                if (previous?.username.trim() != credentials.username.trim() ||
                    (previousIdentity?.studentNo != null &&
                        previousIdentity?.studentNo != number)) {
                  if (previous != null) {
                    // The attendance monitor may not have been opened yet.
                    await ref.read(wemustAttendanceCacheProvider).clear();
                    await ref
                        .read(wemustCheckInAlertsProvider)
                        .clear(logout: true);
                    request.checkActive();
                  }
                  settings = settings.copyWith(
                    moodleLastCheckedAt: null,
                    moodleLastUpdatedAt: null,
                    moodleLastSummary: null,
                    moodleHistoryDiagnostics: null,
                    moodleKnownActionableIds: const [],
                    moodleKnownCompletedIds: const [],
                    recentNewMoodleDeadlineIds: const [],
                  );
                  active = active._copyWith(
                    moodleLastError: null,
                    moodleLastErrorWasManual: false,
                  );
                  await settingsService.saveWemustSyncSettings(settings);
                  request.checkActive();
                }
                startedSaving = true;
                await store.saveCredentials(
                  credentials.username,
                  credentials.password,
                );
                request.checkActive();
                await store.saveToken(validated.token);
                request.checkActive();
                await store.saveStudentIdentity(
                  studentName: student.studentName,
                  studentNo: number,
                );
              },
            ),
          );
          signedIn = true;
          result = signedInImport.syncResult;
        } catch (_) {
          if (request.isCancelled) rethrow;
          // The credential store commits several keys. Restore the old login
          // on partial failure, or fall back to an explicit signed-out retry.
          settings = current.settings.copyWith(lastCheckedAt: checkedAt);
          active = current._copyWith(isSyncing: true);
          if (startedSaving) {
            signedIn = false;
            try {
              if (previous == null) {
                await store.clearAll();
              } else {
                await store.saveCredentials(
                  previous.username,
                  previous.password,
                );
                await store.saveStudentIdentity(
                  studentName: previousIdentity?.studentName,
                  studentNo: previousIdentity?.studentNo,
                );
                signedIn = true;
              }
            } catch (_) {
              settings = settings.copyWith(studentName: null, studentNo: null);
              await store.clearAll();
            }
            await settingsService.saveWemustSyncSettings(settings);
          }
          rethrow;
        }
      }
      final summary = result.summary;
      scheduleChanged = summary.hasChanges;
      if (scheduleChanged) {
        _refreshSchedule(result.identityChanges);
        // A combined sync can be cancelled while Moodle is still downloading.
        await _markRemindersPending();
      }
      if (_disposed || request.isCancelled) return;
      settings = settings.copyWith(
        availableTerms: result.terms,
        autoUpdatePausedReason: credentials == null
            ? settings.autoUpdatePausedReason
            : null,
        lastUpdatedAt: scheduleChanged
            ? summary.syncedAt
            : settings.lastUpdatedAt,
        lastSummary: summary,
        studentName:
            result.studentName ??
            (credentials == null ? settings.studentName : null),
        studentNo:
            result.studentNo ??
            credentials?.username.trim() ??
            settings.studentNo,
      );
      await settingsService.saveWemustSyncSettings(settings);
    } on WemustImportCancelled {
      if (!_disposed && !request.isCancelled) {
        state = AsyncData(current._copyWith(settings: settings));
      }
      return;
    } catch (error) {
      if (_disposed || request.isCancelled) return;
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
      // A temporary timetable outage need not cost a full interval of DDL
      // updates. Moodle preserves the timetable error and finishes both jobs.
      if (!request.manualSchedule &&
          settings.moodleSyncEnabled &&
          _signOut == null &&
          (failure.code == WemustAuthErrorCode.networkError ||
              failure.code == WemustAuthErrorCode.apiError)) {
        await _performMoodleSync(
          failed,
          ref.read(wemustClockProvider)(),
          request: request,
          scheduleChanged: scheduleChanged,
        );
        return;
      }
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

    if (_disposed || request.isCancelled) return;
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
    final initialized =
        current.settings.moodleLastCheckedAt != null ||
        current.settings.moodleLastSummary?.isHistory == false;
    MoodleDeadlineBatch? batch;
    var settings = request.history
        ? current.settings
        : current.settings.copyWith(moodleLastCheckedAt: checkedAt);
    final active = current._copyWith(
      settings: settings,
      isMoodleSyncing: true,
      moodleLastError: null,
      moodleLastErrorWasManual: false,
    );
    state = AsyncData(active);

    final report = request.history
        ? MoodleHistoryRun(
            onProgress: (progress) {
              if (!_disposed &&
                  !request.isCancelled &&
                  identical(_running, request)) {
                ref.read(moodleHistoryProgressProvider.notifier).state =
                    progress;
              }
            },
          )
        : null;
    report?.progress(MoodleHistoryStage.catalogue);
    var deadlinesChanged = false;
    WemustClientException? failure;
    var pauseSaveFailed = false;
    try {
      await settingsService.saveWemustSyncSettings(settings);
      if (_disposed || request.isCancelled) return;
      if (_signOut == null) {
        final result = await request.waitFor(
          ref
              .read(moodleDeadlineSyncServiceProvider)
              .sync(
                settings: settings,
                request: request,
                history: request.history,
                report: report,
              ),
        );
        final summary = result.summary;
        deadlinesChanged = summary.hasChanges;
        if (deadlinesChanged) await _markRemindersPending();
        if (_disposed || request.isCancelled) return;
        final pending = settings.recentNewMoodleDeadlineIds.toSet()
          ..removeAll(result.removedUnreadIds);
        if (!request.history &&
            initialized &&
            result.addedDeadlines.isNotEmpty) {
          final added =
              result.addedDeadlines
                  .where(
                    (d) =>
                        !d.completed && !d.deleted && !pending.contains(d.id),
                  )
                  .toList()
                ..sort((a, b) => a.dueAt.compareTo(b.dueAt));
          if (added.isNotEmpty) {
            pending.addAll(added.map((d) => d.id));
            batch = (
              deadlines: List<Deadline>.unmodifiable(added),
              automatic: !request.manual,
            );
          }
        }
        settings = settings.copyWith(
          moodleLastSummary: summary,
          moodleHistoryDiagnostics:
              report?.snapshot(
                summary.syncedAt,
                summary.partial
                    ? MoodleHistoryOutcome.partial
                    : MoodleHistoryOutcome.complete,
              ) ??
              settings.moodleHistoryDiagnostics,
          moodleLastUpdatedAt: deadlinesChanged
              ? summary.syncedAt
              : settings.moodleLastUpdatedAt,
          moodleKnownActionableIds: result.nextKnownActionableIds,
          moodleKnownCompletedIds: result.nextKnownCompletedIds,
          recentNewMoodleDeadlineIds: pending.toList(),
        );
        await settingsService.saveWemustSyncSettings(settings);
      }
    } catch (error) {
      if (_disposed || request.isCancelled) return;
      failure = error is WemustClientException
          ? error
          : const WemustClientException(
              WemustAuthErrorCode.unexpectedResponse,
              '无法完成 Moodle 截止事项同步。',
            );
      final reason = _pauseReason(failure.code);
      if (report != null) {
        settings = settings.copyWith(
          moodleHistoryDiagnostics: report.snapshot(
            checkedAt,
            MoodleHistoryOutcome.failed,
          ),
        );
      }
      if (reason != null) {
        settings = settings.copyWith(autoUpdatePausedReason: reason);
      }
      if (reason != null || report != null) {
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
          pauseSaveFailed = reason != null;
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
      moodleBatch: failure == null ? batch : null,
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

  Future<void> _markRemindersPending() async {
    if (_reminderRetryPending) return;
    _reminderRetryPending = true;
    try {
      await ref.read(settingsServiceProvider).saveLocalJson(_retryKey, {
        'pending': true,
      });
    } catch (_) {
      // Keep the in-memory retry even if local preferences are unavailable.
    }
  }

  Future<void> _finishSync(
    WemustSyncState result, {
    required bool scheduleChanged,
    bool deadlinesChanged = false,
    MoodleDeadlineBatch? moodleBatch,
  }) async {
    if (_disposed) return;
    var failures = result.reminderFailures;
    final changed = scheduleChanged || deadlinesChanged;
    final settings = ref.read(settingsServiceProvider);
    final request = _running;
    try {
      if (deadlinesChanged) ref.read(deadlinesRefreshProvider.notifier).state++;
      if (changed || _reminderRetryPending || failures > 0) {
        await _markRemindersPending();
        if (_disposed || request?.isCancelled == true) return;
        final refresh = ref
            .read(reminderSettingsProvider.notifier)
            .resyncReminders();
        failures = await (request?.waitFor(refresh) ?? refresh);
        if (failures == 0) {
          await settings.saveLocalJson(_retryKey, {'pending': false});
          _reminderRetryPending = false;
        }
      }
    } catch (_) {
      // The import already committed. Report a refresh failure without
      // exposing platform exceptions or leaving either busy flag set.
      if (failures == 0) failures = 1;
    }
    if (!_disposed && request?.isCancelled != true) {
      state = AsyncData(
        result._copyWith(
          isSyncing: false,
          isMoodleSyncing: false,
          reminderFailures: failures,
          moodleBatch: moodleBatch,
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
    if (identical(next, current.settings)) return;
    await ref.read(settingsServiceProvider).saveWemustSyncSettings(next);
    if (!_disposed) {
      state = AsyncData(current._copyWith(settings: next));
    }
  });

  Future<void> signOut() {
    final pending = _signOut;
    if (pending != null) return pending;
    // Invalidate the operation before closing its sockets. A late transport
    // response must never cache another token or enqueue a local change.
    _running?.cancel();
    _pending?.cancel();
    ref.invalidate(wemustTimetableClientProvider);
    ref.invalidate(moodleDeadlineClientProvider);
    final operation = _operations.run(() async {
      final current = await future;
      if (_disposed) return;
      state = AsyncData(
        current._copyWith(isSyncing: false, isMoodleSyncing: false),
      );
      final settingsService = ref.read(settingsServiceProvider);
      final store = ref.read(wemustCredentialStoreProvider);
      final attendanceCache = ref.read(wemustAttendanceCacheProvider);
      final alerts = ref.read(wemustCheckInAlertsProvider);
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
        lastAutoUpdateInterval: current.settings.lastAutoUpdateInterval,
        wifiOnly: current.settings.wifiOnly,
        hideStudentIdentity: current.settings.hideStudentIdentity,
        moodleSyncEnabled: current.settings.moodleSyncEnabled,
        attendanceMonitoringEnabled:
            current.settings.attendanceMonitoringEnabled,
        backgroundCheckInAlertEnabled:
            current.settings.backgroundCheckInAlertEnabled,
        strongAlertFirstCheckIn: current.settings.strongAlertFirstCheckIn,
        strongAlertSubsequentCheckIn:
            current.settings.strongAlertSubsequentCheckIn,
        shiftMidnightDeadlines: current.settings.shiftMidnightDeadlines,
      );
      if (!_disposed) {
        state = AsyncData(
          WemustSyncState(
            settings: next,
            reminderFailures:
                _reminderRetryPending && current.reminderFailures == 0
                ? 1
                : current.reminderFailures,
          ),
        );
      }
      await Future.wait([
        attendanceCache.clear(),
        alerts.clear(logout: true),
        settingsService.saveWemustSyncSettings(next),
      ]);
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
