import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/services/windows_reminder_maintenance.dart';
import 'package:orbit/services/android_native_reminder_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:orbit/models/notification_copy.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/models/reminder_schedule_report.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/services/reminder_scheduler.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/providers/launch_providers.dart';

export 'course_color_providers.dart'
    show
        CourseColorOverridesNotifier,
        CourseIconOverridesNotifier,
        courseColorOverridesProvider,
        courseIconOverridesProvider;

final reminderSchedulerProvider = Provider<ReminderScheduler>(
  (ref) => ReminderScheduler.shared,
);

final settingsServiceProvider = Provider<SettingsService>(
  (ref) => SettingsService(),
);

final localeProvider = NotifierProvider<LocaleNotifier, Locale>(
  LocaleNotifier.new,
);

final themeColorProvider = NotifierProvider<ThemeColorNotifier, Color>(
  ThemeColorNotifier.new,
);

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

final themeStyleProvider = NotifierProvider<ThemeStyleNotifier, AppThemeStyle>(
  ThemeStyleNotifier.new,
);

final colorSchemeProvider =
    NotifierProvider<ColorSchemeNotifier, AppColorScheme>(
      ColorSchemeNotifier.new,
    );

final multicolorSettingsProvider =
    NotifierProvider<MulticolorSettingsNotifier, MulticolorSettings>(
      MulticolorSettingsNotifier.new,
    );

class MulticolorSettingsNotifier extends Notifier<MulticolorSettings> {
  int _generation = 0;
  Future<void> _saves = Future.value();
  @override
  MulticolorSettings build() {
    final generation = ++_generation;
    ref.onDispose(() => _generation++);
    ref.read(settingsServiceProvider).loadMulticolorSettings().then((value) {
      if (generation == _generation) state = value;
    });
    return ref.read(launchSnapshotProvider)?.multicolor ??
        const MulticolorSettings();
  }

  Future<void> setValue(MulticolorSettings value) {
    _generation++;
    state = value;
    final service = ref.read(settingsServiceProvider);
    return _saves = _saves
        .catchError((Object _) {})
        .then((_) => service.saveMulticolorSettings(value));
  }
}

class ColorSchemeNotifier extends Notifier<AppColorScheme> {
  int _generation = 0;
  Future<void> _saves = Future.value();
  @override
  AppColorScheme build() {
    final generation = ++_generation;
    ref.read(settingsServiceProvider).loadColorScheme().then((saved) {
      if (generation == _generation) state = saved;
    });
    ref.onDispose(() => _generation++);
    return AppColorScheme.original;
  }

  Future<void> setScheme(AppColorScheme scheme) {
    _generation++;
    state = scheme;
    return _saves = _saves
        .catchError((Object _) {})
        .then((_) => ref.read(settingsServiceProvider).saveColorScheme(scheme));
  }
}

class ThemeColorNotifier extends Notifier<Color> {
  int _loadGeneration = 0;
  Future<void> _saves = Future.value();

  @override
  Color build() {
    _loadSavedColor();
    return ref.read(launchSnapshotProvider)?.color ?? kDefaultThemeColor;
  }

  Future<void> _loadSavedColor() async {
    final generation = ++_loadGeneration;
    final saved = await ref.read(settingsServiceProvider).loadThemeColor();
    if (generation != _loadGeneration) {
      return;
    }
    state = saved;
  }

  Future<void> setColor(Color color) {
    _loadGeneration++;
    state = color;
    final service = ref.read(settingsServiceProvider);
    return _saves = _saves
        .catchError((Object _) {})
        .then((_) => service.saveThemeColor(color));
  }
}

class ThemeModeNotifier extends Notifier<ThemeMode> {
  int _loadGeneration = 0;
  Future<void> _saves = Future.value();

  @override
  ThemeMode build() {
    ref.onDispose(() => _loadGeneration++);
    _loadSavedMode();
    return ref.read(launchSnapshotProvider)?.mode ?? ThemeMode.system;
  }

  Future<void> _loadSavedMode() async {
    final generation = ++_loadGeneration;
    final saved = await ref.read(settingsServiceProvider).loadThemeMode();
    if (generation != _loadGeneration) {
      return;
    }
    state = saved;
  }

