import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/settings_subpanel.dart';
import 'package:orbit/features/deadline/moodle_sync_feedback.dart';
import 'package:orbit/features/import/wemust_exam_diagnostics.dart';
import 'package:orbit/features/session/wemust_attendance_batch.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/navigation_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/wemust_schedule_sync_service.dart';
import 'package:orbit/services/wemust_timetable_client.dart';

class WemustImportCard extends ConsumerStatefulWidget {
  const WemustImportCard({super.key});

  @override
  ConsumerState<WemustImportCard> createState() => _WemustImportCardState();
}

class _WemustImportCardState extends ConsumerState<WemustImportCard> {
  bool _expanded = false;
  bool _updating = false;
  bool _moodleUpdating = false;
  bool _accountAction = false;
  bool? _pendingHideStudentIdentity;
  WemustAuthErrorCode? _manualError;

  Future<void> _signIn({String? studentNo}) async {
    final previous = ref.read(wemustSyncProvider).valueOrNull;
    if (_accountAction || _syncing(previous)) return;
    setState(() => _accountAction = true);
    try {
      final result = await showDialog<WemustSyncState>(
        context: context,
        animationStyle: MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : null,
        builder: (_) => _WemustLoginDialog(studentNo: studentNo),
      );
      if (!mounted || result == null) return;
      _manualError = null;
      _showResult(result, previous: previous);
    } finally {
      if (mounted) setState(() => _accountAction = false);
    }
  }

  Future<void> _update() async {
    final previous = ref.read(wemustSyncProvider).valueOrNull;
    if (_accountAction || previous == null || _syncing(previous)) return;
    setState(() {
      _updating = true;
      _manualError = null;
    });
    try {
      final notifier = ref.read(wemustSyncProvider.notifier);
      await notifier.withRemovalPrompt(
        (removed, replaced) => _confirmRemoval(context, removed, replaced),
        notifier.syncNow,
      );
      if (!mounted) return;
      final result = ref.read(wemustSyncProvider).valueOrNull;
      if (result != null &&
          !identical(
            result.settings.lastSummary,
            previous.settings.lastSummary,
          )) {
        _showResult(result, previous: previous);
      }
    } catch (error) {
      if (mounted) _manualError = _errorCode(error);
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  Future<void> _syncMoodle() async {
    final previous = ref.read(wemustSyncProvider).valueOrNull;
    if (previous == null ||
        !previous.isSignedIn ||
        !previous.settings.moodleSyncEnabled ||
        _accountAction ||
        _syncing(previous)) {
      return;
    }
    setState(() => _moodleUpdating = true);
    try {
      await ref.read(wemustSyncProvider.notifier).syncMoodleOnly(manual: true);
      if (!mounted) return;
      final result = ref.read(wemustSyncProvider).valueOrNull;
      if (result == null || !result.isSignedIn) return;
      if (result.moodleBatch != null) return;
      final l = AppLocalizations.of(context)!;
      final message = _moodleFeedback(l, result, previous);
      if (message != null) {
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(
            content: Text(
              _withReminderFailures(l, message, result.reminderFailures),
            ),
          ),
          isError: result.moodleLastError != null,
        );
      }
    } catch (error) {
      if (!mounted) return;
      final l = AppLocalizations.of(context)!;
      final failure = ref.read(wemustSyncProvider).valueOrNull?.moodleLastError;
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(
          content: Text(
            moodleSyncErrorMessage(l, failure?.code ?? _errorCode(error)),
          ),
        ),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _moodleUpdating = false);
    }
  }

