import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/features/session/session_detail_sheet.dart';
import 'package:orbit/features/session/wemust_attendance_widgets.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/navigation_assist_text.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/providers/wemust_attendance_providers.dart';
import 'package:orbit/services/wemust_launcher.dart';

class WemustActiveCheckInBanner extends ConsumerWidget {
  const WemustActiveCheckInBanner({
    super.key,
    this.maxHeight,
    this.onGrid = false,
  });

  final double? maxHeight;
  final bool onGrid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(wemustAttendanceOverviewProvider);
    if (onGrid && !ref.watch(showGridAttendanceProvider)) {
      return const SizedBox.shrink();
    }
    final check = ref.watch(
      wemustAttendanceProvider.select(
        (s) => s.isMonitoring && s.activeSign != null ? s.global : null,
      ),
    );
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    Widget child = const SizedBox.shrink();
    if (check != null) {
      final session = check.matchedSession;
      child = _ActiveCard(
        attendance: check.attendance,
        name: session?.displayName,
        room: session?.room,
        onTap: session == null
            ? null
            : () => SessionDetailSheet.show(context, session),
      );
      if (maxHeight case final limit?) {
        child = ConstrainedBox(
          constraints: BoxConstraints(maxHeight: limit),
          child: SingleChildScrollView(primary: false, child: child),
        );
      }
    }
    if (reduceMotion) return child;
    return AnimatedSize(
      alignment: Alignment.topCenter,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: child,
    );
  }
}

class _ActiveCard extends StatelessWidget {
  const _ActiveCard({
    required this.attendance,
    required this.name,
    required this.room,
    required this.onTap,
  });

  final WemustSessionAttendance attendance;
  final String? name;
  final String? room;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = attendanceColors(
      theme.colorScheme,
      WemustAttendanceKind.active,
    );
    final text = AppLocalizations.of(context)!;
    final previous = attendance.completedCount;
    final liveRoom = attendance.record!.room.trim();
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (name != null && name!.trim().isNotEmpty)
              Text(
                name!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            if (previous > 0)
              AttendancePill(
                kind: WemustAttendanceKind.completed,
                label: text.attendancePrevious(previous),
              ),
            AttendancePill(
              kind: WemustAttendanceKind.active,
              label: previous > 0
                  ? text.attendanceNewActive
                  : text.attendanceActive,
            ),
          ],
        ),
        WemustCheckInTiming(
          attendance: attendance,
          room: liveRoom.isEmpty ? room?.trim() : liveRoom,
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: Material(
        key: const Key('wemust-active-checkin'),
        color: colors.fill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: attendanceActiveStroke(theme.colorScheme)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
                if (constraints.maxWidth < 550 * scale) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 4,
                    children: [details, const _Actions()],
                  );
                }
                return Row(
                  spacing: 12,
                  children: [
                    Expanded(child: details),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: 254 * scale),
                      child: const _Actions(),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _Actions extends ConsumerStatefulWidget {
  const _Actions();

  @override
  ConsumerState<_Actions> createState() => _ActionsState();
}

class _ActionsState extends ConsumerState<_Actions> {
  bool _opening = false;

  void _error(String message) => ScaffoldMessenger.of(
    context,
  ).showAppSnackBar(SnackBar(content: Text(message)), isError: true);

  Future<void> _open() async {
    if (_opening) return;
    setState(() => _opening = true);
    final result = await ref
        .read(wemustLauncherProvider)
        .open(timetable: true, fallbackToApp: true);
    if (!mounted) return;
    setState(() => _opening = false);
    final text = NavigationAssistText.of(context);
    switch (result) {
      case WemustLaunchResult.linkLaunched || WemustLaunchResult.appLaunched:
        return;
      case WemustLaunchResult.notInstalled:
        _error(text.notInstalled);
      default:
        _error(text.failed);
    }
  }

  Future<void> _refresh() async {
    await ref
        .read(wemustAttendanceProvider.notifier)
        .refreshGlobal(manual: true);
    if (!mounted) return;
    if (ref.read(wemustAttendanceProvider).lastErrorWasManual) {
      _error(AppLocalizations.of(context)!.attendanceRefreshFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = attendanceColors(
      theme.colorScheme,
      WemustAttendanceKind.active,
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      spacing: 4,
      children: [
        Flexible(
          child: ref.watch(wemustLauncherProvider).supported
              ? FilledButton(
                  key: const Key('wemust-banner-open'),
                  style: FilledButton.styleFrom(
                    backgroundColor: attendanceActiveStroke(theme.colorScheme),
                    foregroundColor: theme.brightness == Brightness.light
                        ? Colors.white
                        : colors.fill,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                  ),
                  onPressed: _opening ? null : _open,
                  child: Text(text.attendanceOpen, textAlign: TextAlign.center),
                )
              : Text(text.attendancePhone, style: theme.textTheme.bodySmall),
        ),
        AttendanceRefreshButton(
          key: const Key('wemust-banner-refresh'),
          busy: ref.watch(
            wemustAttendanceProvider.select((s) => s.isRefreshingGlobal),
          ),
          onRefresh: _refresh,
        ),
      ],
    );
  }
}
