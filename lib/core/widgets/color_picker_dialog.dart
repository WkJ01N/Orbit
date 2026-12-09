import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/theme/layout_breakpoints.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_icon_catalog.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/course_color_providers.dart';
import 'package:orbit/services/course_color_utils.dart';

/// Shows a dialog to pick a preset or custom HEX color.
Future<Color?> showColorPickerDialog(
  BuildContext context, {
  required Color initialColor,
  Color? defaultColor,
  VoidCallback? onUseDefault,
}) {
  return showDialog<Color>(
    context: context,
    builder: (dialogContext) => _ColorPickerDialog(
      initialColor: initialColor,
      defaultColor: defaultColor,
      onUseDefault: onUseDefault,
    ),
  );
}

/// Edits a course's color and icon together and commits on Apply.
Future<void> showCourseAppearanceDialog({
  required BuildContext context,
  required CourseSession session,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final icons = container.read(courseIconOverridesProvider.notifier);
  try {
    await icons.ensureLoaded();
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showAppSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context)!.courseAppearanceSaveFailed,
          ),
        ),
        isError: true,
      );
    }
    return;
  }
  if (!context.mounted) return;

  final key = courseColorKey(session);
  final initialColor = container.read(courseColorOverridesProvider)[key];
  final initialIcon = container.read(courseIconOverridesProvider)[key];
  final themeStyle = appThemeStyleOf(context);
  final multicolor = container.read(multicolorSettingsProvider);
  final defaultColor = resolvedCourseColor(
    session: session,
    colorScheme: Theme.of(context).colorScheme,
    themeStyle: themeStyle,
    palette: multicolor.enabled ? multicolor.palette : const [],
    automaticColorId: themeStyle == AppThemeStyle.colorful
        ? container.read(
            resolvedAutomaticCourseColorIdsProvider,
          )[automaticCourseColorKey(session)]
        : null,
  );
  return showAdaptiveBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => _CourseAppearancePanel(
      defaultColor: defaultColor,
      defaultIcon: session.isExam ? Icons.quiz_outlined : Icons.school_outlined,
      initialColor: initialColor,
      initialIcon: initialIcon,
      onApply: (change) => container
          .read(courseIconOverridesProvider.notifier)
          .setAppearance(
            key,
            color: change.color,
            iconId: change.iconId,
            resetColor: change.resetColor,
            resetIcon: change.resetIcon,
          ),
    ),
  );
}

typedef _AppearanceChange = ({
  Color? color,
  String? iconId,
  bool resetColor,
  bool resetIcon,
});

enum _AppearanceTab { color, icon }

const _coursePresets = [
  (light: Color(0xFF4F71BD), dark: Color(0xFF91ABF2)),
  (light: Color(0xFF608BCD), dark: Color(0xFF9CC6F7)),
  (light: Color(0xFF3695A8), dark: Color(0xFF7DD4E3)),
  (light: Color(0xFF318D7D), dark: Color(0xFF80D1BC)),
  (light: Color(0xFF579161), dark: Color(0xFFA5D6A6)),
  (light: Color(0xFF788C46), dark: Color(0xFFC4D48E)),
  (light: Color(0xFF9B823D), dark: Color(0xFFE1C581)),
  (light: Color(0xFFB57846), dark: Color(0xFFEDB288)),
  (light: Color(0xFFC56D63), dark: Color(0xFFF2A59A)),
  (light: Color(0xFFB85670), dark: Color(0xFFF39AB4)),
  (light: Color(0xFFA9679E), dark: Color(0xFFE1A5D9)),
  (light: Color(0xFF8B69BD), dark: Color(0xFFC8A9EF)),
  (light: Color(0xFF736BC7), dark: Color(0xFFB4ACF4)),
  (light: Color(0xFF647E93), dark: Color(0xFFA9BECE)),
  (light: Color(0xFF8D766D), dark: Color(0xFFD0B4A8)),
  (light: Color(0xFF777681), dark: Color(0xFFB8B6C3)),
];

class _CourseAppearancePanel extends StatefulWidget {
  const _CourseAppearancePanel({
    required this.defaultColor,
    required this.defaultIcon,
    required this.initialColor,
    required this.initialIcon,
    required this.onApply,
  });

  final Color defaultColor;
  final IconData defaultIcon;
  final Color? initialColor;
  final String? initialIcon;
  final Future<void> Function(_AppearanceChange) onApply;

  @override
  State<_CourseAppearancePanel> createState() => _CourseAppearancePanelState();
}

class _CourseAppearancePanelState extends State<_CourseAppearancePanel> {
  late Color? _color = widget.initialColor;
  late String? _icon = widget.initialIcon;
  late final _hex = TextEditingController(text: _hexDigits(_preview));
  _AppearanceTab _tab = _AppearanceTab.color;
  bool _invalidHex = false;
  bool _saving = false;
  bool _saveFailed = false;

  Color get _preview => _color ?? widget.defaultColor;

  static String _hexDigits(Color color) =>
      formatThemeHexColor(color).substring(1);

