import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/course_color_providers.dart';
import 'package:orbit/services/course_color_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _courseKey = Key('upcoming-session-cs');
const _searchKey = Key('upcoming-search');
const _dateKey = Key('upcoming-course-date-cs');
const _locale = Locale('en');
final _day = DateTime(2026, 12, 9);
final _course = CourseSession(
  id: 'cs',
  classType: 'Lecture',
  room: 'A101',
  date: _day,
  weekday: _day.weekday,
  courseName: 'Data Structures',
  courseCode: 'CS101',
  section: '01',
  startAt: _day.add(const Duration(hours: 10)),
  endAt: _day.add(const Duration(hours: 11)),
  teachers: const ['Teacher'],
  faculty: 'Engineering',
  semester: '2026',
);
final _courseIds = StateProvider((_) => {automaticCourseColorKey(_course): 0});

Future<ProviderContainer> _pumpAgenda(
  WidgetTester tester,
  DateTime Function() clock,
) async {
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appNavIndexProvider.overrideWith((_) => AppTab.upcoming.index),
        currentTimeClockProvider.overrideWithValue(clock),
        sessionsProvider.overrideWith((_) async => [_course]),
        resolvedAutomaticCourseColorIdsProvider.overrideWith(
          (ref) => ref.watch(_courseIds),
        ),
        upcomingSessionsProvider.overrideWith((_) async => [_course]),
        deadlinesProvider.overrideWith(
          (ref) async => [
            if (ref.watch(deadlinesRefreshProvider) > 0)
              Deadline(
                id: 'worksheet',
                subject: 'CS101',
                title: 'Worksheet',
                dueAt: _day.add(const Duration(days: 1)),
                leadMinutes: const [60],
              ),
          ],
        ),
      ],
      child: MaterialApp(
        locale: _locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.light(style: AppThemeStyle.colorful),
        home: const UpcomingPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(UpcomingPage)));
}

Map<Key, int> _trackBuilds() {
  final counts = {_courseKey: 0, _searchKey: 0};
  for (final key in counts.keys) {
    expect(find.byKey(key), findsOneWidget);
  }
  final previous = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (element, builtOnce) {
    previous?.call(element, builtOnce);
    final key = element.widget.key;
    if (key != null && counts.containsKey(key)) {
      counts[key] = counts[key]! + 1;
    }
  };
  addTearDown(() => debugOnRebuildDirtyWidget = previous);
  return counts;
}

void main() {
  testWidgets(
    'minute ticks update the label and rebuild the card only at appearance changes',
    (tester) async {
      var now = _course.startAt.subtract(const Duration(minutes: 32));
      await _pumpAgenda(tester, () => now);
      final counts = _trackBuilds();
      final l10n = lookupAppLocalizations(_locale);
      expect(
        find.text(l10n.upcomingSessionStartsInMinutes(32)),
        findsOneWidget,
      );

      Future<void> tick(DateTime time) async {
        now = time;
        await tester.pump(const Duration(minutes: 1));
      }

      await tick(now.add(const Duration(minutes: 1)));
      expect(
        find.text(l10n.upcomingSessionStartsInMinutes(31)),
        findsOneWidget,
      );
      expect(counts[_courseKey], 0);
      await tick(now.add(const Duration(minutes: 1)));
      expect(
        find.text(l10n.upcomingSessionStartsInMinutes(30)),
        findsOneWidget,
      );
      expect(counts[_courseKey], 1);
      await tick(_course.startAt.add(const Duration(minutes: 1)));
      expect(find.text(l10n.inClass), findsOneWidget);
      expect(counts[_courseKey], 1);
      await tick(_course.endAt.add(const Duration(minutes: 1)));
      expect(find.text(l10n.upcomingSessionEnded), findsOneWidget);
      expect(
        tester.widget<Text>(find.text(_course.displayName)).style?.decoration,
        TextDecoration.lineThrough,
      );
      expect(counts[_courseKey], 2);
      expect(counts[_searchKey], 0);
    },
  );

  testWidgets(
    'inserting a deadline and changing grid or button settings keep the course and search intact',
    (tester) async {
      final container = await _pumpAgenda(tester, () => _day);
      final counts = _trackBuilds();
      final settings = container.read(scheduleDisplaySettingsProvider.notifier);
      expect(find.byKey(_dateKey), findsOneWidget);
      await settings.setVerticalScalePercent(120);
      await tester.pumpAndSettle();

      final course = tester.element(find.byKey(_courseKey));
      container.read(deadlinesRefreshProvider.notifier).state++;
      await tester.pumpAndSettle();
      expect(find.text('Worksheet'), findsOneWidget);
      const deadlineKey = Key('upcoming-deadline-worksheet');
      expect(find.byKey(deadlineKey), findsOneWidget);
      counts[deadlineKey] = 0;
      await settings.setBackToTopPosition(BackToTopPosition.left);
      await tester.pumpAndSettle();
      expect(counts[deadlineKey], 0);
      expect(tester.element(find.byKey(_courseKey)), same(course));
      expect(counts[_searchKey], 0);
      expect(counts[_courseKey], 0);

      await settings.setShowUpcomingCourseDate(false);
      await tester.pumpAndSettle();
      expect(find.byKey(_dateKey), findsNothing);
      expect(counts[_courseKey], 1);
      expect(counts[_searchKey], 0);
    },
  );

  testWidgets('automatic colors invalidate just the affected course', (
    tester,
  ) async {
    final container = await _pumpAgenda(tester, () => _day);
    final counts = _trackBuilds();
    final colors = container.read(_courseIds.notifier);
    Color? iconColor() => tester
        .widget<Icon>(find.byKey(const Key('upcoming-course-icon-cs')))
        .color;
    final initial = iconColor();
    colors.state = {...colors.state, 'other': 1};
    await tester.pumpAndSettle();
    expect(counts[_courseKey], 0);
    expect(iconColor(), initial);
    colors.state = {...colors.state, automaticCourseColorKey(_course): 2};
    await tester.pumpAndSettle();
    expect(counts[_courseKey], 1);
    expect(iconColor(), isNot(initial));
    expect(counts[_searchKey], 0);
  });
}
