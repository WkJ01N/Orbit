import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/formatters/date_time_formatters.dart';
import 'package:orbit/core/widgets/orbit_detail_card.dart';
import 'package:orbit/features/session/wemust_attendance_widgets.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/providers/wemust_attendance_providers.dart';

class WemustSessionAttendanceCard extends ConsumerStatefulWidget {
  const WemustSessionAttendanceCard({super.key, required this.session});

  final CourseSession session;

  @override
  ConsumerState<WemustSessionAttendanceCard> createState() =>
      _WemustSessionAttendanceCardState();
}

class _WemustSessionAttendanceCardState
    extends ConsumerState<WemustSessionAttendanceCard> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
  }

  Future<void> _refresh({bool force = false}) => ref
      .read(wemustAttendanceProvider.notifier)
      .refreshSession(widget.session, force: force);

  @override
  Widget build(BuildContext context) {
    final id = widget.session.id;
    final (attendance, busy, failed) = ref.watch(
      wemustAttendanceProvider.select(
        (state) => (
          state.bySession[id],
          state.refreshingSessionIds.contains(id),
          state.failedSessionIds.contains(id),
        ),
      ),
    );
    final theme = Theme.of(context);
    final text = AppLocalizations.of(context)!;
    final card = OrbitDetailCard(
      color: theme.colorScheme.surfaceContainerHigh,
      children: [
        Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(text.attendanceTitle, style: theme.textTheme.titleSmall),
                  if (attendance != null) ...[
                    if (attendance.kind == WemustAttendanceKind.active &&
                        attendance.completedCount > 0)
                      AttendancePill(
                        kind: WemustAttendanceKind.completed,
                        label: text.attendancePrevious(
                          attendance.completedCount,
                        ),
                      ),
                    AttendancePill(
                      kind: attendance.kind,
                      label: _status(text, attendance),
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(
              height: 36,
              child: AttendanceRefreshButton(
                key: const Key('wemust-session-refresh'),
                busy: busy || (attendance == null && !failed),
                onRefresh: () => _refresh(force: true),
              ),
            ),
          ],
        ),
        if (failed && !busy)
          Semantics(
            liveRegion: true,
            child: Text(
              text.attendanceRefreshFailed,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        if (attendance != null) ..._details(context, attendance),
      ],
    );
    if (MediaQuery.disableAnimationsOf(context)) return card;
    return AnimatedSize(
      alignment: Alignment.topCenter,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      child: card,
    );
  }

  String _time(DateTime value) =>
      DateUtils.isSameDay(widget.session.date, value)
      ? formatTimeHm(value)
      : formatDateTimeMinute(value);

  String _status(AppLocalizations text, WemustSessionAttendance value) =>
      switch (value.kind) {
        WemustAttendanceKind.active =>
          value.completedCount > 0
              ? text.attendanceNewActive
              : text.attendanceActive,
        WemustAttendanceKind.partial => text.attendancePartial(
          value.completedCount,
          value.totalCount,
        ),
        WemustAttendanceKind.completed =>
          value.totalCount > 1
              ? text.attendanceCount(value.completedCount, value.totalCount)
              : _completion(text, value.completedSubType!),
        WemustAttendanceKind.missed => text.attendanceMissed,
        WemustAttendanceKind.none => text.attendanceNone,
      };

  String _completion(AppLocalizations text, WemustCompletedSubType type) =>
      switch (type) {
        WemustCompletedSubType.signed => text.attendanceSigned,
        WemustCompletedSubType.resigned => text.attendanceResigned,
        WemustCompletedSubType.teacherResigned => text.attendanceTeacher,
        WemustCompletedSubType.zoomSigned => text.attendanceZoom,
      };

  List<Widget> _details(BuildContext context, WemustSessionAttendance value) {
    final text = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final summary = value.summary;
    final entries = summary?.entries ?? const <WemustSignHistoryEntry>[];
    return [
      if (value.kind == WemustAttendanceKind.active &&
          (value.record?.signEndTimestamp ?? 0) > 0)
        OrbitDetailRow(
          icon: Icons.timer_outlined,
          child: WemustCheckInTiming(attendance: value),
        ),
      if ((value.kind == WemustAttendanceKind.completed ||
              value.kind == WemustAttendanceKind.partial) &&
          value.latestSignedTime != null)
        OrbitDetailRow(
          icon: Icons.schedule_outlined,
          child: Text(text.attendanceLatest(_time(value.latestSignedTime!))),
        ),
      if (value.kind == WemustAttendanceKind.missed)
        Text(
          text.attendanceMissedCount(value.totalCount),
          style: theme.textTheme.bodySmall,
        ),
      if (entries.isNotEmpty ||
          summary?.zoomLoginTime != null ||
          summary?.zoomLogoutTime != null)
        const Divider(height: 8),
      for (final (index, entry) in entries.indexed)
        OrbitDetailRow(
          icon: entry.isCompleted
              ? Icons.check_circle_outline_rounded
              : Icons.radio_button_unchecked_rounded,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text.rich(
                TextSpan(
                  text: text.attendanceRollCall(index + 1),
                  children: [
                    const TextSpan(text: '  '),
                    TextSpan(
                      text: entry.completion != null
                          ? _completion(text, entry.completion!)
                          : entry.isUnsigned
                          ? text.attendanceMissed
                          : text.attendanceUnknown,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    if (entry.effectiveTime case final time?)
                      TextSpan(
                        text: '  ${_time(time)}',
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
                style: const TextStyle(textBaseline: TextBaseline.alphabetic),
              ),
              if (entry.remark?.trim() case final remark?
                  when remark.isNotEmpty)
                Text(
                  remark,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      if (summary?.teacherResign == true &&
          (value.completedSubType != WemustCompletedSubType.teacherResigned ||
              value.kind == WemustAttendanceKind.active ||
              value.totalCount > 1))
        OrbitDetailRow(
          icon: Icons.person_outline,
          child: Text(text.attendanceTeacher),
        ),
      if (summary?.zoomLoginTime case final login?)
        OrbitDetailRow(
          icon: Icons.videocam_outlined,
          child: Text(text.attendanceZoomLogin(_time(login))),
        ),
      if (summary?.zoomLogoutTime case final logout?)
        OrbitDetailRow(
          icon: Icons.videocam_off_outlined,
          child: Text(text.attendanceZoomLogout(_time(logout))),
        ),
    ];
  }
}
