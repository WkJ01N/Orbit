import 'package:orbit/core/widgets/statistics_deletion_choice.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/features/archive/archive_actions.dart';
import 'package:orbit/models/orbit_feature_text.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/formatters/date_time_formatters.dart';
import 'package:orbit/features/session/session_metadata.dart';
import 'package:orbit/features/session/session_edit_sheet.dart';
import 'package:orbit/features/session/deletion_feedback.dart';
import 'package:orbit/features/session/course_scope_dialog.dart';
import 'package:orbit/features/session/session_note_sheet.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/course_operation.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/models/course_quick_actions.dart';
export 'package:orbit/models/course_quick_actions.dart' show SessionAction;

class SessionActionMenu {
  static Future<void> show({
    required BuildContext context,
    required WidgetRef ref,
    required CourseSession session,
    Offset? position,
    VoidCallback? onDeleted,
  }) async {
    final l10n = AppLocalizations.of(context)!;
    final action = await _pickAction(context, l10n, position);

    if (!context.mounted || action == null) {
      return;
    }

    await perform(
      context: context,
      ref: ref,
      session: session,
      action: action,
      onDeleted: onDeleted,
    );
  }

  static Future<bool> perform({
    required BuildContext context,
    required WidgetRef ref,
    required CourseSession session,
    required SessionAction action,
    VoidCallback? onDeleted,
  }) async {
    switch (action) {
      case SessionAction.edit:
        await SessionEditSheet.showEdit(context, session);
      case SessionAction.note:
        await SessionNoteSheet.show(context, session);
      case SessionAction.archive:
        await archiveCourseAction(
          context,
          ProviderScope.containerOf(context),
          session,
        );
      case SessionAction.delete:
        final container = ProviderScope.containerOf(context);
        final deleted = await _confirmDelete(context, container, session);
        if (deleted) {
          onDeleted?.call();
        }
        return deleted;
    }
    return false;
  }

  static Future<SessionAction?> _pickAction(
    BuildContext context,
    AppLocalizations l10n,
    Offset? position,
  ) async {
    final desktop = switch (Theme.of(context).platform) {
      TargetPlatform.windows ||
      TargetPlatform.macOS ||
      TargetPlatform.linux => true,
      _ => false,
    };
    if (desktop && position != null) {
      return showMenu<SessionAction>(
        context: context,
        position: RelativeRect.fromLTRB(
          position.dx,
          position.dy,
          position.dx + 1,
          position.dy + 1,
        ),
        items: _menuItems(l10n, context),
      );
    }

    return showAdaptiveBottomSheet<SessionAction>(
      context: context,
      builder: (context) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(l10n.editSession),
              onTap: () => Navigator.pop(context, SessionAction.edit),
            ),
            ListTile(
              leading: const Icon(Icons.sticky_note_2_outlined),
              title: Text(l10n.addSessionNote),
              onTap: () => Navigator.pop(context, SessionAction.note),
            ),
            ListTile(
              leading: const Icon(Icons.archive_outlined),
              title: Text(OrbitFeatureText.of(context).archive),
              onTap: () => Navigator.pop(context, SessionAction.archive),
            ),
            ListTile(
              leading: Icon(
                Icons.delete_outline,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(l10n.deleteSession),
              onTap: () => Navigator.pop(context, SessionAction.delete),
            ),
          ],
        ),
      ),
    );
  }

  static List<PopupMenuEntry<SessionAction>> _menuItems(
    AppLocalizations l10n,
    BuildContext context,
  ) {
    final errorColor = Theme.of(context).colorScheme.error;
    return [
      PopupMenuItem(
        value: SessionAction.edit,
        child: Row(
          children: [
            const Icon(Icons.edit_outlined, size: 20),
            const SizedBox(width: 12),
            Text(l10n.editSession),
          ],
        ),
      ),
      PopupMenuItem(
        value: SessionAction.note,
        child: Row(
          children: [
            const Icon(Icons.sticky_note_2_outlined, size: 20),
            const SizedBox(width: 12),
            Text(l10n.addSessionNote),
          ],
        ),
      ),
      PopupMenuItem(
        value: SessionAction.archive,
        child: Row(
          children: [
            const Icon(Icons.archive_outlined, size: 20),
            const SizedBox(width: 12),
            Text(OrbitFeatureText.of(context).archive),
          ],
        ),
      ),
      PopupMenuItem(
        value: SessionAction.delete,
        child: Row(
          children: [
            Icon(Icons.delete_outline, size: 20, color: errorColor),
            const SizedBox(width: 12),
            Text(l10n.deleteSession),
          ],
        ),
      ),
    ];
  }

  static Future<bool> confirmAndDelete({
    required BuildContext context,
    required ProviderContainer container,
    required CourseSession session,
  }) {
    return _confirmDelete(context, container, session);
  }

  static Future<bool> _confirmDelete(
    BuildContext context,
    ProviderContainer container,
    CourseSession session,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final repository = container.read(scheduleRepositoryProvider);
    var scope = CourseOperationScope.single;
    final allMatching = await repository.getCourseSeries(
      session,
      CourseOperationScope.all,
    );
    if (!context.mounted) return false;
    if (allMatching.length > 1) {
      final selectedScope = await showCourseScopeDialog(context);
      if (selectedScope == null || !context.mounted) return false;
      scope = selectedScope;
    }
    final targets = await repository.getCourseSeries(session, scope);
    if (!context.mounted) return false;
    final dateLabel = formatIsoDate(session.startAt);
    final timeLabel = sessionTimeRangeLabel(session);
    final room = session.room.trim();

    var deleteStatistics = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.deleteSessionConfirmTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              targets.length > 1
                  ? l10n.courseOperationSummary(
                      targets.length,
                      formatIsoDate(targets.first.date),
                      formatIsoDate(targets.last.date),
                      0,
                    )
                  : l10n.deleteSessionConfirmContent(
                      session.courseName,
                      dateLabel,
                      timeLabel,
                      room.isEmpty ? '' : '\n$room',
                    ),
            ),
            StatisticsDeletionChoice(onChanged: (v) => deleteStatistics = v),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.actionCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            child: Text(l10n.actionDelete),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        final result = await repository.deleteCourseSeries(
          selected: session,
          scope: scope,
          deleteStatistics: deleteStatistics,
        );
        refreshScheduleContainer(container);
        if (context.mounted) {
          final baseMessage = result.affectedCount > 1
              ? l10n.courseBatchDeleted(result.affectedCount)
              : l10n.sessionDeleted;
          showDeletionUndo(
            context: context,
            container: container,
            ids: targets.map((target) => target.id).toList(),
            message: baseMessage,
          );
        }
        container.read(reminderSettingsProvider.notifier).scheduleResync();
        return true;
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showAppSnackBar(
            SnackBar(
              duration: const Duration(seconds: 6),
              content: Text(l10n.deleteFailed(l10n.errorDetail(e))),
            ),
          );
        }
        return false;
      }
    }
    return false;
  }
}
