import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/formatters/date_time_formatters.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/widgets/adaptive_action_pair.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/statistics_deletion_choice.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/data/repositories/schedule_repository.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_text.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/deadline_text.dart';
import 'package:orbit/models/portable_settings.dart';
import 'package:orbit/models/statistics_text.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/archive_providers.dart';
import 'package:orbit/providers/background_providers.dart';
import 'package:orbit/providers/course_color_providers.dart';
import 'package:orbit/providers/import_providers.dart';
import 'package:orbit/providers/launch_providers.dart';
import 'package:orbit/providers/quick_action_providers.dart';
import 'package:orbit/providers/typography_providers.dart';
import 'package:orbit/services/background_asset_service.dart';
import 'package:orbit/services/background_package_service.dart';
import 'package:orbit/services/backup_file_export.dart';
import 'package:orbit/services/calendar_export_service.dart';
import 'package:orbit/services/launch_icon_service.dart';
import 'package:orbit/services/schedule_backup_service.dart';

Future<void> exportScheduleJson(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context)!;
  try {
    final database = ref.read(appDatabaseProvider);
    await database.refreshStatistics();
    final sessions = await database.getAllSessions(includeDeleted: true);
    if (!context.mounted) {
      return;
    }
    await ref
        .read(automaticCourseColorIdsProvider.notifier)
        .ensureSaved(sessions);
    final settings = await ref
        .read(settingsServiceProvider)
        .exportPortableSettings(
          accountUid: (await database.activeSyncAccount())?.uid,
        );
    final json = await ScheduleBackupService().encodeWithAudio(
      sessions,
      settings,
      deadlines: await ref
          .read(appDatabaseProvider)
          .getDeadlines(includeDeleted: true),
      statistics: await ref.read(appDatabaseProvider).statisticsRecords(),
      sessionAliases: await ref
          .read(appDatabaseProvider)
          .reminderSessionAliases(),
      seriesMemberships: await ref
          .read(appDatabaseProvider)
          .reminderSeriesMemberships(),
    );
    if (!context.mounted) return;
    var includeMedia = false;
    final text = BackgroundText(context);
    final proceed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          scrollable: true,
          title: Text(l10n.exportScheduleJson),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${(utf8.encode(json).length / 1024 / 1024).toStringAsFixed(2)} MiB',
              ),
              CheckboxListTile(
                value: includeMedia,
                onChanged: (value) =>
                    update(() => includeMedia = value ?? false),
                title: Text(
                  text.t(
                    'Include background media (.orbit)',
                    '包含背景素材（.orbit）',
                    '包含背景素材（.orbit）',
                  ),
                ),
              ),
            ],
          ),
          actions: [
            AdaptiveActionPair.dialog(
              first: TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(l10n.actionCancel, textAlign: TextAlign.center),
              ),
              second: FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(l10n.reminderSave, textAlign: TextAlign.center),
              ),
            ),
          ],
        ),
      ),
    );
    if (proceed != true) return;
    if (includeMedia) {
      final staging = await Directory.systemTemp.createTemp('orbit-export-');
      try {
        final package = await BackgroundPackageService(
          ref.read(backgroundAssetServiceProvider),
        ).create(json, staging);
        if (await exportBackupPackage(package) && context.mounted) {
          _showSnackBar(context, l10n.exportDone(sessions.length));
        }
      } finally {
        await staging.delete(recursive: true);
      }
      return;
    }
    final saved = await exportScheduleBytes(
      utf8.encode(json),
      dialogTitle: l10n.exportScheduleJson,
      filename: 'orbit-backup.json',
    );
    if (saved && context.mounted) {
      _showSnackBar(context, l10n.exportDone(sessions.length));
    }
  } catch (e) {
    if (context.mounted) {
      _showSnackBar(context, _exportErrorMessage(l10n, e), isError: true);
    }
  }
}

