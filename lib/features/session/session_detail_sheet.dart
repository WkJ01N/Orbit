import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/formatters/date_time_formatters.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/theme/layout_breakpoints.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/core/widgets/color_picker_dialog.dart';
import 'package:orbit/features/archive/archive_actions.dart';
import 'package:orbit/features/reminder/strong_badge.dart';
import 'package:orbit/features/session/session_action_menu.dart';
import 'package:orbit/features/session/session_edit_sheet.dart';
import 'package:orbit/features/session/session_note_sheet.dart';
import 'package:orbit/features/session/wemust_check_in_action.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_icon_catalog.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/orbit_feature_text.dart';
import 'package:orbit/models/v162_text.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/course_color_providers.dart';
import 'package:orbit/services/course_color_utils.dart';

class SessionDetailSheet extends ConsumerWidget {
  const SessionDetailSheet({
    super.key,
    required this.session,
    this.fromCheckInReminder = false,
  });

  final CourseSession session;
  final bool fromCheckInReminder;

  static Future<void> show(
    BuildContext context,
    CourseSession session, {
    bool fromCheckInReminder = false,
  }) {
    return showAdaptiveBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      maxDialogWidth: 760,
      builder: (context) => SessionDetailSheet(
        session: session,
        fromCheckInReminder: fromCheckInReminder,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final bottomSheet =
        MediaQuery.sizeOf(context).width < kNarrowDialogBreakpoint;
    final showTeachers = !session.isExam && session.teachers.isNotEmpty;
    final faculty = session.faculty.trim();
    final note = session.note;
    final minutes = session.endAt.difference(session.startAt).inMinutes;
    final strong = ref.watch(
      strongCourseIdsProvider.select(
        (ids) => ids.valueOrNull?.contains(session.id) ?? false,
      ),
    );

    return SafeArea(
      top: false,
      left: false,
      right: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, bottomSheet ? 10 : 20, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (bottomSheet) ...[
              Center(
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: scheme.outlineVariant,
                    shape: const StadiumBorder(),
                  ),
                  child: const SizedBox(width: 36, height: 4),
                ),
              ),
              const SizedBox(height: 12),
            ],
            _SessionHeading(session: session),
            const SizedBox(height: 14),
            _DetailCard(
              color: scheme.surfaceContainerHigh,
              children: [
                _DetailRow(
                  icon: Icons.calendar_today_outlined,
                  label: l10n.fieldDate,
                  child: Text(formatIsoDate(session.date)),
                ),
                _DetailRow(
                  icon: Icons.schedule_outlined,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '${formatTimeHm(session.startAt)} – ${formatTimeHm(session.endAt)}',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      if (minutes > 0)
                        Text(
                          l10n.sessionDurationMinutes(minutes),
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
                if (session.room.trim().isNotEmpty)
                  _DetailRow(
                    icon: Icons.room_outlined,
                    label: l10n.fieldRoom,
                    child: Text(
                      session.room,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                if (strong)
                  StrongCourseBadge(
                    session: session,
                    layout: (icon, label) => _DetailRow(
                      icon: icon,
                      textStyle: Theme.of(context).textTheme.labelSmall,
                      child: Text(label),
                    ),
                  ),
              ],
            ),
            if (showTeachers || faculty.isNotEmpty) ...[
              const SizedBox(height: 8),
              _DetailCard(
                color: scheme.surfaceContainerLow,
                children: [
                  if (showTeachers)
                    _DetailRow(
                      icon: Icons.person_outline_rounded,
                      child: Text(
                        session.teachers.join(
                          localeListSeparator(Localizations.localeOf(context)),
                        ),
                      ),
                    ),
                  if (faculty.isNotEmpty)
                    _DetailRow(
                      icon: Icons.school_outlined,
                      label: l10n.fieldFaculty,
                      child: Text(faculty),
                    ),
                ],
              ),
            ],
            if (note != null && note.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              _DetailCard(
                color: scheme.tertiaryContainer.withValues(alpha: .38),
                children: [
                  _DetailRow(
                    icon: Icons.notes_rounded,
                    label: l10n.sessionNoteTitle,
                    child: Text(note),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 14),
            if (!session.isExam)
              WemustCheckInAction(
                startAt: session.startAt,
                openOnShow: fromCheckInReminder,
              ),
            _SessionActionButtons(session: session),
          ],
        ),
      ),
    );
  }
}

class _SessionHeading extends ConsumerWidget {
  const _SessionHeading({required this.session});

  final CourseSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final key = courseColorKey(session);
    final themeStyle = appThemeStyleOf(context);
    final multi = ref.watch(multicolorSettingsProvider);
    final accent = resolvedCourseColor(
      session: session,
      colorScheme: scheme,
      themeStyle: themeStyle,
      override: ref.watch(
        courseColorOverridesProvider.select((colors) => colors[key]),
      ),
      automaticColorId: themeStyle == AppThemeStyle.colorful
          ? ref.watch(
              resolvedAutomaticCourseColorIdsProvider,
            )[automaticCourseColorKey(session)]
          : null,
      palette: multi.enabled ? multi.palette : const [],
    );
    final iconId = ref.watch(
      courseIconOverridesProvider.select((icons) => icons[key]),
    );
    final icon = isKnownCourseIconId(iconId)
        ? courseIconDataForId(iconId)
        : session.isExam
        ? Icons.quiz_outlined
        : Icons.school_outlined;
    final code = session.courseCode.trim();
    final section = session.section.trim();

    return Row(
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: Color.alphaBlend(
              accent.withValues(alpha: .23),
              scheme.surfaceContainerHigh,
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: SizedBox.square(
            dimension: 48,
            child: Icon(
              icon,
              key: const Key('session-detail-course-icon'),
              color: Color.lerp(scheme.onSurface, accent, .28),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  session.courseName,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (code.isNotEmpty || section.isNotEmpty || session.isExam) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (code.isNotEmpty)
                      _SessionTag(text: code, label: l10n.fieldCourseCode),
                    if (section.isNotEmpty)
                      _SessionTag(text: section, label: l10n.fieldSection),
                    if (session.isExam)
                      _SessionTag(
                        text: V162Text.of(context).exam,
                        highlighted: true,
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SessionTag extends StatelessWidget {
  const _SessionTag({required this.text, this.label, this.highlighted = false});

  final String text;
  final String? label;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      label: label,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: highlighted
              ? colors.tertiaryContainer
              : colors.surfaceContainerHighest,
          shape: const StadiumBorder(),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Text(
            text,
            style: theme.textTheme.labelSmall?.copyWith(
              color: highlighted
                  ? colors.onTertiaryContainer
                  : colors.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

class _DetailCard extends StatelessWidget {
  const _DetailCard({required this.color, required this.children});

  final Color color;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: children,
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.icon,
    required this.child,
    this.label,
    this.textStyle,
  });

  final IconData icon;
  final Widget child;
  final String? label;
  final TextStyle? textStyle;

  static const _iconSize = 18.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = textStyle ?? theme.textTheme.bodyMedium;
    final fontSize = MediaQuery.textScalerOf(
      context,
    ).scale(style?.fontSize ?? 14);
    return Semantics(
      label: label,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          _DetailIconBaseline(
            // Digits, capitals and CJK ink sit about .35 em above the
            // alphabetic baseline. Align to the first line's ink center.
            baseline: _iconSize / 2 + fontSize * .35,
            child: Icon(
              icon,
              size: _iconSize,
              applyTextScaling: false,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: DefaultTextStyle.merge(style: style, child: child),
          ),
        ],
      ),
    );
  }
}

class _DetailIconBaseline extends SingleChildRenderObjectWidget {
  const _DetailIconBaseline({required this.baseline, required super.child});

  final double baseline;

  @override
  _RenderDetailIconBaseline createRenderObject(BuildContext context) =>
      _RenderDetailIconBaseline(baseline);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDetailIconBaseline renderObject,
  ) => renderObject.baseline = baseline;
}

class _RenderDetailIconBaseline extends RenderProxyBox {
  _RenderDetailIconBaseline(this._baseline);

  double _baseline;

  set baseline(double value) {
    if (value == _baseline) return;
    _baseline = value;
    markNeedsLayout();
  }

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) => _baseline;

  @override
  double computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => _baseline;
}

class _SessionActionButtons extends StatelessWidget {
  const _SessionActionButtons({required this.session});

  final CourseSession session;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final columns = width >= 600
            ? 4
            : width >= 250
            ? 2
            : 1;
        final fullLabels = columns == 4;

        Widget buildButton({
          required VoidCallback onPressed,
          required IconData icon,
          required String label,
          required String tooltip,
          bool danger = false,
        }) {
          final foreground = danger ? colorScheme.error : null;
          return Tooltip(
            message: tooltip,
            child: OutlinedButton.icon(
              onPressed: onPressed,
              style: OutlinedButton.styleFrom(
                foregroundColor: foreground,
                backgroundColor: danger
                    ? colorScheme.error.withValues(alpha: .06)
                    : colorScheme.surfaceContainerLow,
                side: BorderSide(
                  color:
                      (danger ? colorScheme.error : colorScheme.outlineVariant)
                          .withValues(alpha: danger ? .35 : .70),
                ),
                minimumSize: const Size(0, 48),
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 10,
                ),
              ),
              icon: Icon(icon, size: 18),
              label: Text(label, textAlign: TextAlign.center),
            ),
          );
        }

        final regular = [
          buildButton(
            onPressed: () {
              final navigator = Navigator.of(context);
              navigator.pop();
              SessionEditSheet.showEdit(navigator.context, session);
            },
            icon: Icons.edit_outlined,
            label: fullLabels ? l10n.editSession : l10n.editSessionShort,
            tooltip: l10n.editSession,
          ),
          buildButton(
            onPressed: () {
              final navigator = Navigator.of(context);
              navigator.pop();
              SessionNoteSheet.show(navigator.context, session);
            },
            icon: Icons.sticky_note_2_outlined,
            label: fullLabels ? l10n.addSessionNote : l10n.addSessionNoteShort,
            tooltip: l10n.addSessionNote,
          ),
          buildButton(
            onPressed: () =>
                showCourseAppearanceDialog(context: context, session: session),
            icon: Icons.palette_outlined,
            label: l10n.sessionAppearance,
            tooltip: l10n.sessionAppearance,
          ),
          if (!session.archived)
            buildButton(
              onPressed: () async {
                if (await archiveCourseAction(
                      context,
                      ProviderScope.containerOf(context),
                      session,
                    ) &&
                    context.mounted) {
                  Navigator.pop(context);
                }
              },
              icon: Icons.archive_outlined,
              label: OrbitFeatureText.of(context).archive,
              tooltip: OrbitFeatureText.of(context).archive,
            ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            for (var start = 0; start < regular.length; start += columns)
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    for (var slot = 0; slot < columns; slot++)
                      Expanded(
                        child: start + slot < regular.length
                            ? regular[start + slot]
                            : const SizedBox.shrink(),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 2),
            buildButton(
              onPressed: () async {
                final container = ProviderScope.containerOf(context);
                final navigator = Navigator.of(context);
                navigator.pop();
                await SessionActionMenu.confirmAndDelete(
                  context: navigator.context,
                  container: container,
                  session: session,
                );
              },
              icon: Icons.delete_outline,
              label: fullLabels ? l10n.deleteSession : l10n.deleteSessionShort,
              tooltip: l10n.deleteSession,
              danger: true,
            ),
          ],
        );
      },
    );
  }
}
