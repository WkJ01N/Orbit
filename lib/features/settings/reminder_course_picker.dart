import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/services/course_catalog.dart';
import 'package:orbit/features/session/course_history_list.dart';
import 'package:orbit/features/session/existing_course_picker.dart';
import 'package:orbit/features/session/session_metadata.dart';
import 'package:flutter/material.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/course_operation.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/services/strong_reminder_resolver.dart';

Future<List<String>?> showReminderCourseSelection(
  BuildContext context, {
  required List<CourseSession> sessions,
  required ReminderCourseScope scope,
  required List<String> selected,
  Map<String, String> aliases = const {},
  Map<String, List<String>> memberships = const {},
}) {
  final normalized = normalizeReminderCourseKeys(
    scope: scope,
    keys: selected,
    sessions: sessions,
    aliases: aliases,
    memberships: memberships,
    keepHistorical: true,
  );
  if (scope == ReminderCourseScope.sessions) {
    return showDialog<List<String>>(
      context: context,
      builder: (_) =>
          ReminderCoursePicker(sessions: sessions, selected: normalized),
    );
  }
  final catalog = CourseCatalog(sessions, DateTime.now(), clock: DateTime.now);
  final entries = existingCourses(sessions).map((e) => e.course).toList();
  final choices = normalized.toSet();
  return showDialog<List<String>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) {
        final l = AppLocalizations.of(ctx)!;
        return AlertDialog(
          title: PageModule(child: Text(l.strongCourses)),
          content: SizedBox(
            width: 450,
            height: MediaQuery.sizeOf(ctx).height * .5,
            child: CourseHistoryList<CourseSession>(
              items: entries,
              isEnded: catalog.isEnded,
              itemBuilder: (ctx, s) {
                final key = CourseSeriesKey.fromSession(s).value;
                final metadata = sessionCourseMetadata(
                  s,
                  Localizations.localeOf(ctx),
                );
                return PageModule(
                  child: CheckboxListTile(
                    value: choices.contains(key),
                    title: Text(s.courseName),
                    subtitle: metadata.isEmpty ? null : Text(metadata),
                    onChanged: (v) => update(() {
                      v == true ? choices.add(key) : choices.remove(key);
                    }),
                  ),
                );
              },
            ),
          ),
          actions: [
            PageModule(
              child: TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(l.actionCancel),
              ),
            ),
            PageModule(
              child: TextButton(
                onPressed: () => Navigator.pop(ctx, choices.toList()),
                child: Text(l.reminderSave),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class ReminderCoursePicker extends StatefulWidget {
  const ReminderCoursePicker({
    super.key,
    required this.sessions,
    required this.selected,
  });
  final List<CourseSession> sessions;
  final List<String> selected;
  @override
  State<ReminderCoursePicker> createState() => _ReminderCoursePickerState();
}

class _ReminderCoursePickerState extends State<ReminderCoursePicker> {
  late final List<CourseSession> _sessions;
  late final Set<String> _selected;
  final _scroll = ScrollController(keepScrollOffset: false);
  late final CourseCatalog _catalog;
  CourseSession? _target;
  bool _historyExpanded = false;
  DateTime _date = DateUtils.dateOnly(DateTime.now());

  @override
  void initState() {
    super.initState();
    _sessions = [...widget.sessions]
      ..sort((a, b) => a.startAt.compareTo(b.startAt));
    _selected = widget.selected.toSet();
    _catalog = CourseCatalog(_sessions, DateTime.now(), clock: DateTime.now);
    _target = _nearestSession();
  }

  CourseSession? _nearestSession() {
    CourseSession? nearest;
    Duration? distance;
    // Match the list's order: prefer an active class on a tied date.
    for (final ended in [false, if (_historyExpanded) true]) {
      for (final session in _sessions) {
        if (_catalog.isEnded(session) != ended) continue;
        final delta = DateUtils.dateOnly(session.date).difference(_date).abs();
        if (delta == Duration.zero) return session;
        if (distance == null || delta < distance) {
          distance = delta;
          nearest = session;
        }
      }
    }
    return nearest;
  }

  void _locate(DateTime date) {
    setState(() {
      _date = DateUtils.dateOnly(date);
      final onDate = _sessions.where((s) => DateUtils.isSameDay(s.date, _date));
      if (onDate.isNotEmpty && onDate.every(_catalog.isEnded)) {
        _historyExpanded = true;
      }
      _target = _nearestSession();
    });
    // CourseHistoryList lays out the requested session at scroll offset zero.
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final material = MaterialLocalizations.of(context);
    return AlertDialog(
      title: PageModule(child: Text(l.reminderScope)),
      content: SizedBox(
        width: 480,
        height: MediaQuery.sizeOf(context).height * .6,
        child: Column(
          children: [
            Row(
              children: [
                PageModule(
                  child: IconButton(
                    tooltip: l.reminderPreviousDay,
                    icon: const Icon(Icons.chevron_left),
                    onPressed: () => _locate(
                      DateTime(_date.year, _date.month, _date.day - 1),
                    ),
                  ),
                ),
                Expanded(
                  child: PageModule(
                    child: TextButton.icon(
                      icon: const Icon(Icons.calendar_month),
                      label: Text(material.formatCompactDate(_date)),
                      onPressed: () async {
                        final date = await showDatePicker(
                          context: context,
                          initialDate: _date,
                          firstDate: DateTime(2000),
                          lastDate: DateTime(2100),
                        );
                        if (date != null && mounted) _locate(date);
                      },
                    ),
                  ),
                ),
                PageModule(
                  child: IconButton(
                    tooltip: l.reminderNextDay,
                    icon: const Icon(Icons.chevron_right),
                    onPressed: () => _locate(
                      DateTime(_date.year, _date.month, _date.day + 1),
                    ),
                  ),
                ),
              ],
            ),
            Expanded(
              child: CourseHistoryList<CourseSession>(
                controller: _scroll,
                anchorItem: _target,
                expanded: _historyExpanded,
                onExpanded: (v) => setState(() => _historyExpanded = v),
                items: _sessions,
                isEnded: _catalog.isEnded,
                itemBuilder: (context, session) => PageModule(
                  child: CheckboxListTile(
                    key: Key('reminder-course-${session.id}'),
                    value: _selected.contains(session.id),
                    title: Text(session.courseName),
                    subtitle: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(sessionScheduleLabel(session)),
                        if (session.room.trim().isNotEmpty) Text(session.room),
                      ],
                    ),
                    onChanged: (value) => setState(() {
                      value == true
                          ? _selected.add(session.id)
                          : _selected.remove(session.id);
                    }),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        PageModule(
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(material.cancelButtonLabel),
          ),
        ),
        PageModule(
          child: TextButton(
            onPressed: () => Navigator.pop(context, _selected.toList()),
            child: Text(l.reminderSave),
          ),
        ),
      ],
    );
  }
}
