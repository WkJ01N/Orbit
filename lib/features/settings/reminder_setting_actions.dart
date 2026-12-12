import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/providers/reminder_providers.dart';

Future<void> applyReminderUpdate(
  BuildContext context,
  WidgetRef ref,
  Future<int> Function() action, {
  AppLocalizations? messages,
}) async {
  final l10n = messages ?? AppLocalizations.of(context)!;
  try {
    final failures = await action();
    if (!context.mounted) {
      return;
    }
    final syncError = ref.read(lastRescheduleErrorProvider);
    final isPartialFailure =
        syncError != null && syncError.startsWith('partial:');
    final isVerifyFailure = syncError == 'verify';
    if (isVerifyFailure) {
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(l10n.reminderScheduleVerifyFailed),
        ),
      );
    } else if (syncError != null && !isPartialFailure) {
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(switch (syncError) {
            'strong' => l10n.reminderStrongDegraded,
            'maintenance' => l10n.reminderMaintenanceFailed,
            _ => l10n.reminderResyncFailedBanner,
          }),
        ),
      );
    } else if (failures > 0) {
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(l10n.resyncPartialFailed(failures)),
        ),
      );
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(l10n.reminderSyncFailed(l10n.errorDetail(e))),
        ),
      );
    }
  }
}

String reminderResyncSuccessMessage(AppLocalizations l10n, WidgetRef ref) {
  final failures = ref.read(reminderSchedulerProvider).lastScheduleFailureCount;
  if (failures > 0) {
    return l10n.resyncPartialFailed(failures);
  }

  final pending = ref.read(lastScheduledCountProvider);
  if (pending > 0) {
    return '${l10n.resyncDone} ${l10n.reminderScheduledCount(pending)}';
  }

  return l10n.resyncDone;
}