  Future<void> _signOut() async {
    if (_accountAction) return;
    setState(() => _accountAction = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        animationStyle: MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : null,
        builder: (context) {
          final l = AppLocalizations.of(context)!;
          return _WemustDialog(
            title: l.wemustSignOutTitle,
            children: [
              Text(l.wemustSignOutDescription),
              _ActionRow(
                children: [
                  OutlinedButton(
                    key: const Key('wemust-cancel'),
                    onPressed: () => Navigator.of(context).pop(false),
                    child: Text(l.actionCancel, textAlign: TextAlign.center),
                  ),
                  FilledButton(
                    key: const Key('wemust-sign-out'),
                    style: FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                      foregroundColor: Theme.of(context).colorScheme.onError,
                    ),
                    onPressed: () => Navigator.of(context).pop(true),
                    child: Text(l.wemustSignOut, textAlign: TextAlign.center),
                  ),
                ],
              ),
            ],
          );
        },
      );
      if (!mounted || confirmed != true) return;
      await ref.read(wemustSyncProvider.notifier).signOut();
      _manualError = null;
      _expanded = false;
    } catch (_) {
      if (mounted) _showSettingsError();
    } finally {
      if (mounted) setState(() => _accountAction = false);
    }
  }

  Future<void> _save(
    WemustSyncSettings Function(WemustSyncSettings) update,
  ) async {
    try {
      await ref.read(wemustSyncProvider.notifier).updateSettings(update);
    } catch (_) {
      if (mounted) _showSettingsError();
    }
  }

  Future<void> _setStudentIdentityHidden(bool hidden) async {
    setState(() => _pendingHideStudentIdentity = hidden);
    await _save((settings) => settings.copyWith(hideStudentIdentity: hidden));
    if (mounted) setState(() => _pendingHideStudentIdentity = null);
  }

  void _showSettingsError() => ScaffoldMessenger.of(context).showAppSnackBar(
    SnackBar(content: Text(AppLocalizations.of(context)!.wemustSettingsFailed)),
    isError: true,
  );

  bool _syncing(WemustSyncState? state) =>
      _updating ||
      _moodleUpdating ||
      state?.isSyncing == true ||
      state?.isMoodleSyncing == true;

  void _showResult(
    WemustSyncState result, {
    required WemustSyncState? previous,
  }) {
    final summary = result.settings.lastSummary;
    if (summary == null || result.moodleBatch != null) return;
    final l = AppLocalizations.of(context)!;
    final changes = _changes(l, summary);
    final moodle = _moodleFeedback(l, result, previous);
    final message = moodle == null
        ? changes
        : l.wemustMoodleCombinedResult(changes, moodle);
    ScaffoldMessenger.of(context).showAppSnackBar(
      SnackBar(
        content: Text(
          _withReminderFailures(l, message, result.reminderFailures),
        ),
        action: SnackBarAction(
          label: l.importViewGrid,
          onPressed: () {
            if (!mounted) return;
            final route = ModalRoute.of(context);
            final navigator = Navigator.of(context);
            navigateToAppTab(ref, AppTab.grid, context: context);
            if (route?.isFirst == false && navigator.mounted) {
              navigator.popUntil((route) => route.isFirst);
            }
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(wemustSyncProvider);
    final current = sync.valueOrNull;
    return PageModule(
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: current != null && current.isSignedIn
            ? _connectedCard(context, current)
            : _signedOutCard(
                context,
                loading: sync.isLoading,
                failed: sync.hasError,
              ),
      ),
    );
  }

  Widget _signedOutCard(
    BuildContext context, {
    required bool loading,
    required bool failed,
  }) {
    final l = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _AccountHeading(
            title: l.wemustImportTitle,
            subtitle: l.wemustImportDescription,
          ),
          _NoticeTransition(
            child: failed
                ? Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: _Notice(
                      message: l.wemustLoginUnavailable,
                      action: TextButton(
                        onPressed: () => ref.invalidate(wemustSyncProvider),
                        child: Text(l.actionRetry),
                      ),
                    ),
                  )
                : null,
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            key: const Key('wemust-sign-in'),
            icon: const Icon(Icons.login_rounded),
            onPressed: loading || failed || _accountAction ? null : _signIn,
            label: Text(l.wemustSignInImport, textAlign: TextAlign.center),
          ),
        ],
      ),
    );
  }

  Widget _connectedCard(BuildContext context, WemustSyncState current) {
    final l = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final settings = current.settings;
    final hideStudentIdentity =
        _pendingHideStudentIdentity ?? settings.hideStudentIdentity;
    final busy = _syncing(current);
    final moodleBusy = _moodleUpdating || current.isMoodleSyncing;
    final enabled = !busy && !_accountAction;
    final failure =
        _pausedCode(settings.autoUpdatePausedReason) ??
        _manualError ??
        (current.lastErrorWasManual || _needsSignIn(current.lastError?.code)
            ? current.lastError?.code
            : null);
    final needsSignIn = _needsSignIn(failure);
    final moodleFailure = current.moodleLastError?.code;
    final moodleErrorInAccountNotice =
        moodleFailure != null && moodleFailure == failure && needsSignIn;
    final (status, badgeColor, badgeText) = switch ((busy, needsSignIn)) {
      (true, _) => (
        l.wemustUpdating,
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
      (_, true) => (
        l.wemustReconnectRequired,
        colors.tertiaryContainer,
        colors.onTertiaryContainer,
      ),
      _ => (
        l.wemustConnected,
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
    };
    final details = [
      if (!hideStudentIdentity &&
          settings.studentName != null &&
          settings.studentNo != null &&
          settings.studentName != settings.studentNo)
        settings.studentNo!,
      if (settings.lastCheckedAt case final checked?)
        l.wemustLastChecked(_dateLabel(context, checked)),
      if (settings.lastUpdatedAt case final updated?)
        l.wemustLastUpdated(_dateLabel(context, updated)),
    ];
    final selectedTerm = settings.selectedTerm ?? '';
    final terms = {...settings.availableTerms, selectedTerm}..remove('');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: _AccountHeading(
            title: hideStudentIdentity
                ? l.wemustAccount
                : settings.studentName ?? settings.studentNo ?? l.wemustAccount,
            subtitle: details.isEmpty ? null : details.join('\n'),
            action: IconButton(
              key: const Key('wemust-privacy-toggle'),
              icon: Icon(
                hideStudentIdentity
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                size: 20,
              ),
              tooltip: hideStudentIdentity
                  ? l.wemustShowStudentIdentity
                  : l.wemustHideStudentIdentity,
              onPressed: _pendingHideStudentIdentity == null
                  ? () => _setStudentIdentityHidden(!hideStudentIdentity)
                  : null,
            ),
            badge: Semantics(
              liveRegion: true,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: badgeColor,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Text(
                  status,
                  style: Theme.of(
                    context,
                  ).textTheme.labelMedium?.copyWith(color: badgeText),
                ),
              ),
            ),
          ),
        ),
        _NoticeTransition(
          child: failure != null
              ? Padding(
                  key: ValueKey(failure),
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: _Notice(
                    message: _errorMessage(l, failure),
                    warning: needsSignIn,
                    action: needsSignIn
                        ? TextButton(
                            key: const Key('wemust-relogin'),
                            onPressed: enabled
                                ? () => _signIn(studentNo: settings.studentNo)
                                : null,
                            child: Text(l.wemustRelogin),
                          )
                        : null,
                  ),
                )
              : null,
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              DropdownButtonFormField<String>(
                key: const Key('wemust-term'),
                initialValue: selectedTerm,
                isExpanded: true,
                decoration: InputDecoration(labelText: l.wemustTerm),
                items: [
                  DropdownMenuItem(
                    value: '',
                    child: Text(l.wemustAutomaticTerm),
                  ),
                  for (final term in terms)
                    DropdownMenuItem(value: term, child: Text(term)),
                ],
                onChanged: enabled
                    ? (term) => _save(
                        (s) =>
                            s.copyWith(selectedTerm: term == '' ? null : term),
                      )
                    : null,
              ),
              _ActionRow(
                children: [
                  FilledButton.icon(
                    key: const Key('wemust-update'),
                    icon: _syncIcon(
                      _updating || current.isSyncing,
                      Icons.sync_rounded,
                    ),
                    onPressed: enabled ? _update : null,
                    label: _SyncLabel(
                      l.wemustUpdateSchedule,
                      other: !settings.moodleSyncEnabled
                          ? null
                          : moodleBusy
                          ? l.moodleSyncInProgress
                          : l.moodleSyncTitle,
                    ),
                  ),
                  OutlinedButton(
                    key: const Key('wemust-switch-account'),
                    onPressed: _accountAction ? null : _signOut,
                    child: Text(
                      l.wemustSwitchAccount,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
              if (settings.lastSummary case final summary?)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l.wemustSummary(
                          summary.termCode,
                          summary.total,
                          _changes(l, summary),
                        ),
                        style: _secondaryStyle(context),
                      ),
                    ),
                    if (wemustExamDiagnosticsText(l, summary)
                        case final details?)
                      IconButton(
                        tooltip: l.wemustExamDiagnostics,
                        icon: const Icon(Icons.info_outline),
                        onPressed: () => showDialog<void>(
                          context: context,
                          builder: (context) => AlertDialog(
                            scrollable: true,
                            title: Text(l.wemustExamDiagnostics),
                            content: SelectableText(details),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context),
                                child: Text(
                                  MaterialLocalizations.of(
                                    context,
                                  ).closeButtonLabel,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        _moodleSettings(
          context,
          settings,
          enabled: enabled,
          busy: moodleBusy,
          failure: moodleErrorInAccountNotice ? null : moodleFailure,
        ),
        const Divider(height: 1),
        _autoSettings(context, settings, enabled: enabled),
        const Divider(height: 1),
        SwitchListTile(
          key: const Key('wemust-attendance-toggle'),
          title: Text(l.attendanceMonitoring),
          subtitle: Text(l.attendanceMonitoringHint),
          value: settings.attendanceMonitoringEnabled,
          onChanged: enabled
              ? (value) =>
                    _save((s) => s.copyWith(attendanceMonitoringEnabled: value))
              : null,
        ),
        SettingsSubpanel(
          expanded: settings.attendanceMonitoringEnabled,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                key: const Key('wemust-background-checkin'),
                title: Text(l.attendanceBackground),
                subtitle: Text(l.attendanceBackgroundHint),
                value: settings.backgroundCheckInAlertEnabled,
                onChanged: enabled
                    ? (value) => _save(
                        (s) => s.copyWith(backgroundCheckInAlertEnabled: value),
                      )
                    : null,
              ),
              if (settings.backgroundCheckInAlertEnabled) ...[
                SwitchListTile(
                  key: const Key('wemust-strong-first'),
                  title: Text(l.attendanceStrongFirst),
                  value: settings.strongAlertFirstCheckIn,
                  onChanged: enabled
                      ? (value) => _save(
                          (s) => s.copyWith(strongAlertFirstCheckIn: value),
                        )
                      : null,
                ),
                SwitchListTile(
                  key: const Key('wemust-strong-later'),
                  title: Text(l.attendanceStrongLater),
                  subtitle: Text(l.attendanceStrongLaterHint),
                  value: settings.strongAlertSubsequentCheckIn,
                  onChanged: enabled
                      ? (value) => _save(
                          (s) =>
                              s.copyWith(strongAlertSubsequentCheckIn: value),
                        )
                      : null,
                ),
              ],
              if (settings.attendanceMonitoringEnabled)
                WemustAttendanceHistoryActions(enabled: enabled),
            ],
          ),
        ),
      ],
    );
  }

  Widget _moodleSettings(
    BuildContext context,
    WemustSyncSettings settings, {
    required bool enabled,
    required bool busy,
    required WemustAuthErrorCode? failure,
  }) {
    final l = AppLocalizations.of(context)!;
    final summary = settings.moodleLastSummary;
    final syncedAt = summary?.syncedAt ?? settings.moodleLastUpdatedAt;
    final details = summary != null && summary.hasChanges
        ? moodleSyncResultMessage(l, summary)
        : syncedAt != null
        ? l.moodleLastSynced(_dateLabel(context, syncedAt))
        : null;
    final needsSignIn = _needsSignIn(failure);
    final actionLabel = busy ? l.moodleSyncInProgress : l.moodleSyncTitle;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            key: const Key('wemust-moodle-toggle'),
            contentPadding: EdgeInsets.zero,
            title: Text(l.moodleSyncTitle),
            subtitle: Text(l.moodleSyncDescription),
            value: settings.moodleSyncEnabled,
            onChanged: enabled
                ? (value) => _save((s) => s.copyWith(moodleSyncEnabled: value))
                : null,
          ),
          if (settings.moodleSyncEnabled) ...[
            SwitchListTile(
              key: const Key('wemust-moodle-shift-midnight'),
              contentPadding: EdgeInsets.zero,
              title: Text(l.wemustMoodleShiftMidnight),
              value: settings.shiftMidnightDeadlines,
              onChanged: enabled
                  ? (value) =>
                        _save((s) => s.copyWith(shiftMidnightDeadlines: value))
                  : null,
            ),
            if (details != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(details, style: _secondaryStyle(context)),
              ),
            _NoticeTransition(
              child: failure == null
                  ? null
                  : Padding(
                      key: ValueKey(failure),
                      padding: const EdgeInsets.only(bottom: 6),
                      child: _Notice(
                        message: moodleSyncErrorMessage(l, failure),
                        warning: needsSignIn,
                        action: needsSignIn
                            ? TextButton(
                                key: const Key('wemust-moodle-relogin'),
                                onPressed: enabled
                                    ? () =>
                                          _signIn(studentNo: settings.studentNo)
                                    : null,
                                child: Text(l.wemustRelogin),
                              )
                            : null,
                      ),
                    ),
            ),
            _ActionRow(
              children: [
                Tooltip(
                  message: actionLabel,
                  excludeFromSemantics: true,
                  child: FilledButton.icon(
                    key: const Key('wemust-moodle-sync'),
                    onPressed: enabled ? _syncMoodle : null,
                    icon: _syncIcon(busy, Icons.cloud_sync_outlined),
                    label: _SyncLabel(
                      actionLabel,
                      other: l.wemustUpdateSchedule,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _autoSettings(
    BuildContext context,
    WemustSyncSettings settings, {
    required bool enabled,
  }) {
    final l = AppLocalizations.of(context)!;
    final duration = settings.autoUpdateInterval.duration;
    final animation = _motionDuration(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MergeSemantics(
          child: Semantics(
            expanded: _expanded,
            child: ListTile(
              key: const Key('wemust-auto-update'),
              title: Text(l.wemustAutoUpdateTitle),
              subtitle: Text(
                duration == null
                    ? l.wemustManualOnlyDescription
                    : l.wemustAutoUpdateDescription(
                        l.wemustEveryHours(duration.inHours),
                        settings.wifiOnly
                            ? l.wemustUnmeteredNetwork
                            : l.wemustAnyNetwork,
                      ),
              ),
              onTap: () => setState(() => _expanded = !_expanded),
              trailing: AnimatedRotation(
                turns: _expanded ? .5 : 0,
                duration: animation,
                curve: Curves.easeOutCubic,
                child: const Icon(Icons.expand_more),
              ),
            ),
          ),
        ),
        _SizeTransition(
          duration: animation,
          child: _expanded
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _intervalControl(context, settings, enabled: enabled),
                      _SizeTransition(
                        duration: animation,
                        child: duration == null
                            ? const SizedBox.shrink()
                            : Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: SwitchListTile(
                                  key: const Key('wemust-wifi-only'),
                                  title: Text(l.wemustWifiOnly),
                                  value: settings.wifiOnly,
                                  contentPadding: EdgeInsets.zero,
                                  onChanged: enabled
                                      ? (wifiOnly) => _save(
                                          (s) => s.copyWith(wifiOnly: wifiOnly),
                                        )
                                      : null,
                                ),
                              ),
                      ),
                    ],
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _intervalControl(
    BuildContext context,
    WemustSyncSettings settings, {
    required bool enabled,
  }) {
    final l = AppLocalizations.of(context)!;
    const key = Key('wemust-interval');
    const values = WemustAutoUpdateInterval.values;
    String label(WemustAutoUpdateInterval value) {
      final hours = value.duration?.inHours;
      return hours == null ? l.wemustManualOnly : l.wemustHours(hours);
    }

    void select(WemustAutoUpdateInterval value) {
      _save((settings) => settings.copyWith(autoUpdateInterval: value));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 360 || _largeText(context)) {
          return DropdownButtonFormField<WemustAutoUpdateInterval>(
            key: key,
            initialValue: settings.autoUpdateInterval,
            isExpanded: true,
            items: [
              for (final value in values)
                DropdownMenuItem(value: value, child: Text(label(value))),
            ],
            onChanged: enabled
                ? (value) {
                    if (value != null) select(value);
                  }
                : null,
          );
        }
        return SegmentedButton<WemustAutoUpdateInterval>(
          key: key,
          showSelectedIcon: false,
          segments: [
            for (final value in values)
              ButtonSegment(value: value, label: Text(label(value))),
          ],
          selected: {settings.autoUpdateInterval},
          onSelectionChanged: enabled
              ? (values) => select(values.single)
              : null,
        );
      },
    );
  }
}

class _AccountHeading extends StatelessWidget {
  const _AccountHeading({
    required this.title,
    this.subtitle,
    this.badge,
    this.action,
  });

  final String title;
  final String? subtitle;
  final Widget? badge;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final inline = constraints.maxWidth >= 360 && !_largeText(context);
        return Row(
          spacing: 12,
          children: [
            ExcludeSemantics(
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.school_outlined,
                  color: colors.onPrimaryContainer,
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Text(title, style: theme.textTheme.titleMedium),
                  if (subtitle != null)
                    Text(subtitle!, style: _secondaryStyle(context)),
                  if (!inline && badge != null) badge!,
                ],
              ),
            ),
            if (inline && badge != null) badge!,
            ?action,
          ],
        );
      },
    );
  }
}