Future<void> exportScheduleXlsx(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context)!;
  try {
    final repository = ref.read(scheduleRepositoryProvider);
    final sessions = await repository.getAllSessions();
    if (!context.mounted) {
      return;
    }
    if (sessions.isEmpty) {
      _showSnackBar(context, l10n.exportNothingToExport);
      return;
    }

    final bytes = await repository.exportToXlsxBytes();
    final saved = await exportScheduleBytes(
      Uint8List.fromList(bytes),
      dialogTitle: l10n.exportScheduleXlsx,
      filename: 'orbit-schedule.xlsx',
    );
    if (saved && context.mounted) {
      _showSnackBar(context, l10n.exportDone(sessions.length));
    }
  } catch (e) {
    if (context.mounted) {
      _showSnackBar(context, _exportErrorMessage(l10n, e), isError: true);
    }
  }
}

Future<void> exportScheduleIcs(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context)!;
  try {
    final sessions = await ref
        .read(scheduleRepositoryProvider)
        .getAllSessions();
    final deadlines = (await ref.read(appDatabaseProvider).getDeadlines())
        .where((d) => !d.deleted && !d.completed)
        .toList();
    final reminder = await ref.read(settingsServiceProvider).load();
    if (!context.mounted) {
      return;
    }
    if (sessions.isEmpty && deadlines.isEmpty) {
      _showSnackBar(context, l10n.exportNothingToExport);
      return;
    }

    final bytes = Uint8List.fromList(
      utf8.encode(
        const CalendarExportService().build(
          sessions,
          defaultLeadMinutes: reminder.enabled ? reminder.leadMinutes : null,
          deadlines: deadlines,
        ),
      ),
    );
    final saved = await exportScheduleBytes(
      bytes,
      dialogTitle: l10n.exportScheduleIcs,
      filename: 'orbit-schedule.ics',
    );
    if (saved && context.mounted) {
      _showSnackBar(
        context,
        l10n.exportDone(sessions.length + deadlines.length),
      );
    }
  } catch (e) {
    if (context.mounted) {
      _showSnackBar(context, _exportErrorMessage(l10n, e), isError: true);
    }
  }
}

/// Re-importing a rule resets its activation time in restoreAudio. If the
/// schedule is unchanged, keep the local activation time and its receipts.
({PortableSettings settings, Set<String> resetRuleIds}) reconcileBackupSettings(
  PortableSettings local,
  PortableSettings incoming, {
  required bool replace,
}) {
  final effective = replace ? incoming : incoming.mergeWith(local);
  final previous = {for (final r in local.reminders.customRules) r.id: r};
  final reset = previous.keys.toSet();
  final rules = <CustomReminderRule>[];
  for (final rule in effective.reminders.customRules) {
    final old = previous[rule.id];
    if (old != null && _sameSchedule(old, rule)) {
      reset.remove(rule.id);
      rules.add(rule.copyWith(activeFrom: old.activeFrom));
    } else {
      rules.add(rule);
    }
  }
  return (
    settings: effective.withReminders(
      effective.reminders.copyWith(customRules: rules),
    ),
    resetRuleIds: reset,
  );
}

bool _sameSchedule(CustomReminderRule a, CustomReminderRule b) =>
    a.enabled == b.enabled &&
    a.basis == b.basis &&
    (a.basis == ReminderTimeBasis.date
        ? a.dayOffset == b.dayOffset && a.secondOfDay == b.secondOfDay
        : a.offsetSeconds == b.offsetSeconds) &&
    a.scope == b.scope &&
    (a.scope == ReminderCourseScope.all ||
        setEquals(a.courseKeys.toSet(), b.courseKeys.toSet())) &&
    setEquals(a.weekdays.toSet(), b.weekdays.toSet()) &&
    setEquals(a.classTypes.toSet(), b.classTypes.toSet()) &&
    a.dateFrom == b.dateFrom &&
    a.dateTo == b.dateTo &&
    a.repeatMode == b.repeatMode &&
    a.sendCount == b.sendCount &&
    (a.sendCount == 1 || a.intervalSeconds == b.intervalSeconds);

/// Contains only post-commit work. Retrying cannot restore data or preferences.
class RestoreFollowUp {
  RestoreFollowUp(Map<String, Future<void> Function()> steps)
    : _pending = Map.of(steps);