  Future<void> setThemeMode(ThemeMode mode) {
    _loadGeneration++;
    state = mode;
    final service = ref.read(settingsServiceProvider);
    return _saves = _saves
        .catchError((Object _) {})
        .then((_) => service.saveThemeMode(mode));
  }
}

class ThemeStyleNotifier extends Notifier<AppThemeStyle> {
  int _loadGeneration = 0;
  Future<void> _saves = Future.value();

  @override
  AppThemeStyle build() {
    ref.onDispose(() => _loadGeneration++);
    _loadSavedStyle();
    return ref.read(launchSnapshotProvider)?.style ?? AppThemeStyle.standard;
  }

  Future<void> _loadSavedStyle() async {
    final generation = ++_loadGeneration;
    final saved = await ref.read(settingsServiceProvider).loadThemeStyle();
    if (generation == _loadGeneration) {
      state = saved;
    }
  }

  Future<void> setStyle(AppThemeStyle style) {
    _loadGeneration++;
    state = style;
    final service = ref.read(settingsServiceProvider);
    return _saves = _saves
        .catchError((Object _) {})
        .then((_) => service.saveThemeStyle(style));
  }
}

class LocaleNotifier extends Notifier<Locale> {
  int _loadGeneration = 0;

  @override
  Locale build() {
    _loadSavedLocale();
    return ref.read(launchSnapshotProvider)?.locale ?? defaultLocale;
  }

  Future<void> _loadSavedLocale() async {
    final generation = ++_loadGeneration;
    final saved = await ref.read(settingsServiceProvider).loadLocale();
    if (generation != _loadGeneration) {
      return;
    }
    state = saved;
  }

  Future<void> setLocale(Locale locale) async {
    await ref.read(settingsServiceProvider).saveLocale(locale);
    state = locale;
  }
}

NotificationCopy notificationCopyFor(Locale locale) {
  return NotificationCopy.fromL10n(lookupL10n(locale));
}

final reminderSettingsProvider =
    AsyncNotifierProvider<ReminderSettingsNotifier, ReminderSettings>(
      ReminderSettingsNotifier.new,
    );

/// Presentation reads persisted settings without starting platform maintenance.
final reminderConfigurationRevisionProvider = StateProvider<int>((ref) => 0);
final effectiveReminderSettingsProvider = FutureProvider<ReminderSettings>((
  ref,
) async {
  ref.watch(reminderConfigurationRevisionProvider);
  return ref.read(settingsServiceProvider).load();
});

final lastRescheduleErrorProvider = StateProvider<String?>((ref) => null);

/// Number of reminders the OS reports as actually queued after the last
/// reschedule (-1 when verification is unavailable, e.g. on Windows).
final lastScheduledCountProvider = StateProvider<int>((ref) => -1);

final lastReminderScheduleReportProvider =
    StateProvider<ReminderScheduleReport>(
      (ref) => ReminderScheduleReport.empty,
    );

class ReminderSettingsNotifier extends AsyncNotifier<ReminderSettings> {
  Timer? _deferredResync;
  bool _disposed = false;
  int _saveGeneration = 0;
  int _rescheduleGeneration = 0;
  ReminderSettings? _lastSaved;
  ReminderSettings? _latestSelection;
  Future<void> _saveQueue = Future.value();

  @override
  Future<ReminderSettings> build() async {
    _disposed = false;
    final generation = ++_saveGeneration;
    final initialSchedule = _rescheduleGeneration;
    if (Platform.isWindows) {
      WindowsReminderMaintenance.onStatus = (error) {
        if (!_disposed) {
          ref.read(lastRescheduleErrorProvider.notifier).state = error;
        }
      };
    }
    ref.onDispose(() {
      _disposed = true;
      _saveGeneration++;
      _rescheduleGeneration++;
      _deferredResync?.cancel();
    });
    final service = ref.read(settingsServiceProvider);
    await _saveQueue;
    final settings = await service.load();
    if (_disposed || generation != _saveGeneration) {
      return _latestSelection ?? settings;
    }
    _latestSelection = _lastSaved = settings;
    ref.read(reminderConfigurationRevisionProvider.notifier).state++;
    // An explicit resync can already be waiting for this initial load.
    if (initialSchedule != _rescheduleGeneration) return settings;
    if (Platform.isAndroid) {
      await _rescheduleReminders(settings: settings);
    } else if (Platform.isWindows) {
      // Preferences can render immediately; OS scheduling is maintenance work.
      scheduleResync();
    }
    return _latestSelection ?? settings;
  }

