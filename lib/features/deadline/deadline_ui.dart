import 'dart:async';

import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/theme/layout_breakpoints.dart';
import 'package:orbit/core/theme/status_colors.dart';
import 'package:orbit/core/widgets/accent_card.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/orbit_detail_card.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/services/course_catalog.dart';
import 'package:orbit/features/session/course_history_list.dart';
import 'package:orbit/features/deadline/moodle_sync_feedback.dart';
import 'package:orbit/models/deadline_strong_text.dart';
import 'package:orbit/models/deadline_recurrence.dart';
import 'package:orbit/models/deadline_batch_text.dart';
import 'package:orbit/models/statistics_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_icon_catalog.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/deadline_text.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/course_color_utils.dart';
import 'package:orbit/services/moodle_deadline_mapper.dart';
import 'package:uuid/uuid.dart';
import 'package:orbit/features/archive/archive_actions.dart';
import 'package:orbit/models/orbit_feature_text.dart';

const deadlineLeadPresets = [10080, 4320, 1440, 180, 60, 30, 5];
const deadlineCompletionFeedbackDuration = Duration(milliseconds: 240);

Future<void> showDeadlineEditor(BuildContext context, {Deadline? deadline}) =>
    showAdaptiveBottomSheet<void>(
      context: context,
      builder: (_) => _DeadlineEditor(deadline: deadline),
    );

Future<void> showDeadlineDetails(BuildContext context, Deadline deadline) =>
    showAdaptiveBottomSheet<void>(
      context: context,
      builder: (_) => _DeadlineDetails(deadline: deadline),
    );

Future<void> showDeadlinesForDay(
  BuildContext context,
  List<Deadline> deadlines,
) => showAdaptiveBottomSheet<void>(
  context: context,
  builder: (sheetContext) => SafeArea(
    top: false,
    left: false,
    right: false,
    child: ListView(
      primary: false,
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      children: [
        for (final deadline in deadlines)
          DeadlineListTile(
            deadline: deadline,
            onTap: () {
              Navigator.pop(sheetContext);
              unawaited(showDeadlineDetails(context, deadline));
            },
          ),
      ],
    ),
  ),
);

class DeadlineListTile extends ConsumerWidget {
  const DeadlineListTile({super.key, required this.deadline, this.onTap});

  final Deadline deadline;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = DeadlineText.of(context);
    final theme = Theme.of(context);
    final status = deadline.completed
        ? text.completed
        : !deadline.dueAt.isAfter(ref.read(currentTimeClockProvider)())
        ? text.overdue
        : null;
    return PageModule(
      child: ListTile(
        key: Key('deadline-${deadline.id}'),
        leading: Icon(
          deadline.hasStrongReminder
              ? Icons.notifications_active_outlined
              : deadline.completed
              ? Icons.task_alt
              : Icons.flag_outlined,
          color: deadline.hasStrongReminder ? theme.colorScheme.primary : null,
        ),
        title: Text(deadline.title, maxLines: 2),
        subtitle: DeadlineMetadata(deadline: deadline, status: status),
        trailing: const Icon(Icons.chevron_right),
        textColor: deadline.completed
            ? theme.colorScheme.onSurfaceVariant
            : null,
        onTap: onTap ?? () => showDeadlineDetails(context, deadline),
      ),
    );
  }
}

class DeadlineMetadata extends ConsumerWidget {
  const DeadlineMetadata({
    super.key,
    required this.deadline,
    this.status,
    this.courseIcon,
  });

  final Deadline deadline;
  final String? status;
  final IconData? courseIcon;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final foreground = theme.colorScheme.onSurfaceVariant;
    return DefaultTextStyle.merge(
      style: theme.textTheme.bodySmall?.copyWith(color: foreground),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (deadline.subject.trim().isNotEmpty)
            _attribute(
              courseIcon ?? watchDeadlineCourseIcon(ref, deadline.courseKey),
              deadlineCourseLabel(deadline),
              foreground,
            ),
          _attribute(
            Icons.schedule_outlined,
            _dateTime(context, deadline.dueAt),
            foreground,
          ),
          if (status case final label?)
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _attribute(IconData icon, String value, Color foreground) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 5,
    children: [
      Icon(icon, size: 14, applyTextScaling: false, color: foreground),
      Flexible(child: Text(value)),
    ],
  );
}

/// Matches the course association stored by the deadline editor and Moodle.
String deadlineCourseKey(CourseSession session) =>
    '${session.semester}|${session.courseCode}|${session.courseName}';

final deadlineCourseMapProvider = Provider<Map<String, CourseSession>>((ref) {
  final sessions = ref.watch(sessionsProvider).valueOrNull ?? const [];
  final courses = <String, CourseSession>{};
  for (final session in sessions) {
    if (session.isExam || session.deletedAt != null) continue;
    final key = deadlineCourseKey(session);
    final previous = courses[key];
    if (previous == null || session.startAt.isAfter(previous.startAt)) {
      courses[key] = session;
    }
  }
  return courses;
});

IconData watchDeadlineCourseIcon(WidgetRef ref, String? key) {
  final course = key == null || key.isEmpty
      ? null
      : ref.watch(deadlineCourseMapProvider.select((courses) => courses[key]));
  final colorKey = course == null ? null : courseColorKey(course);
  final iconId = colorKey == null
      ? null
      : ref.watch(
          courseIconOverridesProvider.select((icons) => icons[colorKey]),
        );
  return courseIconDataForId(iconId);
}

