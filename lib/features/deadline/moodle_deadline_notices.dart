import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/features/deadline/deadline_ui.dart';
import 'package:orbit/features/deadline/moodle_sync_feedback.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/permission_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/notification_permission_service.dart';

final unreadMoodleIdsProvider = Provider<Set<String>>((ref) {
  final ids = ref.watch(
    wemustSyncProvider.select((value) {
      final sync = value.valueOrNull;
      return sync != null && sync.isSignedIn
          ? sync.settings.recentNewMoodleDeadlineIds
          : const <String>[];
    }),
  );
  return Set.unmodifiable(ids);
});

/// Only a newly committed batch creates an alert. Restoring the unread list
/// after launch or reading a single item must never replay one.
class MoodleDeadlineNoticeHost extends ConsumerWidget {
  const MoodleDeadlineNoticeHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(unreadMoodleIdsProvider.select((ids) => ids.isNotEmpty), (
      wasUnread,
      unread,
    ) {
      if (wasUnread == true && !unread) {
        unawaited(
          ref
              .read(reminderSchedulerProvider)
              .dismissNewMoodleDeadlines()
              .catchError((Object _) {}),
        );
      }
    });
    ref.listen(
      wemustSyncProvider.select((value) => value.valueOrNull?.moodleBatch),
      (_, batch) {
        if (batch == null || batch.deadlines.isEmpty) return;
        final l = AppLocalizations.of(context)!;
        final first = batch.deadlines.first;
        final title = l.moodleNewCount(batch.deadlines.length);
        final body = [
          first.subject.trim(),
          first.title.trim(),
        ].where((part) => part.isNotEmpty).join('\n');
        if (batch.automatic) {
          unawaited(
            _notify(context, ref, first.id, title, body, l.moodleSyncTitle),
          );
        } else if (isViewingUpcoming(context, ref)) {
          return;
        }
        final failures = ref
            .read(wemustSyncProvider)
            .requireValue
            .reminderFailures;
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(
            content: Consumer(
              builder: (context, ref, _) {
                final ids = ref.watch(unreadMoodleIdsProvider);
                final remaining = batch.deadlines
                    .where((d) => ids.contains(d.id))
                    .toList();
                if (remaining.isEmpty) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).hideCurrentSnackBar();
                    }
                  });
                }
                return Text(
                  [
                    remaining.isEmpty
                        ? title
                        : l.moodleNewCount(remaining.length),
                    (remaining.firstOrNull ?? first).title,
                    if (failures > 0) l.resyncPartialFailed(failures),
                  ].join('\n'),
                  maxLines: failures > 0 ? 5 : 3,
                  overflow: TextOverflow.ellipsis,
                );
              },
            ),
            action: SnackBarAction(
              label: l.moodleNewView,
              onPressed: () {
                if (!context.mounted) return;
                if (batch.deadlines.length == 1 &&
                    ref.read(unreadMoodleIdsProvider).contains(first.id)) {
                  final latest = ref
                      .read(deadlinesProvider)
                      .valueOrNull
                      ?.where(
                        (d) => d.id == first.id && !d.completed && !d.deleted,
                      )
                      .firstOrNull;
                  if (latest != null) {
                    unawaited(showDeadlineDetails(context, latest));
                    return;
                  }
                }
                openUpcomingDeadlines(context, ref);
              },
            ),
          ),
        );
      },
    );
    return child;
  }

  Future<void> _notify(
    BuildContext context,
    WidgetRef ref,
    String id,
    String title,
    String body,
    String channel,
  ) async {
    try {
      final permission = await ref
          .read(notificationPermissionServiceProvider)
          .query();
      if (permission != NotificationPermissionState.allowed ||
          !context.mounted ||
          !ref.read(unreadMoodleIdsProvider).contains(id)) {
        return;
      }
      await ref
          .read(reminderSchedulerProvider)
          .showNewMoodleDeadlines(
            title: title,
            body: body,
            channelName: channel,
          );
    } catch (_) {
      // Delivery is optional. Neither permission nor OS failures undo a sync.
    }
  }
}

class NewMoodleDeadlinesBanner extends ConsumerWidget {
  const NewMoodleDeadlinesBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ids = ref.watch(unreadMoodleIdsProvider);
    final items = ids.isEmpty
        ? const <Deadline>[]
        : [
            for (final item
                in ref.watch(deadlinesProvider).valueOrNull ??
                    const <Deadline>[])
              if (ids.contains(item.id) && !item.completed && !item.deleted)
                item,
          ];
    return AnimatedSize(
      alignment: Alignment.topCenter,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: items.isEmpty
          ? const SizedBox.shrink()
          : _card(context, ref, items),
    );
  }

  Widget _card(BuildContext context, WidgetRef ref, List<Deadline> items) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l = AppLocalizations.of(context)!;
    final first = items.first;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: Material(
        key: const Key('moodle-new-banner'),
        color: Color.lerp(colors.surface, colors.primaryContainer, .55),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.primary.withValues(alpha: .35)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => items.length == 1
              ? showDeadlineDetails(context, first)
              : showDeadlinesForDay(context, items),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 8, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  spacing: 8,
                  children: [
                    Expanded(
                      child: Text(
                        l.moodleNewCount(items.length),
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: colors.primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    TextButton(
                      key: const Key('moodle-new-dismiss'),
                      onPressed: () => acknowledgeMoodleDeadlines(
                        context,
                        ref,
                        {for (final item in items) item.id},
                      ),
                      child: Text(l.moodleNewDismiss),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        first.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                DeadlineMetadata(deadline: first),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
