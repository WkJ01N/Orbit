import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/features/deadline/deadline_ui.dart';
import 'package:orbit/features/grid/grid_event_motion.dart';
import 'package:orbit/features/grid/grid_page.dart';
import 'package:orbit/features/grid/grid_selection.dart';
import 'package:orbit/features/grid/grid_week_view.dart';
import 'package:orbit/features/reminder/strong_badge.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/launch_settings.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/course_color_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_and_first_class_test.dart' show sampleClass;

final _monday = DateTime(2026, 10, 19);

class _Clock extends CurrentTimeNotifier {
  @override
  DateTime build() => _monday.add(const Duration(hours: 8));

  void advance() => state = state.add(const Duration(minutes: 1));
}

class _Display extends ScheduleDisplaySettingsNotifier {
  @override
  ScheduleDisplaySettings build() => const ScheduleDisplaySettings();

  void hideDatesOnUpcoming() =>
      state = state.copyWith(showUpcomingCourseDate: false);

  void hideEmptyDays() => state = state.copyWith(
    narrowLayout: NarrowScheduleLayout.adaptive,
    showEmptyDays: false,
  );
}

class _Overrides extends CourseColorOverridesNotifier {
  @override
  Map<String, Color> build() => const {};

  void colorFirstCourse() => state = const {'A': Colors.red};
}