class DeadlineSubject extends ConsumerWidget {
  const DeadlineSubject({super.key, required this.deadline, this.style});

  final Deadline deadline;
  final TextStyle? style;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final label = Text(deadlineCourseLabel(deadline).trim(), style: style);
    // Standalone subjects in the reminder manager and archive are plain text.
    final key = deadline.courseKey;
    if (key == null || key.isEmpty) return label;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        Icon(
          watchDeadlineCourseIcon(ref, key),
          size: 15,
          color: style?.color,
          applyTextScaling: false,
        ),
        Flexible(child: label),
      ],
    );
  }
}

class DeadlineCard extends ConsumerStatefulWidget {
  const DeadlineCard({
    super.key,
    required this.deadline,
    required this.now,
    this.courseAccent,
    this.courseIcon,
    this.isNew = false,
    this.onCompletionStarted,
    this.completionPreview,
    this.completionLocked = false,
  });

  final Deadline deadline;
  final DateTime now;
  final Color? courseAccent;
  final IconData? courseIcon;
  final bool isNew;
  final ValueChanged<Future<Deadline?>>? onCompletionStarted;
  final bool? completionPreview;
  final bool completionLocked;

  @override
  ConsumerState<DeadlineCard> createState() => _DeadlineCardState();
}

class _DeadlineCardState extends ConsumerState<DeadlineCard>
    with SingleTickerProviderStateMixin {
  static final _checkScale = Tween(
    begin: .84,
    end: 1.0,
  ).chain(CurveTween(curve: Curves.easeOutBack));
  static final _checkFill = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 0.0, end: .65), weight: 45),
    TweenSequenceItem(tween: Tween(begin: .65, end: 0.0), weight: 55),
  ]);

  late final AnimationController _completionFeedback;
  bool? _pendingCompleted;
  bool get _completionLocked =>
      _pendingCompleted != null || widget.completionLocked;

  @override
  void initState() {
    super.initState();
    _completionFeedback = AnimationController(
      vsync: this,
      duration: deadlineCompletionFeedbackDuration,
      value: 1,
    );
  }

  @override
  void dispose() {
    _completionFeedback.dispose();
    super.dispose();
  }

  Future<void> _toggleCompletion() async {
    if (_completionLocked) return;
    final deadline = widget.deadline;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    setState(() => _pendingCompleted = !deadline.completed);
    unawaited(HapticFeedback.lightImpact());
    final save = _saveCompletion(deadline);
    if (!reduceMotion) {
      _completionFeedback.forward(from: 0);
      widget.onCompletionStarted?.call(save);
    }
    await save;
    if (mounted) setState(() => _pendingCompleted = null);
  }

  Future<Deadline?> _saveCompletion(Deadline deadline) async {
    try {
      final database = ref.read(appDatabaseProvider);
      final refresh = ref.read(deadlinesRefreshProvider.notifier);
      final reminders = ref.read(reminderSettingsProvider.notifier);
      final now = ref.read(currentTimeClockProvider)();
      final container = ProviderScope.containerOf(context, listen: false);
      await database.saveDeadline(DeadlineEdit.toggleCompletion(deadline, now));
      if (refresh.mounted) {
        reminders.scheduleResync();
        refresh.state++;
        final latest = await container.read(deadlinesProvider.future);
        return latest.where((value) => value.id == deadline.id).firstOrNull;
      }
      return null;
    } catch (error) {
      if (mounted) {
        if (error is DeadlineEditConflict) refreshDeadlines(ref);
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(content: Text(_saveError(context, error))),
          isError: true,
        );
      }
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final deadline = widget.deadline;
    final completed =
        widget.completionPreview ?? _pendingCompleted ?? deadline.completed;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = DeadlineText.of(context);
    // Keep the status capsule's geometry stable until the item changes groups.
    final (label, status) = _deadlineStatus(deadline, widget.now, text, colors);
    final tooltip = completed ? text.reopen : text.complete;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final checkIcon = Icon(
      completed ? Icons.check_circle : Icons.radio_button_unchecked,
      key: ValueKey(completed),
      color: completed ? colors.primary : colors.onSurfaceVariant,
    );
    final titleStyle = theme.textTheme.titleSmall?.copyWith(
      color: completed ? colors.onSurfaceVariant : null,
      decoration: completed ? TextDecoration.lineThrough : null,
    );
    final title = Text(
      deadline.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: titleStyle,
    );
    return AnimatedBuilder(
      animation: _completionFeedback,
      builder: (context, child) {
        final feedback = _checkFill.evaluate(_completionFeedback);
        return AccentCard(
          key: Key('deadline-${deadline.id}'),
          accent: widget.courseAccent ?? status.accent,
          surface: reduceMotion || feedback == 0
              ? null
              : Color.alphaBlend(
                  colors.primaryContainer.withValues(alpha: feedback * .42),
                  theme.cardTheme.color ?? colors.surfaceContainerLow,
                ),
          onTap: !_completionLocked
              ? () => showDeadlineDetails(context, deadline)
              : null,
          child: child!,
        );
      },
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (reduceMotion)
                  title
                else
                  AnimatedOpacity(
                    duration: deadlineCompletionFeedbackDuration,
                    curve: Curves.easeOutCubic,
                    opacity: completed && !deadline.completed ? .78 : 1,
                    child: title,
                  ),
                const SizedBox(height: 4),
                DeadlineMetadata(
                  deadline: deadline,
                  courseIcon: widget.courseIcon,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    DecoratedBox(
                      key: Key('deadline-status-${deadline.id}'),
                      decoration: ShapeDecoration(
                        color: status.fill,
                        shape: const StadiumBorder(),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Text(
                          label,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: status.ink,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    if (widget.isNew && !completed)
                      DecoratedBox(
                        key: Key('deadline-new-${deadline.id}'),
                        decoration: ShapeDecoration(
                          color: colors.primary,
                          shape: const StadiumBorder(),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          child: Text(
                            AppLocalizations.of(context)!.moodleNewBadge,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.onPrimary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    if (deadline.hasStrongReminder)
                      Tooltip(
                        message: DeadlineStrongText.of(context).strong,
                        child: Icon(
                          Icons.notifications_active_outlined,
                          size: 18,
                          color: colors.primary,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            key: Key('deadline-toggle-${deadline.id}'),
            constraints: const BoxConstraints.tightFor(width: 48, height: 48),
            visualDensity: VisualDensity.standard,
            tooltip: tooltip,
            onPressed: _completionLocked ? null : _toggleCompletion,
            icon: reduceMotion
                ? checkIcon
                : AnimatedBuilder(
                    animation: _completionFeedback,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 140),
                      child: checkIcon,
                    ),
                    builder: (context, child) => DecoratedBox(
                      decoration: ShapeDecoration(
                        color: colors.primaryContainer.withValues(
                          alpha: _checkFill.evaluate(_completionFeedback),
                        ),
                        shape: const CircleBorder(),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Transform.scale(
                          scale: _checkScale.evaluate(_completionFeedback),
                          child: child,
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

String _saveError(BuildContext context, Object error) {
  final text = DeadlineText.of(context);
  return switch (error) {
    DeadlineEditConflict.deleted => text.pick(
      'This DDL was deleted. Changes were not saved.',
      '这条 DDL 已删除，未保存修改。',
      '這條 DDL 已刪除，未儲存修改。',
    ),
    DeadlineEditConflict.changed => text.pick(
      'This DDL changed. Reopen it to review the latest version.',
      '这条 DDL 已更改，请重新打开确认最新内容。',
      '這條 DDL 已變更，請重新開啟確認最新內容。',
    ),
    _ => text.saveFailed,
  };
}

(String, StatusColors) _deadlineStatus(
  Deadline deadline,
  DateTime now,
  DeadlineText text,
  ColorScheme colors,
) {
  if (deadline.completed) {
    return (
      text.completed,
      (
        fill: colors.secondaryContainer,
        ink: colors.onSecondaryContainer,
        accent: colors.outline,
      ),
    );
  }
  final remaining = deadline.dueAt.difference(now);
  if (remaining <= Duration.zero) {
    return (
      text.overdue,
      (
        fill: colors.errorContainer,
        ink: colors.onErrorContainer,
        accent: colors.error,
      ),
    );
  }
  final label = text.timeLeft(remaining);
  if (remaining <= const Duration(hours: 24)) {
    return (label, amberStatusColors(colors));
  }
  if (remaining <= const Duration(days: 3)) {
    return (
      label,
      (
        fill: colors.tertiaryContainer,
        ink: colors.onTertiaryContainer,
        accent: colors.tertiary,
      ),
    );
  }
  return (
    label,
    (
      fill: colors.surfaceContainerHighest,
      ink: colors.onSurfaceVariant,
      accent: colors.primary,
    ),
  );
}

String _dateTime(BuildContext context, DateTime value) => DateFormat.yMd(
  Localizations.localeOf(context).toString(),
).add_Hm().format(value);

class _DeadlineEditor extends ConsumerStatefulWidget {
  const _DeadlineEditor({this.deadline});
  final Deadline? deadline;

  @override
  ConsumerState<_DeadlineEditor> createState() => _DeadlineEditorState();
}

class _DeadlineEditorState extends ConsumerState<_DeadlineEditor> {
  late final TextEditingController _subject;
  late final TextEditingController _title;
  final TextEditingController _customMinutes = TextEditingController();
  late DateTime _dueAt;
  late Set<int> _leads;
  bool _strongEnabled = false;
  final Map<int, bool> _strongChoices = {};
  final Set<int> _disabledLeads = {};
  String _courseKey = '';
  bool _batch = false, _reused = false, _counts = true, _useCount = true;
  DeadlineFrequency _frequency = DeadlineFrequency.weekly;
  final _interval = TextEditingController(text: '1');
  final _count = TextEditingController(text: '12');
  final Set<int> _weekdays = {};
  final Map<String, int> _monthDates = {};
  late DateTime _until;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final value = widget.deadline;
    _subject = TextEditingController(
      text: value == null ? '' : deadlineCourseLabel(value),
    );
    _title = TextEditingController(text: value?.title ?? '');
    _dueAt =
        value?.dueAt.toLocal() ??
        DateTime.now()
            .add(const Duration(days: 1))
            .copyWith(hour: 23, minute: 59);
    _leads = value?.leadMinutes.toSet() ?? {1440, 60};
    _strongEnabled = value?.strongReminderEnabled ?? false;
    for (final m in _leads) {
      _strongChoices[m] =
          value?.effectiveStrongLeadMinutes.contains(m) ?? (m <= 180);
    }
    _disabledLeads.addAll(value?.disabledReminderLeadMinutes ?? const []);
    _courseKey = value?.courseKey ?? '';
    _counts = value?.countsTowardStatistics ?? true;
    _until = DateTime(_dueAt.year, _dueAt.month + 3, _dueAt.day);
    _weekdays.add(_dueAt.weekday);
  }

  @override
  void dispose() {
    _interval.dispose();
    _count.dispose();
    _subject.dispose();
    _title.dispose();
    _customMinutes.dispose();
    super.dispose();
  }

  Future<void> _pickDueAt() async {
    final firstDate = DateTime.now().subtract(const Duration(days: 1));
    final date = await showDatePicker(
      context: context,
      initialDate: _dueAt.isBefore(firstDate) ? firstDate : _dueAt,
      firstDate: firstDate,
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_dueAt),
    );
    if (time == null || !mounted) return;
    setState(
      () => _dueAt = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      ),
    );
  }

  void _addCustomLead() {
    final value = int.tryParse(_customMinutes.text.trim());
    if (value == null || value < 1 || value > 43200 || _leads.length >= 8) {
      setState(() => _error = DeadlineText.of(context).invalid);
      return;
    }
    setState(() {
      _leads.add(value);
      _strongChoices.putIfAbsent(value, () => value <= 180);
      _error = null;
      _customMinutes.clear();
    });
  }

  Future<void> _save() async {
    final now = DateTime.now();
    final leads = _leads.toList()..sort((a, b) => b.compareTo(a));
    if (_subject.text.trim().isEmpty ||
        _title.text.trim().isEmpty ||
        !_dueAt.isAfter(now) ||
        leads.isEmpty) {
      setState(() => _error = DeadlineText.of(context).invalid);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      List<DateTime> dates = [_dueAt];
      if (_batch) {
        final generated = await _generateDates();
        if (generated == null || !mounted) {
          if (mounted) setState(() => _saving = false);
          return;
        }
        dates = generated;
      }
      if (_batch || _reused) {
        final selected = await _previewDates(dates);
        if (selected == null || !mounted) {
          if (mounted) setState(() => _saving = false);
          return;
        }
        dates = selected;
      }
      final original = widget.deadline;
      final batchId = _batch ? const Uuid().v4() : original?.batchId;
      final drafts = [
        for (final date in dates)
          Deadline(
            id: original?.id ?? const Uuid().v4(),
            subject: _subject.text == original?.subject
                ? _subject.text
                : _subject.text.trim(),
            title: _title.text == original?.title
                ? _title.text
                : _title.text.trim(),
            dueAt: date,
            leadMinutes: leads,
            courseKey: _courseKey.isEmpty ? null : _courseKey,
            completedAt: original?.completedAt,
            archivedAt: original?.archivedAt,
            archiveHidden: original?.archiveHidden ?? false,
            autoArchivePaused: original?.autoArchivePaused ?? false,
            countsTowardStatistics: _counts,
            batchId: batchId,
            strongReminderEnabled: _strongEnabled,
            strongLeadMinutes: leads
                .where((m) => _strongChoices[m] == true)
                .toList(),
            disabledReminderLeadMinutes: leads
                .where(_disabledLeads.contains)
                .toList(),
          ),
      ];
      final refresh = ref.read(deadlinesRefreshProvider.notifier);
      final reminders = ref.read(reminderSettingsProvider.notifier);
      await ref
          .read(appDatabaseProvider)
          .saveDeadlines(
            original == null
                ? drafts
                : [DeadlineEdit.fields(original, drafts.single)],
          );
      if (refresh.mounted) {
        refresh.state++;
        reminders.scheduleResync();
      }
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        if (error is DeadlineEditConflict) refreshDeadlines(ref);
        setState(() {
          _saving = false;
          _error = _saveError(context, error);
        });
      }
    }
  }

  Future<void> _reuse() async {
    final values = await ref.read(appDatabaseProvider).getDeadlines();
    if (!mounted) return;
    final selected = await showDialog<Deadline>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(DeadlineBatchText.of(c).reuse),
        children: [
          for (final value in values)
            ListTile(
              title: Text(value.title),
              subtitle: DeadlineMetadata(deadline: value),
              onTap: () => Navigator.pop(c, value),
            ),
          if (values.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(DeadlineBatchText.of(c).none),
            ),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    setState(() {
      _subject.text = deadlineCourseLabel(selected);
      _title.text = selected.title;
      _courseKey = selected.courseKey ?? '';
      _leads = selected.leadMinutes.toSet();
      _strongEnabled = selected.strongReminderEnabled;
      _strongChoices.clear();
      for (final m in _leads) {
        _strongChoices[m] = selected.effectiveStrongLeadMinutes.contains(m);
      }
      _disabledLeads.clear();
      _counts = true;
      _reused = true;
    });
  }

  Widget _recurrenceFields() {
    final t = DeadlineBatchText.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownButtonFormField<DeadlineFrequency>(
          initialValue: _frequency,
          decoration: InputDecoration(labelText: t.every),
          items: [
            for (final f in DeadlineFrequency.values)
              DropdownMenuItem(
                value: f,
                child: Text([t.daily, t.weekly, t.monthly][f.index]),
              ),
          ],
          onChanged: _saving ? null : (v) => setState(() => _frequency = v!),
        ),
        TextField(
          controller: _interval,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(labelText: t.interval),
        ),
        if (_frequency == DeadlineFrequency.weekly)
          Wrap(
            spacing: 4,
            children: [
              for (var d = 1; d <= 7; d++)
                FilterChip(
                  label: Text(
                    MaterialLocalizations.of(context).narrowWeekdays[d % 7],
                  ),
                  selected: _weekdays.contains(d),
                  onSelected: _saving
                      ? null
                      : (v) => setState(() {
                          if (v) {
                            _weekdays.add(d);
                          } else {
                            _weekdays.remove(d);
                          }
                        }),
                ),
            ],
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(t.useCount),
          value: _useCount,
          onChanged: _saving ? null : (v) => setState(() => _useCount = v),
        ),
        if (_useCount)
          TextField(
            controller: _count,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(labelText: t.taskCount),
          )
        else
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(t.until),
            subtitle: Text(_dateTime(context, _until)),
            onTap: _saving
                ? null
                : () async {
                    final date = await showDatePicker(
                      context: context,
                      initialDate: _until.isBefore(_dueAt) ? _dueAt : _until,
                      firstDate: DateTime(
                        _dueAt.year,
                        _dueAt.month,
                        _dueAt.day,
                      ),
                      lastDate: DateTime.now().add(const Duration(days: 3650)),
                    );
                    if (date != null && mounted) {
                      setState(() => _until = date);
                    }
                  },
          ),
      ],
    );
  }

  Future<List<DateTime>?> _generateDates() async {
    final t = DeadlineBatchText.of(context);
    try {
      _monthDates.clear();
      if (_frequency == DeadlineFrequency.weekly && _weekdays.isEmpty) {
        throw ArgumentError('Weekdays required');
      }
      DeadlineRecurrenceResult generate() => DeadlineRecurrence(
        start: _dueAt,
        frequency: _frequency,
        interval: int.tryParse(_interval.text) ?? 0,
        weekdays: _weekdays,
        count: _useCount ? int.tryParse(_count.text) ?? 0 : null,
        until: _useCount ? null : _until,
        monthDates: _monthDates,
      ).generate();
      var result = generate();
      if (result.missingMonths.isNotEmpty) {
        final proceed = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text(t.monthly),
            content: Text(
              '${t.missing}\n${result.missingMonths.map(DeadlineRecurrence.monthKey).join(', ')}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(DeadlineText.of(c).cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(DeadlineText.of(c).save),
              ),
            ],
          ),
        );
        if (proceed != true || !mounted) return null;
        for (final month in result.missingMonths) {
          final last = DateTime(month.year, month.month + 1, 0);
          final date = await showDatePicker(
            context: context,
            helpText: MaterialLocalizations.of(context).formatMonthYear(month),
            initialDate: last,
            firstDate: month,
            lastDate: last,
          );
          if (date == null || !mounted) return null;
          _monthDates[DeadlineRecurrence.monthKey(month)] = date.day;
        }
        result = generate();
      }
      if (result.dates.isEmpty ||
          result.missingMonths.isNotEmpty ||
          result.dates.any((d) => !d.isAfter(DateTime.now()))) {
        throw ArgumentError('Invalid dates');
      }
      return result.dates;
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = t.invalid;
          _saving = false;
        });
      }
      return null;
    }
  }

  Future<List<DateTime>?> _previewDates(List<DateTime> dates) async {
    final existing = await ref.read(appDatabaseProvider).getDeadlines();
    if (!mounted) return null;
    final duplicates = dates
        .where(
          (date) => existing.any(
            (d) =>
                d.subject == _subject.text.trim() &&
                d.title == _title.text.trim() &&
                d.dueAt.isAtSameMomentAs(date),
          ),
        )
        .toSet();
    final chosen = dates.toSet()..removeAll(duplicates);
    return showDialog<List<DateTime>>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, change) {
          final t = DeadlineBatchText.of(c);
          return AlertDialog(
            title: Text(t.preview),
            content: SizedBox(
              width: 420,
              height: MediaQuery.sizeOf(c).height * .5,
              child: Column(
                children: [
                  Text(t.previewCount(chosen.length)),
                  if (_strongEnabled)
                    Text(
                      '${DeadlineStrongText.of(c).strong}\n'
                      '${_leads.where((m) => _strongChoices[m] == true).map(DeadlineText.of(c).leadLabel).join(localeListSeparator(Localizations.localeOf(c)))}',
                    ),
                  if (_reused)
                    Text(
                      '${StatisticsText.of(c).include}: ${_counts ? MaterialLocalizations.of(c).okButtonLabel : "—"}',
                    ),
                  Expanded(
                    child: ListView(
                      children: [
                        for (final date in dates)
                          CheckboxListTile(
                            value: chosen.contains(date),
                            title: Text(_dateTime(c, date)),
                            subtitle: duplicates.contains(date)
                                ? Text(t.duplicate)
                                : null,
                            onChanged: (v) => change(() {
                              if (v == true) {
                                chosen.add(date);
                              } else {
                                chosen.remove(date);
                              }
                            }),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: Text(DeadlineText.of(c).cancel),
              ),
              FilledButton(
                onPressed: chosen.isEmpty
                    ? null
                    : () => Navigator.pop(
                        c,
                        dates.where(chosen.contains).toList(),
                      ),
                child: Text(DeadlineText.of(c).save),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = DeadlineText.of(context);
    final sessions =
        ref.watch(sessionsProvider).valueOrNull ?? const <CourseSession>[];
    final courses = ref.watch(deadlineCourseMapProvider);
    final selected = courses.containsKey(_courseKey) ? _courseKey : '';
    final theme = Theme.of(context);
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final l10n = AppLocalizations.of(context)!;
    final midnightHint = _dueAt.hour == 0 && _dueAt.minute == 0
        ? Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
            decoration: BoxDecoration(
              color: theme.colorScheme.secondaryContainer.withValues(
                alpha: .55,
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.deadlineMidnightHint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                TextButton(
                  onPressed: _saving
                      ? null
                      : () => setState(
                          () => _dueAt = _dueAt.subtract(
                            const Duration(minutes: 1),
                          ),
                        ),
                  child: Text(l10n.deadlineShiftMidnight),
                ),
              ],
            ),
          )
        : const SizedBox.shrink();
    final strongReminders = _strongEnabled
        ? Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              children: [
                for (final m
                    in (_leads.toList()..sort((a, b) => b.compareTo(a))))
                  _DeadlineReminderSwitch(
                    switchKey: ValueKey('deadline-strong-lead-$m'),
                    icon: _strongChoices[m] == true
                        ? Icons.notifications_active_outlined
                        : Icons.notifications_none,
                    title: text.leadLabel(m),
                    description: _disabledLeads.contains(m)
                        ? DeadlineStrongText.of(context).disabled
                        : _strongChoices[m] == true
                        ? DeadlineStrongText.of(context).strong
                        : DeadlineStrongText.of(context).normal,
                    value: _strongChoices[m] == true,
                    onChanged: _saving
                        ? null
                        : (v) => setState(() => _strongChoices[m] = v),
                  ),
              ],
            ),
          )
        : const SizedBox.shrink();
    final form = Flexible(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.deadline == null) ...[
                SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(
                      value: false,
                      label: Text(DeadlineBatchText.of(context).single),
                    ),
                    ButtonSegment(
                      value: true,
                      label: Text(DeadlineBatchText.of(context).batch),
                    ),
                  ],
                  selected: {_batch},
                  onSelectionChanged: _saving
                      ? null
                      : (v) => setState(() => _batch = v.first),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.copy_outlined),
                  label: Text(DeadlineBatchText.of(context).reuse),
                  onPressed: _saving ? null : _reuse,
                ),
              ],
              if (_reused)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _counts,
                  title: Text(StatisticsText.of(context).include),
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _counts = v ?? true),
                ),
              ListTile(
                key: const Key('deadline-course-picker'),
                contentPadding: EdgeInsets.zero,
                title: Text(text.chooseSubject),
                leading: selected.isEmpty
                    ? null
                    : Icon(watchDeadlineCourseIcon(ref, selected)),
                subtitle: Text(
                  courses[selected]?.courseName ?? text.customSubject,
                ),
                trailing: const Icon(Icons.arrow_drop_down),
                onTap: _saving
                    ? null
                    : () async {
                        var query = '';
                        final catalog = CourseCatalog(
                          sessions,
                          DateTime.now(),
                          clock: DateTime.now,
                        );
                        final picked = await showDialog<String>(
                          context: context,
                          builder: (c) => StatefulBuilder(
                            builder: (c, update) => Dialog(
                              child: SizedBox(
                                width: 440,
                                height:
                                    (MediaQuery.sizeOf(c).height -
                                            MediaQuery.viewInsetsOf(c).bottom -
                                            64)
                                        .clamp(220.0, 600.0),
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                        text.chooseSubject,
                                        style: Theme.of(c).textTheme.titleLarge,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      const SizedBox(height: 12),
                                      TextField(
                                        decoration: InputDecoration(
                                          prefixIcon: const Icon(Icons.search),
                                          labelText: OrbitFeatureText.of(
                                            c,
                                          ).search,
                                          isDense: true,
                                        ),
                                        onChanged: (v) => update(
                                          () => query = v.trim().toLowerCase(),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Expanded(
                                        child:
                                            CourseHistoryList<
                                              MapEntry<String, CourseSession>
                                            >(
                                              header: ListTile(
                                                title: Text(text.customSubject),
                                                onTap: () =>
                                                    Navigator.pop(c, ''),
                                              ),
                                              items: courses.entries
                                                  .where(
                                                    (e) =>
                                                        '${e.value.courseName} ${e.value.courseCode} ${e.value.semester}'
                                                            .toLowerCase()
                                                            .contains(query),
                                                  )
                                                  .toList(),
                                              isEnded: (e) =>
                                                  catalog.isEnded(e.value),
                                              itemBuilder: (c, e) => ListTile(
                                                leading: Consumer(
                                                  builder: (_, ref, _) => Icon(
                                                    watchDeadlineCourseIcon(
                                                      ref,
                                                      e.key,
                                                    ),
                                                  ),
                                                ),
                                                title: Text(e.value.courseName),
                                                subtitle: Text(
                                                  e.value.semester,
                                                ),
                                                onTap: () =>
                                                    Navigator.pop(c, e.key),
                                              ),
                                            ),
                                      ),
                                      Align(
                                        alignment: Alignment.centerRight,
                                        child: TextButton(
                                          onPressed: () => Navigator.pop(c),
                                          child: Text(text.cancel),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                        if (picked != null && mounted) {
                          setState(() {
                            _courseKey = picked;
                            if (picked.isNotEmpty) {
                              _subject.text = courses[picked]!.courseName;
                            }
                          });
                        }
                      },
              ),
              TextField(
                controller: _subject,
                readOnly: _saving || selected.isNotEmpty,
                maxLength: 100,
                decoration: InputDecoration(labelText: text.subject),
                onChanged: (_) {
                  if (_courseKey.isNotEmpty) setState(() => _courseKey = '');
                },
              ),
              TextField(
                controller: _title,
                readOnly: _saving,
                maxLength: 100,
                decoration: InputDecoration(labelText: text.task),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.event_outlined),
                title: Text(text.dueAt),
                subtitle: Text(_dateTime(context, _dueAt)),
                onTap: _saving ? null : _pickDueAt,
              ),
              if (reducedMotion)
                midnightHint
              else
                AnimatedSize(
                  alignment: Alignment.topCenter,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: midnightHint,
                ),
              if (_batch) _recurrenceFields(),
              const SizedBox(height: 8),
              Text(
                text.reminders,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              Wrap(
                spacing: 6,
                runSpacing: 2,
                children: [
                  for (final minutes in deadlineLeadPresets)
                    FilterChip(
                      label: Text(text.leadLabel(minutes)),
                      selected: _leads.contains(minutes),
                      onSelected: _saving
                          ? null
                          : (selected) => setState(() {
                              if (selected && _leads.length < 8) {
                                _leads.add(minutes);
                                _strongChoices.putIfAbsent(
                                  minutes,
                                  () => minutes <= 180,
                                );
                              }
                              if (!selected) _leads.remove(minutes);
                            }),
                    ),
                  for (final minutes in _leads.where(
                    (m) => !deadlineLeadPresets.contains(m),
                  ))
                    InputChip(
                      label: Text(text.leadLabel(minutes)),
                      onDeleted: _saving
                          ? null
                          : () => setState(() => _leads.remove(minutes)),
                    ),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _customMinutes,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: InputDecoration(
                        labelText: text.customMinutes,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: _saving ? null : _addCustomLead,
                    icon: const Icon(Icons.add),
                    tooltip: text.reminders,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Card(
                margin: EdgeInsets.zero,
                child: Column(
                  children: [
                    _DeadlineReminderSwitch(
                      switchKey: const Key('deadline-strong-enabled'),
                      title: DeadlineStrongText.of(context).enable,
                      description: DeadlineStrongText.of(context).hint,
                      value: _strongEnabled,
                      onChanged: _saving
                          ? null
                          : (v) => setState(() => _strongEnabled = v),
                    ),
                    if (reducedMotion)
                      strongReminders
                    else
                      AnimatedSize(
                        alignment: Alignment.topCenter,
                        duration: const Duration(milliseconds: 180),
                        child: strongReminders,
                      ),
                    if (_disabledLeads.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: TextButton.icon(
                          key: const Key('deadline-restore-reminders'),
                          icon: const Icon(Icons.restore),
                          label: Text(DeadlineStrongText.of(context).restore),
                          onPressed: _saving
                              ? null
                              : () => setState(() => _disabledLeads.clear()),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return SizedBox(
      width: double.infinity,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              MediaQuery.sizeOf(context).width < kNarrowDialogBreakpoint
                  ? 0
                  : 20,
              20,
              12,
            ),
            child: Text(
              widget.deadline == null ? text.addDeadline : text.editDeadline,
              style: theme.textTheme.titleLarge,
            ),
          ),
          form,
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                _error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: 8,
              overflowSpacing: 4,
              children: [
                TextButton(
                  onPressed: _saving ? null : () => Navigator.pop(context),
                  child: Text(text.cancel),
                ),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(
                    _batch ? DeadlineBatchText.of(context).preview : text.save,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DeadlineDetails extends ConsumerStatefulWidget {
  const _DeadlineDetails({required this.deadline});
  final Deadline deadline;

  @override
  ConsumerState<_DeadlineDetails> createState() => _DeadlineDetailsState();
}

class _DeadlineDetailsState extends ConsumerState<_DeadlineDetails> {
  @override
  void initState() {
    super.initState();
    final id = widget.deadline.id;
    if (isMoodleDeadlineId(id)) {
      unawaited(acknowledgeMoodleDeadlines(context, ref, {id}));
    }
  }

  static const _actionStyle = ButtonStyle(
    fixedSize: WidgetStatePropertyAll(Size.fromHeight(48)),
    minimumSize: WidgetStatePropertyAll(Size(0, 48)),
    padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.standard,
  );

  bool _working = false;
  String? _error;

  Future<void> _perform(Future<bool> Function() operation) async {
    if (_working) return;
    setState(() => _working = true);
    try {
      final changed = await operation();
      if (changed && mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        if (error is DeadlineEditConflict) refreshDeadlines(ref);
        setState(() => _error = _saveError(context, error));
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<bool> _change({bool delete = false}) async {
    final database = ref.read(appDatabaseProvider);
    final refresh = ref.read(deadlinesRefreshProvider.notifier);
    final reminders = ref.read(reminderSettingsProvider.notifier);
    if (delete) {
      await database.deleteDeadline(widget.deadline);
    } else {
      await database.saveDeadline(
        DeadlineEdit.toggleCompletion(
          widget.deadline,
          ref.read(currentTimeClockProvider)(),
        ),
      );
    }
    if (refresh.mounted) {
      refresh.state++;
      reminders.scheduleResync();
    }
    return true;
  }

  Future<bool> _confirmDelete() async {
    final text = DeadlineText.of(context);
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(text.deleteConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(text.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(text.delete),
          ),
        ],
      ),
    );
    if (!mounted || approved != true) return false;
    return _change(delete: true);
  }

  void _edit() {
    final navigator = Navigator.of(context);
    navigator.pop();
    unawaited(showDeadlineEditor(navigator.context, deadline: widget.deadline));
  }

  Widget _label(String label) =>
      FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1));

  @override
  Widget build(BuildContext context) {
    final deadline = widget.deadline;
    final courseIcon = watchDeadlineCourseIcon(ref, deadline.courseKey);
    final subject = deadlineCourseLabel(deadline);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = DeadlineText.of(context);
    final strong = DeadlineStrongText.of(context);
    final l10n = AppLocalizations.of(context)!;
    final now = ref.read(currentTimeClockProvider)();
    final (status, statusColors) = _deadlineStatus(deadline, now, text, colors);
    final leads =
        deadline.leadMinutes.where(deadline.reminderEnabledAt).toList()
          ..sort((a, b) => b.compareTo(a));
    final enableStrong = leads.any(deadline.usesStrongReminderAt);
    final narrow = MediaQuery.sizeOf(context).width < kNarrowDialogBreakpoint;
    final outline = OutlinedButton.styleFrom(
      backgroundColor: colors.surfaceContainerLow,
      side: BorderSide(color: colors.outlineVariant.withValues(alpha: .7)),
    ).merge(_actionStyle);
    final danger = OutlinedButton.styleFrom(
      foregroundColor: colors.error,
      backgroundColor: colors.error.withValues(alpha: .06),
      side: BorderSide(color: colors.error.withValues(alpha: .35)),
    ).merge(_actionStyle);

    Widget badge(String label, Color fill, Color ink) => DecoratedBox(
      decoration: ShapeDecoration(color: fill, shape: const StadiumBorder()),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(color: ink),
        ),
      ),
    );

    return SafeArea(
      top: false,
      left: false,
      right: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, narrow ? 0 : 20, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Semantics(
              header: true,
              child: Text(
                deadline.title,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                badge(status, statusColors.fill, statusColors.ink),
                badge(
                  subject,
                  colors.surfaceContainerHighest,
                  colors.onSurfaceVariant,
                ),
              ],
            ),
            OrbitDetailCard(
              color: colors.surfaceContainerHigh,
              children: [
                OrbitDetailRow(
                  icon: courseIcon,
                  label: text.subject,
                  child: Text(subject),
                ),
                OrbitDetailRow(
                  icon: Icons.event_outlined,
                  label: text.due,
                  child: Text(_dateTime(context, deadline.dueAt)),
                ),
                OrbitDetailRow(
                  icon: Icons.schedule_outlined,
                  label: text.reminders,
                  child: Text(
                    leads.isEmpty
                        ? strong.disabled
                        : leads
                              .map(text.leadLabel)
                              .join(
                                localeListSeparator(
                                  Localizations.localeOf(context),
                                ),
                              ),
                  ),
                ),
                if (enableStrong)
                  OrbitDetailRow(
                    icon: Icons.notifications_active_outlined,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(strong.strong),
                        Text(strong.openHint, style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                Row(
                  spacing: 8,
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('deadline-details-delete'),
                        onPressed: _working
                            ? null
                            : () => _perform(_confirmDelete),
                        style: danger,
                        icon: const Icon(Icons.delete_outline, size: 18),
                        label: _label(text.delete),
                      ),
                    ),
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('deadline-details-edit'),
                        onPressed: _working ? null : _edit,
                        style: outline,
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: _label(l10n.editSessionShort),
                      ),
                    ),
                  ],
                ),
                if (_error != null)
                  Text(_error!, style: TextStyle(color: colors.error)),
                FilledButton.icon(
                  key: const Key('deadline-details-completion'),
                  onPressed: _working ? null : () => _perform(_change),
                  style: _actionStyle,
                  icon: Icon(
                    deadline.completed
                        ? Icons.replay_rounded
                        : Icons.check_circle_outline,
                    size: 18,
                  ),
                  label: _label(
                    deadline.completed ? text.reopen : text.complete,
                  ),
                ),
                if (deadline.completed && !deadline.archived)
                  OutlinedButton.icon(
                    key: const Key('deadline-details-archive'),
                    onPressed: _working
                        ? null
                        : () => _perform(
                            () => archiveDeadlineAction(context, ref, deadline),
                          ),
                    style: outline,
                    icon: const Icon(Icons.archive_outlined, size: 18),
                    label: _label(OrbitFeatureText.of(context).archive),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Keep descriptions full width instead of squeezing them beside the switch.
class _DeadlineReminderSwitch extends StatelessWidget {
  const _DeadlineReminderSwitch({
    required this.switchKey,
    required this.title,
    required this.description,
    required this.value,
    required this.onChanged,
    this.icon,
  });
  final Key switchKey;
  final String title;
  final String description;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 20),
                  const SizedBox(width: 8),
                ],
                Expanded(child: Text(title)),
                Switch(key: switchKey, value: value, onChanged: onChanged),
              ],
            ),
            Text(description, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    ),
  );
}
