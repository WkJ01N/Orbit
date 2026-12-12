import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/providers/wemust_attendance_providers.dart';

String _feedback(AppLocalizations l, WemustAttendanceBatchProgress result) {
  if (result.cancelled) {
    return result.cacheSaved
        ? l.attendanceCheckCancelled(result.processed - result.failedCount)
        : l.attendanceCacheSaveFailed;
  }
  if (result.total == 0) {
    return result.scope == WemustAttendanceBatchScope.term
        ? l.attendanceCheckTermEmpty
        : l.attendanceCheckEmpty;
  }
  return [
    l.attendanceCheckDone(
      result.completedCount,
      result.partialCount,
      result.missedCount,
      result.noneCount,
    ),
    if (result.activeCount > 0) l.attendanceCheckActive(result.activeCount),
    if (result.failedCount > 0) l.attendanceCheckFailed(result.failedCount),
    if (!result.cacheSaved) l.attendanceCacheSaveFailed,
  ].join('\n');
}

Future<void> showWemustAttendanceBatch(
  BuildContext context,
  WidgetRef ref, {
  DateTime? displayedWeekStart,
  bool showGridOptions = false,
}) async {
  final l = AppLocalizations.of(context)!;
  final termName = ref.read(wemustAttendanceProvider.notifier).batchTermName();
  final scope = await showDialog<WemustAttendanceBatchScope>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(l.attendanceCheck),
      children: [
        if (showGridOptions) ...[
          const _GridAttendanceSwitch(),
          const Divider(indent: 24, endIndent: 24),
        ],
        for (final option in WemustAttendanceBatchScope.values)
          ListTile(
            key: Key('attendance-check-${option.name}'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            leading: Icon(switch (option) {
              WemustAttendanceBatchScope.week => Icons.date_range_outlined,
              WemustAttendanceBatchScope.term => Icons.calendar_month_outlined,
              WemustAttendanceBatchScope.allTerms => Icons.history_outlined,
            }),
            title: Text(switch (option) {
              WemustAttendanceBatchScope.week => l.attendanceCheckWeek,
              WemustAttendanceBatchScope.term => l.attendanceCheckTerm,
              WemustAttendanceBatchScope.allTerms => l.attendanceCheckAllTerms,
            }),
            subtitle: option == WemustAttendanceBatchScope.term
                ? FutureBuilder<String?>(
                    future: termName,
                    builder: (_, snapshot) => snapshot.hasData
                        ? Text(snapshot.data!)
                        : const SizedBox.shrink(),
                  )
                : null,
            onTap: () => Navigator.pop(context, option),
          ),
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 16),
            child: TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(
                showGridOptions
                    ? MaterialLocalizations.of(context).closeButtonLabel
                    : l.actionCancel,
              ),
            ),
          ),
        ),
      ],
    ),
  );
  if (scope == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final result = await ref
        .read(wemustAttendanceProvider.notifier)
        .runBatchCheck(scope: scope, displayedWeekStart: displayedWeekStart);
    if (result == null || !messenger.mounted) return;
    messenger.showAppSnackBar(SnackBar(content: Text(_feedback(l, result))));
  } catch (_) {
    if (!messenger.mounted) return;
    messenger.showAppSnackBar(
      SnackBar(content: Text(l.attendanceRefreshFailed)),
      isError: true,
    );
  }
}

class _GridAttendanceSwitch extends ConsumerWidget {
  const _GridAttendanceSwitch();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    return SwitchListTile(
      key: const Key('grid-show-attendance'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
      title: Text(l.attendanceShowOnGrid),
      value: ref.watch(showGridAttendanceProvider),
      onChanged: (value) async {
        final messenger = ScaffoldMessenger.of(context);
        try {
          await ref
              .read(scheduleDisplaySettingsProvider.notifier)
              .setShowGridAttendance(value);
        } catch (_) {
          if (messenger.mounted) {
            messenger.showAppSnackBar(
              SnackBar(content: Text(l.wemustSettingsFailed)),
              isError: true,
            );
          }
        }
      },
    );
  }
}

class WemustAttendanceHistoryActions extends ConsumerWidget {
  const WemustAttendanceHistoryActions({super.key, required this.enabled});
  final bool enabled;

  Future<void> _clear(BuildContext context, WidgetRef ref) async {
    final l = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.attendanceCacheConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.actionClear),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(wemustAttendanceProvider.notifier).clearCache();
      if (messenger.mounted) {
        messenger.showAppSnackBar(
          SnackBar(content: Text(l.attendanceCacheCleared)),
        );
      }
    } catch (_) {
      if (messenger.mounted) {
        messenger.showAppSnackBar(
          SnackBar(content: Text(l.attendanceCacheClearFailed)),
          isError: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final running = ref.watch(
      wemustAttendanceProvider.select(
        (state) => state.batchProgress?.running == true,
      ),
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Flexible(
                child: TextButton.icon(
                  key: const Key('wemust-check-history'),
                  onPressed: enabled && !running
                      ? () => showWemustAttendanceBatch(
                          context,
                          ref,
                          displayedWeekStart: ref.read(
                            selectedWeekStartProvider,
                          ),
                        )
                      : null,
                  icon: const Icon(Icons.fact_check_outlined),
                  label: Text(l.attendanceCheckHistory),
                ),
              ),
              IconButton(
                tooltip: l.attendanceCacheClear,
                onPressed: enabled && !running
                    ? () => _clear(context, ref)
                    : null,
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
        ),
        const WemustAttendanceBatchBar(),
      ],
    );
  }
}

class WemustAttendanceBatchBar extends ConsumerWidget {
  const WemustAttendanceBatchBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = ref.watch(
      wemustAttendanceProvider.select(
        (state) =>
            state.batchProgress?.running == true ? state.batchProgress : null,
      ),
    );
    final l = AppLocalizations.of(context)!;
    return AnimatedSize(
      alignment: Alignment.topCenter,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: progress == null
          ? const SizedBox.shrink()
          : Card.filled(
              key: const Key('attendance-check-progress'),
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 8, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l.attendanceChecking(
                              progress.processed,
                              progress.total,
                            ),
                            style: Theme.of(context).textTheme.labelLarge,
                          ),
                        ),
                        TextButton(
                          key: const Key('attendance-check-cancel'),
                          onPressed: ref
                              .read(wemustAttendanceProvider.notifier)
                              .cancelBatchCheck,
                          child: Text(l.actionCancel),
                        ),
                      ],
                    ),
                    LinearProgressIndicator(
                      value: progress.total == 0
                          ? null
                          : progress.processed / progress.total,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}
