import 'package:orbit/core/motion/retained_page_switcher.dart';
import 'package:orbit/core/motion/category_entrance.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/providers/launch_providers.dart';
import 'package:orbit/models/launch_settings.dart';
import 'package:orbit/features/settings/course_quick_action_settings_page.dart';
import 'package:orbit/models/navigation_assist_text.dart';
import 'package:orbit/models/deadline_strong_text.dart';
import 'package:orbit/features/settings/update_page.dart';
import 'package:orbit/features/notices/notice_settings_page.dart';
import 'package:orbit/models/sync_update_text.dart';
import 'package:orbit/core/widgets/settings_choice_tile.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/app_info.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/error_state.dart';
import 'package:orbit/core/widgets/reminder_resync_banner.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/core/widgets/settings_slider.dart';
import 'package:orbit/core/widgets/settings_subpanel.dart';
import 'package:orbit/core/widgets/notification_permission_banner.dart';
import 'package:orbit/features/settings/battery_disable_dialog.dart';
import 'package:orbit/features/settings/check_in_disable_dialog.dart';
import 'package:orbit/features/settings/check_in_template_sheet.dart';
import 'package:orbit/features/settings/class_lead_template_sheet.dart';
import 'package:orbit/features/settings/next_day_summary_template_sheet.dart';
import 'package:orbit/features/settings/reminder_setting_actions.dart';
import 'package:orbit/features/settings/settings_appearance_section.dart';
import 'package:orbit/features/settings/settings_data_section.dart';
import 'package:orbit/features/settings/settings_category_viewport.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/grid_density.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/models/grid_action_text.dart';
import 'package:orbit/models/reminder_permission_status.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/features/settings/custom_reminders_page.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/features/grid/week_calendar_utils.dart';
import 'package:orbit/services/android_reminder_guard.dart';
import 'package:orbit/services/android_native_reminder_service.dart';
import 'package:orbit/services/schedule_layout_engine.dart';
import 'package:url_launcher/url_launcher.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final settingsAsync = ref.watch(reminderSettingsProvider);

    return Scaffold(
      appBar: BackgroundAppBar(
        child: AppBar(title: PageModule(child: Text(l10n.settingsTitle))),
      ),
      body: settingsAsync.when(
        data: (settings) => _SettingsBody(settings: settings),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => PageModule(
          child: ErrorState(
            message: l10n.settingsLoadFailed(l10n.errorDetail(e)),
            retryLabel: l10n.actionRetry,
            onRetry: () => ref.invalidate(reminderSettingsProvider),
          ),
        ),
      ),
    );
  }
}

class _SettingsBody extends ConsumerStatefulWidget {
  const _SettingsBody({required this.settings});

  final ReminderSettings settings;

  @override
  ConsumerState<_SettingsBody> createState() => _SettingsBodyState();
}

