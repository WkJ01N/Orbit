import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/hct/hct.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/services/course_color_utils.dart';

CourseSession _session({required String code, required String name}) {
  final date = DateTime(2026, 6, 1);
  final startAt = DateTime(2026, 6, 1, 10, 0);
  return CourseSession(
    id: 'id',
    classType: '一般課堂',
    room: 'A101',
    date: date,
    weekday: date.weekday,
    courseName: name,
    courseCode: code,
    section: '1',
    startAt: startAt,
    endAt: startAt.add(const Duration(hours: 1)),
    teachers: const [],
    faculty: '',
    semester: '',
  );
}

double _contrastAgainst(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  final ratio = (foregroundLuminance + .05) / (backgroundLuminance + .05);
  return ratio < 1 ? 1 / ratio : ratio;
}

void main() {
  test('Windows 中文主题统一使用微软雅黑 UI', () {
    final theme = AppTheme.light(useWindowsCjkFont: true);
    expect(theme.textTheme.bodyMedium?.fontFamily, 'Microsoft YaHei UI');
    expect(
      theme.textTheme.bodyMedium?.fontFamilyFallback,
      contains('Microsoft YaHei'),
    );
  });

  test('courseColorKey 优先使用课程编号', () {
    expect(courseColorKey(_session(code: 'PHYS101', name: '物理')), 'PHYS101');
  });

  test('courseColorKey 编号为空时回退课程名', () {
    expect(courseColorKey(_session(code: '  ', name: ' 物理 ')), '物理');
  });

  test('contrastForegroundFor 根据亮度选择前景色', () {
    expect(contrastForegroundFor(Colors.white), Colors.black);
    expect(contrastForegroundFor(Colors.black), Colors.white);
  });

  test('彩色主题为同一课程生成稳定颜色', () {
    final session = _session(code: 'PHYS101', name: '物理');
    final first = automaticCourseColor(session, brightness: Brightness.light);
    final second = automaticCourseColor(session, brightness: Brightness.light);
    expect(first, second);
  });

  test('课程自定义颜色优先于主题默认颜色', () {
    final session = _session(code: 'PHYS101', name: '物理');
    const custom = Color(0xFF123456);
    final resolved = resolvedCourseColor(
      session: session,
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
      themeStyle: AppThemeStyle.colorful,
      override: custom,
    );
    expect(resolved, custom);
  });

  test('彩色主题分别适配浅色和深色课程颜色', () {
    final session = _session(code: 'PHYS101', name: '物理');
    expect(
      automaticCourseColor(session, brightness: Brightness.light),
      isNot(automaticCourseColor(session, brightness: Brightness.dark)),
    );
  });

  test('浅色默认色板校准后与自定义设置中的同一色号一致', () {
    final savedPalette = const MulticolorSettings().palette.reversed.toList();
    expect(automaticColorForId(0, Brightness.light), const Color(0xFF009E89));
    expect(automaticColorForId(0, Brightness.dark), const Color(0xFF4DB6AC));
    for (final entry in savedPalette) {
      expect(
        automaticColorForId(entry.id, Brightness.light, palette: savedPalette),
        automaticColorForId(entry.id, Brightness.light),
      );
    }
  });

  test('浅色自定义课程色保留色相并压缩明暗范围', () {
    const custom = Color(0xFF005577);
    const palette = [PaletteColor(0, custom)];
    final calibrated = automaticColorForId(
      0,
      Brightness.light,
      palette: palette,
    );
    final seed = Hct.fromInt(custom.toARGB32());
    final accent = Hct.fromInt(calibrated.toARGB32());

    expect(accent.hue, closeTo(seed.hue, 2));
    expect(accent.tone, closeTo(55 + seed.tone * .14, 1));
    expect(
      automaticColorForId(0, Brightness.dark, palette: palette),
      ColorScheme.fromSeed(
        seedColor: custom,
        brightness: Brightness.dark,
        dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
      ).primary,
    );
  });

  test('浅色课程背景使用白色底与不同的强调色混合比例', () {
    const accent = Color(0xFF3985EC);
    final scheme = AppTheme.light().colorScheme;
    Color surface({bool highlighted = false, bool isPast = false}) =>
        courseCardSurface(
          accent: accent,
          colorScheme: scheme,
          themeStyle: AppThemeStyle.colorful,
          highlighted: highlighted,
          isPast: isPast,
        );

    expect(
      surface(),
      Color.alphaBlend(accent.withValues(alpha: .11), Colors.white),
    );
    expect(
      surface(highlighted: true),
      Color.alphaBlend(accent.withValues(alpha: .17), Colors.white),
    );
    expect(
      surface(highlighted: true, isPast: true),
      Color.alphaBlend(
        accent.withValues(alpha: .05),
        Color.lerp(Colors.white, scheme.surfaceContainerLow, .32)!,
      ),
    );
  });

  test('彩色课程文字在两种主题及高亮背景上均达到 4.5:1', () {
    for (final scheme in [
      AppTheme.light().colorScheme,
      AppTheme.dark().colorScheme,
    ]) {
      final accents = [
        for (var id = 0; id < 8; id++)
          automaticColorForId(id, scheme.brightness),
        Colors.black,
        Colors.white,
      ];
      for (final accent in accents) {
        for (final isPast in [false, true]) {
          final surface = courseCardSurface(
            accent: accent,
            colorScheme: scheme,
            themeStyle: AppThemeStyle.colorful,
            highlighted: true,
            isPast: isPast,
          );
          expect(
            _contrastAgainst(scheme.onSurface, surface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrastAgainst(scheme.onSurfaceVariant, surface),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    }
  });
}
