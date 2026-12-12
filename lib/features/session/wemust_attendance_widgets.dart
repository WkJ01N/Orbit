import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/formatters/date_time_formatters.dart';
import 'package:orbit/features/session/session_pill_label.dart';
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
        value.kind == WemustAttendanceKind.partial ||
            (value.kind == WemustAttendanceKind.completed &&
                value.totalCount > 1 &&
                value.completedCount == value.totalCount)
        ? '${value.completedCount}/${value.totalCount}'
        : null,
  );
}

Color attendanceActiveStroke(ColorScheme scheme) =>
    scheme.brightness == Brightness.dark
    ? const Color(0xFF69C8FF)
    : const Color(0xFF0072CE);

({Color ink, Color fill}) attendanceColors(
  ColorScheme scheme,
  WemustAttendanceKind kind,
) {
  final dark = scheme.brightness == Brightness.dark;
  return switch (kind) {
    WemustAttendanceKind.active =>
      dark
          ? (ink: const Color(0xFF8BD6FF), fill: const Color(0xFF083653))
          : (ink: const Color(0xFF005A9C), fill: const Color(0xFFE0F2FF)),
    WemustAttendanceKind.completed =>
      dark
          ? (ink: const Color(0xFF8BE2B0), fill: const Color(0xFF103D29))
          : (ink: const Color(0xFF14643C), fill: const Color(0xFFDCF7E7)),
    WemustAttendanceKind.partial =>
      dark
          ? (ink: const Color(0xFFF5CF6B), fill: const Color(0xFF423308))
          : (ink: const Color(0xFF7A5300), fill: const Color(0xFFFFF3CC)),
    WemustAttendanceKind.missed =>
      dark
          ? (ink: const Color(0xFFFFB4B2), fill: const Color(0xFF551B20))
          : (ink: const Color(0xFFA31E27), fill: const Color(0xFFFFE7E7)),
    WemustAttendanceKind.none =>
      dark
          ? (ink: const Color(0xFFD0D3DA), fill: const Color(0xFF36393F))
          : (ink: const Color(0xFF50545C), fill: const Color(0xFFEEF0F3)),
  };
}

class AttendancePill extends StatelessWidget {
  const AttendancePill({
    super.key,
    required this.kind,
    required this.label,
    this.iconOnly = false,
    this.compact = false,
    this.semanticLabel,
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
    semanticLabel:
        badge.kind == WemustAttendanceKind.partial && badge.fraction != null
        ? '${l10n.attendancePartialShort} ${badge.fraction}'
        : null,
    label:
        badge.fraction ??
        switch (badge.kind) {
          WemustAttendanceKind.active => l10n.attendanceActiveShort,
          WemustAttendanceKind.completed => l10n.attendanceSignedShort,
          WemustAttendanceKind.partial => l10n.attendancePartialShort,
          WemustAttendanceKind.missed => l10n.attendanceMissedShort,
          WemustAttendanceKind.none => l10n.attendanceNone,
        },
  );

  final WemustAttendanceKind kind;
  final String label;
  final String? semanticLabel;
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
      child: iconOnly
          ? Padding(
              padding: const EdgeInsets.all(1),
              child: Icon(
                switch (kind) {
                  WemustAttendanceKind.active => Icons.circle,
                  WemustAttendanceKind.completed => Icons.check_rounded,
                  WemustAttendanceKind.partial => Icons.timelapse_rounded,
                  WemustAttendanceKind.missed => Icons.close_rounded,
                  WemustAttendanceKind.none => Icons.remove_rounded,
                },
                color: colors.ink,
                size: 11,
                applyTextScaling: false,
                semanticLabel: semanticLabel ?? label,
              ),
            )
          : SessionPillLabel(
              label,
              semanticLabel: semanticLabel,
              fontWeight: FontWeight.w700,
              compact: compact,
              color: colors.ink,
            ),
    );
  }
}

class AttendanceRefreshButton extends StatelessWidget {
  const AttendanceRefreshButton({
    super.key,
    required this.busy,
    required this.onRefresh,
    this.compact = false,
  });

  final bool busy;
  final VoidCallback onRefresh;
  final bool compact;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: AppLocalizations.of(context)!.attendanceRefresh,
    onPressed: busy ? null : onRefresh,
    style: compact
        ? IconButton.styleFrom(
            minimumSize: const Size(40, 20),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.standard,
          )
        : null,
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
