import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/widgets/settings_app_bar.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/core/widgets/settings_subpanel.dart';
import 'package:orbit/features/deadline/moodle_sync_feedback.dart';
import 'package:orbit/features/import/wemust_sync_feedback.dart';
import 'package:orbit/features/notices/notice_settings_page.dart';
import 'package:orbit/features/session/wemust_attendance_batch.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/moodle_history.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/must_cas_client.dart';

class WemustSyncSettingsPage extends ConsumerWidget {
  const WemustSyncSettingsPage({super.key, required this.onRelogin});

  final Future<void> Function({String? studentNo}) onRelogin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final sync = ref.watch(wemustSyncProvider);
    final current = sync.valueOrNull;
    return BackgroundScaffold(
      appBar: settingsAppBar(context, title: l.wemustOnlineSyncSettings),
      body: current != null
          ? _settings(context, ref, current)
          : sync.hasError
          ? Center(
              child: TextButton(
                onPressed: () => ref.invalidate(wemustSyncProvider),
                child: Text(l.actionRetry),
              ),
            )
          : const Center(child: CircularProgressIndicator()),
    );
  }

  Widget _settings(
    BuildContext context,
    WidgetRef ref,
    WemustSyncState current,
  ) {
    final l = AppLocalizations.of(context)!;
    final settings = current.settings;
    final autoUpdateEnabled = settings.autoUpdateInterval.duration != null;
    final enabled =
        current.isSignedIn && !current.isSyncing && !current.isMoodleSyncing;

    Future<void> save(WemustSyncSettings Function(WemustSyncSettings) update) =>
        saveWemustSettings(context, ref, update);

    Widget toggle(
      String key,
      String title,
      bool value,
      WemustSyncSettings Function(WemustSyncSettings, bool) update, {
      String? hint,
    }) => PageModule(
      child: SwitchListTile(
        key: Key(key),
        title: Text(title),
        subtitle: hint == null ? null : Text(hint),
        value: value,
        onChanged: enabled ? (v) => save((s) => update(s, v)) : null,
      ),
    );

    return ListView(
      padding: settingsListPadding(context),
      children: [
        SettingsGroup(
          horizontalMargin: 0,
          children: [
            toggle(
              'wemust-moodle-toggle',
              l.moodleSyncTitle,
              settings.moodleSyncEnabled,
              (s, v) => s.copyWith(moodleSyncEnabled: v),
              hint: l.moodleSyncDescription,
            ),
            SettingsSubpanel(
              expanded: settings.moodleSyncEnabled,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  toggle(
                    'wemust-moodle-shift-midnight',
                    l.wemustMoodleShiftMidnight,
                    settings.shiftMidnightDeadlines,
                    (s, v) => s.copyWith(shiftMidnightDeadlines: v),
                  ),
                  ListTile(
                    key: const Key('wemust-moodle-history'),
                    title: Text(l.moodleHistory),
                    trailing: const Icon(Icons.history_rounded),
                    enabled: enabled && settings.moodleSyncEnabled,
                    onTap: enabled && settings.moodleSyncEnabled
                        ? () async {
                            try {
                              await ref
                                  .read(wemustSyncProvider.notifier)
                                  .syncMoodleHistory();
                            } on WemustClientException {
                              // The shared status panel shows the error and re-login action.
                            }
                          }
                        : null,
                  ),
                  Consumer(
                    builder: (context, ref, _) {
                      final progress = ref.watch(moodleHistoryProgressProvider);
                      final status = progress != null
                          ? _historyProgress(context, progress)
                          : _moodleStatus(context, current, enabled);
                      if (status == null) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: status,
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
        SettingsGroup(
          key: const Key('wemust-auto-update'),
          horizontalMargin: 0,
          children: [
            toggle(
              'wemust-auto-update-toggle',
              l.wemustAutoUpdateTitle,
              autoUpdateEnabled,
              (s, v) => s.copyWith(
                autoUpdateInterval: v
                    ? s.lastAutoUpdateInterval
                    : WemustAutoUpdateInterval.manualOnly,
              ),
              hint: l.wemustAutoUpdateHint,
            ),
            SettingsSubpanel(
              expanded: autoUpdateEnabled,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: PageModule(
                      child: DropdownButtonFormField<WemustAutoUpdateInterval>(
                        key: const Key('wemust-interval'),
                        initialValue: settings.lastAutoUpdateInterval,
                        decoration: InputDecoration(
                          labelText: l.wemustUpdateInterval,
                        ),
                        isExpanded: true,
                        items: [
                          for (final interval
                              in WemustAutoUpdateInterval.values)
                            if (interval.duration case final duration?)
                              DropdownMenuItem(
                                value: interval,
                                child: Text(l.wemustHours(duration.inHours)),
                              ),
                        ],
                        onChanged: enabled && autoUpdateEnabled
                            ? (value) {
                                if (value != null) {
                                  save(
                                    (s) =>
                                        s.copyWith(autoUpdateInterval: value),
                                  );
                                }
                              }
                            : null,
                      ),
                    ),
                  ),
                  const Divider(height: 1, indent: 16, endIndent: 16),
                  toggle(
                    'wemust-wifi-only',
                    l.wemustWifiOnly,
                    settings.wifiOnly,
                    (s, v) => s.copyWith(wifiOnly: v),
                  ),
                ],
              ),
            ),
          ],
        ),
        SettingsGroup(
          horizontalMargin: 0,
          children: [
            toggle(
              'wemust-attendance-toggle',
              l.attendanceMonitoring,
              settings.attendanceMonitoringEnabled,
              (s, v) => s.copyWith(attendanceMonitoringEnabled: v),
            ),
            SettingsSubpanel(
              expanded: settings.attendanceMonitoringEnabled,
              child: Column(
                children: [
                  toggle(
                    'wemust-background-checkin',
                    l.attendanceBackground,
                    settings.backgroundCheckInAlertEnabled,
                    (s, v) => s.copyWith(backgroundCheckInAlertEnabled: v),
                    hint: l.attendanceBackgroundHint,
                  ),
                  if (settings.backgroundCheckInAlertEnabled) ...[
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    toggle(
                      'wemust-strong-first',
                      l.attendanceStrongFirst,
                      settings.strongAlertFirstCheckIn,
                      (s, v) => s.copyWith(strongAlertFirstCheckIn: v),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    toggle(
                      'wemust-strong-later',
                      l.attendanceStrongLater,
                      settings.strongAlertSubsequentCheckIn,
                      (s, v) => s.copyWith(strongAlertSubsequentCheckIn: v),
                      hint: l.attendanceStrongLaterHint,
                    ),
                  ],
                  if (settings.attendanceMonitoringEnabled) ...[
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    WemustAttendanceHistoryActions(enabled: enabled),
                  ],
                ],
              ),
            ),
          ],
        ),
        SettingsDescription(l.attendanceMonitoringHint, small: true),
        const SettingsGroup(
          horizontalMargin: 0,
          children: [NoticeSettingsTile()],
        ),
      ],
    );
  }

  Widget _historyProgress(
    BuildContext context,
    MoodleHistoryProgress progress,
  ) {
    final l = AppLocalizations.of(context)!;
    final label = switch (progress.stage) {
      MoodleHistoryStage.catalogue => l.moodleFetchingAssignments,
      MoodleHistoryStage.calendar => l.moodleReadingCalendar,
      MoodleHistoryStage.completion => l.moodleCheckingCompletion,
      MoodleHistoryStage.submission => l.moodleCheckingSubmissions,
      MoodleHistoryStage.saving => l.moodleSavingAssignments,
    };
    final finished = progress.finished;
    final total = progress.total;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Text(
          total > 0 ? '$label  $finished/$total' : label,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        LinearProgressIndicator(
          key: const Key('wemust-moodle-history-progress'),
          value: total > 0 ? finished / total : null,
          semanticsLabel: label,
        ),
      ],
    );
  }

  Widget? _moodleStatus(
    BuildContext context,
    WemustSyncState current,
    bool enabled,
  ) {
    final l = AppLocalizations.of(context)!;
    final settings = current.settings;
    final failure = current.moodleLastError?.code;
    if (failure != null) {
      return WemustSyncNotice.moodle(
        l,
        failure,
        onRelogin: enabled
            ? () => onRelogin(studentNo: settings.studentNo)
            : null,
      );
    }
    final summary = settings.moodleLastSummary;
    final syncedAt = summary?.syncedAt ?? settings.moodleLastUpdatedAt;
    final details = [
      if (current.isMoodleSyncing)
        l.moodleSyncInProgress
      else ...[
        if (syncedAt != null)
          l.moodleLastSynced(wemustDateLabel(context, syncedAt)),
        if (summary != null && (summary.hasChanges || summary.isHistory))
          moodleSyncResultMessage(l, summary),
        if (summary?.partial == true) l.moodleHistoryPartial,
      ],
    ];
    if (details.isEmpty) return null;
    final theme = Theme.of(context);
    return Text(
      details.join('\n'),
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}
