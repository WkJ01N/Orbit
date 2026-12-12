import 'dart:io';

import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/models/notification_copy.dart';
import 'package:orbit/models/reminder_permission_status.dart';
import 'package:orbit/services/android_native_reminder_service.dart';
import 'package:orbit/services/reminder_scheduler.dart';
import 'package:orbit/services/settings_service.dart';

const _androidPackageName = 'com.must.orbit.orbit';
const _batteryChannel = MethodChannel('com.must.orbit.orbit/battery');

class AndroidReminderGuard {
  AndroidReminderGuard._();

  static final AndroidReminderGuard instance = AndroidReminderGuard._();

  final ReminderScheduler _scheduler = ReminderScheduler.shared;
  final SettingsService _settingsService = SettingsService();
  // main() awaits the guard before runApp. A missing channel or a rejected
  // maintenance alarm must not prevent the user from opening the app.
  Future<void> _runGuardAction(Future<void> Function() action) async {
    if (!Platform.isAndroid) return;
    try {
      await action();
    } on PlatformException catch (error) {
      debugPrint('Android reminder guard unavailable: ${error.code}');
    } on MissingPluginException {
      debugPrint('Android reminder guard channel unavailable');
    }
  }

  Future<void> initialize() =>
      _runGuardAction(AndroidNativeReminderService.instance.initialize);

  // The native bridge already initializes on demand and retries failed starts.
  Future<void> scheduleMaintenanceAlarm() => _runGuardAction(
    AndroidNativeReminderService.instance.ensureMaintenanceAlarm,
  );

  Future<void> ensureReminderPermissions() async {
    if (!Platform.isAndroid) {
      return;
    }
    final locale = await _settingsService.loadLocale();
    final copy = NotificationCopy.fromL10n(lookupL10n(locale));
    await _scheduler.initialize(copy: copy);
    await scheduleMaintenanceAlarm();
  }

  Future<ReminderPermissionStatus> queryPermissionStatus() {
    return _scheduler.queryPermissionStatus();
  }

  Future<void> openNotificationSettings() async {
    if (!Platform.isAndroid) {
      return;
    }

    final status = await queryPermissionStatus();
    if (status.notificationsEnabled && !status.exactAlarmsEnabled) {
      try {
        final exactAlarmIntent = AndroidIntent(
          action: 'android.settings.REQUEST_SCHEDULE_EXACT_ALARM',
          data: 'package:$_androidPackageName',
        );
        await exactAlarmIntent.launch();
        return;
      } catch (_) {
        // Fall through to general notification settings.
      }
    }

    await openAppNotificationSettings();
  }

  Future<void> openAppNotificationSettings() async {
    if (!Platform.isAndroid) return;
    final intent = AndroidIntent(
      action: 'android.settings.APP_NOTIFICATION_SETTINGS',
      arguments: {'android.provider.extra.APP_PACKAGE': _androidPackageName},
    );
    try {
      await intent.launch();
    } catch (_) {
      await openAppBatterySettings();
    }
  }

  Future<bool> isIgnoringBatteryOptimizations() async {
    if (!Platform.isAndroid) {
      return false;
    }
    try {
      final result = await _batteryChannel.invokeMethod<bool>(
        'isIgnoringBatteryOptimizations',
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> requestIgnoreBatteryOptimizations() async {
    if (!Platform.isAndroid) {
      return;
    }

    try {
      final intent = AndroidIntent(
        action: 'android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS',
        data: 'package:$_androidPackageName',
      );
      await intent.launch();
    } catch (_) {
      final fallback = AndroidIntent(
        action: 'android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS',
      );
      try {
        await fallback.launch();
      } on Exception {
        await openAppBatterySettings();
      }
    }
  }

  Future<void> openAppBatterySettings() async {
    if (!Platform.isAndroid) {
      return;
    }

    final intent = AndroidIntent(
      action: 'android.settings.APPLICATION_DETAILS_SETTINGS',
      data: 'package:$_androidPackageName',
    );
    await _runGuardAction(intent.launch);
  }
}
