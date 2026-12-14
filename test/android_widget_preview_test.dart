import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/features/settings/android_widget_settings_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/providers/widget_providers.dart';
import 'package:orbit/services/android_widget_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final width in [320.0, 1100.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('widget previews fit at ${width.toInt()}dp in $brightness', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        await tester.binding.setSurfaceSize(Size(width, 950));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final theme = brightness == Brightness.dark
            ? AppTheme.dark()
            : AppTheme.light();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              androidWidgetServiceProvider.overrideWithValue(
                AndroidWidgetService(isAndroidOverride: false),
              ),
            ],
            child: MaterialApp(
              theme: theme,
              locale: const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(1.6)),
                child: child!,
              ),
              home: const AndroidWidgetSettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final next = find.byKey(const Key('widget-preview-next-class'));
        final today = find.byKey(const Key('widget-preview-today-schedule'));
        final nextBounds = tester.getRect(next);
        final todayBounds = tester.getRect(today);
        expect(nextBounds.width, todayBounds.width);
        if (width == 320) {
          expect(nextBounds.bottom, lessThan(todayBounds.top));
          expect(nextBounds.left, todayBounds.left);
        } else {
          expect(nextBounds.right, lessThan(todayBounds.left));
          expect(nextBounds.top, todayBounds.top);
        }
        final deadline = find.descendant(
          of: today,
          matching: find.byKey(const Key('widget-preview-deadline')),
        );
        expect(deadline, findsOneWidget);
        final badge = find.descendant(of: deadline, matching: find.text('DDL'));
        expect(
          tester.widget<Text>(badge).style!.color,
          brightness == Brightness.dark
              ? const Color(0xFFF5CF6B)
              : const Color(0xFF7A5300),
        );
        for (final preview in [next, today]) {
          final decoration = tester.widget<DecoratedBox>(preview).decoration;
          expect(
            decoration,
            isA<BoxDecoration>().having(
              (box) => box.color,
              'current widget surface and opacity',
              theme.colorScheme.surface.withValues(alpha: .92),
            ),
          );
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
