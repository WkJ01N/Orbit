import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/features/settings/components_page.dart';
import 'package:orbit/models/navigation_assist_text.dart';
import 'package:orbit/features/settings/typography_settings_page.dart';
import 'package:orbit/models/typography_text.dart';
import 'package:orbit/core/widgets/settings_choice_tile.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/features/settings/theme_scheme_page.dart';
import 'package:orbit/features/settings/android_widget_settings_page.dart';
import 'package:orbit/models/android_widget_text.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/color_picker_dialog.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/features/settings/background_editor_page.dart';
import 'package:orbit/models/background_text.dart';
import 'package:orbit/models/launch_text.dart';
import 'package:orbit/features/settings/launch_settings_page.dart';

class SettingsAppearanceSection extends ConsumerWidget {
  const SettingsAppearanceSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final style = ref.watch(themeStyleProvider);
    final mode = ref.watch(themeModeProvider);
    final color = ref.watch(themeColorProvider);
    final multi = ref.watch(multicolorSettingsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          title: l10n.sectionAppearance,
          children: [
            PageModule(
              child: ListTile(
                key: const Key('components-settings'),
                leading: const Icon(Icons.download_for_offline_outlined),
                title: Text(
                  NavigationAssistText.of(
                    context,
                  ).pick('Resources & components', '资源与组件', '資源與元件'),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const ComponentsPage(),
                  ),
                ),
              ),
            ),
            PageModule(
              child: ListTile(
                key: const Key('typography-settings'),
                leading: const Icon(Icons.font_download_outlined),
                title: Text(TypographyText(context).title),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const TypographySettingsPage(),
                  ),
                ),
              ),
            ),
            PageModule(
              child: ListTile(
                key: const Key('launch-animation-settings'),
                leading: const Icon(Icons.animation_rounded),
                title: Text(LaunchText(context).title),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const LaunchSettingsPage(),
                  ),
                ),
              ),
            ),
            PageModule(
              child: ListTile(
                key: const Key('page-background-settings'),
                leading: const Icon(Icons.wallpaper),
                title: Text(BackgroundText(context).title),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const BackgroundSettingsPage(),
                  ),
                ),
              ),
            ),
            if (Platform.isAndroid)
              PageModule(
                child: ListTile(
                  key: const Key('android-widget-settings'),
                  leading: const Icon(Icons.widgets_outlined),
                  title: Text(AndroidWidgetText.of(context).title),
                  subtitle: Text(AndroidWidgetText.of(context).subtitle),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const AndroidWidgetSettingsPage(),
                    ),
                  ),
                ),
              ),
            SettingsChoiceTile(
              title: Text(l10n.themeStyleTitle),
              subtitle: Text(l10n.themeStyleSubtitle),
              trailing: SettingsDropdown<AppThemeStyle>(
                value: style,
                items: AppThemeStyle.values
                    .map(
                      (value) => DropdownMenuItem(
                        value: value,
                        child: Text(
                          value == AppThemeStyle.standard
                              ? l10n.themeStyleStandard
                              : l10n.themeStyleColorful,
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (value) {
                  if (value != null) {
                    ref.read(themeStyleProvider.notifier).setStyle(value);
                  }
                },
              ),
            ),
            SettingsChoiceTile(
              title: Text(l10n.themeModeTitle),
              subtitle: Text(l10n.themeModeSubtitle),
              trailing: SettingsDropdown<ThemeMode>(
                value: mode,
                items: ThemeMode.values
                    .map(
                      (value) => DropdownMenuItem(
                        value: value,
                        child: Text(_themeModeLabel(l10n, value)),
                      ),
                    )
                    .toList(),
                onChanged: (value) {
                  if (value != null) {
                    ref.read(themeModeProvider.notifier).setThemeMode(value);
                  }
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  PageModule(child: Text(l10n.paletteMode)),
                  const SizedBox(height: 8),
                  PageModule(
                    child: SegmentedButton<bool>(
                      segments: [
                        ButtonSegment(
                          value: false,
                          label: Text(l10n.paletteSingle),
                        ),
                        ButtonSegment(
                          value: true,
                          label: Text(l10n.themeMulticolor),
                        ),
                      ],
                      selected: {multi.enabled},
                      showSelectedIcon: false,
                      onSelectionChanged: (v) => ref
                          .read(multicolorSettingsProvider.notifier)
                          .setValue(multi.copyWith(enabled: v.first)),
                    ),
                  ),
                ],
              ),
            ),
            if (!multi.enabled)
              _ThemeColorPicker(
                currentColor: color,
                onSelected: (value) =>
                    ref.read(themeColorProvider.notifier).setColor(value),
              ),
            PageModule(
              child: ListTile(
                title: Text(l10n.themeMulticolor),
                subtitle: Text(
                  !multi.enabled
                      ? l10n.paletteSingle
                      : multi.isCustom
                      ? l10n.paletteCustom
                      : multi.scheme == AppColorScheme.original
                      ? l10n.paletteTonalSpot
                      : l10n.themeSchemeNames.split('|')[multi.scheme.index -
                            1],
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ThemeSchemePage()),
                  );
                },
              ),
            ),
          ],
        ),
        if (Platform.isWindows) ...[
          SettingsGroup(
            title: l10n.sectionSystem,
            children: const [_LaunchAtStartupTile()],
          ),
        ],
        const SizedBox(height: 8),
      ],
    );
  }

  String _themeModeLabel(AppLocalizations l10n, ThemeMode mode) {
    return switch (mode) {
      ThemeMode.system => l10n.themeModeSystem,
      ThemeMode.light => l10n.themeModeLight,
      ThemeMode.dark => l10n.themeModeDark,
    };
  }
}

