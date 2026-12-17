import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/theme/status_colors.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/settings_choice_tile.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/core/widgets/settings_slider.dart';
import 'package:orbit/core/widgets/settings_subpanel.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/android_widget_settings.dart';
import 'package:orbit/models/android_widget_text.dart';
import 'package:orbit/providers/widget_providers.dart';
import 'package:orbit/services/android_widget_service.dart';
import 'package:uuid/uuid.dart';

class AndroidWidgetSettingsPage extends ConsumerStatefulWidget {
  const AndroidWidgetSettingsPage({super.key});

  @override
  ConsumerState<AndroidWidgetSettingsPage> createState() =>
      _AndroidWidgetSettingsPageState();
}

class _AndroidWidgetSettingsPageState
    extends ConsumerState<AndroidWidgetSettingsPage>
    with WidgetsBindingObserver {
  AndroidWidgetStatus? _status;
  AndroidWidgetKind? _pinning;
  ({AndroidWidgetKind kind, String id, int previousCount})? _pendingPin;
  Timer? _pinTimer;
  final _opacityPreview = ValueNotifier<int?>(null);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadStatus());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _pinTimer?.cancel();
      _pinTimer = null;
    } else if (_pendingPin != null) {
      _schedulePinCheck(const Duration(milliseconds: 700));
    } else if (_pinning == null) {
      unawaited(_loadStatus());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _opacityPreview.dispose();
    _pinTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    final status = await ref.read(androidWidgetServiceProvider).getStatus();
    if (mounted && _pinning == null) {
      setState(() => _status = status);
    }
  }

  Future<void> _pin(AndroidWidgetKind kind) async {
    if (_pinning != null) return;
    setState(() => _pinning = kind);
    final service = ref.read(androidWidgetServiceProvider);
    final before = await service.getStatus();
    if (!mounted) return;
    final id = const Uuid().v4();
    final accepted =
        before.canPin && await service.requestPin(kind, requestId: id);
    if (!mounted) return;
    if (!accepted) {
      _finishPin(before, confirmed: false);
      return;
    }

    _pendingPin = (kind: kind, id: id, previousCount: before.countFor(kind));
    _schedulePinCheck(const Duration(milliseconds: 2800));
  }

  void _schedulePinCheck(Duration delay) {
    _pinTimer?.cancel();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final request = _pendingPin;
    if (request == null ||
        (lifecycle != null && lifecycle != AppLifecycleState.resumed)) {
      return;
    }
    late final Timer timer;
    _pinTimer = timer = Timer(delay, () async {
      final status = await ref
          .read(androidWidgetServiceProvider)
          .getStatus(kind: request.kind, requestId: request.id);
      if (!mounted || _pinTimer != timer) return;
      _finishPin(
        status,
        confirmed:
            status.pinConfirmed ||
            (status.supported &&
                status.countFor(request.kind) > request.previousCount),
      );
    });
  }

  void _finishPin(AndroidWidgetStatus status, {required bool confirmed}) {
    _pinTimer?.cancel();
    _pinTimer = null;
    _pendingPin = null;
    setState(() {
      _pinning = null;
      if (status.supported || _status == null) _status = status;
    });
    if (ModalRoute.isCurrentOf(context) == false) return;
    if (confirmed) {
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.widgetPinAdded)),
      );
    } else {
      unawaited(_showPinGuide());
    }
  }

  Future<void> _showPinGuide() async {
    final l = AppLocalizations.of(context)!;
    final openDetails = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l.widgetPinGuideTitle),
        content: Text(
          '${l.widgetPinGuideInstructions}\n\n${l.widgetPinPermissionsHint}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
          FilledButton.tonal(
            style: AppTheme.tonalButtonStyle(context),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.widgetPinOpenAppInfo),
          ),
        ],
      ),
    );
    if (!mounted || openDetails != true) return;
    final opened = await ref
        .read(androidWidgetServiceProvider)
        .openAppDetails();
    if (!mounted || opened) return;
    ScaffoldMessenger.of(context).showAppSnackBar(
      SnackBar(content: Text(l.widgetPinAppInfoUnavailable)),
      isError: true,
    );
  }

  Widget? _pinButton(AndroidWidgetKind kind, String label) {
    if (_status == null) return null;
    final busy = _pinning == kind;
    return FilledButton.tonal(
      style: AppTheme.tonalButtonStyle(context),
      onPressed: _pinning == null ? () => _pin(kind) : null,
      child: busy
          ? SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                value: MediaQuery.disableAnimationsOf(context) ? .5 : null,
                semanticsLabel: AppLocalizations.of(context)!.widgetPinChecking,
              ),
            )
          : Text(label),
    );
  }

  Future<void> _refreshNow() async {
    final text = AndroidWidgetText.of(context);
    await ref.read(androidWidgetServiceProvider).refreshWidgets();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showAppSnackBar(SnackBar(content: Text(text.refreshedToast)));
    await _loadStatus();
  }

  @override
  Widget build(BuildContext context) {
    final text = AndroidWidgetText.of(context);
    final settings = ref.watch(androidWidgetSettingsProvider);
    final notifier = ref.read(androidWidgetSettingsProvider.notifier);
    final status = _status;

    return BackgroundScaffold(
      appBar: AppBar(title: Text(text.title)),
      body: ListView(
        padding: settingsListPadding(context),
        children: [
          SettingsGroup(
            horizontalMargin: 0,
            title: text.previewSection,
            children: [
              ValueListenableBuilder<int?>(
                valueListenable: _opacityPreview,
                builder: (context, opacity, _) => _WidgetPreviewCard(
                  settings: settings.copyWith(backgroundOpacity: opacity),
                  text: text,
                ),
              ),
            ],
          ),
          SettingsGroup(
            horizontalMargin: 0,
            title: text.addSection,
            children: [
              PageModule(
                child: ListTile(
                  key: const Key('pin-next-class-widget'),
                  leading: const Icon(Icons.view_agenda_outlined),
                  title: Text(text.nextClassTitle),
                  subtitle: Text(
                    status == null
                        ? text.nextClassSubtitle
                        : '${text.nextClassSubtitle}\n${text.addedCount(status.nextClassCount)}',
                  ),
                  isThreeLine: status != null,
                  trailing: _pinButton(
                    AndroidWidgetKind.nextClass,
                    text.addAction,
                  ),
                ),
              ),
              const Divider(height: 1),
              PageModule(
                child: ListTile(
                  key: const Key('pin-today-schedule-widget'),
                  leading: const Icon(Icons.calendar_view_day_outlined),
                  title: Text(text.todayScheduleTitle),
                  subtitle: Text(
                    status == null
                        ? text.todayScheduleSubtitle
                        : '${text.todayScheduleSubtitle}\n${text.addedCount(status.todayScheduleCount)}',
                  ),
                  isThreeLine: status != null,
                  trailing: _pinButton(
                    AndroidWidgetKind.todaySchedule,
                    text.addAction,
                  ),
                ),
              ),
            ],
          ),
          SettingsGroup(
            horizontalMargin: 0,
            title: text.displaySection,
            children: [
              PageModule(
                child: SwitchListTile(
                  key: const Key('widget-show-deadlines-switch'),
                  title: Text(text.showDeadlinesTitle),
                  subtitle: Text(text.showDeadlinesSubtitle),
                  value: settings.showDeadlines,
                  onChanged: notifier.setShowDeadlines,
                ),
              ),
              SettingsSubpanel(
                enabled: settings.showDeadlines,
                child: SettingsChoiceTile(
                  enabled: settings.showDeadlines,
                  title: Text(text.lookaheadTitle),
                  trailing: DropdownButton<int>(
                    key: const Key('widget-lookahead-dropdown'),
                    value: settings.deadlineLookaheadDays,
                    underline: const SizedBox.shrink(),
                    onChanged: settings.showDeadlines
                        ? (value) {
                            if (value != null) {
                              notifier.setDeadlineLookaheadDays(value);
                            }
                          }
                        : null,
                    items: AndroidWidgetSettings.allowedLookaheadDays
                        .map(
                          (days) => DropdownMenuItem<int>(
                            value: days,
                            child: Text(text.lookaheadDaysLabel(days)),
                          ),
                        )
                        .toList(),
                  ),
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            text.opacityTitle,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        const SizedBox(width: 8),
                        ValueListenableBuilder<int?>(
                          valueListenable: _opacityPreview,
                          builder: (context, opacity, _) => Text(
                            text.opacitySubtitle(
                              opacity ?? settings.backgroundOpacity,
                            ),
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                          ),
                        ),
                      ],
                    ),
                    SettingsSlider(
                      sliderKey: const Key('widget-opacity-slider'),
                      value: settings.backgroundOpacity,
                      min: AndroidWidgetSettings.minOpacity,
                      max: AndroidWidgetSettings.maxOpacity,
                      onPreview: (value) => _opacityPreview.value = value,
                      onCommit: notifier.setBackgroundOpacity,
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              PageModule(
                child: ListTile(
                  key: const Key('widget-refresh-now'),
                  leading: const Icon(Icons.refresh_rounded),
                  title: Text(text.refreshTitle),
                  subtitle: Text(text.refreshSubtitle),
                  onTap: _refreshNow,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WidgetPreviewCard extends StatelessWidget {
  const _WidgetPreviewCard({required this.settings, required this.text});

  final AndroidWidgetSettings settings;
  final AndroidWidgetText text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final styles = theme.textTheme;
    final l10n = AppLocalizations.of(context)!;
    final course = text.previewSampleCourse;
    final secondary = styles.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final timeStyle = secondary?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final rowTitle = styles.titleSmall?.copyWith(fontWeight: FontWeight.w700);
    final refresh = Icon(
      Icons.refresh_rounded,
      size: 18,
      color: colors.onSurfaceVariant,
    );
    final nextClass = _frame(
      key: const Key('widget-preview-next-class'),
      colors: colors,
      children: [
        Row(
          children: [
            Expanded(
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                runSpacing: 4,
                children: [
                  Text(
                    'Orbit',
                    style: styles.labelSmall?.copyWith(
                      color: colors.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  _pill(context, text.previewNextClassBadge),
                  _pill(
                    context,
                    text.previewNextClassCountdown,
                    fill: colors.primaryContainer,
                    ink: colors.onPrimaryContainer,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            refresh,
          ],
        ),
        Row(
          spacing: 8,
          children: [
            _accent(colors.primary),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    course,
                    style: styles.titleMedium?.copyWith(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(text.previewSampleSubtitle, style: timeStyle),
                ],
              ),
            ),
          ],
        ),
      ],
    );

    final date = MaterialLocalizations.of(
      context,
    ).formatMediumDate(DateTime.now());
    final todayDeadline = amberStatusColors(colors);
    final todaySchedule = _frame(
      key: const Key('widget-preview-today-schedule'),
      colors: colors,
      children: [
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    date,
                    style: styles.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 2,
                    children: [
                      Text(l10n.widgetPreviewRemaining, style: secondary),
                      if (settings.showDeadlines)
                        Text(l10n.widgetPreviewDeadlineCount, style: secondary),
                    ],
                  ),
                ],
              ),
            ),
            refresh,
          ],
        ),
        _scheduleRow(
          colors: colors,
          title: Text(
            course,
            style: rowTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          description: Text('A204', style: secondary),
          trailing: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '14:00',
                style: timeStyle?.copyWith(
                  color: colors.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text('15:30', style: timeStyle),
            ],
          ),
        ),
        if (settings.showDeadlines)
          _scheduleRow(
            key: const Key('widget-preview-deadline'),
            colors: colors,
            accent: todayDeadline.accent,
            title: Text(l10n.widgetPreviewDeadlineName, style: rowTitle),
            description: Text(
              course,
              style: secondary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              spacing: 2,
              children: [
                _pill(
                  context,
                  'DDL',
                  fill: todayDeadline.fill,
                  ink: todayDeadline.ink,
                ),
                Text(
                  '${l10n.groupToday} 23:59',
                  style: timeStyle?.copyWith(color: todayDeadline.ink),
                  textAlign: TextAlign.end,
                ),
              ],
            ),
          ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.all(16),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          gradient: LinearGradient(
            colors: [
              colors.primaryContainer.withValues(alpha: .5),
              colors.tertiaryContainer.withValues(alpha: .45),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: LayoutBuilder(
                builder: (context, constraints) => constraints.maxWidth >= 560
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 12,
                        children: [
                          Expanded(child: nextClass),
                          Expanded(child: todaySchedule),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 12,
                        children: [nextClass, todaySchedule],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _frame({
    required Key key,
    required ColorScheme colors,
    required List<Widget> children,
  }) => DecoratedBox(
    key: key,
    decoration: BoxDecoration(
      color: colors.surface.withValues(alpha: settings.backgroundOpacity / 100),
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: colors.outlineVariant.withValues(alpha: .6)),
    ),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: children,
      ),
    ),
  );

  Widget _pill(BuildContext context, String label, {Color? fill, Color? ink}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: fill ?? colors.surfaceContainerLow,
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        child: Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: ink ?? colors.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _scheduleRow({
    Key? key,
    Color? accent,
    required ColorScheme colors,
    required Widget title,
    required Widget description,
    required Widget trailing,
  }) => DecoratedBox(
    key: key,
    decoration: BoxDecoration(
      color: colors.surfaceContainerLow.withValues(
        alpha: (settings.backgroundOpacity * .009).clamp(.28, 1),
      ),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          spacing: 8,
          children: [
            _accent(accent ?? colors.primary),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [title, description],
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .42),
              child: trailing,
            ),
          ],
        ),
      ),
    ),
  );

  Widget _accent(Color color) => SizedBox(
    width: 3,
    height: 27,
    child: DecoratedBox(
      decoration: ShapeDecoration(color: color, shape: const StadiumBorder()),
    ),
  );
}
