import 'package:orbit/services/strong_session_service.dart';
import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/services/custom_reminder_planner.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:orbit/core/timezone_utils.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/notification_copy.dart';
import 'package:orbit/models/reminder_alarm_spec.dart';
import 'package:orbit/models/reminder_permission_status.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/reminder_schedule_report.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/services/android_native_reminder_service.dart';
import 'package:orbit/services/reminder_alarm_planner.dart';
import 'package:orbit/services/deadline_reminder_planner.dart';
import 'package:orbit/services/exam_quiet_guard.dart';
import 'package:orbit/services/reminder_id_ranges.dart';
import 'package:orbit/services/windows_notification_worker.dart';

typedef NotificationTapCallback = void Function(String? payload);

class ReminderScheduler {
  ReminderScheduler._()
    : _windows = WindowsNotificationWorker(),
      _now = DateTime.now;

  @visibleForTesting
  ReminderScheduler.forTesting({
    WindowsNotificationWorker? windows,
    DateTime Function()? now,
  }) : _windows = windows ?? WindowsNotificationWorker(),
       _now = now ?? DateTime.now;

  static final ReminderScheduler shared = ReminderScheduler._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  Timer? _strongTestTimer;
  Future<void>? _initializing;
  final WindowsNotificationWorker _windows;
  AppDatabase? database;
  bool _permissionsRequested = false;
  NotificationTapCallback? _notificationTapCallback;
  Future<void> _rescheduleChain = Future.value();
  String? _lastLiveWindowsPayload;
  final DateTime Function() _now;
  final _sinceReschedule = Stopwatch();
  DateTime? _lastSuccessfulRescheduleAt;
  Duration? _lastTimezoneOffset;
  String? _scheduleZone;
  bool _reloadLocalCourses = false;
  bool? _scheduledWithExactPermission;

  static const _foregroundResyncDebounce = Duration(hours: 6);
  static const _channelId = 'orbit_course_reminders';

  ReminderScheduleReport lastScheduleReport = ReminderScheduleReport.empty;

  int get lastScheduleFailureCount => lastScheduleReport.failed;
  int get lastExpectedCount => lastScheduleReport.expected;
  int get lastPendingCount => lastScheduleReport.pending;
  bool get lastScheduleVerificationFailed =>
      lastScheduleReport.verificationFailed;

  Future<void> ensurePluginInitialized() async {
    if (_initialized) return;
    return _initializing ??= _initializePlugin().whenComplete(() {
      _initializing = null;
    });
  }

