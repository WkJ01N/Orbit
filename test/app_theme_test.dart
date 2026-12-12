import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/features/settings/settings_appearance_section.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

double _contrast(Color first, Color second) {
  final a = first.computeLuminance() + .05;
  final b = second.computeLuminance() + .05;
  return a > b ? a / b : b / a;
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'selected swatches maximize contrast in ${brightness.name} mode',
      (tester) async {
        for (final color in [
          ...kThemePresetColors,
          Colors.black,
          Colors.white,
          const Color(0xFF757575),
          const Color(0xFF777575), // Black wins just below 0.18 luminance.
          const Color(0x40000000),
        ]) {
          SharedPreferences.setMockInitialValues({
            'theme_color': color.toARGB32(),
          });
          final theme = brightness == Brightness.light
              ? AppTheme.light(seed: color)
              : AppTheme.dark(seed: color);
          await tester.pumpWidget(
            ProviderScope(
              key: ValueKey(color),
              child: MaterialApp(
                theme: theme,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: const Scaffold(
                  body: SingleChildScrollView(
                    child: SettingsAppearanceSection(),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final mark = find.byIcon(
            kThemePresetColors.contains(color) ? Icons.check : Icons.colorize,
          );
          final ink =
              tester.widget<Icon>(mark).color ??
              IconTheme.of(tester.element(mark)).color!;
          final fill = Color.alphaBlend(color, theme.cardTheme.color!);
          final black = _contrast(Colors.black, fill);
          final white = _contrast(Colors.white, fill);
          expect(
            ink,
            black >= white ? Colors.black : Colors.white,
            reason: '$color',
          );
          expect(
            _contrast(Color.alphaBlend(ink, fill), fill),
            greaterThanOrEqualTo(4.5),
          );
        }
      },
    );
  }

  test('light filled controls stay soft and readable across palettes', () {
    const selected = {WidgetState.selected};
    for (final seed in [...kThemePresetColors, Colors.black, Colors.white]) {
      for (final scheme in AppColorScheme.values) {
        for (final multicolor in [
          null,
          MulticolorSettings(enabled: true, primary: seed, scheme: scheme),
        ]) {
          final theme = AppTheme.light(
            seed: seed,
            scheme: scheme,
            multicolor: multicolor,
          );
          final button = theme.filledButtonTheme.style!;
          final fill = button.backgroundColor!.resolve({})!;
          final label = button.foregroundColor!.resolve({})!;
          final track = theme.switchTheme.trackColor!;
          final thumb = theme.switchTheme.thumbColor!.resolve(selected)!;
          final enabledTrack = track.resolve(selected)!;
          final disabledTrack = track.resolve({})!;
          expect(_contrast(fill, label), greaterThanOrEqualTo(4.5));
          expect(_contrast(enabledTrack, thumb), greaterThanOrEqualTo(3));
          expect(
            enabledTrack.computeLuminance(),
            greaterThan(theme.colorScheme.primary.computeLuminance()),
          );
          expect(
            disabledTrack.computeLuminance(),
            greaterThan(enabledTrack.computeLuminance()),
          );
        }
      }
    }
  });

  test('dark filled controls keep Material defaults', () {
    final theme = AppTheme.dark();
    expect(theme.filledButtonTheme.style?.backgroundColor, isNull);
    expect(theme.filledButtonTheme.style?.foregroundColor, isNull);
    expect(theme.switchTheme.trackColor, isNull);
    expect(theme.switchTheme.thumbColor, isNull);
  });
}