Deadline _deadline(String id) => Deadline(
  id: id,
  subject: 'Science',
  title: id,
  dueAt: _monday.add(const Duration(hours: 13)),
  leadMinutes: const [60],
);

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  List<Deadline> Function()? deadlines,
  Set<String> strong = const {},
}) async {
  SharedPreferences.setMockInitialValues({});
  final container = ProviderContainer(
    overrides: [
      sessionsProvider.overrideWith(
        (_) async => [
          sampleClass('a', _monday.add(const Duration(hours: 9)), code: 'A'),
          sampleClass('b', _monday.add(const Duration(hours: 11)), code: 'B'),
          sampleClass('c', _monday.add(const Duration(hours: 15)), code: 'C'),
        ],
      ),
      deadlinesProvider.overrideWith((ref) async {
        ref.watch(deadlinesRefreshProvider);
        return deadlines?.call() ?? [];
      }),
      selectedScheduleDateProvider.overrideWith((_) => _monday),
      selectedWeekStartProvider.overrideWith((_) => _monday),
      scheduleDisplaySettingsProvider.overrideWith(_Display.new),
      currentTimeProvider.overrideWith(_Clock.new),
      strongCourseIdsProvider.overrideWith((_) async => strong),
      courseColorOverridesProvider.overrideWith(_Overrides.new),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: GridPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byType(GridSessionChip), findsNWidgets(3));
  return container;
}

// Count remounts too, so replacing a whole subtree cannot mask a rebuild.
Future<List<String>> _buildsDuring(Future<void> Function() action) async {
  final builds = <String>[];
  final previous = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (element, builtOnce) {
    previous?.call(element, builtOnce);
    final widget = element.widget;
    if (widget is GridPage ||
        widget is WeekGridView ||
        widget is GridEventMotion) {
      builds.add(widget.runtimeType.toString());
    } else if (widget is GridSessionChip) {
      builds.add(widget.session.id);
    } else if (widget is StrongCourseBadge) {
      builds.add('badge-${widget.session.id}');
    }
  };
  try {
    await action();
  } finally {
    debugOnRebuildDirtyWidget = previous;
  }
  return builds;
}

void main() {
  testWidgets(
    'a minute tick and Upcoming preferences leave the grid and date header intact',
    (tester) async {
      final container = await _pump(tester);
      final header = find.byKey(const Key('schedule-date-header'));
      final before = tester.widget(header);
      final now = find.byKey(const Key('schedule-current-time-line'));
      final y = tester.getCenter(now).dy;
      final builds = await _buildsDuring(() async {
        (container.read(currentTimeProvider.notifier) as _Clock).advance();
        (container.read(scheduleDisplaySettingsProvider.notifier) as _Display)
            .hideDatesOnUpcoming();
        await tester.pumpAndSettle();
      });
      expect(builds, isEmpty);
      expect(tester.widget(header), same(before));
      expect(tester.getCenter(now).dy, greaterThan(y));
    },
  );

  testWidgets(
    'highlight, color and multi-selection rebuild only affected cards',
    (tester) async {
      final container = await _pump(tester);
      Future<List<String>> down() => _buildsDuring(() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
      });
      expect(await down(), ['a']);
      expect(await down(), unorderedEquals(['a', 'b']));
      expect(
        tester
            .widget<GridSessionChip>(find.byKey(const ValueKey('b')))
            .isSelected,
        isTrue,
      );
      expect(
        await _buildsDuring(() async {
          (container.read(courseColorOverridesProvider.notifier) as _Overrides)
              .colorFirstCourse();
          await tester.pumpAndSettle();
        }),
        ['a'],
      );
      final selection = container.read(gridSelectionProvider.notifier);
      selection.enter();
      await tester.pumpAndSettle();
      expect(
        await _buildsDuring(() async {
          selection.toggle('c');
          await tester.pumpAndSettle();
        }),
        ['c'],
      );
      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('grid-selection-submit')))
            .onPressed,
        isNotNull,
      );
    },
  );

  testWidgets('tapping the day badge shows and tracks the linked course icon', (
    tester,
  ) async {
    final course = sampleClass(
      'a',
      _monday.add(const Duration(hours: 9)),
      code: 'A',
    );
    final item = Deadline(
      id: 'assignment',
      title: 'Worksheet',
      subject: course.courseName,
      courseKey: deadlineCourseKey(course),
      dueAt: _monday.add(const Duration(hours: 15)),
      leadMinutes: const [],
    );
    final container = await _pump(tester, deadlines: () => [item]);
    final appearance = container.read(courseIconOverridesProvider.notifier);
    await appearance.setIcon(courseColorKey(course), 'code');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('deadline-day-2026-10-19')));
    await tester.pumpAndSettle();
    Finder subjectIcon(IconData icon) => find.descendant(
      of: find.byKey(const Key('deadline-assignment')),
      matching: find.byIcon(icon),
    );
    expect(subjectIcon(Icons.code), findsOneWidget);
    expect(subjectIcon(Icons.school_outlined), findsNothing);
    await appearance.clearIcon(courseColorKey(course));
    await tester.pumpAndSettle();
    expect(subjectIcon(Icons.code), findsNothing);
    expect(subjectIcon(Icons.school_outlined), findsOneWidget);
  });

  testWidgets(
    'deadline badges update locally and open the latest same-count list',
    (tester) async {
      var items = [_deadline('original')];
      final container = await _pump(tester, deadlines: () => items);
      final day = find.byKey(const Key('deadline-day-2026-10-19'));
      final other = find.byKey(const Key('schedule-day-2026-10-20'));
      final before = tester.widget(other);
      Future<List<String>> refresh() => _buildsDuring(() async {
        container.read(deadlinesRefreshProvider.notifier).state++;
        await tester.pumpAndSettle();
      });
      items = [...items, _deadline('second')];
      expect(await refresh(), isEmpty);
      expect(find.text('DDL 2'), findsOneWidget);
      expect(tester.widget(other), same(before));
      final badge = tester.widget(day);
      items = [
        _deadline('updated'),
        _deadline('second'),
        _deadline('completed').copyWith(completedAt: _monday),
      ];
      expect(await refresh(), isEmpty);
      expect(tester.widget(day), same(badge));
      await tester.tap(day);
      await tester.pumpAndSettle();
      expect(find.text('updated'), findsOneWidget);
      expect(find.text('completed'), findsOneWidget);
      expect(find.text('original'), findsNothing);
    },
  );

  testWidgets(
    'large text with hidden empty days invalidates columns only when occupancy changes',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final tuesday = Deadline(
        id: 'lab',
        subject: 'Science',
        title: 'Lab',
        dueAt: _monday.add(const Duration(days: 1, hours: 13)),
        leadMinutes: const [60],
      );
      var items = [tuesday];
      final container = await _pump(tester, deadlines: () => items);
      (container.read(scheduleDisplaySettingsProvider.notifier) as _Display)
          .hideEmptyDays();
      await tester.pumpAndSettle();
      final day = find.descendant(
        of: find.byKey(const Key('adjacent-page-current')),
        matching: find.byKey(const Key('schedule-day-2026-10-20')),
      );
      expect(day, findsOneWidget);
      Future<List<String>> update(Deadline deadline) => _buildsDuring(() async {
        items = [deadline];
        container.read(deadlinesRefreshProvider.notifier).state++;
        await tester.pumpAndSettle();
      });
      expect(
        await update(tuesday.copyWith(strongReminderEnabled: true)),
        isEmpty,
      );
      final done = tuesday.copyWith(completedAt: _monday);
      await update(done);
      expect(day, findsNothing);
      await update(done.copyWith(archivedAt: _monday));
      expect(day, findsOneWidget);
    },
  );

  testWidgets(
    'scrolling reuses unoccluded badges and hides partially clipped ones',
    (tester) async {
      await _pump(tester, strong: {'a'});
      final bell = find.byKey(const ValueKey('grid-strong-bell-a'));
      final body = find.byKey(const Key('schedule-timeline-body'));
      final top = tester.getTopLeft(bell).dy - tester.getTopLeft(body).dy;
      final scroll = Scrollable.of(tester.element(body)).position;
      final before = tester.widget(bell);
      final cards = tester.renderObject(find.byType(GridEventMotion));
      final previous = debugOnProfilePaint;
      var paints = 0;
      debugOnProfilePaint = (object) {
        previous?.call(object);
        if (object == cards) paints++;
      };
      try {
        final builds = await _buildsDuring(() async {
          for (var i = 1; i <= 5; i++) {
            scroll.jumpTo(top * i / 6);
            await tester.pump();
          }
        });
        expect(builds, isEmpty);
        expect(paints, 0);
      } finally {
        debugOnProfilePaint = previous;
      }
      expect(tester.widget(bell), same(before));
      scroll.jumpTo(top + 1);
      await tester.pump();
      expect(bell, findsNothing);
      scroll.jumpTo(0);
      await tester.pump();
      expect(bell, findsOneWidget);
    },
  );

  testWidgets(
    'adding a card does not rebuild stationary animation wrappers on every tick',
    (tester) async {
      const first = GridMotionEvent(
        id: 'first',
        signature: 'first',
        rect: Rect.fromLTWH(0, 0, 120, 80),
        child: Text('fixed'),
      );
      const second = GridMotionEvent(
        id: 'second',
        signature: 'second',
        rect: Rect.fromLTWH(0, 100, 120, 80),
        child: Text('moving'),
      );
      Widget scene(List<GridMotionEvent> events) => MaterialApp(
        home: GridEventMotion(
          events: events,
          viewport: const Rect.fromLTWH(0, 0, 400, 600),
          mode: CardEntranceMode.nearby,
        ),
      );
      Opacity opacity(String label) => tester.widget<Opacity>(
        find
            .ancestor(of: find.text(label), matching: find.byType(Opacity))
            .first,
      );
      await tester.pumpWidget(scene([first]));
      await tester.pumpWidget(scene([first, second]));
      final fixed = opacity('fixed');
      expect(opacity('moving').opacity, 0);
      await tester.pump(const Duration(milliseconds: 100));
      expect(opacity('fixed'), same(fixed));
      expect(opacity('moving').opacity, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(opacity('moving').opacity, 1);
    },
  );
}