  Future<void> _initializePlugin() async {
    if (Platform.isWindows) {
      _windows.onNotificationTap = (payload) {
        if (_notificationTapCallback != null) _lastLiveWindowsPayload = payload;
        _notificationTapCallback?.call(payload);
      };
      await _windows.initialize();
      _initialized = true;
      return;
    }
    await configureReminderTimezone();
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      windows: WindowsInitializationSettings(
        appName: 'Orbit',
        appUserModelId: 'com.must.orbit',
        guid: '7f8d9c2a-4b1e-4f6a-9c3d-2e1f0a9b8c7d',
      ),
    );
    await _plugin.initialize(
      settings,
      onDidReceiveNotificationResponse: _onNotificationResponse,
    );
    _initialized = true;
  }

  Future<void> initialize({required NotificationCopy copy}) async {
    await _prepare(copy);
    if (!Platform.isAndroid) return;
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (!_permissionsRequested && android != null) {
      _permissionsRequested = true;
      await _permissionCall(android.requestNotificationsPermission);
      await _permissionCall(android.requestExactAlarmsPermission);
    }
  }

  // A device may lack the settings activity, or reject a request from the
  // background. Still check actual permissions and plan an inexact fallback.
  Future<bool> _permissionCall(Future<bool?> Function() call) async {
    try {
      return await call() ?? false;
    } on PlatformException catch (error) {
      debugPrint('Reminder permission request failed: ${error.code}');
    } on MissingPluginException {
      debugPrint('Reminder permission API unavailable');
    }
    return false;
  }

  Future<void> _prepare(NotificationCopy copy) async {
    await ensurePluginInitialized();
    if (Platform.isAndroid) await _ensureAndroidChannel(copy);
  }

  void registerNotificationTapHandler(NotificationTapCallback? callback) {
    _notificationTapCallback = callback;
    AndroidNativeReminderService.instance.registerNotificationTapHandler(
      callback == null ? null : (payload) => callback(payload),
    );
  }

  Future<String?> getLaunchNotificationPayload() async {
    await ensurePluginInitialized();
    if (Platform.isWindows) {
      final payload = await _windows.launchPayload();
      return payload == _lastLiveWindowsPayload ? null : payload;
    }
    if (Platform.isAndroid) {
      final nativePayload = await AndroidNativeReminderService.instance
          .consumeLaunchPayload();
      if (nativePayload != null) return nativePayload;
    }
    final details = await _plugin.getNotificationAppLaunchDetails();
    if (details?.didNotificationLaunchApp != true) return null;
    return details?.notificationResponse?.payload;
  }

  void markRescheduleSuccess() {
    if (lastScheduleReport.failed > 0 ||
        lastScheduleReport.pending < 0 ||
        lastScheduleReport.isBlocked) {
      return;
    }
    final now = _now();
    _lastSuccessfulRescheduleAt = now;
    _lastTimezoneOffset = now.timeZoneOffset;
    _sinceReschedule
      ..reset()
      ..start();
  }

  Future<String> _deviceZone() async {
    try {
      return await FlutterTimezone.getLocalTimezone();
    } on Exception {
      return _now().timeZoneName;
    }
  }

  Future<bool> shouldResyncOnForeground() async {
    final last = _lastSuccessfulRescheduleAt;
    if (last == null ||
        lastScheduleReport.failed > 0 ||
        lastScheduleReport.pending < 0 ||
        lastScheduleReport.isBlocked) {
      return true;
    }
    final now = _now();
    final elapsed = now.difference(last);
    if (elapsed.isNegative ||
        elapsed >= _foregroundResyncDebounce ||
        (elapsed - _sinceReschedule.elapsed).abs() >
            const Duration(seconds: 5) ||
        last.year != now.year ||
        last.month != now.month ||
        last.day != now.day ||
        _lastTimezoneOffset != now.timeZoneOffset) {
      return true;
    }
    if (_scheduleZone != null && _scheduleZone != await _deviceZone()) {
      return true;
    }
    if (Platform.isAndroid) {
      final permission = await queryPermissionStatus();
      if (!permission.notificationsEnabled ||
          _scheduledWithExactPermission != permission.exactAlarmsEnabled) {
        return true;
      }
      final pending = await _pendingCourseReminderCount();
      return pending != lastScheduleReport.pending;
    }
    return false;
  }

  Future<bool?> queryNotificationAuthorization() async {
    await ensurePluginInitialized();
    return _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.areNotificationsEnabled();
  }

  Future<ReminderPermissionStatus> queryPermissionStatus() async {
    if (Platform.isWindows) {
      try {
        final enabled = await StrongSessionService.windows.invokeMethod<bool>(
          'notificationsEnabled',
        );
        return ReminderPermissionStatus(
          notificationsEnabled: enabled ?? false,
          exactAlarmsEnabled: true,
        );
      } on MissingPluginException {
        return const ReminderPermissionStatus(
          notificationsEnabled: true,
          exactAlarmsEnabled: true,
        );
      } on PlatformException {
        return const ReminderPermissionStatus(
          notificationsEnabled: false,
          exactAlarmsEnabled: true,
        );
      }
    }

    if (!Platform.isAndroid) {
      return const ReminderPermissionStatus(
        notificationsEnabled: true,
        exactAlarmsEnabled: true,
      );
    }
    await ensurePluginInitialized();
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android == null) return ReminderPermissionStatus.unknown;
    return ReminderPermissionStatus(
      notificationsEnabled: await _permissionCall(
        android.areNotificationsEnabled,
      ),
      exactAlarmsEnabled: await _permissionCall(
        android.canScheduleExactNotifications,
      ),
    );
  }

  Future<void> rescheduleAll({
    required List<CourseSession> upcomingSessions,
    required List<CourseSession> allSessions,
    List<Deadline> deadlines = const [],
    required ReminderSettings settings,
    required NotificationCopy copy,
    bool requestPermissions = true,
    List<PeriodTimePlan> periodPlans = const [],
  }) => _enqueueChange(
    () => _rescheduleAllImpl(
      upcomingSessions: upcomingSessions,
      allSessions: allSessions,
      deadlines: deadlines,
      settings: settings,
      copy: copy,
      requestPermissions: requestPermissions,
      periodPlans: periodPlans,
    ),
  );

  // A cancellation must run after any in-flight replacement, even if that
  // replacement fails. Otherwise it can be undone by a late platform reply.
  Future<void> _enqueueChange(Future<void> Function() change) {
    _rescheduleChain = _rescheduleChain
        .catchError((Object error, StackTrace stackTrace) {
          debugPrint('Reschedule chain error: $error');
          debugPrint('$stackTrace');
        })
        .then((_) => change());
    return _rescheduleChain;
  }

  Future<void> _rescheduleAllImpl({
    required List<CourseSession> upcomingSessions,
    required List<CourseSession> allSessions,
    required List<Deadline> deadlines,
    required ReminderSettings settings,
    required NotificationCopy copy,
    required bool requestPermissions,
    required List<PeriodTimePlan> periodPlans,
  }) async {
    // A provider can retain local DateTimes created in the previous zone for
    // the lifetime of the app. Reload their wall times from SQLite after travel.
    final zone = await _deviceZone();
    if (_scheduleZone != null && _scheduleZone != zone) {
      _reloadLocalCourses = true;
    }
    _scheduleZone = zone;
    final db = database;
    if (_reloadLocalCourses && db != null) {
      allSessions = await db.getAllSessions();
      final now = _now();
      upcomingSessions = allSessions
          .where((s) => s.endAt.isAfter(now))
          .toList();
    }
    // Exceptions below must not leave an older plan eligible for the debounce.
    _lastSuccessfulRescheduleAt = null;
    upcomingSessions = upcomingSessions
        .where((s) => !s.archived && s.deletedAt == null)
        .toList();
    allSessions = allSessions
        .where((s) => !s.archived && s.deletedAt == null)
        .toList();
    final examWindows = examQuietWindows(allSessions);
    if (Platform.isAndroid || Platform.isWindows) {
      // Publish even an empty list, before permission prompts or replacing
      // pending jobs. The worker may already be playing an earlier plan.
      final nowMillis = _now().millisecondsSinceEpoch;
      try {
        await StrongSessionService.channel.invokeMethod<void>(
          'strongExamWindows',
          jsonEncode(
            examWindows.where((w) => w.endAtMillis >= nowMillis).toList(),
          ),
        );
      } on MissingPluginException {
        // Platform-independent tests have no native worker.
      }
    }
    if (requestPermissions) {
      await initialize(copy: copy);
    } else {
      await _prepare(copy);
    }
    final pendingCatchUps = <(String, String, int, int)>{};
    if (Platform.isWindows && db != null) {
      final pending = (await _pendingNotificationIds()).toSet();
      for (final row in await db.reminderSchedules()) {
        final id = 3000000 + (row['id'] as int);
        if (row['rule_id'] == '@builtin' || !pending.contains(id)) continue;
        try {
          final spec = ReminderAlarmSpec.fromJson(
            jsonDecode(row['spec'] as String) as Map<String, dynamic>,
          );
          if (spec.catchUp &&
              spec.notificationId == id &&
              spec.originalFireAt != null &&
              spec.sendIndex == row['send_index'] &&
              spec.ruleId == row['rule_id'] &&
              spec.sessionId == row['session_id']) {
            pendingCatchUps.add((
              spec.ruleId!,
              spec.sessionId!,
              spec.sendIndex,
              spec.originalFireAt!.millisecondsSinceEpoch,
            ));
          }
        } catch (error) {
          debugPrint('Skipping invalid catch-up row $id: $error');
        }
      }
    }
    if (Platform.isAndroid || Platform.isWindows) {
      final valid = <String>[
        for (final d in deadlines)
          if (!d.completed && !d.deleted && !d.archived)
            for (final m in d.leadMinutes)
              if (d.usesStrongReminderAt(m) && d.reminderEnabledAt(m))
                '${d.id}:$m:${d.dueAt.subtract(Duration(minutes: m)).millisecondsSinceEpoch}',
      ];
      try {
        await StrongSessionService.channel.invokeMethod<void>(
          'deadlineStrongReconcile',
          jsonEncode(valid),
        );
      } on MissingPluginException {
        /* Test backends. */
      } on PlatformException catch (error) {
        debugPrint('Deadline session reconciliation failed: ${error.code}');
      }
    }

    final now = _now();
    final sessionAliases = db == null
        ? <String, String>{}
        : await db.reminderSessionAliases();
    final seriesMemberships = db == null
        ? <String, List<String>>{}
        : await db.reminderSeriesMemberships();
    final timeMetadata = Platform.isAndroid
        ? reminderTimeMetadata(
            settings: settings,
            sessions: allSessions,
            sessionAliases: sessionAliases,
            plannedAt: now,
          )
        : null;
    final builtins = <ReminderAlarmSpec>[
      ...buildReminderAlarmSpecs(
        upcomingSessions: upcomingSessions,
        allSessions: allSessions,
        pendingGrace: Platform.isAndroid
            ? const Duration(minutes: 15)
            : Duration.zero,
        periodPlans: periodPlans,
        settings: settings,
        now: now,
        copy: copy,
        sessionAliases: sessionAliases,
        seriesMemberships: seriesMemberships,
      ),
      ...buildNextDaySummaryAlarmSpecs(
        allSessions: allSessions,
        settings: settings,
        now: now,
        copy: copy,
        sessionAliases: sessionAliases,
        seriesMemberships: seriesMemberships,
      ),
      if (db != null)
        ...buildDeadlineReminderSpecs(
          strongSettings: settings.strong,
          deadlines: deadlines,
          notificationIds: await db.reserveDeadlineNotificationIds(deadlines),
          // Read the previous plan before pruning. Rebuild a valid missed
          // occurrence from the latest deadline, never from stale JSON.
          missedFireAtMillis: {
            if (Platform.isAndroid)
              for (final row in await db.missedDeadlineSchedules(now))
                if (row['delivery_key'] is String && row['fire_at'] is int)
                  row['delivery_key'] as String: row['fire_at'] as int,
          },
          now: now,
          text: copy.deadlineText,
        ),
    ];
    var custom = <ReminderAlarmSpec>[];
    if (db != null) {
      if (Platform.isWindows) {
        try {
          final delivered =
              await const MethodChannel(
                    'com.must.orbit.orbit/windows_reminders',
                  )
                  .invokeListMethod<int>('deliveredIds')
                  .timeout(const Duration(seconds: 10)) ??
              [];
          for (final row in await db.reminderSchedules()) {
            if (delivered.contains(3000000 + (row['id'] as int))) {
              await db.markReminderProcessed(
                row['rule_id'] as String,
                row['session_id'] as String,
                row['send_index'] as int,
              );
            }
          }
        } catch (error) {
          debugPrint('Notification delivery verification unavailable: $error');
        }
      }
      if (Platform.isAndroid) {
        await AndroidNativeReminderService.instance.configureDatabase(
          db.path,
          copy,
        );
      }
      final deliveryStates = await db.reminderDeliveryStates();
      custom = planCustomReminders(
        sessions: allSessions,
        periodPlans: periodPlans,
        rules: settings.customRules,
        strong: settings.strong,
        now: now,
        states: deliveryStates,
        pendingCatchUps: pendingCatchUps,
        sessionAliases: sessionAliases,
        seriesMemberships: seriesMemberships,
        catchUpLabel: copy.catchUpLabel,
        catchUpNotice: copy.catchUpNotice,
        originalLabel: copy.originalLabel,
        deliveredLabel: copy.deliveredLabel,
        acknowledgeLabel: copy.acknowledgeLabel,
        localeTag: copy.deadlineText.locale.toLanguageTag(),
        stopLabel: copy.stopLabel,
        weekdayNames: copy.weekdayNames,
      );
    }
    // Guard before materialization too: native replenishment can read later
    // custom occurrences directly from the database after a restart.
    final guarded = applyExamQuietGuard([...builtins, ...custom], examWindows);
    final specs = guarded.take(builtins.length).toList();
    if (db != null) {
      final keys = Platform.isWindows
          ? await db.storeWindowsBuiltinSchedules(specs)
          : <String>{};
      final groups = <(String?, String?)>{};
      for (final spec in await db.materializeReminderSchedules(
        guarded.sublist(builtins.length),
        timeMetadata: timeMetadata,
      )) {
        keys.add(customReminderDeliveryKey(spec));
        if (!Platform.isAndroid || groups.add((spec.ruleId, spec.sessionId))) {
          specs.add(spec);
        }
      }
      if (Platform.isAndroid) {
        // The receiver stores a receipt against this exact DDL occurrence.
        keys.addAll(
          await db.storeDeadlineSchedules(
            specs.where((spec) => spec.deadlineId != null).toList(),
          ),
        );
      }
      await db.pruneReminderSchedules(keys);
    }
    specs.sort((a, b) => a.fireAt.compareTo(b.fireAt));
    var truncated = 0;
    if (Platform.isWindows && specs.length > 3000) {
      truncated = specs.length - 3000;
      specs.removeRange(3000, specs.length);
      // Windows keeps only the earliest 3000 alarms. Say so, and report it:
      // silently dropping reminders is what made this look like lost data.
      debugPrint(
        'Windows reminder cap: dropped $truncated of '
        '${specs.length + truncated} alarms',
      );
    }

    var exactAlarmsEnabled = true;
    var notificationsBlocked = false;
    if (Platform.isAndroid) {
      final permission = await queryPermissionStatus();
      exactAlarmsEnabled = permission.exactAlarmsEnabled;
      _scheduledWithExactPermission = exactAlarmsEnabled;
      // Keep the native plan current even while delivery is blocked. Old
      // alarms must not fire after the user re-enables notifications.
      notificationsBlocked =
          !permission.notificationsEnabled && specs.isNotEmpty;
    }

    // Android replaces its records in one native transaction. Cancelling the
    // previous batch first leaves a gap if the process dies or the channel fails.
    if (!Platform.isAndroid || specs.isEmpty) {
      await _cancelScheduledCourseReminders();
    }

    var accepted = 0;
    var expected = specs.length;
    var recovered = 0;
    final queuedCustom = <int>{};
    var failed = 0;
    var usedFallback = false;
    final strongBatch = <int>{};
    if (Platform.isWindows) {
      final strongSpecs = specs.where((s) => s.strong.enabled).toList();
      if (strongSpecs.isNotEmpty) {
        try {
          await StrongSessionService.windows.invokeMethod<String>(
            'scheduleStrongBatch',
            jsonEncode([
              for (final spec in strongSpecs) _windowsStrongPayload(spec),
            ]),
          );
          strongBatch.addAll(strongSpecs.map((s) => s.notificationId));
        } on MissingPluginException {
          /* Injected unit-test backends schedule each spec below. */
        } catch (e) {
          debugPrint(
            'Strong reminder batch failed; retrying individual reminders: $e',
          );
        }
      }
    }
    if (Platform.isAndroid && specs.isNotEmpty) {
      final batch = await AndroidNativeReminderService.instance.scheduleBatch(
        specs,
        copy: copy,
        exactPreferred: exactAlarmsEnabled,
        allowInexactFallback: true,
        restoreOnReboot: true,
        replaceCourseReminders: true,
        timeMetadata: timeMetadata,
      );
      if (batch == null) {
        // A failed channel reply does not tell us whether the native commit
        // happened. Do not mix the two plans one alarm at a time.
        lastScheduleReport = ReminderScheduleReport(
          expected: specs.length,
          scheduled: 0,
          pending: -1,
          failed: specs.length,
        );
        return;
      }
      accepted = batch.scheduled;
      failed = batch.failed;
      usedFallback = batch.usedInexactFallback;
      queuedCustom.addAll(batch.scheduledNotificationIds);
      // An optional recovery candidate is ignored if its previous alarm was
      // already delivered, cancelled or never scheduled.
      final candidates = specs
          .where((s) => isPendingCourseCandidate(s, now))
          .toList();
      expected -= (expected - accepted - failed).clamp(0, candidates.length);
      recovered = candidates
          .where((s) => queuedCustom.contains(s.notificationId))
          .length;
    } else {
      for (final spec in specs) {
        final attempt = strongBatch.contains(spec.notificationId)
            ? const _ScheduleAttempt(scheduled: true)
            : await _scheduleSpec(
                spec,
                copy,
                exactAlarmsEnabled: exactAlarmsEnabled,
              );
        if (attempt.scheduled) {
          accepted++;
          queuedCustom.add(spec.notificationId);
          if (Platform.isWindows &&
              spec.catchUp &&
              spec.ruleId != null &&
              db != null) {
            await db.markCatchUpQueued(
              spec.ruleId!,
              spec.sessionId!,
              spec.sendIndex,
            );
          }
        } else {
          failed++;
        }
        usedFallback = usedFallback || attempt.usedInexactFallback;
      }
    }

    if (db != null) await db.markQueuedReminders(queuedCustom);
    if (notificationsBlocked && expected > 0) {
      lastScheduleReport = ReminderScheduleReport(
        expected: expected,
        scheduled: 0,
        pending: -1,
        failed: expected,
        blockReason: ReminderScheduleBlockReason.notificationsDenied,
      );
      return;
    }
    final pending = await _pendingCourseReminderCount();
    if (pending >= 0 && recovered > 0) {
      // A recovered alarm can fire before the verification query completes.
      expected -= (accepted - pending).clamp(0, recovered);
    }
    final verifiedScheduled = pending >= 0 ? pending : accepted;
    final missing = expected - verifiedScheduled;
    final verifiedFailed = pending >= 0 && missing > failed ? missing : failed;
    lastScheduleReport = ReminderScheduleReport(
      expected: expected,
      scheduled: verifiedScheduled,
      pending: pending,
      failed: verifiedFailed,
      usedInexactFallback: usedFallback,
      truncated: truncated,
    );
  }

  Future<ReminderTestResult> testStrongReminder({
    required String title,
    required String body,
    required NotificationCopy copy,
    required StrongReminderSettings strong,
    bool background = false,
  }) async {
    try {
      await _prepare(copy);
      final permission = await queryPermissionStatus();
      if (!permission.notificationsEnabled && !Platform.isWindows) {
        return const ReminderTestResult.failure(
          ReminderTestFailure.notificationsDenied,
        );
      }
      if (Platform.isWindows &&
          !permission.notificationsEnabled &&
          !strong.soundEnabled) {
        return const ReminderTestResult.failure(
          ReminderTestFailure.notificationsDenied,
        );
      }
      if (background && Platform.isAndroid && !permission.exactAlarmsEnabled) {
        return const ReminderTestResult.failure(
          ReminderTestFailure.exactAlarmsDenied,
        );
      }
      await stopStrongTests();
      final delay = background
          ? const Duration(minutes: 1)
          : const Duration(seconds: 1);
      final at = DateTime.now().add(delay);
      final id = background
          ? backgroundStrongTestNotificationId
          : strongTestNotificationId;
      final spec = ReminderAlarmSpec(
        alarmId: id,
        notificationId: id,
        title: title,
        body: body,
        payload: 'test_strong_reminder',
        fireAt: at,
        strong: strong.copyWith(enabled: true),
        localeTag: copy.deadlineText.locale.toLanguageTag(),
        stopLabel: copy.stopLabel,
      );
      final bool accepted;
      if (Platform.isAndroid && !background) {
        accepted = await AndroidNativeReminderService.instance.showStrongTest(
          spec,
          copy,
        );
      } else {
        accepted = (await _scheduleSpec(
          spec,
          copy,
          exactAlarmsEnabled: permission.exactAlarmsEnabled,
          allowInexactFallback: !background,
          rescheduleOnReboot: false,
        )).scheduled;
      }
      if (!accepted) {
        return const ReminderTestResult.failure(
          ReminderTestFailure.schedulingFailed,
        );
      }
      if (Platform.isWindows && !background) {
        try {
          final key = '${spec.alarmId}:${spec.fireAt.millisecondsSinceEpoch}';
          final timer = Stopwatch()..start();
          while (timer.elapsed < const Duration(seconds: 8)) {
            final raw = await StrongSessionService.windows.invokeMethod<String>(
              'strongDiagnostics',
            );
            if (raw == null) {
              throw MissingPluginException('No native diagnostics');
            }
            final status = Map<String, dynamic>.from(jsonDecode(raw) as Map);
            final receipt =
                (status['instances'] as Map?)?[key] as Map? ?? status;
            final toast = receipt['toast'] as Map?;
            final audio = receipt['audio'] as Map?;
            final triggered = (receipt['trigger'] as Map?)?['key'] == key;
            final sounded =
                !strong.soundEnabled ||
                (audio?['key'] == key && audio?['ok'] == true);
            if (triggered &&
                sounded &&
                (toast?['key'] == key && toast?['ok'] == true ||
                    !permission.notificationsEnabled)) {
              return ReminderTestResult.success();
            }
            await Future<void>.delayed(const Duration(milliseconds: 150));
          }
          return const ReminderTestResult.failure(
            ReminderTestFailure.schedulingFailed,
          );
        } on MissingPluginException {
          /* Mock notification backends have no native worker. */
        }
      }
      return ReminderTestResult.success(fireAt: background ? at : null);
    } catch (error) {
      debugPrint('Strong reminder test failed: $error');
      return const ReminderTestResult.failure(
        ReminderTestFailure.schedulingFailed,
      );
    }
  }

  Future<void> stopStrongTests() async {
    _strongTestTimer?.cancel();
    _strongTestTimer = null;
    if (Platform.isWindows) {
      try {
        await StrongSessionService.windows.invokeMethod<String>(
          'stopStrongTests',
        );
      } on MissingPluginException {
        /* Mock backend. */
      }
    }
    await ensurePluginInitialized();
    for (final id in [
      strongTestNotificationId,
      backgroundStrongTestNotificationId,
    ]) {
      await _cancelNotification(id);
      await AndroidNativeReminderService.instance.cancel(id);
    }
    await AndroidNativeReminderService.instance.stopStrongTests();
  }

  /// One ordinary notification per automatic Moodle batch. Keep the same ID
  /// so an unattended device never accumulates a notification per assignment.
  Future<void> showNewMoodleDeadlines({
    required String title,
    required String body,
    required String channelName,
  }) => _showUpdate(
    id: newMoodleDeadlinesNotificationId,
    payload: newMoodleDeadlinesPayload,
    channel: 'orbit_moodle_updates',
    channelName: channelName,
    title: title,
    body: body,
  );

  Future<bool> requestNoticePermission() async {
    if (!Platform.isAndroid) {
      return (await queryPermissionStatus()).notificationsEnabled;
    }
    await ensurePluginInitialized();
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    return android != null &&
        await _permissionCall(android.requestNotificationsPermission);
  }

  Future<void> showCampusNotices({
    required String title,
    required String body,
  }) => _showUpdate(
    id: campusNoticesNotificationId,
    payload: campusNoticesPayload,
    channel: 'orbit_campus_notices',
    channelName: title,
    title: title,
    body: body,
  );

  Future<void> _showUpdate({
    required int id,
    required String payload,
    required String channel,
    required String channelName,
    required String title,
    required String body,
  }) async {
    await ensurePluginInitialized();
    if (Platform.isWindows) {
      await _windows.show(id, title, body, payload);
    } else if (Platform.isAndroid) {
      await _plugin.show(
        id,
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            channel,
            channelName,
            importance: Importance.defaultImportance,
            priority: Priority.defaultPriority,
            visibility: NotificationVisibility.private,
          ),
        ),
        payload: payload,
      );
    }
  }

  Future<void> dismissCampusNotices() =>
      _dismissUpdate(campusNoticesNotificationId);

  Future<void> dismissNewMoodleDeadlines() =>
      _dismissUpdate(newMoodleDeadlinesNotificationId);

  Future<void> _dismissUpdate(int id) async {
    await ensurePluginInitialized();
    if (Platform.isWindows) {
      await _windows.cancel(id);
    } else if (Platform.isAndroid) {
      await _plugin.cancel(id);
    }
  }

  Future<ReminderTestResult> showImmediateTest({
    required String title,
    required String body,
    required NotificationCopy copy,
  }) async {
    await _prepare(copy);
    await _cancelNotification(backgroundTestNotificationId);
    await AndroidNativeReminderService.instance.cancel(
      backgroundTestNotificationId,
    );
    final permission = await queryPermissionStatus();
    if (!permission.notificationsEnabled) {
      return const ReminderTestResult.failure(
        ReminderTestFailure.notificationsDenied,
      );
    }
    try {
      await _cancelNotification(immediateTestNotificationId);
      if (Platform.isWindows) {
        await _windows.show(
          immediateTestNotificationId,
          title,
          body,
          'test_immediate_reminder',
        );
      } else {
        await _plugin.show(
          immediateTestNotificationId,
          title,
          body,
          _notificationDetails(copy),
          payload: 'test_immediate_reminder',
        );
      }
      return const ReminderTestResult.success();
    } catch (error, stackTrace) {
      debugPrint('Immediate reminder test failed: $error');
      debugPrint('$stackTrace');
      return const ReminderTestResult.failure(
        ReminderTestFailure.schedulingFailed,
      );
    }
  }

  Future<ReminderTestResult> scheduleBackgroundTest({
    required String title,
    required String body,
    required NotificationCopy copy,
  }) async {
    await _prepare(copy);
    final permission = await queryPermissionStatus();
    if (!permission.notificationsEnabled) {
      return const ReminderTestResult.failure(
        ReminderTestFailure.notificationsDenied,
      );
    }
    if (!permission.exactAlarmsEnabled) {
      return const ReminderTestResult.failure(
        ReminderTestFailure.exactAlarmsDenied,
      );
    }

    final fireAt = DateTime.now().add(const Duration(minutes: 1));
    final attempt = await _scheduleSpec(
      ReminderAlarmSpec(
        alarmId: backgroundTestNotificationId,
        notificationId: backgroundTestNotificationId,
        title: title,
        body: body,
        payload: 'test_background_reminder',
        fireAt: fireAt,
      ),
      copy,
      allowInexactFallback: false,
      exactAlarmsEnabled: true,
      rescheduleOnReboot: false,
    );
    if (!attempt.scheduled) {
      return const ReminderTestResult.failure(
        ReminderTestFailure.schedulingFailed,
      );
    }
    final queued = await AndroidNativeReminderService.instance.contains(
      backgroundTestNotificationId,
    );
    return queued
        ? ReminderTestResult.success(fireAt: fireAt)
        : const ReminderTestResult.failure(
            ReminderTestFailure.schedulingFailed,
          );
  }

  Future<void> acknowledgeOccurrence(
    AppDatabase db,
    String ruleId,
    String sessionId,
  ) async {
    // Record the acknowledgement immediately so the receiver sees it while
    // the scheduler is still replacing alarms. Serialize only the IPC.
    final ids = await db.acknowledgeReminderAndGetAlarmIds(ruleId, sessionId);
    if (ids.isEmpty) return;
    await _enqueueChange(() async {
      await ensurePluginInitialized();
      for (final id in ids) {
        if (Platform.isAndroid) {
          await AndroidNativeReminderService.instance.cancel(id);
        }
        await _cancelNotification(id);
      }
    });
  }

  Future<void> cancelScheduledCourseReminders() => _enqueueChange(() async {
    // A maintenance restore must not rebuild explicitly cancelled custom
    // alarms from the ledger. Keep delivery/acknowledgement history.
    await database?.pruneReminderSchedules(const {});
    await _cancelScheduledCourseReminders();
  });

  Future<void> _cancelScheduledCourseReminders() async {
    await ensurePluginInitialized();
    if (Platform.isWindows) {
      try {
        await StrongSessionService.windows.invokeMethod<String>(
          'cancelStrongScheduled',
        );
      } on MissingPluginException {
        /* Mock backend. */
      }
    }
    if (Platform.isAndroid) {
      await AndroidNativeReminderService.instance.cancelCourseReminders();
    }
    try {
      final pending = await _pendingNotificationIds();
      for (final id in pending) {
        if (isCourseReminderNotificationId(id)) {
          await _cancelNotification(id);
        }
      }
    } catch (error) {
      debugPrint('Failed to cancel scheduled course reminders: $error');
      // A failed Windows query must not trigger thousands of synchronous RPCs
      // or replace reminders while their previous IDs are unknown.
      if (Platform.isWindows) rethrow;
      for (
        var id = nextDaySummaryAlarmBase;
        id < nextDaySummaryAlarmLimit;
        id++
      ) {
        await _cancelNotification(id);
      }
    }
  }

  Future<void> cancelAllReminders() => cancelScheduledCourseReminders();

  Future<void> _cancelNotification(int id) async {
    if (Platform.isWindows) {
      try {
        await StrongSessionService.windows.invokeMethod<String>(
          'strongCancel',
          '$id',
        );
      } on MissingPluginException {
        /* Mock backend. */
      }
      await _windows.cancel(id);
    } else {
      await _plugin.cancel(id);
    }
  }

  Future<List<int>> _pendingNotificationIds() async {
    if (!Platform.isWindows) {
      return (await _plugin.pendingNotificationRequests())
          .map((n) => n.id)
          .toList();
    }
    final ids = await _windows.pendingIds();
    try {
      final raw = await StrongSessionService.windows.invokeMethod<String>(
        'strongPendingIds',
      );
      if (raw != null) ids.addAll((jsonDecode(raw) as List).cast<int>());
    } on MissingPluginException {
      /* Mock backend. */
    }
    return ids.toSet().toList();
  }

  Map<String, dynamic> _windowsStrongPayload(ReminderAlarmSpec spec) => {
    ...spec.toJson(),
    'fireAtMillis': spec.fireAt.millisecondsSinceEpoch,
    'key': '${spec.alarmId}:${spec.fireAt.millisecondsSinceEpoch}',
    'xml': windowsReminderXml(spec),
    'normalXml': windowsReminderXml(spec.asOrdinary()),
  };

  Future<_ScheduleAttempt> _scheduleSpec(
    ReminderAlarmSpec spec,
    NotificationCopy copy, {
    bool allowInexactFallback = true,
    bool exactAlarmsEnabled = true,
    bool rescheduleOnReboot = true,
  }) async {
    if (Platform.isAndroid) {
      final result = await AndroidNativeReminderService.instance.schedule(
        spec,
        copy: copy,
        exactPreferred: exactAlarmsEnabled,
        allowInexactFallback: allowInexactFallback,
        restoreOnReboot: rescheduleOnReboot,
      );
      return _ScheduleAttempt(
        scheduled: result.scheduled,
        usedInexactFallback: result.usedInexactFallback,
      );
    }

    try {
      if (Platform.isWindows) {
        if (spec.strong.enabled) {
          try {
            await StrongSessionService.windows.invokeMethod<String>(
              'scheduleStrong',
              jsonEncode(_windowsStrongPayload(spec)),
            );
            return const _ScheduleAttempt(scheduled: true);
          } on MissingPluginException {
            /* Unit-test backends use the worker below. */
          }
        }
        await _windows.schedule(spec);
        return const _ScheduleAttempt(scheduled: true);
      }
      await _plugin.zonedSchedule(
        spec.notificationId,
        spec.title,
        spec.body,
        reminderAtToTzDateTime(spec.fireAt),
        _notificationDetails(copy, bigText: spec.bigText),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        payload: spec.payload,
      );
      return const _ScheduleAttempt(scheduled: true);
    } catch (error, stackTrace) {
      debugPrint('Reminder schedule failed: $error');
      debugPrint('$stackTrace');
      return const _ScheduleAttempt(scheduled: false);
    }
  }

  Future<int> _pendingCourseReminderCount() async {
    try {
      if (Platform.isAndroid) {
        return await AndroidNativeReminderService.instance
            .pendingCourseReminderCount();
      }
      final pending = await _pendingNotificationIds();
      return pending.where(isCourseReminderNotificationId).length;
    } catch (error) {
      debugPrint('Failed to query pending notifications: $error');
      return -1;
    }
  }

  NotificationDetails _notificationDetails(
    NotificationCopy copy, {
    String? bigText,
  }) {
    return NotificationDetails(
      android: AndroidNotificationDetails(
        _channelId,
        copy.channelName,
        channelDescription: copy.channelDescription,
        importance: Importance.max,
        priority: Priority.max,
        category: AndroidNotificationCategory.alarm,
        visibility: NotificationVisibility.public,
        styleInformation: bigText == null
            ? null
            : BigTextStyleInformation(bigText),
      ),
      windows: const WindowsNotificationDetails(),
    );
  }

  Future<void> _ensureAndroidChannel(NotificationCopy copy) async {
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    await android?.createNotificationChannel(
      AndroidNotificationChannel(
        _channelId,
        copy.channelName,
        description: copy.channelDescription,
        importance: Importance.max,
      ),
    );
  }

  void _onNotificationResponse(NotificationResponse response) {
    _notificationTapCallback?.call(response.payload);
  }
}

class _ScheduleAttempt {
  const _ScheduleAttempt({
    required this.scheduled,
    this.usedInexactFallback = false,
  });

  final bool scheduled;
  final bool usedInexactFallback;
}