class _ThemeColorPicker extends StatelessWidget {
  const _ThemeColorPicker({
    required this.currentColor,
    required this.onSelected,
  });

  final Color currentColor;
  final ValueChanged<Color> onSelected;

  Future<void> _showCustom(BuildContext context) async {
    final selected = await showColorPickerDialog(
      context,
      initialColor: currentColor,
    );
    if (selected != null) onSelected(selected);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final isCustom = !kThemePresetColors.any(
      (color) => colorsMatchTheme(color, currentColor),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PageModule(
            child: Text(
              l10n.themeColorTitle,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          const SizedBox(height: 2),
          PageModule(
            child: Text(
              l10n.themeColorSubtitle,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.start,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final color in kThemePresetColors)
                PageModule(
                  child: _ColorSwatch(
                    color: color,
                    selected: colorsMatchTheme(color, currentColor),
                    onTap: () => onSelected(color),
                  ),
                ),
              PageModule(
                child: Semantics(
                  selected: isCustom ? true : null,
                  child: IconButton(
                    tooltip: l10n.themeColorCustom,
                    style: IconButton.styleFrom(
                      fixedSize: const Size.square(36),
                      minimumSize: const Size.square(36),
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.standard,
                      tapTargetSize: MaterialTapTargetSize.padded,
                      shape: const CircleBorder(),
                      backgroundColor: isCustom
                          ? currentColor
                          : colors.primaryContainer.withValues(alpha: .6),
                      foregroundColor: isCustom
                          ? currentColor.computeLuminance() > .18
                                ? Colors.black
                                : Colors.white
                          : colors.onPrimaryContainer,
                      side: BorderSide(
                        color: isCustom
                            ? colors.primary
                            : colors.outlineVariant,
                        width: isCustom ? 2.5 : 1,
                      ),
                    ),
                    icon: const Icon(Icons.colorize, size: 18),
                    onPressed: () => _showCustom(context),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ColorSwatch extends StatelessWidget {
  const _ColorSwatch({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? colors.primary : colors.outlineVariant,
              width: selected ? 2.5 : 1,
            ),
          ),
          child: selected
              ? Icon(
                  Icons.check,
                  size: 18,
                  color: color.computeLuminance() > 0.5
                      ? Colors.black87
                      : Colors.white,
                )
              : null,
        ),
      ),
    );
  }
}

class _LaunchAtStartupTile extends ConsumerStatefulWidget {
  const _LaunchAtStartupTile();

  @override
  ConsumerState<_LaunchAtStartupTile> createState() =>
      _LaunchAtStartupTileState();
}

class _LaunchAtStartupTileState extends ConsumerState<_LaunchAtStartupTile> {
  bool? _enabled;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final enabled = await ref.read(startupServiceProvider).loadPreference();
    if (mounted) setState(() => _enabled = enabled);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return PageModule(
      child: SwitchListTile(
        title: Text(l10n.launchAtStartup),
        subtitle: Text(l10n.launchAtStartupSubtitle),
        value: _enabled ?? false,
        onChanged: _enabled == null
            ? null
            : (value) async {
                try {
                  await ref.read(startupServiceProvider).setEnabled(value);
                  if (mounted) setState(() => _enabled = value);
                } catch (error) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showAppSnackBar(
                      SnackBar(
                        content: Text(
                          l10n.launchAtStartupFailed(l10n.errorDetail(error)),
                        ),
                      ),
                    );
                  }
                }
              },
      ),
    );
  }
}
