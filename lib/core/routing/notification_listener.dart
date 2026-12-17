import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/features/notices/campus_notices_page.dart';
import 'package:orbit/features/grid/week_calendar_utils.dart';
import 'package:orbit/features/deadline/deadline_ui.dart';
import 'package:orbit/features/session/session_detail_sheet.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/notification_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/reminder_scheduler.dart';
import 'package:orbit/services/reminder_id_ranges.dart';
import 'package:orbit/features/reminder/strong_confirmation.dart';
import 'package:orbit/services/tray_service.dart';

class OrbitNotificationListener extends ConsumerStatefulWidget {
  const OrbitNotificationListener({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<OrbitNotificationListener> createState() =>
      _OrbitNotificationListenerState();
}

class _OrbitNotificationListenerState
    extends ConsumerState<OrbitNotificationListener>
    with WidgetsBindingObserver {
  bool _launchPayloadLoaded = false;
  bool _initialPayloadChecked = false;
  Timer? _foregroundResync;
  bool _resyncRunning = false;
  bool _clockPaused = false;
  final _openCheckInSessions = <String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _launchPayloadLoaded = ref.read(pendingNotificationPayloadProvider) != null;
    ReminderScheduler.shared.registerNotificationTapHandler(
      (payload) => ref.read(notificationTapHandlerProvider)(payload),
    );
  }

  @override
  void dispose() {
    _foregroundResync?.cancel();
    ReminderScheduler.shared.registerNotificationTapHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _clockPaused = false;
      ref.read(currentTimeProvider.notifier).syncNow();
      _foregroundResync?.cancel();
      // Let the restored window paint before maintenance and coalesce focus
      // changes. A hidden window does not need minute-by-minute UI rebuilds.
      _foregroundResync = Timer(const Duration(milliseconds: 350), () {
        _foregroundResync = null;
        unawaited(_maybeResyncOnForeground());
      });
    } else {
      _foregroundResync?.cancel();
      if (state == AppLifecycleState.inactive && _clockPaused) {
        _clockPaused = false;
        ref.read(currentTimeProvider.notifier).syncNow();
      }
      if (state == AppLifecycleState.hidden ||
          state == AppLifecycleState.paused ||
          state == AppLifecycleState.detached) {
        _clockPaused = true;
        ref.read(currentTimeProvider.notifier).pauseTicks();
      }
    }
  }

  Future<void> _maybeResyncOnForeground() async {
    if (!mounted ||
        _resyncRunning ||
        !ref.read(foregroundReminderMaintenanceSupportedProvider)) {
      return;
    }
    _resyncRunning = true;
    try {
      final scheduler = ref.read(reminderSchedulerProvider);
      if (!await scheduler.shouldResyncOnForeground() || !mounted) return;
      if (!ref.read(reminderSettingsProvider).hasValue) return;
      await ref.read(reminderSettingsProvider.notifier).resyncReminders();
    } catch (error, stack) {
      debugPrint('Foreground reminder sync failed: $error\n$stack');
    } finally {
      _resyncRunning = false;
    }
  }

  void _scheduleLaunchPayloadLoad() {
    if (_launchPayloadLoaded) {
      return;
    }
    _launchPayloadLoaded = true;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        return;
      }
      try {
        final payload = await ref
            .read(reminderSchedulerProvider)
            .getLaunchNotificationPayload();
        if (payload != null && mounted) {
          ref.read(pendingNotificationPayloadProvider.notifier).state = payload;
        }
      } catch (error, stack) {
        debugPrint('Notification launch payload failed: $error\n$stack');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(reminderSettingsProvider, (previous, next) {
      if (next.hasValue) {
        _scheduleLaunchPayloadLoad();
      }
    });
    if (ref.read(reminderSettingsProvider).hasValue) {
      _scheduleLaunchPayloadLoad();
    }

    ref.listen<String?>(pendingNotificationPayloadProvider, (previous, next) {
      if (next != null) _schedulePayload(next);
    });

    if (!_initialPayloadChecked) {
      _initialPayloadChecked = true;
      final initial = ref.read(pendingNotificationPayloadProvider);
      if (initial != null) _schedulePayload(initial);
    }
    return widget.child;
  }

