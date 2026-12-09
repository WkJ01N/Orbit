import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';

double _contrast(Color first, Color second) {
  final a = first.computeLuminance() + .05;
  final b = second.computeLuminance() + .05;
  return a > b ? a / b : b / a;
}

void main() {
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