  void _selectColor(Color? color) => setState(() {
    _color = color;
    _hex.text = _hexDigits(_preview);
    _invalidHex = false;
  });

  void _changeHex(String value) {
    final color = parseThemeHexColor(value);
    setState(() {
      _invalidHex = color == null;
      if (color != null) _color = color;
    });
  }

  Future<void> _apply() async {
    if (_saving) return;
    if (_invalidHex) {
      setState(() => _tab = _AppearanceTab.color);
      return;
    }
    final colorChanged = _color?.toARGB32() != widget.initialColor?.toARGB32();
    final iconChanged = _icon != widget.initialIcon;
    if (!colorChanged && !iconChanged) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      await widget.onApply((
        color: colorChanged ? _color : null,
        iconId: iconChanged ? _icon : null,
        resetColor: colorChanged && _color == null,
        resetIcon: iconChanged && _icon == null,
      ));
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      } else {
        setState(() => _saving = false);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveFailed = true;
      });
    }
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  static Widget _paneLayout(Widget? current, List<Widget> outgoing) => Stack(
    alignment: Alignment.topCenter,
    children: [
      for (final pane in outgoing)
        Positioned.fill(
          child: IgnorePointer(
            child: ExcludeFocus(
              child: ExcludeSemantics(
                child: OverflowBox(
                  alignment: Alignment.topCenter,
                  minHeight: 0,
                  maxHeight: double.infinity,
                  child: pane,
                ),
              ),
            ),
          ),
        ),
      ?current,
    ],
  );

  Widget _buildPane(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final pane = _tab == _AppearanceTab.color
        ? _buildColorPane(l10n, dark: dark)
        : _buildIconPane(l10n);
    if (MediaQuery.disableAnimationsOf(context)) return pane;

    const duration = Duration(milliseconds: 200);
    return AnimatedSize(
      duration: duration,
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: duration,
        layoutBuilder: _paneLayout,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: animation.drive(
              Tween(begin: const Offset(0, .03), end: Offset.zero),
            ),
            child: child,
          ),
        ),
        child: pane,
      ),
    );
  }

  Widget _buildColorPane(AppLocalizations l10n, {required bool dark}) => Column(
    key: const Key('course-appearance-color-pane'),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final pair in _coursePresets)
            _courseSwatch(dark ? pair.dark : pair.light),
        ],
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          _CourseIconPreview(
            accent: _preview,
            icon: isKnownCourseIconId(_icon)
                ? courseIconDataForId(_icon)
                : widget.defaultIcon,
            selected: false,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              key: const Key('course-appearance-hex'),
              controller: _hex,
              enabled: !_saving,
              inputFormatters: _hexInputFormatters,
              textInputAction: TextInputAction.done,
              onChanged: _changeHex,
              decoration: InputDecoration(
                prefixText: '#',
                labelText: 'HEX',
                errorText: _invalidHex ? l10n.themeColorInvalidHex : null,
                errorMaxLines: 3,
              ),
            ),
          ),
        ],
      ),
    ],
  );

  Widget _buildIconPane(AppLocalizations l10n) => Wrap(
    key: const Key('course-appearance-icon-pane'),
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final preset in courseIconCatalog)
        _CourseIconPreview(
          key: ValueKey('course-appearance-icon-${preset.id}'),
          accent: _preview,
          icon: preset.icon,
          selected: _icon == preset.id,
          tooltip: preset.label(l10n),
          onPressed: _saving ? null : () => setState(() => _icon = preset.id),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final colorTab = _tab == _AppearanceTab.color;
    final keyboardInset = screen.width < kNarrowDialogBreakpoint
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;

    return Padding(
      padding: EdgeInsets.only(bottom: keyboardInset),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: screen.height * .86),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.sessionAppearance, style: theme.textTheme.titleLarge),
                const SizedBox(height: 12),
                SegmentedButton<_AppearanceTab>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: _AppearanceTab.color,
                      label: Text(l10n.sessionColorShort),
                    ),
                    ButtonSegment(
                      value: _AppearanceTab.icon,
                      label: Text(l10n.courseAppearanceIconTab),
                    ),
                  ],
                  selected: {_tab},
                  onSelectionChanged: _saving
                      ? null
                      : (tabs) => setState(() => _tab = tabs.single),
                ),
                const SizedBox(height: 16),
                _buildPane(context),
                const SizedBox(height: 12),
                if (_saveFailed)
                  Text(
                    l10n.courseAppearanceSaveFailed,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                OverflowBar(
                  spacing: 8,
                  overflowSpacing: 4,
                  alignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      key: const Key('course-appearance-reset'),
                      onPressed:
                          _saving ||
                              (colorTab
                                  ? _color == null && !_invalidHex
                                  : _icon == null)
                          ? null
                          : colorTab
                          ? () => _selectColor(null)
                          : () => setState(() => _icon = null),
                      child: Text(l10n.courseAppearanceReset),
                    ),
                    TextButton(
                      onPressed: _saving ? null : () => Navigator.pop(context),
                      child: Text(l10n.actionCancel),
                    ),
                    FilledButton(
                      key: const Key('course-appearance-apply'),
                      onPressed: _saving ? null : _apply,
                      child: _saving
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(l10n.actionApply),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _courseSwatch(Color color) {
    final hex = formatThemeHexColor(color);
    final selected = colorsMatchTheme(color, _preview);
    return Semantics(
      label: hex,
      selected: selected,
      button: true,
      child: Tooltip(
        message: hex,
        excludeFromSemantics: true,
        child: _PresetSwatch(
          color: color,
          selected: selected,
          size: 40,
          onTap: _saving ? null : () => _selectColor(color),
        ),
      ),
    );
  }
}

final _hexInputFormatters = [
  FilteringTextInputFormatter.allow(RegExp(r'[0-9A-Fa-f#]')),
  LengthLimitingTextInputFormatter(7),
];

class _CourseIconPreview extends StatelessWidget {
  const _CourseIconPreview({
    super.key,
    required this.accent,
    required this.icon,
    required this.selected,
    this.tooltip,
    this.onPressed,
  });

  final Color accent;
  final IconData icon;
  final bool selected;
  final String? tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final surface = Color.alphaBlend(
      accent.withValues(alpha: selected ? .33 : .18),
      colors.surfaceContainerHigh,
    );
    final foreground = contrastForegroundFor(surface);
    const radius = BorderRadius.all(Radius.circular(12));
    if (tooltip == null) {
      return Material(
        color: surface,
        borderRadius: radius,
        child: SizedBox.square(
          dimension: 44,
          child: Icon(icon, color: foreground),
        ),
      );
    }
    return SizedBox.square(
      dimension: 44,
      child: IconButton(
        isSelected: selected,
        icon: Icon(icon, size: 22),
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          backgroundColor: surface,
          foregroundColor: foreground,
          shape: const RoundedRectangleBorder(borderRadius: radius),
          side: selected ? BorderSide(color: colors.primary, width: 2) : null,
          padding: EdgeInsets.zero,
        ),
      ),
    );
  }
}

