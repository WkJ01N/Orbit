import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/formatters/date_time_formatters.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';

typedef AttendanceBadgeData = ({WemustAttendanceKind kind, String? fraction});

/// Select only fields painted by a course chip. Clock samples and history
/// updates for the same roll call do not change the chip.
AttendanceBadgeData? attendanceBadgeFor(WemustSessionAttendance? value) {
  if (value == null || value.kind == WemustAttendanceKind.none) return null;
  return (
    kind: value.kind,
    fraction:
        value.kind == WemustAttendanceKind.completed && value.totalCount > 1
        ? '${value.completedCount}/${value.totalCount}'
        : null,
  );
}

const attendanceOrange = Color(0xFFE87913);

({Color ink, Color fill}) attendanceColors(
  ColorScheme scheme,
  WemustAttendanceKind kind,
) {
  final dark = scheme.brightness == Brightness.dark;
  return switch (kind) {
    WemustAttendanceKind.active =>
      dark
          ? (ink: const Color(0xFFFFBF82), fill: const Color(0xFF502C0C))
          : (ink: const Color(0xFF914000), fill: const Color(0xFFFFE9D1)),
    WemustAttendanceKind.completed =>
      dark
          ? (ink: const Color(0xFF8BE2B0), fill: const Color(0xFF103D29))
          : (ink: const Color(0xFF14643C), fill: const Color(0xFFDCF7E7)),
    WemustAttendanceKind.missed => (
      ink: scheme.onErrorContainer,
      fill: scheme.errorContainer,
    ),
    WemustAttendanceKind.none => (
      ink: scheme.onSurfaceVariant,
      fill: scheme.surfaceContainerHighest,
    ),
  };
}

class AttendancePill extends StatelessWidget {
  const AttendancePill({
    super.key,
    required this.kind,
    required this.label,
    this.iconOnly = false,
    this.compact = false,
  });

  factory AttendancePill.badge(
    AppLocalizations l10n,
    AttendanceBadgeData badge, {
    bool iconOnly = false,
    bool compact = false,
  }) => AttendancePill(
    kind: badge.kind,
    iconOnly: iconOnly,
    compact: compact,
    label:
        badge.fraction ??
        switch (badge.kind) {
          WemustAttendanceKind.active => l10n.attendanceActiveShort,
          WemustAttendanceKind.completed => l10n.attendanceSignedShort,
          WemustAttendanceKind.missed => l10n.attendanceMissedShort,
          WemustAttendanceKind.none => l10n.attendanceNone,
        },
  );

  final WemustAttendanceKind kind;
  final String label;
  final bool iconOnly;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = attendanceColors(theme.colorScheme, kind);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: colors.fill,
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: iconOnly
            ? const EdgeInsets.all(1)
            : EdgeInsets.symmetric(
                horizontal: compact ? 4 : 8,
                vertical: compact ? 1 : 3,
              ),
        child: iconOnly
            ? Icon(
                switch (kind) {
                  WemustAttendanceKind.active => Icons.circle,
                  WemustAttendanceKind.completed => Icons.check_rounded,
                  WemustAttendanceKind.missed => Icons.close_rounded,
                  WemustAttendanceKind.none => Icons.remove_rounded,
                },
                color: kind == WemustAttendanceKind.active
                    ? attendanceOrange
                    : colors.ink,
                size: 11,
                applyTextScaling: false,
                semanticLabel: label,
              )
            : Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  height: compact ? 1.15 : null,
                  color: colors.ink,
                ),
              ),
      ),
    );
  }
}

class AttendanceRefreshButton extends StatelessWidget {
  const AttendanceRefreshButton({
    super.key,
    required this.busy,
    required this.onRefresh,
  });

  final bool busy;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: AppLocalizations.of(context)!.attendanceRefresh,
    onPressed: busy ? null : onRefresh,
    icon: busy
        ? const SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.refresh_rounded, size: 20),
  );
}

class WemustCheckInTiming extends StatelessWidget {
  const WemustCheckInTiming({super.key, required this.attendance, this.room});

  final WemustSessionAttendance attendance;
  final String? room;

  @override
  Widget build(BuildContext context) {
    final record = attendance.record!;
    final start = record.signStartTimestamp;
    final end = record.signEndTimestamp;
    String time(int ms) =>
        formatTimeHm(DateTime.fromMillisecondsSinceEpoch(ms));
    final details = [
      if (room != null && room!.isNotEmpty) room!,
      if (start > 0 && end > 0) '${time(start)} – ${time(end)}',
    ].join('  ');
    final theme = Theme.of(context);
    return DefaultTextStyle(
      style: theme.textTheme.bodySmall!.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      child: Text.rich(
        TextSpan(
          text: details,
          children: [
            if (end > 0) ...[
              if (details.isNotEmpty) const TextSpan(text: '  '),
              // WidgetSpan already scales the countdown with the time range.
              WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: MediaQuery.withNoTextScaling(
                  child: RepaintBoundary(
                    child: WemustAttendanceCountdown(attendance: attendance),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class WemustAttendanceCountdown extends ConsumerStatefulWidget {
  const WemustAttendanceCountdown({super.key, required this.attendance});

  final WemustSessionAttendance attendance;

  @override
  ConsumerState<WemustAttendanceCountdown> createState() =>
      _WemustAttendanceCountdownState();
}

class _WemustAttendanceCountdownState
    extends ConsumerState<WemustAttendanceCountdown> {
  Timer? _timer;

  void _syncTimer() {
    _timer?.cancel();
    // Retained tabs stay mounted. Resume from the calibrated wall clock.
    if (!TickerMode.valuesOf(context).enabled) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_remaining == Duration.zero) timer.cancel();
      setState(() {});
    });
  }

  Duration get _remaining =>
      widget.attendance.remainingDuration(ref.read(wemustClockProvider)());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTimer();
  }

  @override
  void didUpdateWidget(WemustAttendanceCountdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attendance != widget.attendance) _syncTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = (_remaining.inMilliseconds + 999) ~/ 1000;
    final minutes = (seconds ~/ 60).toString().padLeft(2, '0');
    final rest = (seconds % 60).toString().padLeft(2, '0');
    return Text(
      AppLocalizations.of(context)!.attendanceRemaining('$minutes:$rest'),
      style: TextStyle(
        color: attendanceColors(
          Theme.of(context).colorScheme,
          WemustAttendanceKind.active,
        ).ink,
        fontWeight: FontWeight.w700,
      ),
    );
  }
}
