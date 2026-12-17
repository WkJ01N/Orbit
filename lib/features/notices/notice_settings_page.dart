import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/settings_app_bar.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/core/widgets/settings_subpanel.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/campus_notice.dart';
import 'package:orbit/providers/campus_notice_providers.dart';
import 'package:orbit/providers/permission_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/services/notification_permission_service.dart';

String noticeChannelLabel(AppLocalizations l, NoticeChannel? c) => switch (c) {
  null => l.noticeAll,
  NoticeChannel.important => l.noticeImportant,
  NoticeChannel.notices => l.noticeLatest,
  NoticeChannel.defenses => l.noticeDefenses,
  NoticeChannel.news => l.noticeNews,
  NoticeChannel.activities => l.noticeActivities,
  NoticeChannel.offCampus => l.noticeOffCampus,
};

Future<void> setNoticeAlerts(
  BuildContext context,
  WidgetRef ref,
  bool enabled,
) async {
  final notifier = ref.read(campusNoticesProvider.notifier);
  final prefs = ref.read(campusNoticesProvider).preferences;
  if (!await notifier.configure(prefs.copyWith(enabled: enabled))) {
    if (context.mounted) _saveFailure(context);
    return;
  }
  if (!enabled || !context.mounted) return;
  if (ref.read(campusNoticesProvider.notifier) != notifier) return;
  unawaited(notifier.checkAutomatically());
  var allowed = false;
  try {
    allowed = await ref
        .read(reminderSchedulerProvider)
        .requestNoticePermission();
  } catch (_) {
    // Some devices only allow the user to grant permission in Settings.
  }
  if (!context.mounted) return;
  ref.invalidate(notificationPermissionProvider);
  if (!allowed) {
    final l = AppLocalizations.of(context)!;
    final service = ref.read(notificationPermissionServiceProvider);
    ScaffoldMessenger.of(context).showAppSnackBar(
      SnackBar(
        content: Text(l.noticePermission),
        action: SnackBarAction(
          label: l.notificationOpen,
          onPressed: () => service.openSettings().catchError((_) {}),
        ),
      ),
    );
  }
}

void _saveFailure(BuildContext context) {
  ScaffoldMessenger.of(context).showAppSnackBar(
    SnackBar(content: Text(AppLocalizations.of(context)!.noticeSaveError)),
  );
}

class NoticeSettingsTile extends ConsumerWidget {
  const NoticeSettingsTile({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => ListTile(
    key: const Key('notice-settings'),
    leading: const Icon(Icons.campaign_outlined),
    title: Text(AppLocalizations.of(context)!.noticeAlerts),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => NoticeSettingsPage.show(context),
  );
}

class NoticeSettingsPage extends ConsumerWidget {
  const NoticeSettingsPage({super.key});

  static Future<void> show(BuildContext context) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const NoticeSettingsPage()));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final inbox = ref.watch(campusNoticesProvider);
    final p = inbox.preferences;
    final notifier = ref.read(campusNoticesProvider.notifier);
    Future<void> save(NoticePreferences value) async {
      if (!await notifier.configure(value) && context.mounted) {
        _saveFailure(context);
      }
    }

    Widget filter(bool department) {
      final label = department ? l.noticeDepartments : l.noticeKeywords;
      final current = department ? p.departments : p.keywords;
      return ListTile(
        key: Key(department ? 'notice-departments' : 'notice-keywords'),
        title: Text(label),
        subtitle: current.isEmpty ? null : Text(current),
        trailing: const Icon(Icons.edit_outlined),
        onTap: () async {
          var value = current;
          final result = await showDialog<String>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(label),
              scrollable: true,
              content: TextFormField(
                initialValue: current,
                autofocus: true,
                maxLines: 3,
                minLines: 1,
                maxLength: 250,
                decoration: InputDecoration(
                  helperText: l.noticeFilterHint,
                  helperMaxLines: 4,
                ),
                onChanged: (s) => value = s,
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(l.actionCancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, value.trim()),
                  child: Text(l.reminderSave),
                ),
              ],
            ),
          );
          if (result == null ||
              !context.mounted ||
              ref.read(campusNoticesProvider.notifier) != notifier) {
            return;
          }
          await save(
            department
                ? p.copyWith(departments: result)
                : p.copyWith(keywords: result),
          );
        },
      );
    }

    return BackgroundScaffold(
      appBar: settingsAppBar(context, title: l.noticeAlerts),
      body: !inbox.ready
          ? const Center(child: CircularProgressIndicator())
          : !inbox.signedIn
          ? Center(child: Text(l.noticeSignIn))
          : ListView(
              padding: settingsListPadding(context),
              children: [
                SettingsGroup(
                  horizontalMargin: 0,
                  children: [
                    SwitchListTile(
                      key: const Key('notice-alert-toggle'),
                      title: Text(l.noticeSystem),
                      value: p.enabled,
                      onChanged: (v) => setNoticeAlerts(context, ref, v),
                    ),
                    if (p.enabled &&
                        ref.watch(notificationPermissionProvider).valueOrNull ==
                            NotificationPermissionState.denied)
                      ListTile(
                        title: Text(l.noticePermission),
                        trailing: const Icon(Icons.open_in_new),
                        onTap: () => ref
                            .read(notificationPermissionServiceProvider)
                            .openSettings()
                            .catchError((_) {}),
                      ),
                    SettingsSubpanel(
                      expanded: p.enabled,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  l.noticeChannels,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                                const SizedBox(height: 12),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    for (final c in NoticeChannel.values)
                                      FilterChip(
                                        label: Text(noticeChannelLabel(l, c)),
                                        selected: p.channels.contains(c),
                                        onSelected:
                                            p.channels.length == 1 &&
                                                p.channels.contains(c)
                                            ? null
                                            : (on) => save(
                                                p.copyWith(
                                                  channels: on
                                                      ? [...p.channels, c]
                                                      : (p.channels.toList()
                                                          ..remove(c)),
                                                ),
                                              ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const Divider(height: 1, indent: 16, endIndent: 16),
                          filter(true),
                          const Divider(height: 1, indent: 16, endIndent: 16),
                          filter(false),
                        ],
                      ),
                    ),
                  ],
                ),
                SettingsDescription(l.noticeTiming, small: true),
              ],
            ),
    );
  }
}