  final Map<String, Future<void> Function()> _pending;

  Future<List<String>> runPending() async {
    for (final entry in _pending.entries.toList()) {
      try {
        await entry.value();
        _pending.remove(entry.key);
      } catch (error) {
        debugPrint(
          'Backup follow-up failed (${entry.key}): ${error.runtimeType}',
        );
      }
    }
    return _pending.keys.toList();
  }
}

Future<void> restoreFromBackup(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context)!;
  final text = BackgroundText(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final assets = ref.read(backgroundAssetServiceProvider);
  final service = ScheduleBackupService(fonts: ref.read(fontServiceProvider));
  Directory? staging;
  PreparedBackgroundPackage? package;
  late final RestoreFollowUp followUp;
  late final String success;
  final warnings = <String>[];
  try {
    final result = await FilePicker.platform.pickFiles(
      // Android has no registered MIME mapping for the .orbit extension.
      type: Platform.isAndroid ? FileType.any : FileType.custom,
      allowedExtensions: Platform.isAndroid ? null : ['json', 'orbit'],
      withData: false,
    );
    if (result == null || result.files.isEmpty) return;
    final file = result.files.first;
    if (file.path == null) {
      if (context.mounted) {
        _showSnackBar(
          context,
          l10n.importPickMissingPath(file.name),
          isError: true,
        );
      }
      return;
    }
    final source = File(file.path!);
    if (file.extension?.toLowerCase() == 'orbit') {
      staging = await Directory.systemTemp.createTemp('orbit-restore-');
      package = await BackgroundPackageService(assets).inspect(source, staging);
    }
    final backup = package?.backup ?? await service.readBackup(source);
    if (!context.mounted) return;
    final selection = await _showRestoreOptions(context, backup);
    if (selection == null || !context.mounted) return;

    success = selection.restoreCourses
        ? l10n.restoreDone(backup.sessions.length)
        : selection.restoreSettings
        ? l10n.restoreSettingsDone
        : text.t('Backup restored.', '备份已恢复。', '備份已還原。');

    Future<RestoreFollowUp> commit() => _commitRestore(
      container,
      service,
      backup,
      package,
      selection,
      text,
      l10n,
      warnings,
    );
    followUp = selection.restoreSettings && backup.settings?.backgrounds != null
        ? await assets.serialized(
            commit,
            pendingSave: backup.settings!.backgrounds,
          )
        : await commit();
  } catch (error) {
    if (context.mounted) {
      _showSnackBar(context, _restoreErrorMessage(l10n, error), isError: true);
    }
    return;
  } finally {
    if (staging != null) {
      try {
        await staging.delete(recursive: true);
      } on FileSystemException catch (error) {
        debugPrint(
          'Could not clear restore staging: ${error.osError?.errorCode}',
        );
      }
    }
  }

  // The transaction has committed. This path has no rollback or re-import.
  final messenger = context.mounted ? ScaffoldMessenger.of(context) : null;
  Future<void> finish() async {
    final pending = await followUp.runPending();
    if (messenger == null || !messenger.mounted) return;
    final steps = pending.join(localeListSeparator(text.locale));
    messenger.showAppSnackBar(
      SnackBar(
        content: Text(
          pending.isEmpty
              ? success
              : text.t(
                  'Backup restored. Please retry $steps.',
                  '备份已恢复，$steps尚未完成。',
                  '備份已還原，$steps尚未完成。',
                ),
        ),
        action: pending.isEmpty
            ? null
            : SnackBarAction(label: l10n.actionRetry, onPressed: finish),
      ),
    );
  }

  if (context.mounted) {
    for (final warning in warnings) {
      _showSnackBar(context, warning);
    }
  }
  await finish();
}

