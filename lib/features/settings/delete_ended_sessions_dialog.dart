import 'package:orbit/core/widgets/statistics_deletion_choice.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/widgets/step_confirm_dialog.dart';
import 'package:orbit/features/session/deletion_feedback.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/providers/app_providers.dart';

Future<bool> confirmDeleteEndedSessions(
  BuildContext context,
  WidgetRef ref, {
  ValueChanged<bool>? onDeleteStatistics,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final count = await ref.read(scheduleRepositoryProvider).countEndedSessions();

  if (!context.mounted) {
    return false;
  }

  if (count == 0) {
    ScaffoldMessenger.of(
      context,
    ).showAppSnackBar(SnackBar(content: Text(l10n.deleteEndedNone)));
    return false;
  }

  return confirmWithSteps(
    context,
    finalContent: StatisticsDeletionChoice(
      onChanged: (v) => onDeleteStatistics?.call(v),
    ),
    steps: [
      (l10n.deleteEndedConfirm1Title, l10n.deleteEndedConfirm1Content(count)),
      (l10n.deleteEndedConfirm2Title, l10n.deleteEndedConfirm2Content),
    ],
  );
}

Future<void> deleteEndedSessionsWithFeedback(
  BuildContext context,
  WidgetRef ref,
) async {
  final l10n = AppLocalizations.of(context)!;
  var deleteStatistics = false;
  final confirmed = await confirmDeleteEndedSessions(
    context,
    ref,
    onDeleteStatistics: (v) => deleteStatistics = v,
  );
  if (!confirmed || !context.mounted) {
    return;
  }

  try {
    final now = DateTime.now();
    final deletedIds =
        (await ref.read(scheduleRepositoryProvider).getAllSessions())
            .where((session) => !session.endAt.isAfter(now))
            .map((session) => session.id)
            .toList();
    final deleted = await ref
        .read(scheduleRepositoryProvider)
        .deleteEndedSessions(before: now, deleteStatistics: deleteStatistics);
    await rescheduleAllReminders(ref);
    refreshSchedule(ref);

    if (context.mounted) {
      showDeletionUndo(
        context: context,
        container: ProviderScope.containerOf(context),
        ids: deletedIds,
        message: l10n.deleteEndedDone(deleted),
      );
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(l10n.deleteFailed(l10n.errorDetail(e))),
        ),
      );
    }
  }
}