class _SettingsBodyState extends ConsumerState<_SettingsBody> {
  int _selectedCategory = 0;
  void _selectCategory(int value) {
    if (value != _selectedCategory) setState(() => _selectedCategory = value);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final settings = widget.settings;
    final currentLocale = ref.watch(localeProvider);
    final rescheduleError = ref.watch(lastRescheduleErrorProvider);
    final notifier = ref.read(reminderSettingsProvider.notifier);
    final layout = ref.watch(
      scheduleDisplaySettingsProvider.select((value) => value.narrowLayout),
    );
    final showUpcomingDate = ref.watch(
      scheduleDisplaySettingsProvider.select(
        (value) => value.showUpcomingCourseDate,
      ),
    );
    final motion = ref.watch(launchSettingsProvider);
    return Column(
      children: [
        PageModule(
          child: BackgroundRegion(
            region: BackgroundRegionId.categories,
            child: _SettingsCategoryTabs(
              selectedIndex: _selectedCategory,
              onSelected: _selectCategory,
            ),
          ),
        ),
        Expanded(
          child: RetainedPageSwitcher(
            immediate: ref.watch(pageTransitionSuppressedProvider),
            index: _selectedCategory,
            itemCount: 4,
            keepOutgoingTickers: true,
            keyPrefix: 'settings-category-layer',
            style: motion.pageTransitionStyle,
            duration: motion.transitionDurationFor(3),
            builder: (context, category, transition) => CategoryEntranceHost(
              transition: transition,
              child: BackgroundRegion(
                key: Key('settings-category-content-$category'),
                region: BackgroundRegionId.content,
                child: SettingsCategoryViewport(
                  active: transition.active,
                  scrollKey: PageStorageKey(
                    'settings-category-scroll-$category',
                  ),
                  children: [
                    if (category == 0) ...[
                      PageModule(
                        child: ListTile(
                          leading: const Icon(Icons.system_update),
                          title: Text(SyncUpdateText.of(context).check),
                          subtitle: const Text(
                            '$kAppVersion ($kAppBuildNumber)',
                          ),
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => const UpdatePage(),
                            ),
                          ),
                        ),
                      ),
                      SettingsGroup(
                        title: l10n.sectionLanguage,
                        children: [
                          SettingsChoiceTile(
                            title: Text(l10n.languageTitle),
                            subtitle: Text(l10n.languageSubtitle),
                            trailing: SettingsDropdown<Locale>(
                              value: _matchingLocale(currentLocale),
                              onChanged: (locale) async {
                                if (locale == null) {
                                  return;
                                }
                                final targetL10n = lookupL10n(locale);
                                await ref
                                    .read(localeProvider.notifier)
                                    .setLocale(locale);
                                if (!context.mounted) {
                                  return;
                                }
                                await applyReminderUpdate(
                                  context,
                                  ref,
                                  () => ref
                                      .read(reminderSettingsProvider.notifier)
                                      .resyncReminders(),
                                  messages: targetL10n,
                                );
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showAppSnackBar(
                                    SnackBar(
                                      content: Text(
                                        targetL10n.languageChangedResynced,
                                      ),
                                    ),
                                  );
                                }
                              },
                              items: supportedAppLocales
                                  .map(
                                    (locale) => DropdownMenuItem(
                                      value: locale,
                                      child: Text(
                                        languageOptionLabel(l10n, locale),
                                      ),
                                    ),
                                  )
                                  .toList(),
                            ),
                          ),
                        ],
                      ),
                      const SettingsAppearanceSection(),
                    ],
                    if (category == 1) ...[
                      SettingsGroup(
                        title: l10n.settingsNavigationGroup,
                        children: const [
                          _GridDefaultWeekTile(),
                          _WeekStartDayTile(),
                          _PageVisibilityTile(upcoming: true),
                          _PageVisibilityTile(upcoming: false),
                        ],
                      ),
                      SettingsGroup(
                        title: l10n.settingsLayoutGroup,
                        children: [
                          _GridDensityTile(),
                          _ScheduleVerticalScaleTile(),
                          _ScheduleNarrowLayoutTile(),
                          SettingsSubpanel(
                            enabled: layout == NarrowScheduleLayout.adaptive,
                            child: const Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _ScheduleMultiDayCountTile(),
                                _ScheduleShowEmptyDaysTile(),
                              ],
                            ),
                          ),
                          _StrongCardGradientTile(),
                          if (Theme.of(context).platform ==
                                  TargetPlatform.android ||
                              Theme.of(context).platform == TargetPlatform.iOS)
                            CourseQuickActionSettingsTile(),
                        ],
                      ),
                      SettingsGroup(
                        title: l10n.navUpcoming,
                        children: [
                          const _UpcomingCourseDateTile(),
                          SettingsSubpanel(
                            expanded: showUpcomingDate,
                            child: const _UpcomingDateDisplayTile(),
                          ),
                          const _UpcomingPullRefreshTile(),
                          const _NoticePullDistanceTile(),
                          const _BackToTopPositionTile(),
                        ],
                      ),
                    ],
                    if (category == 2) ...[
                      if (rescheduleError != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: ReminderResyncBanner(
                            error: rescheduleError,
                            onResync: () => _resyncReminders(context, ref),
                          ),
                        ),
                      SettingsGroup(
                        title: l10n.strongClassLead,
                        children: [
                          PageModule(
                            child: SwitchListTile(
                              title: Text(l10n.enableReminders),
                              subtitle: Text(l10n.enableRemindersSubtitle),
                              value: settings.enabled,
                              onChanged: (enabled) => applyReminderUpdate(
                                context,
                                ref,
                                () => notifier.setEnabled(enabled),
                              ),
                            ),
                          ),
                          SettingsSubpanel(
                            expanded: settings.enabled,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SettingsChoiceTile(
                                  enabled: settings.enabled,
                                  title: Text(l10n.leadTimeTitle),
                                  subtitle: Text(
                                    l10n.leadTimeSubtitle(settings.leadMinutes),
                                  ),
                                  trailing: SettingsDropdown<int>(
                                    value: _effectiveLeadMinutes(
                                      settings.leadMinutes,
                                    ),
                                    onChanged: settings.enabled
                                        ? (value) {
                                            if (value != null) {
                                              applyReminderUpdate(
                                                context,
                                                ref,
                                                () => notifier
                                                    .updateLeadMinutes(value),
                                              );
                                            }
                                          }
                                        : null,
                                    items: ReminderSettings.leadMinuteOptions
                                        .map(
                                          (min) => DropdownMenuItem(
                                            value: min,
                                            child: Text(
                                              l10n.leadTimeOption(min),
                                            ),
                                          ),
                                        )
                                        .toList(),
                                  ),
                                ),
                                PageModule(
                                  child: ListTile(
                                    enabled: settings.enabled,
                                    title: Text(
                                      l10n.classLeadCustomizeTemplates,
                                    ),
                                    subtitle: Text(
                                      l10n.classLeadCustomizeTemplatesSubtitle,
                                    ),
                                    trailing: const Icon(Icons.edit_outlined),
                                    onTap: settings.enabled
                                        ? () => ClassLeadTemplateSheet.show(
                                            context,
                                            settings: settings,
                                          )
                                        : null,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      SettingsGroup(
                        title: l10n.strongCheckIn,
                        children: [
                          PageModule(
                            child: SwitchListTile(
                              title: Text(l10n.enableCheckInReminder),
                              subtitle: Text(
                                l10n.enableCheckInReminderSubtitle,
                              ),
                              value: settings.checkInReminderEnabled,
                              onChanged: (enabled) async {
                                if (enabled) {
                                  await applyReminderUpdate(
                                    context,
                                    ref,
                                    () => notifier.setCheckInReminderEnabled(
                                      true,
                                    ),
                                  );
                                  return;
                                }
                                final confirmed =
                                    await confirmDisableCheckInReminder(
                                      context,
                                    );
                                if (confirmed && context.mounted) {
                                  await applyReminderUpdate(
                                    context,
                                    ref,
                                    () => notifier.setCheckInReminderEnabled(
                                      false,
                                    ),
                                  );
                                }
                              },
                            ),
                          ),
                          SettingsSubpanel(
                            expanded: settings.checkInReminderEnabled,
                            child: PageModule(
                              child: ListTile(
                                enabled: settings.checkInReminderEnabled,
                                title: Text(l10n.checkInCustomizeTemplates),
                                subtitle: Text(
                                  l10n.checkInCustomizeTemplatesSubtitle,
                                ),
                                trailing: const Icon(Icons.edit_outlined),
                                onTap: settings.checkInReminderEnabled
                                    ? () => CheckInTemplateSheet.show(
                                        context,
                                        settings: settings,
                                      )
                                    : null,
                              ),
                            ),
                          ),
                        ],
                      ),
                      SettingsGroup(
                        title: l10n.strongSummary,
                        children: [
                          PageModule(
                            child: SwitchListTile(
                              title: Text(l10n.enableNextDaySummary),
                              subtitle: Text(l10n.enableNextDaySummarySubtitle),
                              value: settings.nextDaySummaryEnabled,
                              onChanged: (enabled) => applyReminderUpdate(
                                context,
                                ref,
                                () =>
                                    notifier.setNextDaySummaryEnabled(enabled),
                              ),
                            ),
                          ),
                          SettingsSubpanel(
                            expanded: settings.nextDaySummaryEnabled,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                PageModule(
                                  child: ListTile(
                                    enabled: settings.nextDaySummaryEnabled,
                                    title: Text(l10n.nextDaySummaryTimeTitle),
                                    subtitle: Text(
                                      l10n.nextDaySummaryTimeSubtitle(
                                        settings.nextDaySummaryTimeLabel,
                                      ),
                                    ),
                                    trailing: const Icon(Icons.schedule),
                                    onTap: settings.nextDaySummaryEnabled
                                        ? () => _pickNextDaySummaryTime(
                                            context,
                                            ref,
                                          )
                                        : null,
                                  ),
                                ),
                                PageModule(
                                  child: SwitchListTile(
                                    title: Text(l10n.nextDayRemindWhenNoClass),
                                    subtitle: Text(
                                      l10n.nextDayRemindWhenNoClassSubtitle,
                                    ),
                                    value: settings.nextDayRemindWhenNoClass,
                                    onChanged: settings.nextDaySummaryEnabled
                                        ? (enabled) => applyReminderUpdate(
                                            context,
                                            ref,
                                            () => notifier
                                                .setNextDayRemindWhenNoClass(
                                                  enabled,
                                                ),
                                          )
                                        : null,
                                  ),
                                ),
                                PageModule(
                                  child: ListTile(
                                    enabled: settings.nextDaySummaryEnabled,
                                    title: Text(l10n.nextDayCustomizeTemplates),
                                    subtitle: Text(
                                      l10n.nextDayCustomizeTemplatesSubtitle,
                                    ),
                                    trailing: const Icon(Icons.edit_outlined),
                                    onTap: settings.nextDaySummaryEnabled
                                        ? () =>
                                              NextDaySummaryTemplateSheet.show(
                                                context,
                                                settings: settings,
                                              )
                                        : null,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const CustomRemindersSettingsTiles(),
                      SettingsGroup(
                        title: l10n.settingsMaintenanceGroup,
                        children: [
                          const NotificationPermissionSettingsTiles(),
                          const Divider(indent: 16, endIndent: 16),
                          const NoticeSettingsTile(),
                          const Divider(indent: 16, endIndent: 16),
                          PageModule(
                            child: ListTile(
                              enabled:
                                  settings.enabled ||
                                  settings.checkInReminderEnabled ||
                                  settings.nextDaySummaryEnabled,
                              title: Text(l10n.resyncReminders),
                              subtitle: Text(l10n.resyncRemindersSubtitle),
                              trailing: const Icon(Icons.refresh),
                              onTap:
                                  (settings.enabled ||
                                      settings.checkInReminderEnabled ||
                                      settings.nextDaySummaryEnabled)
                                  ? () => _resyncReminders(context, ref)
                                  : null,
                            ),
                          ),
                        ],
                      ),
                      if (Platform.isAndroid)
                        SettingsGroup(
                          title: l10n.sectionAndroidBackground,
                          children: [_AndroidBackgroundSection()],
                        ),
                    ],
                    if (category == 3) ...[
                      const SettingsDataSection(),
                      const SizedBox(height: 16),
                      _SettingsFooter(l10n: l10n),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  int _effectiveLeadMinutes(int saved) {
    if (ReminderSettings.leadMinuteOptions.contains(saved)) {
      return saved;
    }
    return ReminderSettings.leadMinuteOptions.first;
  }

  Locale _matchingLocale(Locale current) {
    final key = localeStorageKey(current);
    return supportedAppLocales.firstWhere(
      (locale) => localeStorageKey(locale) == key,
      orElse: () => defaultLocale,
    );
  }

  Future<void> _pickNextDaySummaryTime(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final current =
        ref.read(reminderSettingsProvider).value ?? const ReminderSettings();
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: current.nextDaySummaryHour,
        minute: current.nextDaySummaryMinute,
      ),
    );
    if (picked != null && context.mounted) {
      await applyReminderUpdate(
        context,
        ref,
        () => ref
            .read(reminderSettingsProvider.notifier)
            .setNextDaySummaryTime(picked),
      );
    }
  }

  Future<void> _resyncReminders(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    await applyReminderUpdate(
      context,
      ref,
      () => ref.read(reminderSettingsProvider.notifier).resyncReminders(),
    );
    if (!context.mounted) {
      return;
    }
    final syncError = ref.read(lastRescheduleErrorProvider);
    // 'partial:N' is a partial-failure sentinel (see reminder_providers.dart);
    // a real exception stores the full error string.
    final isFullFailure =
        syncError != null && !syncError.startsWith('partial:');
    if (!isFullFailure) {
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(
          content: PageModule(
            child: Text(reminderResyncSuccessMessage(l10n, ref)),
          ),
        ),
      );
    }
  }
}

class _SettingsCategoryTabs extends ConsumerWidget {
  const _SettingsCategoryTabs({
    required this.selectedIndex,
    required this.onSelected,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final isLight = colors.brightness == Brightness.light;
    final selectedFill = colors.primaryContainer.withValues(alpha: .72);
    final selectedForeground = isLight
        ? colors.onPrimaryContainer
        : colors.primary;
    final motion = ref.watch(launchSettingsProvider);
    final suppressMotion =
        MediaQuery.disableAnimationsOf(context) ||
        ref.watch(pageTransitionSuppressedProvider);
    final iconDuration = suppressMotion
        ? Duration.zero
        : motion.transitionDurationFor(
            3,
            baseline: const Duration(milliseconds: 160),
          );
    final indicatorDuration =
        suppressMotion ||
            motion.pageTransitionStyle != PageTransitionStyle.slideFade
        ? Duration.zero
        : motion.transitionDurationFor(3);
    final items = [
      (
        icon: Icons.tune_outlined,
        selectedIcon: Icons.tune,
        label: l10n.settingsCategoryGeneral,
      ),
      (
        icon: Icons.calendar_view_week_outlined,
        selectedIcon: Icons.calendar_view_week,
        label: l10n.sectionSchedule,
      ),
      (
        icon: Icons.notifications_outlined,
        selectedIcon: Icons.notifications,
        label: l10n.sectionReminders,
      ),
      (
        icon: Icons.storage_outlined,
        selectedIcon: Icons.storage,
        label: l10n.sectionData,
      ),
    ];

    return Material(
      key: const Key('settings-category-tabs'),
      color: BackgroundPageScope.color(
        context,
        BackgroundRegionId.categories,
        colors.surface,
      ),
      child: Container(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: colors.outlineVariant)),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth < 520) {
              return SizedBox(
                height: 56,
                child: Stack(
                  children: [
                    AnimatedPositionedDirectional(
                      duration: indicatorDuration,
                      curve: Curves.easeOutCubic,
                      start:
                          (constraints.maxWidth / items.length) *
                              (selectedIndex + .5) -
                          (isLight ? 24 : 16),
                      bottom: isLight ? 10 : 0,
                      width: isLight ? 48 : 32,
                      height: isLight ? 36 : 3,
                      child: DecoratedBox(
                        key: Key('settings-category-indicator-$selectedIndex'),
                        decoration: BoxDecoration(
                          color: isLight ? selectedFill : colors.primary,
                          borderRadius: isLight
                              ? const BorderRadius.all(Radius.circular(18))
                              : const BorderRadius.vertical(
                                  top: Radius.circular(3),
                                ),
                        ),
                      ),
                    ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var index = 0; index < items.length; index++)
                          Expanded(
                            child: Tooltip(
                              message: items[index].label,
                              child: Semantics(
                                selected: selectedIndex == index,
                                label: items[index].label,
                                button: true,
                                child: InkWell(
                                  key: Key('settings-category-$index'),
                                  onTap: () => onSelected(index),
                                  child: Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      AnimatedSwitcher(
                                        duration: iconDuration,
                                        switchInCurve: Curves.easeOutCubic,
                                        switchOutCurve: Curves.easeInCubic,
                                        child: Icon(
                                          selectedIndex == index
                                              ? items[index].selectedIcon
                                              : items[index].icon,
                                          key: ValueKey(selectedIndex == index),
                                          size: 21,
                                          color: selectedIndex == index
                                              ? selectedForeground
                                              : colors.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              );
            }

            return DefaultTabController(
              length: items.length,
              initialIndex: selectedIndex,
              child: TabBar(
                dividerHeight: 0,
                indicator: isLight
                    ? ShapeDecoration(
                        color: selectedFill,
                        shape: const StadiumBorder(),
                      )
                    : null,
                indicatorSize: isLight ? TabBarIndicatorSize.tab : null,
                indicatorPadding: isLight
                    ? const EdgeInsets.symmetric(horizontal: 8, vertical: 12)
                    : EdgeInsets.zero,
                labelColor: isLight ? selectedForeground : null,
                onTap: onSelected,
                tabs: [
                  for (var index = 0; index < items.length; index++)
                    _SettingsTab(
                      key: Key('settings-category-$index'),
                      icon: items[index].icon,
                      label: items[index].label,
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _SettingsTab extends StatelessWidget {
  const _SettingsTab({super.key, required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Tab(
      height: 64,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 19),
          const SizedBox(height: 4),
          PageModule(
            child: Text(label, maxLines: 1, overflow: TextOverflow.fade),
          ),
        ],
      ),
    );
  }
}

class _GridDefaultWeekTile extends ConsumerWidget {
  const _GridDefaultWeekTile();

  String _modeLabel(AppLocalizations l10n, GridDefaultWeekMode mode) {
    return switch (mode) {
      GridDefaultWeekMode.smart => l10n.gridDefaultWeekSmart,
      GridDefaultWeekMode.current => l10n.gridDefaultWeekCurrent,
      GridDefaultWeekMode.earliest => l10n.gridDefaultWeekEarliest,
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final mode = ref.watch(gridDefaultWeekModeProvider);

    return SettingsChoiceTile(
      title: Text(l10n.gridDefaultWeekTitle),
      subtitle: Text(l10n.gridDefaultWeekSubtitle),
      trailing: SettingsDropdown<GridDefaultWeekMode>(
        value: mode,
        onChanged: (value) {
          if (value != null) {
            ref.read(gridDefaultWeekModeProvider.notifier).setMode(value);
            ref.read(selectedWeekStartProvider.notifier).state = null;
          }
        },
        items: GridDefaultWeekMode.values
            .map(
              (item) => DropdownMenuItem(
                value: item,
                child: Text(_modeLabel(l10n, item)),
              ),
            )
            .toList(),
      ),
    );
  }
}

class _WeekStartDayTile extends ConsumerWidget {
  const _WeekStartDayTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final startDay = ref.watch(weekStartDayProvider);

    return SettingsChoiceTile(
      title: Text(l10n.weekStartDayTitle),
      subtitle: Text(l10n.weekStartDaySubtitle),
      trailing: SettingsDropdown<int>(
        value: startDay,
        onChanged: (value) {
          if (value != null) {
            ref.read(weekStartDayProvider.notifier).setWeekStartDay(value);
          }
        },
        items: [
          DropdownMenuItem(
            value: DateTime.monday,
            child: Text(l10n.weekStartMonday),
          ),
          DropdownMenuItem(
            value: DateTime.sunday,
            child: Text(l10n.weekStartSunday),
          ),
        ],
      ),
    );
  }
}

class _GridDensityTile extends ConsumerWidget {
  const _GridDensityTile();

  String _label(AppLocalizations l10n, GridDensity density) {
    return switch (density) {
      GridDensity.compact => l10n.gridDensityCompact,
      GridDensity.standard => l10n.gridDensityStandard,
      GridDensity.comfortable => l10n.gridDensityComfortable,
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final density = ref.watch(gridDensityProvider);

    return SettingsChoiceTile(
      title: Text(l10n.gridDensityTitle),
      subtitle: Text(l10n.gridDensitySubtitle),
      trailing: SettingsDropdown<GridDensity>(
        value: density,
        onChanged: (value) {
          if (value != null) {
            ref.read(gridDensityProvider.notifier).setDensity(value);
          }
        },
        items: GridDensity.values
            .map(
              (item) => DropdownMenuItem(
                value: item,
                child: Text(_label(l10n, item)),
              ),
            )
            .toList(),
      ),
    );
  }
}

class _ScheduleVerticalScaleTile extends ConsumerStatefulWidget {
  const _ScheduleVerticalScaleTile();

  @override
  ConsumerState<_ScheduleVerticalScaleTile> createState() =>
      _ScheduleVerticalScaleTileState();
}

class _ScheduleVerticalScaleTileState
    extends ConsumerState<_ScheduleVerticalScaleTile> {
  int? _preview;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final saved = ScheduleDisplaySettings.normalizeVerticalScalePercent(
      ref.watch(scheduleDisplaySettingsProvider).verticalScalePercent,
    );
    final percent = _preview ?? saved;
    final fit = ref.watch(scheduleDisplaySettingsProvider).fitToPage;
    final notifier = ref.read(scheduleDisplaySettingsProvider.notifier);
    return Padding(
      key: const Key('schedule-vertical-scale-setting'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: PageModule(
                  child: Text(
                    l10n.scheduleVerticalScaleTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              PageModule(
                child: Text(
                  '$percent%',
                  key: const Key('schedule-vertical-scale-value'),
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          PageModule(
            child: Text(
              l10n.scheduleVerticalScaleSubtitle,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          PageModule(
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              key: const Key('schedule-fit-to-page'),
              title: Text(l10n.scheduleFitPage),
              subtitle: Text(l10n.scheduleFitPageHint),
              value: fit,
              onChanged: notifier.setFitToPage,
            ),
          ),
          SettingsSubpanel(
            margin: EdgeInsets.zero,
            enabled: !fit,
            child: Semantics(
              label: l10n.scheduleVerticalScaleTitle,
              child: PageModule(
                child: SettingsSlider(
                  sliderKey: const Key('schedule-vertical-scale-slider'),
                  min: ScheduleDisplaySettings.minVerticalScalePercent,
                  max: ScheduleDisplaySettings.maxVerticalScalePercent,
                  step: ScheduleDisplaySettings.verticalScaleStep,
                  value: saved,
                  onPreview: (value) => setState(() => _preview = value),
                  onCommit: fit ? null : notifier.setVerticalScalePercent,
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: PageModule(
              child: TextButton(
                key: const Key('schedule-vertical-scale-reset'),
                onPressed: percent == 100 && !fit
                    ? null
                    : notifier.resetVerticalScale,
                child: Text(l10n.scheduleVerticalScaleReset),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScheduleNarrowLayoutTile extends ConsumerWidget {
  const _ScheduleNarrowLayoutTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(scheduleDisplaySettingsProvider);
    return SettingsChoiceTile(
      title: Text(l10n.scheduleNarrowLayoutTitle),
      subtitle: Text(l10n.scheduleNarrowLayoutSubtitle),
      trailing: SettingsDropdown<NarrowScheduleLayout>(
        value: settings.narrowLayout,
        onChanged: (value) {
          if (value != null) {
            ref
                .read(scheduleDisplaySettingsProvider.notifier)
                .setNarrowLayout(value);
          }
        },
        items: [
          DropdownMenuItem(
            value: NarrowScheduleLayout.compactWeek,
            child: Text(l10n.scheduleNarrowLayoutCompactWeek),
          ),
          DropdownMenuItem(
            value: NarrowScheduleLayout.adaptive,
            child: Text(l10n.scheduleNarrowLayoutAdaptive),
          ),
        ],
      ),
    );
  }
}

class _ScheduleMultiDayCountTile extends ConsumerWidget {
  const _ScheduleMultiDayCountTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(scheduleDisplaySettingsProvider);
    final maxCount = maxMultiDayCountForWidth(MediaQuery.sizeOf(context).width);
    final effectiveValue = settings.preferredMultiDayCount.clamp(1, maxCount);
    final adaptive = settings.narrowLayout == NarrowScheduleLayout.adaptive;
    return SettingsChoiceTile(
      enabled: adaptive,
      title: Text(l10n.scheduleMultiDayCountTitle),
      subtitle: Text(l10n.scheduleMultiDayCountSubtitle(maxCount)),
      trailing: SettingsDropdown<int>(
        value: effectiveValue,
        onChanged: !adaptive || maxCount <= 1
            ? null
            : (value) {
                if (value != null) {
                  ref
                      .read(scheduleDisplaySettingsProvider.notifier)
                      .setPreferredMultiDayCount(value);
                }
              },
        items: [
          for (var count = 1; count <= maxCount; count++)
            DropdownMenuItem(
              value: count,
              child: Text(l10n.scheduleDayCountOption(count)),
            ),
        ],
      ),
    );
  }
}

class _ScheduleShowEmptyDaysTile extends ConsumerWidget {
  const _ScheduleShowEmptyDaysTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(scheduleDisplaySettingsProvider);
    final adaptive = settings.narrowLayout == NarrowScheduleLayout.adaptive;
    return PageModule(
      child: SwitchListTile(
        title: Text(l10n.scheduleShowEmptyDaysTitle),
        subtitle: Text(l10n.scheduleShowEmptyDaysSubtitle),
        value: settings.showEmptyDays,
        onChanged: adaptive
            ? (value) => ref
                  .read(scheduleDisplaySettingsProvider.notifier)
                  .setShowEmptyDays(value)
            : null,
      ),
    );
  }
}

class _UpcomingCourseDateTile extends ConsumerWidget {
  const _UpcomingCourseDateTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(scheduleDisplaySettingsProvider);
    return PageModule(
      child: SwitchListTile(
        title: Text(l10n.upcomingShowCourseDateTitle),
        subtitle: Text(l10n.upcomingShowCourseDateSubtitle),
        value: settings.showUpcomingCourseDate,
        onChanged: (value) => ref
            .read(scheduleDisplaySettingsProvider.notifier)
            .setShowUpcomingCourseDate(value),
      ),
    );
  }
}

class _UpcomingDateDisplayTile extends ConsumerWidget {
  const _UpcomingDateDisplayTile();

  String _label(AppLocalizations l10n, UpcomingDateDisplay display) {
    return switch (display) {
      UpcomingDateDisplay.dateAndWeekday =>
        l10n.upcomingDateDisplayDateAndWeekday,
      UpcomingDateDisplay.dateOnly => l10n.upcomingDateDisplayDateOnly,
      UpcomingDateDisplay.weekdayOnly => l10n.upcomingDateDisplayWeekdayOnly,
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(scheduleDisplaySettingsProvider);
    return SettingsChoiceTile(
      enabled: settings.showUpcomingCourseDate,
      title: Text(l10n.upcomingDateDisplayTitle),
      subtitle: Text(l10n.upcomingDateDisplaySubtitle),
      trailing: SettingsDropdown<UpcomingDateDisplay>(
        value: settings.upcomingDateDisplay,
        onChanged: settings.showUpcomingCourseDate
            ? (value) {
                if (value != null) {
                  ref
                      .read(scheduleDisplaySettingsProvider.notifier)
                      .setUpcomingDateDisplay(value);
                }
              }
            : null,
        items: UpcomingDateDisplay.values
            .map(
              (display) => DropdownMenuItem(
                value: display,
                child: Text(_label(l10n, display)),
              ),
            )
            .toList(),
      ),
    );
  }
}

class _AndroidBackgroundSection extends ConsumerStatefulWidget {
  const _AndroidBackgroundSection();

  @override
  ConsumerState<_AndroidBackgroundSection> createState() =>
      _AndroidBackgroundSectionState();
}

class _AndroidBackgroundSectionState
    extends ConsumerState<_AndroidBackgroundSection>
    with WidgetsBindingObserver {
  bool _isIgnoringBatteryOptimizations = false;
  ReminderPermissionStatus? _permissionStatus;
  ReminderReliabilityStatus? _reliabilityStatus;
  bool _changingEnhancedMode = false;
  Future<void>? _statusRefresh;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshStatuses();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshStatuses();
    }
  }

  Future<void> _refreshStatuses({bool refreshAfterActive = false}) async {
    final active = _statusRefresh;
    if (active != null) {
      await active;
      if (refreshAfterActive && mounted) await _refreshStatuses();
      return;
    }

    late final Future<void> operation;
    operation = _performStatusRefresh().whenComplete(() {
      if (identical(_statusRefresh, operation)) _statusRefresh = null;
    });
    _statusRefresh = operation;
    await operation;
  }

  Future<void> _performStatusRefresh() async {
    final values = await Future.wait<Object?>([
      _readStatus(AndroidReminderGuard.instance.isIgnoringBatteryOptimizations),
      _readStatus(AndroidReminderGuard.instance.queryPermissionStatus),
      _readStatus(AndroidNativeReminderService.instance.reliabilityStatus),
    ]);
    if (!mounted) return;
    setState(() {
      if (values[0] case final bool ignoring) {
        _isIgnoringBatteryOptimizations = ignoring;
      }
      if (values[1] case final ReminderPermissionStatus permission) {
        _permissionStatus = permission;
      }
      if (values[2] case final ReminderReliabilityStatus reliability) {
        _reliabilityStatus = reliability;
      }
    });
  }

  Future<T?> _readStatus<T>(Future<T> Function() load) async {
    try {
      return await load();
    } catch (_) {
      return null;
    }
  }

  Future<void> _setEnhancedMode(bool enabled) async {
    final l10n = AppLocalizations.of(context)!;
    setState(() => _changingEnhancedMode = true);
    try {
      await AndroidNativeReminderService.instance.setEnhancedReminderMode(
        enabled: enabled,
        channel: l10n.androidEnhancedReminderChannel,
        title: l10n.androidEnhancedReminderNotificationTitle,
        body: l10n.androidEnhancedReminderNotificationBody,
        disable: l10n.androidEnhancedReminderDisable,
      );
      await _refreshStatuses(refreshAfterActive: true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(
            content: PageModule(
              child: Text(l10n.androidTestBackgroundReminderFailed),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _changingEnhancedMode = false);
    }
  }

  Future<void> _checkPermissions() async {
    await AndroidReminderGuard.instance.ensureReminderPermissions();
    await _refreshStatuses(refreshAfterActive: true);
    if (!mounted) {
      return;
    }
    final l10n = AppLocalizations.of(context)!;
    final status = _permissionStatus ?? ReminderPermissionStatus.unknown;
    final message = _permissionStatusMessage(l10n, status);
    ScaffoldMessenger.of(
      context,
    ).showAppSnackBar(SnackBar(content: PageModule(child: Text(message))));
    if (!status.allGranted) {
      await AndroidReminderGuard.instance.openNotificationSettings();
    }
  }

  String _permissionStatusMessage(
    AppLocalizations l10n,
    ReminderPermissionStatus status,
  ) {
    final parts = <String>[
      status.notificationsEnabled
          ? l10n.androidNotificationsEnabled
          : l10n.androidNotificationsDisabled,
      status.exactAlarmsEnabled
          ? l10n.androidExactAlarmsEnabled
          : l10n.androidExactAlarmsDisabled,
    ];
    return parts.join(localeListSeparator(Localizations.localeOf(context)));
  }

  Future<void> _onBatteryOptimizationChanged(bool enabled) async {
    if (enabled) {
      await AndroidReminderGuard.instance.requestIgnoreBatteryOptimizations();
      return;
    }

    final confirmed = await confirmDisableBatteryOptimization(context);
    if (confirmed && mounted) {
      await AndroidReminderGuard.instance.openAppBatterySettings();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: PageModule(
            child: Text(
              l10n.androidBackgroundSubtitle,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        PageModule(
          child: ListTile(
            title: Text(l10n.androidCheckReminderPermissions),
            subtitle: _permissionStatus == null
                ? null
                : Text(_permissionStatusMessage(l10n, _permissionStatus!)),
            trailing: const Icon(Icons.notifications_active_outlined),
            onTap: _checkPermissions,
          ),
        ),
        PageModule(
          child: SwitchListTile(
            title: Text(l10n.androidBatteryOptimization),
            subtitle: Text(
              _isIgnoringBatteryOptimizations
                  ? l10n.androidBatteryOptimizationSubtitleOn
                  : l10n.androidBatteryOptimizationSubtitleOff,
            ),
            value: _isIgnoringBatteryOptimizations,
            onChanged: _onBatteryOptimizationChanged,
          ),
        ),
        if (_reliabilityStatus?.forcedStopDetected == true)
          PageModule(
            child: Card(
              margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              color: Theme.of(context).colorScheme.errorContainer,
              child: ListTile(
                leading: Icon(
                  Icons.report_problem_outlined,
                  color: Theme.of(context).colorScheme.onErrorContainer,
                ),
                title: Text(l10n.androidForcedStopDetected),
                subtitle: Text(l10n.androidForcedStopDetectedSubtitle),
              ),
            ),
          ),
        PageModule(
          child: SwitchListTile(
            secondary: const Icon(Icons.shield_outlined),
            title: Text(l10n.androidEnhancedReminder),
            subtitle: Text(
              '${l10n.androidEnhancedReminderSubtitle}\n'
              '${l10n.androidEnhancedReminderLimit}',
            ),
            value: _reliabilityStatus?.enhancedMode ?? false,
            onChanged: _changingEnhancedMode ? null : _setEnhancedMode,
          ),
        ),
        PageModule(
          child: ListTile(
            leading: const Icon(Icons.fact_check_outlined),
            title: Text(l10n.androidReminderReliability),
            subtitle: _reliabilityStatus == null
                ? null
                : Text(
                    l10n.androidReminderReliabilityStatus(
                      _reliabilityStatus!.registeredReminderCount,
                      _reliabilityStatus!.storedReminderCount,
                    ),
                  ),
            trailing: IconButton(
              tooltip: l10n.actionRefresh,
              onPressed: _refreshStatuses,
              icon: const Icon(Icons.refresh),
            ),
          ),
        ),
        PageModule(
          child: ListTile(
            leading: const Icon(Icons.phonelink_setup_outlined),
            title: Text(l10n.androidOriginOsSettings),
            subtitle: Text(l10n.androidOriginOsSettingsSubtitle),
            trailing: const Icon(Icons.open_in_new),
            onTap: AndroidNativeReminderService.instance.openAutostartSettings,
          ),
        ),
      ],
    );
  }
}

class _SettingsFooter extends StatelessWidget {
  const _SettingsFooter({required this.l10n});

  final AppLocalizations l10n;

  Future<void> _openGithub(BuildContext context) async {
    final uri = Uri.parse(kGithubRepoUrl);
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && context.mounted) {
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          content: PageModule(child: Text(l10n.settingsGithubOpenFailed)),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final mutedStyle = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      child: Column(
        children: [
          PageModule(
            child: Text(
              l10n.settingsVersion(kAppVersion),
              style: mutedStyle,
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 12),
          PageModule(
            child: OutlinedButton.icon(
              onPressed: () => _openGithub(context),
              icon: const Icon(Icons.code, size: 18),
              label: Text(l10n.settingsGithub),
              style: OutlinedButton.styleFrom(
                foregroundColor: colorScheme.onSurfaceVariant,
                side: BorderSide(color: colorScheme.outlineVariant),
              ),
            ),
          ),
          const SizedBox(height: 16),
          PageModule(
            child: Text(
              l10n.appTagline,
              style: mutedStyle,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }
}

class _StrongCardGradientTile extends ConsumerWidget {
  const _StrongCardGradientTile();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = GridActionText.of(context);
    final settings = ref.watch(scheduleDisplaySettingsProvider);
    return SettingsChoiceTile(
      title: Text(text.gradient),
      trailing: SettingsDropdown<StrongCardGradient>(
        value: settings.strongCardGradient,
        onChanged: (v) {
          if (v != null) {
            ref
                .read(scheduleDisplaySettingsProvider.notifier)
                .setStrongCardGradient(v);
          }
        },
        items: [
          for (final v in StrongCardGradient.values)
            DropdownMenuItem(value: v, child: Text(text.gradientName(v))),
        ],
      ),
    );
  }
}

class _PageVisibilityTile extends ConsumerWidget {
  const _PageVisibilityTile({required this.upcoming});
  final bool upcoming;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(scheduleDisplaySettingsProvider);
    final t = DeadlineStrongText.of(context);
    return PageModule(
      child: SwitchListTile(
        key: ValueKey(upcoming ? 'hide-upcoming-page' : 'hide-import-page'),
        title: Text(upcoming ? t.hideUpcoming : t.hideImport),
        subtitle: Text(t.navigationHint),
        value: upcoming ? settings.hideUpcomingPage : settings.hideImportPage,
        onChanged: (value) async {
          try {
            final notifier = ref.read(scheduleDisplaySettingsProvider.notifier);
            if (upcoming) {
              await notifier.setHideUpcomingPage(value);
            } else {
              await notifier.setHideImportPage(value);
            }
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showAppSnackBar(SnackBar(content: Text(t.failed)));
            }
          }
        },
      ),
    );
  }
}

class _UpcomingPullRefreshTile extends ConsumerWidget {
  const _UpcomingPullRefreshTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final action = ref.watch(
      scheduleDisplaySettingsProvider.select(
        (settings) => settings.upcomingPullRefreshAction,
      ),
    );
    Widget optionLabel(String label) => FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Text(label, maxLines: 1),
    );
    return SettingsChoiceTile(
      key: const Key('upcoming-pull-refresh-setting'),
      title: Text(l10n.upcomingPullRefreshSetting),
      trailing: SettingsDropdown<UpcomingPullRefreshAction>(
        value: action == UpcomingPullRefreshAction.ask ? null : action,
        hint: optionLabel(l10n.upcomingPullRefreshAsk),
        items: [
          DropdownMenuItem(
            value: UpcomingPullRefreshAction.refreshOnly,
            child: optionLabel(l10n.upcomingPullRefreshOnly),
          ),
          DropdownMenuItem(
            value: UpcomingPullRefreshAction.refreshAndSync,
            child: optionLabel(l10n.upcomingPullRefreshAndSync),
          ),
        ],
        onChanged: (value) async {
          if (value == null) return;
          try {
            await ref
                .read(scheduleDisplaySettingsProvider.notifier)
                .setUpcomingPullRefreshAction(value);
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showAppSnackBar(
                SnackBar(content: Text(l10n.upcomingPullRefreshSaveFailed)),
                isError: true,
              );
            }
          }
        },
      ),
    );
  }
}

class _NoticePullDistanceTile extends ConsumerStatefulWidget {
  const _NoticePullDistanceTile();
  @override
  ConsumerState<_NoticePullDistanceTile> createState() =>
      _NoticePullDistanceTileState();
}

class _NoticePullDistanceTileState
    extends ConsumerState<_NoticePullDistanceTile> {
  int? _drag;

  Future<void> _save(int distance) async {
    try {
      await ref
          .read(scheduleDisplaySettingsProvider.notifier)
          .setNoticePullDistance(distance);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context)!.upcomingPullRefreshSaveFailed,
            ),
          ),
          isError: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final saved = ref.watch(
      scheduleDisplaySettingsProvider.select((s) => s.noticePullDistance),
    );
    final distance = _drag ?? saved;
    const min = ScheduleDisplaySettings.minNoticePull;
    const max = ScheduleDisplaySettings.maxNoticePull;
    const initial = ScheduleDisplaySettings.defaultNoticePull;
    return PageModule(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l.noticePullDistance,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '$distance dp',
                  key: const Key('notice-pull-value'),
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                IconButton(
                  key: const Key('notice-pull-reset'),
                  tooltip: l.scheduleVerticalScaleReset,
                  icon: const Icon(Icons.restart_alt_rounded),
                  onPressed: distance == initial ? null : () => _save(initial),
                ),
              ],
            ),
            Semantics(
              label: l.noticePullDistance,
              child: SettingsSlider(
                sliderKey: const Key('notice-pull-distance'),
                min: min,
                max: max,
                step: ScheduleDisplaySettings.noticePullStep,
                value: saved,
                suffix: ' dp',
                onPreview: (value) => setState(() => _drag = value),
                onCommit: _save,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BackToTopPositionTile extends ConsumerWidget {
  const _BackToTopPositionTile();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = NavigationAssistText.of(context);
    final settings = ref.watch(scheduleDisplaySettingsProvider);
    return SettingsChoiceTile(
      title: Text(text.position),
      subtitle: Text(text.smartHint),
      trailing: SettingsDropdown<BackToTopPosition>(
        value: settings.backToTopPosition,
        onChanged: (value) {
          if (value != null) {
            ref
                .read(scheduleDisplaySettingsProvider.notifier)
                .setBackToTopPosition(value);
          }
        },
        items: [
          for (final value in BackToTopPosition.values)
            DropdownMenuItem(
              value: value,
              child: Text(text.positionLabel(value)),
            ),
        ],
      ),
    );
  }
}