Future<RestoreFollowUp> _commitRestore(
  ProviderContainer container,
  ScheduleBackupService service,
  OrbitBackup backup,
  PreparedBackgroundPackage? package,
  _RestoreSelection selection,
  BackgroundText text,
  AppLocalizations l10n,
  List<String> warnings,
) async {
  final db = container.read(appDatabaseProvider);
  final settingsService = container.read(settingsServiceProvider);
  final assets = container.read(backgroundAssetServiceProvider);
  final replace = selection.strategy == ImportMergeStrategy.replaceWeek;
  final withSettings = selection.restoreSettings && backup.settings != null;
  final accountUid = (await db.activeSyncAccount())?.uid;
  final previousPreferences = withSettings
      ? await settingsService.snapshotPreferences()
      : null;
  final previous = withSettings
      ? await settingsService.exportPortableSettings(accountUid: accountUid)
      : null;
  final restored = withSettings ? await service.restoreAudio(backup) : null;
  var writingPreferences = false;
  try {
    PortableSettings? settings;
    Set<String> resetIds = const {};
    if (restored != null) {
      await package?.install(assets);
      final plan = reconcileBackupSettings(
        previous!,
        restored.settings,
        replace: replace,
      );
      settings = plan.settings;
      resetIds = plan.resetRuleIds;
      if (restored.soundFallback) warnings.add(l10n.reminderSoundFallback);
      final backgrounds = settings.backgrounds;
      if (backgrounds != null) {
        final referenced = BackgroundAssetService.referencedOnly(backgrounds);
        final available = await assets.resolveAvailable(referenced);
        if (jsonEncode(available.toJson()) != jsonEncode(referenced.toJson())) {
          warnings.add(
            text.t(
              'Some background media is missing. Choose it again in Page backgrounds.',
              '部分背景素材缺失，相关页面已停用背景，请在页面背景中补选。',
              '部分背景素材遺失，相關頁面已停用背景，請在頁面背景中補選。',
            ),
          );
        }
        settings = PortableSettings.fromJson({
          ...settings.toJson(),
          'backgrounds': BackgroundAssetService.referencedOnly(
            available,
          ).toJson(),
        });
      }
    }

    final oldAssets = previous?.backgrounds?.assets.values;
    final followUp = RestoreFollowUp({
      if (selection.restoreCourses || selection.restoreDeadlines)
        text.t('schedule refresh', '刷新课表', '重新整理課表'): () async =>
            refreshScheduleContainer(container),
      if (restored != null) ...{
        text.t('settings refresh', '刷新设置', '重新整理設定'): () async =>
            _refreshSettings(container),
        text.t('font loading', '字体加载', '字型載入'): () async {
          final typography = await container
              .read(fontServiceProvider)
              .initialize();
          container
              .read(typographySettingsProvider.notifier)
              .restoreLoaded(typography);
          if (typography.loadWarning) throw StateError('Font unavailable');
        },
        text.t('startup settings', '同步启动项', '同步啟動項目'): () =>
            container.read(startupServiceProvider).syncWithPreference(),
        if (settings?.backgrounds != null && oldAssets != null)
          text.t('background cleanup', '清理背景', '清理背景'): () =>
              assets.serialized(() async {
                await assets.removeUnreferenced(
                  oldAssets,
                  await settingsService.loadBackgroundSettings(),
                );
              }),
      },
      text.t('reminder scheduling', '重排提醒', '重新排程提醒'): () async {
        if (withSettings) container.invalidate(reminderSettingsProvider);
        await container.read(reminderSettingsProvider.future);
        final failures = await container
            .read(reminderSettingsProvider.notifier)
            .resyncReminders();
        if (failures > 0 ||
            container.read(lastRescheduleErrorProvider) != null) {
          throw StateError('Reminder reschedule incomplete');
        }
      },
    });

    await db.restoreUserBackup(
      sessions: selection.restoreCourses ? backup.sessions : null,
      deadlines: selection.restoreDeadlines ? backup.deadlines : null,
      statistics: selection.restoreStatistics ? backup.statistics : null,
      aliases: backup.sessionAliases,
      memberships: backup.seriesMemberships,
      replace: replace,
      deleteStatistics: selection.deleteStatistics,
      resetReminderRuleIds: resetIds,
      restoreSettings: restored == null
          ? null
          : () async {
              writingPreferences = true;
              await settingsService.importPortableSettings(
                settings!,
                accountUid: accountUid,
              );
              if (restored.launchPresentation != null) {
                await settingsService.saveLocalJson(
                  'launch_presentation_v1',
                  restored.launchPresentation!,
                );
              }
            },
    );
    return followUp;
  } catch (_) {
    if (restored != null) {
      try {
        if (writingPreferences) {
          await settingsService.restorePreferences(previousPreferences!);
        }
      } finally {
        await package?.rollback();
        await service.discardImportedAudio(restored.importedFiles);
        await deleteLaunchIcon(restored.createdLaunchIcon);
        for (final id in restored.importedComponents) {
          await service.fontService.components.remove(id);
        }
        for (final font in restored.importedFonts) {
          await service.fontService.deleteFile(font);
        }
      }
    }
    rethrow;
  }
}