  void _schedulePayload(String payload) {
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (!mounted) return;
      final pending = ref.read(pendingNotificationPayloadProvider.notifier);
      if (pending.state == payload) pending.state = null;
      unawaited(_handlePayload(context, payload));
    });
    // A tap can arrive while the foreground UI has no frame scheduled.
    binding.ensureVisualUpdate();
  }

  Future<void> _handlePayload(BuildContext context, String payload) async {
    if (payload.startsWith('{')) {
      final data = jsonDecode(payload) as Map<String, dynamic>;
      if (data['action'] == 'strong') {
        if (ref.read(strongConfirmationWindowsProvider)) await showMainWindow();
        if (mounted) await openStrongConfirmation(ref);
        return;
      }
      if (data['action'] == 'ack') {
        await ReminderScheduler.shared.acknowledgeOccurrence(
          ref.read(appDatabaseProvider),
          data['rule'] as String,
          data['session'] as String,
        );
        await ref.read(reminderSettingsProvider.notifier).resyncReminders();
        return;
      }
      if (data['identity'] is String && data['index'] is int) {
        await ref
            .read(appDatabaseProvider)
            .markReminderProcessed(
              data['rule'] as String,
              data['identity'] as String,
              data['index'] as int,
            );
      }
      payload = data['session'] as String;
    }
    // On Windows the window may be hidden in the tray; surface it so tapping a
    // notification has a visible effect instead of silently routing.
    if (Platform.isWindows) {
      await showMainWindow();
    }

    if (!context.mounted) return;
    if (payload == campusNoticesPayload) {
      CampusNoticesPage.show(context);
      return;
    }
    if (payload == newMoodleDeadlinesPayload) {
      openUpcomingDeadlines(context, ref);
      return;
    }
    if (payload == 'wemust_attendance') {
      navigateToAppTab(ref, AppTab.grid, context: context);
      await ref.read(wemustCheckInAlertsProvider).dismiss();
      return;
    }
    if (payload.startsWith('deadline:')) {
      final deadline = await ref
          .read(appDatabaseProvider)
          .getDeadlineById(payload.substring('deadline:'.length));
      if (deadline != null && context.mounted) {
        await showDeadlineDetails(context, deadline);
      }
      return;
    }

    if (payload.startsWith('next_day')) {
      navigateToAppTab(ref, AppTab.upcoming, context: context);
      return;
    }

    final fromCheckInReminder = payload.startsWith('checkin_');
    final sessionId = fromCheckInReminder
        ? payload.substring('checkin_'.length)
        : payload;

    // A tap can also be delivered again while the course is loading or while
    // its return sheet is on screen. Keep one route and one launch per visit.
    if (fromCheckInReminder && !_openCheckInSessions.add(sessionId)) return;
    try {
      await _showSession(context, sessionId, fromCheckInReminder);
    } finally {
      if (fromCheckInReminder) _openCheckInSessions.remove(sessionId);
    }
  }

  Future<void> _showSession(
    BuildContext context,
    String sessionId,
    bool fromCheckInReminder,
  ) async {
    final session = await ref
        .read(scheduleRepositoryProvider)
        .getSessionById(sessionId);
    if (!context.mounted) return;
    if (session == null) {
      navigateToAppTab(ref, AppTab.upcoming, context: context);
      return;
    }

    ref.read(selectedScheduleDateProvider.notifier).state = session.date;
    ref.read(selectedWeekStartProvider.notifier).state = weekStartFor(
      session.date,
    );
    navigateToAppTab(ref, AppTab.grid);

    if (!context.mounted) {
      return;
    }

    await SessionDetailSheet.show(
      context,
      session,
      fromCheckInReminder: fromCheckInReminder,
    );
  }
}