class _ColorPickerDialog extends StatefulWidget {
  const _ColorPickerDialog({
    required this.initialColor,
    this.defaultColor,
    this.onUseDefault,
  });

  final Color initialColor;
  final Color? defaultColor;
  final VoidCallback? onUseDefault;

  @override
  State<_ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  late final TextEditingController _controller;
  late Color _preview;

  @override
  void initState() {
    super.initState();
    _preview = widget.initialColor;
    _controller = TextEditingController(
      text: formatThemeHexColor(widget.initialColor).substring(1),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _updatePreview(String value) {
    final parsed = parseThemeHexColor(value);
    setState(() {
      _preview = parsed ?? widget.initialColor;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    var errorText = '';
    final parsed = parseThemeHexColor(_controller.text);
    if (parsed == null && _controller.text.trim().isNotEmpty) {
      errorText = l10n.themeColorInvalidHex;
    }

    return AlertDialog(
      title: Text(l10n.themeColorCustomTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final color in kThemePresetColors)
                _PresetSwatch(
                  color: color,
                  selected: colorsMatchTheme(color, _preview),
                  onTap: () {
                    setState(() {
                      _preview = color;
                      _controller.text = formatThemeHexColor(
                        color,
                      ).substring(1);
                    });
                  },
                ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: _preview,
                  shape: BoxShape.circle,
                  border: Border.all(color: colorScheme.outline),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _controller,
                  decoration: InputDecoration(
                    prefixText: '#',
                    labelText: 'HEX',
                    errorText: errorText.isEmpty ? null : errorText,
                  ),
                  inputFormatters: _hexInputFormatters,
                  onChanged: _updatePreview,
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        if (widget.defaultColor != null && widget.onUseDefault != null)
          TextButton.icon(
            onPressed: () {
              widget.onUseDefault!();
              Navigator.pop(context);
            },
            icon: Container(
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                color: widget.defaultColor,
                shape: BoxShape.circle,
                border: Border.all(color: colorScheme.outline),
              ),
            ),
            label: Text(l10n.courseColorDefault),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.actionCancel),
        ),
        FilledButton(
          onPressed: () {
            final color = parseThemeHexColor(_controller.text);
            if (color == null) {
              setState(() {});
              return;
            }
            Navigator.pop(context, color);
          },
          child: Text(l10n.actionApply),
        ),
      ],
    );
  }
}

class _PresetSwatch extends StatelessWidget {
  const _PresetSwatch({
    required this.color,
    required this.selected,
    required this.onTap,
    this.size = 32,
  });

  final Color color;
  final bool selected;
  final VoidCallback? onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? colorScheme.primary : colorScheme.outlineVariant,
            width: selected ? 2.5 : 1,
          ),
        ),
        child: selected
            ? Icon(Icons.check, size: 16, color: contrastForegroundFor(color))
            : null,
      ),
    );
  }
}