Widget _syncIcon(bool busy, IconData icon) => SizedBox.square(
  dimension: 18,
  child: Center(child: busy ? const _BusyIndicator() : Icon(icon, size: 18)),
);

/// The two labels can wrap at different widths, especially with large text.
/// Reserve the taller label's height using the button's actual text style.
class _SyncLabel extends StatelessWidget {
  const _SyncLabel(this.text, {required this.other});
  final String text;
  final String? other;

  @override
  Widget build(BuildContext context) {
    final label = Text(text, textAlign: TextAlign.center);
    if (other == null) return label;
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(
            text: other,
            style: DefaultTextStyle.of(context).style,
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.localeOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final height = painter.height;
        painter.dispose();
        return ConstrainedBox(
          constraints: BoxConstraints(minHeight: height),
          child: Center(widthFactor: 1, heightFactor: 1, child: label),
        );
      },
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 360 || _largeText(context)) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: children,
        );
      }
      return Row(
        spacing: 8,
        children: [
          for (final child in children) Expanded(child: child),
          if (children.length == 1) const Spacer(),
        ],
      );
    },
  );
}

class _NoticeTransition extends StatelessWidget {
  const _NoticeTransition({required this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final duration = _motionDuration(context);
    if (duration == Duration.zero) return child ?? const SizedBox.shrink();
    return AnimatedSize(
      duration: duration,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: duration,
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.topCenter,
          children: [
            for (final outgoing in previous)
              IgnorePointer(
                child: ExcludeFocus(child: ExcludeSemantics(child: outgoing)),
              ),
            ?current,
          ],
        ),
        child: child ?? const SizedBox.shrink(),
      ),
    );
  }
}

