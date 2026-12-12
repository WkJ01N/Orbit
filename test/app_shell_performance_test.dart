import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/motion/retained_page_switcher.dart';
import 'package:orbit/core/routing/app_shell.dart';
import 'package:orbit/core/widgets/reminder_resync_banner.dart';
import 'package:orbit/models/launch_settings.dart';
import 'package:orbit/providers/launch_providers.dart';
import 'package:orbit/features/grid/grid_page.dart';
import 'package:orbit/features/grid/grid_week_view.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_and_first_class_test.dart' show sampleClass;

Future<ProviderContainer> _pumpShell(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  await tester.binding.setSurfaceSize(const Size(400, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final now = DateTime.now();
  final rows = [
    for (var day = 0; day < 90; day++)
      sampleClass(
        'course-$day',
        DateTime(now.year, now.month, now.day + day, 17),
      ),
  ];
  final container = ProviderContainer(
    overrides: [
      sessionsProvider.overrideWith((ref) async => rows),
      upcomingSessionsProvider.overrideWith((ref) async => rows),
      deadlinesProvider.overrideWith((ref) async => []),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        locale: Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: AppShell(),
      ),
    ),
  );
  await tester.pumpAndSettle();

  return container;
}

void main() {
  testWidgets(
    'unrelated settings and banner updates leave navigation and pages intact',
    (tester) async {
      final container = await _pumpShell(tester);
      final display = container.read(scheduleDisplaySettingsProvider.notifier);
      final launch = container.read(launchSettingsProvider.notifier);
      final error = container.read(lastRescheduleErrorProvider.notifier);
      final previous = debugOnRebuildDirtyWidget;
      final rebuilt = <Type>[];
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        final w = element.widget;
        if (w is AppShell || w is RetainedPageSwitcher || w is NavigationBar) {
          rebuilt.add(w.runtimeType);
        }
      };
      try {
        await display.setShowUpcomingCourseDate(false);
        await tester.pumpAndSettle();
        await launch.update((s) => s.copyWith(brandEnabled: !s.brandEnabled));
        await tester.pumpAndSettle();
        error.state = 'error';
        await tester.pumpAndSettle();
        expect(find.byType(ReminderResyncBanner), findsOneWidget);
        tester
            .widget<ReminderResyncBanner>(find.byType(ReminderResyncBanner))
            .onDismiss!();
        await tester.pumpAndSettle();
        expect(find.byType(ReminderResyncBanner), findsNothing);
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(rebuilt, isEmpty);
      // Changing a real navigation input must still take effect.
      await display.setHideImportPage(true);
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).destinations,
        hasLength(3),
      );
      await launch.update(
        (s) => s.copyWith(pageTransitionSpeed: PageTransitionSpeed.relaxed),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<RetainedPageSwitcher>(find.byType(RetainedPageSwitcher))
            .duration,
        const Duration(milliseconds: 440),
      );
      await tester.pumpWidget(const SizedBox());
      container.dispose();
    },
  );
  testWidgets(
    'a warm tab switch animates without rebuilding the shell, stack or pages',
    (tester) async {
      final container = await _pumpShell(tester);
      final nav = container.read(appNavIndexProvider.notifier);
      nav.state = 1;
      await tester.pumpAndSettle();
      nav.state = 0;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final stack = find
          .descendant(
            of: find.byType(RetainedPageSwitcher).first,
            matching: find.byType(Stack),
          )
          .first;
      final before = tester.widget(stack);
      final destination = find.byType(WeekGridView);
      final from = tester.getTopLeft(destination);
      expect(find.byType(UpcomingPage), findsOneWidget);
      final previous = debugOnRebuildDirtyWidget;
      final rebuilt = <Type>[];
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        final w = element.widget;
        if (w is AppShell ||
            w is GridPage ||
            w is WeekGridView ||
            w is UpcomingPage ||
            w is RetainedPageSwitcher) {
          rebuilt.add(w.runtimeType);
        }
      };
      try {
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 8));
        }
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(tester.getTopLeft(destination), isNot(from));
      expect(tester.widget(stack), same(before));
      expect(rebuilt, isEmpty);
      await tester.pumpAndSettle();
      expect(find.byType(UpcomingPage), findsNothing);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
    },
  );
}