  void _select(ReminderSettings settings) {
    _latestSelection = settings;
    state = AsyncData(settings);
  }

  Future<int> _saveAndReschedule(
    ReminderSettings Function(ReminderSettings) edit,
  ) async {
    _lastSaved ??= state.valueOrNull ?? await future;
    if (_disposed) return 1;
    final before = _latestSelection ?? _lastSaved!;
    final preview = edit(before);
    final generation = ++_saveGeneration;
    _select(preview);
    final service = ref.read(settingsServiceProvider);
    final write = _saveQueue.then((_) async {
      // An earlier optimistic edit may have failed while this one waited.
      try {
        final updated = identical(before, _lastSaved)
            ? preview
            : edit(_lastSaved!);
        if (!_disposed && generation == _saveGeneration && updated != preview) {
          _select(updated);
        }
        await service.save(updated);
        _lastSaved = updated;
      } catch (_) {
        if (!_disposed && generation == _saveGeneration) _select(_lastSaved!);
        // SharedPreferences updates its in-memory cache before writing to disk.
        // A subsequent reload or backup must not pick up the rejected value.
        try {
          await SharedPreferences.getInstance()
              .then((prefs) => prefs.reload())
              .timeout(const Duration(seconds: 3));
        } catch (_) {
          debugPrint('Reminder preferences reload failed');
        }
        rethrow;
      }
    });
    _saveQueue = write.catchError((Object _) {});
    await write;
    if (_disposed) return 1;
    _deferredResync?.cancel();
    ref.read(reminderConfigurationRevisionProvider.notifier).state++;
    return _rescheduleReminders(settings: _lastSaved);
  }

  /// Pass the original rules when retrying a change or editing a subset.
  Future<int> setCustomRules(
    List<CustomReminderRule> rules, {
    List<CustomReminderRule>? previousRules,
  }) {
    final baseline =
        previousRules ?? state.valueOrNull?.customRules ?? const [];
    final previous = {for (final rule in baseline) rule.id: rule};
    final now = DateTime.now();
    final next = {
      for (final rule in rules)
        rule.id: rule.enabled && previous[rule.id]?.enabled != true
            ? rule.copyWith(activeFrom: now)
            : rule,
    };
    final deleted = previous.keys.toSet().difference(next.keys.toSet());
    CustomReminderRule apply(CustomReminderRule saved) {
      final old = previous[saved.id];
      final changed = next[saved.id];
      if (old == null || changed == null || old == changed) return saved;
      if (old == saved) return changed;
      // A queued rename, for example, must not also repeat a rejected toggle.
      final original = old.toJson();
      final delta = changed.toJson()
        ..removeWhere(
          (key, value) => jsonEncode(value) == jsonEncode(original[key]),
        );
      return CustomReminderRule.fromJson({...saved.toJson(), ...delta});
    }

    return _saveAndReschedule((current) {
      final ids = current.customRules.map((rule) => rule.id).toSet();
      return current.copyWith(
        customRules: [
          for (final rule in current.customRules)
            if (!deleted.contains(rule.id)) apply(rule),
          for (final rule in next.values)
            if (!previous.containsKey(rule.id) && !ids.contains(rule.id)) rule,
        ],
      );
    });
  }

  Future<int> setStrong(StrongReminderSettings strong) async {
    await ref.read(settingsServiceProvider).saveLocalJson(
      'sync_sound_reselect',
      {'required': false},
    );
    return _saveAndReschedule((current) => current.copyWith(strong: strong));
  }