void _refreshSettings(ProviderContainer ref) {
  ref.invalidate(launchSettingsProvider);
  ref.invalidate(courseQuickActionsProvider);
  ref.invalidate(backgroundSettingsProvider);
  ref.invalidate(localeProvider);
  ref.invalidate(themeColorProvider);
  ref.invalidate(themeModeProvider);
  ref.invalidate(themeStyleProvider);
  ref.invalidate(colorSchemeProvider);
  ref.invalidate(multicolorSettingsProvider);
  ref.invalidate(automaticCourseColorIdsProvider);
  ref.invalidate(courseColorOverridesProvider);
  ref.invalidate(courseIconOverridesProvider);
  ref.invalidate(gridDefaultWeekModeProvider);
  ref.invalidate(weekStartDayProvider);
  ref.invalidate(gridDensityProvider);
  ref.invalidate(scheduleDisplaySettingsProvider);
  ref.invalidate(archiveSettingsProvider);
  ref.invalidate(importConfigurationProvider);
  ref.invalidate(autoSyncSettingsProvider);
}

class _RestoreSelection {
  const _RestoreSelection({
    required this.restoreCourses,
    required this.restoreDeadlines,
    required this.restoreSettings,
    required this.restoreStatistics,
    required this.deleteStatistics,
    required this.strategy,
  });

  final bool restoreCourses;
  final bool restoreDeadlines;
  final bool restoreSettings;
  final bool restoreStatistics;
  final bool deleteStatistics;
  final ImportMergeStrategy strategy;
}