class _SizeTransition extends StatelessWidget {
  const _SizeTransition({required this.duration, required this.child});

  final Duration duration;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (duration == Duration.zero) return child;
    return AnimatedSize(
      alignment: Alignment.topCenter,
      duration: duration,
      curve: Curves.easeInOutCubic,
      child: child,
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.message, this.warning = false, this.action});

  final String message;
  final bool warning;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = warning
        ? colors.onTertiaryContainer
        : colors.onErrorContainer;
    final style = theme.textTheme.bodyMedium?.copyWith(color: foreground);
    final firstLineHeight =
        MediaQuery.textScalerOf(context).scale(style?.fontSize ?? 14) *
        (style?.height ?? 1.4);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: warning ? colors.tertiaryContainer : colors.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            ExcludeSemantics(
              child: SizedBox(
                height: firstLineHeight,
                child: Center(
                  child: Icon(
                    warning
                        ? Icons.warning_amber_rounded
                        : Icons.error_outline_rounded,
                    color: foreground,
                    size: 20,
                  ),
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Text(message, style: style),
                  ),
                  ?action,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WemustLoginDialog extends ConsumerStatefulWidget {
  const _WemustLoginDialog({this.studentNo});

  final String? studentNo;

  @override
  ConsumerState<_WemustLoginDialog> createState() => _WemustLoginDialogState();
}

class _WemustLoginDialogState extends ConsumerState<_WemustLoginDialog> {
  late final _username = TextEditingController(text: widget.studentNo);
  final _password = TextEditingController();
  final _usernameFocus = FocusNode();
  final _passwordFocus = FocusNode();
  bool _obscure = true;
  bool _submitting = false;
  WemustAuthErrorCode? _failure;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _usernameFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final username = _username.text.trim();
    if (username != _username.text) {
      _username.value = TextEditingValue(
        text: username,
        selection: TextSelection.collapsed(offset: username.length),
      );
    }
    final password = _password.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() => _failure = WemustAuthErrorCode.missingCredentials);
      (username.isEmpty ? _usernameFocus : _passwordFocus).requestFocus();
      return;
    }

    final previous = ref.read(wemustSyncProvider).valueOrNull;
    if (previous?.isSyncing == true || previous?.isMoodleSyncing == true) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _submitting = true;
      _failure = null;
    });
    try {
      final notifier = ref.read(wemustSyncProvider.notifier);
      await notifier.withRemovalPrompt(
        (removed, replaced) => _confirmRemoval(context, removed, replaced),
        () => notifier.signInAndImport(username: username, password: password),
      );
      if (!mounted) return;
      final result = ref.read(wemustSyncProvider).valueOrNull;
      if (result != null &&
          result.isSignedIn &&
          !identical(
            result.settings.lastSummary,
            previous?.settings.lastSummary,
          )) {
        Navigator.of(context).pop(result);
      }
    } catch (error) {
      if (mounted) _failure = _errorCode(error);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _clearError(String _) {
    if (_failure != null) setState(() => _failure = null);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return PopScope(
      canPop: !_submitting,
      child: _WemustDialog(
        title: l.wemustSignInTitle,
        children: [
          TextField(
            key: const Key('wemust-username'),
            controller: _username,
            focusNode: _usernameFocus,
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => _passwordFocus.requestFocus(),
            onChanged: _clearError,
            enabled: !_submitting,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            autofillHints: null,
            decoration: InputDecoration(
              labelText: l.wemustStudentNumber,
              border: const OutlineInputBorder(),
            ),
          ),
          TextField(
            key: const Key('wemust-password'),
            controller: _password,
            focusNode: _passwordFocus,
            textInputAction: TextInputAction.done,
            keyboardType: TextInputType.visiblePassword,
            onSubmitted: (_) => _submit(),
            onChanged: _clearError,
            enabled: !_submitting,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            autofillHints: null,
            obscureText: _obscure,
            decoration: InputDecoration(
              labelText: l.wemustPassword,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                tooltip: _obscure ? l.wemustShowPassword : l.wemustHidePassword,
                onPressed: _submitting
                    ? null
                    : () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.wemustCredentialSafety, style: _secondaryStyle(context)),
              _NoticeTransition(
                child: _failure == null
                    ? null
                    : Padding(
                        key: ValueKey(_failure),
                        padding: const EdgeInsets.only(top: 12),
                        child: _Notice(message: _errorMessage(l, _failure!)),
                      ),
              ),
            ],
          ),
          _ActionRow(
            children: [
              OutlinedButton(
                key: const Key('wemust-cancel'),
                onPressed: _submitting
                    ? null
                    : () => Navigator.of(context).pop(),
                child: Text(l.actionCancel, textAlign: TextAlign.center),
              ),
              FilledButton.icon(
                key: const Key('wemust-submit'),
                icon: _submitting ? const _BusyIndicator() : null,
                onPressed: _submitting ? null : _submit,
                label: Text(l.wemustSignIn, textAlign: TextAlign.center),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<WemustRemovalChoice?> _confirmRemoval(
  BuildContext context,
  int removed,
  int replaced,
) async {
  if (!context.mounted) return null;
  final l = AppLocalizations.of(context)!;
  final (message, keep, replace) = switch (l.localeName) {
    'en' => (
      'Existing classes and exams may belong to another account. Replacing them will remove $removed and overwrite $replaced.',
      'Keep existing',
      'Replace',
    ),
    'zh_Hant' => (
      '現有課程和考試可能來自其他帳號。替換將移除 $removed 節、覆蓋 $replaced 節。',
      '保留舊課',
      '替換',
    ),
    _ => ('现有课程和考试可能来自其他账号。替换将移除 $removed 节、覆盖 $replaced 节。', '保留旧课', '替换'),
  };
  return showDialog<WemustRemovalChoice>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l.wemustImportTitle),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionCancel),
        ),
        OutlinedButton(
          onPressed: () => Navigator.pop(context, WemustRemovalChoice.keep),
          child: Text(keep),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
          onPressed: () => Navigator.pop(context, WemustRemovalChoice.replace),
          child: Text(replace),
        ),
      ],
    ),
  );
}

class _WemustDialog extends StatelessWidget {
  const _WemustDialog({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      insetAnimationDuration: reduced
          ? Duration.zero
          : const Duration(milliseconds: 100),
      constraints: const BoxConstraints(maxWidth: 440),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Semantics(
              header: true,
              namesRoute: true,
              child: Text(title, style: Theme.of(context).textTheme.titleLarge),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _BusyIndicator extends StatelessWidget {
  const _BusyIndicator();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox.square(
      dimension: 16,
      child: CircularProgressIndicator(
        value: MediaQuery.disableAnimationsOf(context) ? .7 : null,
        strokeWidth: 2,
      ),
    ),
  );
}

bool _largeText(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(14) > 14 * 1.35;

Duration _motionDuration(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : const Duration(milliseconds: 220);

TextStyle? _secondaryStyle(BuildContext context) {
  final theme = Theme.of(context);
  return theme.textTheme.bodySmall?.copyWith(
    color: theme.colorScheme.onSurfaceVariant,
  );
}

String _dateLabel(BuildContext context, DateTime date) {
  final local = date.toLocal();
  final l = MaterialLocalizations.of(context);
  final time = l.formatTimeOfDay(
    TimeOfDay.fromDateTime(local),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return '${l.formatCompactDate(local)} $time';
}

String _changes(AppLocalizations l, WemustSyncSummary summary) =>
    summary.hasChanges
    ? l.wemustChanges(summary.added, summary.updated, summary.removed)
    : l.wemustLatest;

String? _moodleFeedback(
  AppLocalizations l,
  WemustSyncState result,
  WemustSyncState? previous,
) {
  final settings = result.settings;
  if (!settings.moodleSyncEnabled) return null;
  if (settings.moodleLastCheckedAt == previous?.settings.moodleLastCheckedAt &&
      identical(
        settings.moodleLastSummary,
        previous?.settings.moodleLastSummary,
      ) &&
      identical(result.moodleLastError, previous?.moodleLastError)) {
    return null;
  }
  final failure = result.moodleLastError;
  if (failure != null) return moodleSyncErrorMessage(l, failure.code);
  final summary = settings.moodleLastSummary;
  return summary == null ? null : moodleSyncResultMessage(l, summary);
}

String _withReminderFailures(
  AppLocalizations l,
  String message,
  int reminderFailures,
) => reminderFailures > 0
    ? '$message ${l.resyncPartialFailed(reminderFailures)}'
    : message;

WemustAuthErrorCode _errorCode(Object error) => error is WemustClientException
    ? error.code
    : WemustAuthErrorCode.unexpectedResponse;

WemustAuthErrorCode? _pausedCode(String? reason) => switch (reason) {
  'invalid_credentials' => WemustAuthErrorCode.invalidCredentials,
  'account_locked' => WemustAuthErrorCode.accountLocked,
  'captcha_required' => WemustAuthErrorCode.captchaRequired,
  _ => null,
};

bool _needsSignIn(WemustAuthErrorCode? code) => switch (code) {
  WemustAuthErrorCode.invalidCredentials ||
  WemustAuthErrorCode.missingCredentials ||
  WemustAuthErrorCode.accountLocked ||
  WemustAuthErrorCode.captchaRequired ||
  WemustAuthErrorCode.tokenMissing ||
  WemustAuthErrorCode.tokenExpired => true,
  _ => false,
};

String _errorMessage(AppLocalizations l, WemustAuthErrorCode code) =>
    switch (code) {
      WemustAuthErrorCode.missingCredentials => l.wemustMissingCredentials,
      WemustAuthErrorCode.invalidCredentials => l.wemustInvalidCredentials,
      WemustAuthErrorCode.accountLocked => l.wemustAccountLocked,
      WemustAuthErrorCode.captchaRequired => l.wemustCaptchaRequired,
      WemustAuthErrorCode.networkError => l.wemustNetworkError,
      WemustAuthErrorCode.tokenExpired => l.wemustSessionExpired,
      WemustAuthErrorCode.pageStructureChanged ||
      WemustAuthErrorCode.tokenMissing => l.wemustLoginUnavailable,
      WemustAuthErrorCode.apiError ||
      WemustAuthErrorCode.unexpectedResponse => l.wemustSyncFailed,
    };