  Future<int> updateLeadMinutes(int minutes) async {
    return _saveAndReschedule(
      (current) => current.copyWith(leadMinutes: minutes),
    );
  }

  Future<int> setEnabled(bool enabled) async {
    return _saveAndReschedule((current) => current.copyWith(enabled: enabled));
  }

  Future<int> setNextDaySummaryEnabled(bool enabled) async {
    return _saveAndReschedule(
      (current) => current.copyWith(nextDaySummaryEnabled: enabled),
    );
  }

  Future<int> setNextDaySummaryTime(TimeOfDay time) async {
    return _saveAndReschedule(
      (current) => current.copyWith(
        nextDaySummaryHour: time.hour,
        nextDaySummaryMinute: time.minute,
      ),
    );
  }

  Future<int> setNextDayRemindWhenNoClass(bool enabled) async {
    return _saveAndReschedule(
      (current) => current.copyWith(nextDayRemindWhenNoClass: enabled),
    );
  }

  Future<int> updateNextDayTemplates({
    String? withClassTitle,
    String? withClassBody,
    String? noClassTitle,
    String? noClassBody,
  }) async {
    final wt = withClassTitle?.trim() ?? '';
    final wb = withClassBody?.trim() ?? '';
    final nt = noClassTitle?.trim() ?? '';
    final nb = noClassBody?.trim() ?? '';
    return _saveAndReschedule(
      (current) => current.copyWith(
        nextDayWithClassTitleTemplate: wt.isEmpty ? null : wt,
        nextDayWithClassBodyTemplate: wb.isEmpty ? null : wb,
        nextDayNoClassTitleTemplate: nt.isEmpty ? null : nt,
        nextDayNoClassBodyTemplate: nb.isEmpty ? null : nb,
        clearNextDayWithClassTitleTemplate: wt.isEmpty,
        clearNextDayWithClassBodyTemplate: wb.isEmpty,
        clearNextDayNoClassTitleTemplate: nt.isEmpty,
        clearNextDayNoClassBodyTemplate: nb.isEmpty,
      ),
    );
  }

  Future<int> updateClassLeadTemplates({String? title, String? body}) async {
    final t = title?.trim() ?? '';
    final b = body?.trim() ?? '';
    return _saveAndReschedule(
      (current) => current.copyWith(
        classLeadTitleTemplate: t.isEmpty ? null : t,
        classLeadBodyTemplate: b.isEmpty ? null : b,
        clearClassLeadTitleTemplate: t.isEmpty,
        clearClassLeadBodyTemplate: b.isEmpty,
      ),
    );
  }

  Future<int> updateCheckInTemplates({String? title, String? body}) async {
    final t = title?.trim() ?? '';
    final b = body?.trim() ?? '';
    return _saveAndReschedule(
      (current) => current.copyWith(
        checkInTitleTemplate: t.isEmpty ? null : t,
        checkInBodyTemplate: b.isEmpty ? null : b,
        clearCheckInTitleTemplate: t.isEmpty,
        clearCheckInBodyTemplate: b.isEmpty,
      ),
    );
  }

  Future<int> setCheckInReminderEnabled(bool enabled) async {
    return _saveAndReschedule(
      (current) => current.copyWith(checkInReminderEnabled: enabled),
    );
  }

  Future<int> resyncReminders() {
    _deferredResync?.cancel();
    return _rescheduleReminders();
  }

  Future<void> reloadAfterSync() async {
    final service = ref.read(settingsServiceProvider);
    while (!_disposed) {
      final writes = _saveQueue;
      await writes;
      if (_disposed) return;
      final settings = await service.load();
      if (_disposed) return;
      // An edit made during this read still has to reach storage before the
      // reload can replace the optimistic state.
      if (!identical(writes, _saveQueue)) continue;
      _saveGeneration++;
      _lastSaved = settings;
      _select(settings);
      ref.read(reminderConfigurationRevisionProvider.notifier).state++;
      await resyncReminders();
      return;
    }
  }

  void scheduleResync() {
    _deferredResync?.cancel();
    _deferredResync = Timer(const Duration(milliseconds: 250), () {
      _deferredResync = null;
      unawaited(_rescheduleReminders());
    });
  }