Future<_RestoreSelection?> _showRestoreOptions(
  BuildContext context,
  OrbitBackup backup,
) {
  final l10n = AppLocalizations.of(context)!;
  var restoreCourses = backup.version >= 9 || backup.sessions.isNotEmpty;
  var restoreStatistics = backup.version >= 9;
  var deleteStatistics = false;
  var restoreDeadlines = backup.version >= 9 || backup.deadlines.isNotEmpty;
  var restoreSettings = backup.settings != null;
  var strategy = ImportMergeStrategy.mergeOverwrite;
  final dates = backup.sessions.map((session) => session.date).toList()..sort();
  final start = dates.isEmpty ? '—' : formatIsoDate(dates.first);
  final end = dates.isEmpty ? '—' : formatIsoDate(dates.last);

  return showDialog<_RestoreSelection>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(l10n.restoreConfirmTitle),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.restorePreviewSummary(
                  backup.version,
                  backup.sessions.length,
                  start,
                  end,
                ),
              ),
              if (backup.settings != null) ...[
                const SizedBox(height: 8),
                Text(l10n.backupIncludesSettings),
              ],
              const SizedBox(height: 16),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: restoreCourses,
                title: Text(l10n.restoreCoursesOption),
                onChanged: backup.version < 9 && backup.sessions.isEmpty
                    ? null
                    : (value) =>
                          setState(() => restoreCourses = value ?? false),
              ),
              if (backup.version >= 9 || backup.deadlines.isNotEmpty)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: restoreDeadlines,
                  title: Text(
                    '${DeadlineText.of(context).ddl} (${backup.deadlines.length})',
                  ),
                  onChanged: (value) =>
                      setState(() => restoreDeadlines = value ?? false),
                ),
              if (backup.version >= 9)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: restoreStatistics,
                  title: Text(
                    '${StatisticsText.of(context).selectStatistics} (${backup.statistics.length})',
                  ),
                  onChanged: (v) =>
                      setState(() => restoreStatistics = v ?? false),
                ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: restoreSettings,
                title: Text(l10n.restoreSettingsOption),
                onChanged: backup.settings == null
                    ? null
                    : (value) =>
                          setState(() => restoreSettings = value ?? false),
              ),
              if (restoreCourses || restoreDeadlines || restoreStatistics)
                DropdownButtonFormField<ImportMergeStrategy>(
                  initialValue: strategy,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: ImportMergeStrategy.mergeOverwrite,
                      child: Text(l10n.restoreModeMerge),
                    ),
                    DropdownMenuItem(
                      value: ImportMergeStrategy.replaceWeek,
                      child: Text(l10n.restoreModeReplace),
                    ),
                  ],
                  onChanged: (value) => setState(
                    () =>
                        strategy = value ?? ImportMergeStrategy.mergeOverwrite,
                  ),
                ),
              if (restoreCourses)
                StatisticsDeletionChoice(
                  onChanged: (v) => deleteStatistics = v,
                ),
              if (!restoreCourses &&
                  !restoreDeadlines &&
                  !restoreSettings &&
                  !restoreStatistics) ...[
                const SizedBox(height: 12),
                Text(
                  l10n.restoreNothingSelected,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
        actions: [
          AdaptiveActionPair.dialog(
            first: TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.actionCancel, textAlign: TextAlign.center),
            ),
            second: FilledButton(
              onPressed:
                  !restoreCourses &&
                      !restoreDeadlines &&
                      !restoreSettings &&
                      !restoreStatistics
                  ? null
                  : () => Navigator.pop(
                      context,
                      _RestoreSelection(
                        restoreCourses: restoreCourses,
                        restoreDeadlines: restoreDeadlines,
                        restoreSettings: restoreSettings,
                        restoreStatistics: restoreStatistics,
                        deleteStatistics: deleteStatistics,
                        strategy: strategy,
                      ),
                    ),
              child: Text(l10n.actionContinue, textAlign: TextAlign.center),
            ),
          ),
        ],
      ),
    ),
  );
}

String _exportErrorMessage(AppLocalizations l10n, Object error) {
  if (isBackupStorageFull(error)) return _storageFullMessage(l10n);
  return error is ScheduleBackupException
      ? _backupErrorMessage(l10n, error.message)
      : l10n.exportFailed(l10n.errorDetail(error));
}

String _restoreErrorMessage(AppLocalizations l10n, Object error) {
  if (isBackupStorageFull(error)) return _storageFullMessage(l10n);
  if (error is ScheduleBackupException) {
    return _backupErrorMessage(l10n, error.message);
  }
  if (error is FormatException) return l10n.backupInvalidFormat;
  return l10n.restoreFailed(l10n.errorDetail(error));
}

String _storageFullMessage(AppLocalizations l10n) => pickLocalized(
  localeFromTag(l10n.localeName),
  'Not enough storage. Free up space and try again.',
  '存储空间不足，请释放空间后重试。',
  '儲存空間不足，請釋放空間後重試。',
);

String _backupErrorMessage(AppLocalizations l10n, String code) {
  return switch (code) {
    'unsupported_version' => l10n.backupUnsupportedVersion,
    'backup_size' => pickLocalized(
      localeFromTag(l10n.localeName),
      'Backup exceeds the size limit.',
      '备份超出大小限制。',
      '備份超出大小限制。',
    ),
    'audio_size' => l10n.reminderAudioInvalid,
    _ => l10n.backupInvalidFormat,
  };
}

void _showSnackBar(
  BuildContext context,
  String message, {
  bool isError = false,
}) {
  ScaffoldMessenger.of(
    context,
  ).showAppSnackBar(SnackBar(content: Text(message)), isError: isError);
}