  Future<int> _rescheduleReminders({ReminderSettings? settings}) async {
    final generation = ++_rescheduleGeneration;
    try {
      return await _runReschedule(
        generation,
        settings,
      ).timeout(const Duration(seconds: 30));
    } catch (error) {
      if (!_disposed && generation == _rescheduleGeneration) {
        // Invalidate any late reply before publishing the retryable failure.
        _rescheduleGeneration++;
        final code = error is TimeoutException ? 'timeout' : 'schedule';
        debugPrint('Reminder reschedule failed ($code)');
        ref.read(lastRescheduleErrorProvider.notifier).state = code;
      }
      return 1;
    }
  }

  Future<int> _runReschedule(int generation, ReminderSettings? settings) async {
    bool stale() => _disposed || generation != _rescheduleGeneration;
    final effectiveSettings = settings ?? _lastSaved ?? await future;
    if (stale()) return 1;
    final locale = ref.read(localeProvider);
    final copy = notificationCopyFor(locale);
    final repository = ref.read(scheduleRepositoryProvider);
    final List<CourseSession> all;
    final List<CourseSession> upcoming;
    final sessionsAsync = ref.read(sessionsProvider);
    if (sessionsAsync.hasValue && !sessionsAsync.isLoading) {
      all = sessionsAsync.value!;
      final now = DateTime.now();
      upcoming = all.where((session) => session.endAt.isAfter(now)).toList();
    } else {
      all = await repository.getAllSessions();
      upcoming = await repository.getUpcomingSessions();
    }
    if (stale()) return 1;
    final scheduler = ref.read(reminderSchedulerProvider);
    final database = ref.read(appDatabaseProvider);
    final service = ref.read(settingsServiceProvider);
    final deadlines = await database.getDeadlines();
    final periodPlans = (await service.loadImportConfiguration()).periodTimes;
    if (stale()) return 1;
    scheduler.database = database;
    await scheduler.rescheduleAll(
      upcomingSessions: upcoming,
      allSessions: all,
      deadlines: deadlines,
      settings: effectiveSettings,
      copy: copy,
      periodPlans: periodPlans,
    );
    if (stale()) return 1;
    final report = scheduler.lastScheduleReport;
    final failures = scheduler.lastScheduleFailureCount;
    ref.read(lastScheduledCountProvider.notifier).state =
        scheduler.lastPendingCount;
    ref.read(lastReminderScheduleReportProvider.notifier).state = report;
    if (report.isBlocked) {
      ref.read(lastRescheduleErrorProvider.notifier).state = 'schedule';
      return failures > 0 ? failures : 1;
    } else if (scheduler.lastScheduleVerificationFailed || report.pending < 0) {
      ref.read(lastRescheduleErrorProvider.notifier).state = 'verify';
      return failures > 0 ? failures : 1;
    } else if (failures > 0) {
      ref.read(lastRescheduleErrorProvider.notifier).state =
          'partial:$failures';
    } else {
      final prefs = await SharedPreferences.getInstance();
      if (Platform.isWindows &&
          prefs.getString('windows_reminder_failure') == 'maintenance') {
        try {
          await WindowsReminderMaintenance.register();
        } catch (_) {
          debugPrint('Reminder maintenance retry failed');
        }
      }
      if (Platform.isWindows &&
          prefs.getString('windows_reminder_failure') == 'schedule') {
        await prefs.remove('windows_reminder_failure');
      }
      if (stale()) return 1;
      ref.read(lastRescheduleErrorProvider.notifier).state = prefs.getString(
        'windows_reminder_failure',
      );
      if (Platform.isAndroid &&
          await AndroidNativeReminderService.instance.runtimeStatus() != null &&
          !stale()) {
        ref.read(lastRescheduleErrorProvider.notifier).state = 'strong';
      }
    }
    if (!stale() && failures == 0) {
      scheduler.markRescheduleSuccess();
    }
    return failures;
  }
}

Future<int> rescheduleAllReminders(WidgetRef ref) {
  return ref.read(reminderSettingsProvider.notifier).resyncReminders();
}
