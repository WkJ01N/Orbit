import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/widgets/adjacent_page_pager.dart';
import 'package:orbit/features/grid/grid_week_picker.dart';
import 'package:orbit/features/grid/grid_week_view.dart';
import 'package:orbit/features/grid/week_calendar_utils.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/grid_density.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/grid_builder.dart';

class _ScheduleSettingsNotifier extends ScheduleDisplaySettingsNotifier {
  @override
  ScheduleDisplaySettings build() => const ScheduleDisplaySettings();
}

class _DensityNotifier extends GridDensityNotifier {
  @override
  GridDensity build() => GridDensity.standard;
}

class _CurrentTimeNotifier extends CurrentTimeNotifier {
  _CurrentTimeNotifier(this.now);
  final DateTime? now;
  @override
  DateTime build() => now ?? DateTime(2026, 8, 24, 12);
}

CourseSession _session(DateTime date, String code, {int endHour = 18}) {
  final start = DateTime(date.year, date.month, date.day, 8);
  final end = DateTime(date.year, date.month, date.day, endHour);
  return CourseSession(
    id: CourseSession.buildId(
      date: date,
      courseCode: code,
      startAt: start,
      section: '01',
    ),
    classType: 'Class',
    room: 'A101',
    date: date,
    weekday: date.weekday,
    courseName: 'Course $code',
    courseCode: code,
    section: '01',
    startAt: start,
    endAt: end,
    teachers: const ['Teacher'],
    faculty: 'Faculty',
    semester: '2026',
  );
}

Future<ProviderContainer> _pumpGrid(
  WidgetTester tester,
  DateTime monday,
  List<CourseSession> sessions, {
  BackgroundRegionRegistry? registry,
  DateTime? now,
  bool reduceMotion = false,
}) async {
  final container = ProviderContainer(
    overrides: [
      selectedScheduleDateProvider.overrideWith((ref) => monday),
      scheduleDisplaySettingsProvider.overrideWith(
        _ScheduleSettingsNotifier.new,
      ),
      gridDensityProvider.overrideWith(_DensityNotifier.new),
      currentTimeProvider.overrideWith(() => _CurrentTimeNotifier(now)),
    ],
  );
  addTearDown(container.dispose);
  await tester.binding.setSurfaceSize(const Size(320, 520));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: defaultLocale,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: reduceMotion),
          child: child!,
        ),
        home: Scaffold(
          body: BackgroundPageScope(
            settings: const BackgroundSettings(),
            owner: BackgroundPage.grid,
            registry: registry,
            child: WeekGridView(
              grid: GridBuilder().buildWeekGrid(
                weekStart: monday,
                sessions: sessions,
              ),
              sessions: sessions,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Finder _currentScrollable({bool skipOffstage = true}) => find.descendant(
  of: find.descendant(
    of: find.byKey(
      const Key('adjacent-page-current'),
      skipOffstage: skipOffstage,
    ),
    matching: find.byKey(
      const Key('schedule-vertical-body'),
      skipOffstage: skipOffstage,
    ),
    skipOffstage: skipOffstage,
  ),
  matching: find.byType(Scrollable, skipOffstage: skipOffstage),
  skipOffstage: skipOffstage,
);

void _expectToolbarWeek(WidgetTester tester, DateTime anchor) {
  final week = weekStartFor(anchor);
  final picker = tester.widget<GridWeekPicker>(find.byType(GridWeekPicker));
  final format = DateFormat.MMMd(defaultLocale.toString());
  expect(picker.weekStart, week);
  expect(
    picker.labelOverride,
    '${format.format(week)} - ${format.format(weekEndDate(week))}',
  );
}

void main() {
  const next = Key('grid-next-period');
  const previous = Key('grid-previous-period');
  const today = Key('grid-today-period');
  const currentPage = Key('adjacent-page-current');
  const jumpPage = Key('adjacent-page-jump-target');
  testWidgets('窄屏课表箭头和键盘按整周切换并保留纵向位置', (tester) async {
    final monday = DateTime(2026, 8, 24);
    final sessions = [
      for (var week = 0; week < 3; week++)
        for (var day = 0; day < 5; day++)
          _session(monday.add(Duration(days: week * 7 + day)), 'C$week-$day'),
    ];
    final container = await _pumpGrid(tester, monday, sessions);
    expect(find.byType(AdjacentPagePager), findsOneWidget);
    expect(find.byKey(const Key('schedule-day-2026-8-24')), findsOneWidget);
    expect(find.byKey(const Key('schedule-day-2026-8-30')), findsOneWidget);
    expect(find.byKey(const Key('schedule-horizontal-header')), findsNothing);
    expect(find.byKey(const Key('schedule-horizontal-body')), findsNothing);
    final dayRects = [
      for (var day = 24; day <= 30; day++)
        tester.getRect(find.byKey(Key('schedule-day-2026-8-$day'))),
    ];
    expect(dayRects.first.left, closeTo(54, 0.1));
    expect(dayRects.last.right, closeTo(320, 0.1));
    expect(dayRects.map((rect) => rect.width).toSet().length, 1);
    final cornerRect = tester.getRect(
      find.byKey(const Key('schedule-corner')).hitTestable(),
    );
    expect(cornerRect.right, closeTo(dayRects.first.left, 0.1));
    expect(cornerRect.bottom, closeTo(dayRects.first.bottom, 0.1));
    final currentLineRect = tester.getRect(
      find.byKey(const Key('schedule-current-time-line')),
    );
    expect(currentLineRect.left, closeTo(dayRects.first.left, 0.1));
    expect(currentLineRect.width, closeTo(dayRects.first.width, 0.1));

    await tester.drag(find.byType(AdjacentPagePager), const Offset(-240, 0));
    await tester.pump();
    expect(container.read(selectedScheduleDateProvider), monday);
    _expectToolbarWeek(tester, monday.add(const Duration(days: 7)));
    await tester.pumpAndSettle();
    expect(
      container.read(selectedScheduleDateProvider),
      monday.add(const Duration(days: 7)),
    );

    final verticalScrollable = _currentScrollable();
    expect(verticalScrollable, findsOneWidget);
    await tester.drag(verticalScrollable, const Offset(0, -180));
    await tester.pumpAndSettle();
    final before = tester
        .state<ScrollableState>(verticalScrollable)
        .position
        .pixels;
    expect(before, greaterThan(0));

    await tester.tap(find.byKey(next));
    await tester.pump();
    expect(
      container.read(selectedScheduleDateProvider),
      monday.add(const Duration(days: 7)),
    );
    _expectToolbarWeek(tester, monday.add(const Duration(days: 14)));
    await tester.pumpAndSettle();
    expect(
      container.read(selectedScheduleDateProvider),
      monday.add(const Duration(days: 14)),
    );
    final after = tester
        .state<ScrollableState>(verticalScrollable)
        .position
        .pixels;
    expect(after, closeTo(before, 0.1));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    _expectToolbarWeek(tester, monday.add(const Duration(days: 21)));
    await tester.pumpAndSettle();
    expect(
      container.read(selectedScheduleDateProvider),
      monday.add(const Duration(days: 21)),
    );
  });

  testWidgets(
    'rapid toolbar taps advance during a spring and keep every step',
    (tester) async {
      final monday = DateTime(2026, 8, 31);
      final container = await _pumpGrid(tester, monday, [
        _session(monday, 'A'),
      ]);
      final nextButton = find.byKey(next);
      final previousButton = find.byKey(previous);
      final dates = [
        for (var offset = 0; offset < 6; offset++)
          monday.add(Duration(days: offset * 7)),
      ];
      for (final (button, week) in [
        (nextButton, 1),
        (nextButton, 2),
        (nextButton, 3),
        (nextButton, 4),
        (nextButton, 5),
        (previousButton, 4),
      ]) {
        await tester.tap(button);
        await tester.pump();
        _expectToolbarWeek(tester, dates[week]);
      }
      await tester.pumpAndSettle();
      expect(container.read(selectedScheduleDateProvider), dates[4]);
      _expectToolbarWeek(tester, dates[4]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an interrupted page spring restores the committed week', (
    tester,
  ) async {
    final monday = DateTime(2026, 8, 24);
    final upcoming = monday.add(const Duration(days: 7));
    final container = await _pumpGrid(tester, monday, [
      _session(monday, 'Current'),
      _session(upcoming, 'Upcoming'),
    ]);
    final home = find.byKey(today);
    expect(tester.widget<IconButton>(home).onPressed, isNull);
    await tester.tap(find.byKey(next));
    await tester.pump();
    _expectToolbarWeek(tester, upcoming);
    expect(tester.widget<IconButton>(home).onPressed, isNotNull);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(AdjacentPagePager)),
    );
    await gesture.moveBy(const Offset(-42, 0));
    await tester.pump();
    _expectToolbarWeek(tester, monday);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(container.read(selectedScheduleDateProvider), monday);
    _expectToolbarWeek(tester, monday);
    expect(tester.widget<IconButton>(home).onPressed, isNull);
  });

  testWidgets('an external date change replaces the in-flight date preview', (
    tester,
  ) async {
    final monday = DateTime(2026, 8, 24);
    final upcoming = monday.add(const Duration(days: 7));
    final external = monday.subtract(const Duration(days: 14));
    final container = await _pumpGrid(tester, monday, [
      _session(monday, 'Current'),
    ]);
    await tester.tap(find.byKey(next));
    await tester.pump();
    _expectToolbarWeek(tester, upcoming);
    container.read(selectedScheduleDateProvider.notifier).state = external;
    await tester.pump();
    _expectToolbarWeek(tester, external);
    await tester.pumpAndSettle();
    expect(container.read(selectedScheduleDateProvider), external);
    _expectToolbarWeek(tester, external);
  });

  testWidgets('populated and empty weeks retain the timeline scroll position', (
    tester,
  ) async {
    final monday = DateTime(2026, 8, 31);
    final registry = BackgroundRegionRegistry();
    addTearDown(registry.dispose);
    await _pumpGrid(tester, monday, [
      _session(monday, 'A', endHour: 23),
      _session(monday.add(const Duration(days: 14)), 'C', endHour: 23),
    ], registry: registry);
    final active = find.byKey(const Key('adjacent-page-current'));
    final nextPage = find.byKey(const Key('adjacent-page-next'));
    final dateHeaderCenter = tester.getCenter(
      find.descendant(
        of: active,
        matching: find.byKey(const Key('schedule-date-header')),
      ),
    );
    expect(registry.at(dateHeaderCenter)?.region, BackgroundRegionId.dates);
    final position = tester
        .state<ScrollableState>(_currentScrollable())
        .position;
    final offset = position.maxScrollExtent;
    expect(offset, greaterThan(100));
    position.jumpTo(offset);
    await tester.pumpAndSettle();

    final empty = find.text('本週無課程');
    await tester.tap(find.byKey(next));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final nextX = tester
        .widget<Transform>(nextPage)
        .transform
        .getTranslation()
        .x;
    expect(nextX, inExclusiveRange(0, 320));
    expect(find.descendant(of: nextPage, matching: empty), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.descendant(of: active, matching: empty), findsOneWidget);
    expect(registry.at(dateHeaderCenter)?.region, BackgroundRegionId.content);
    expect(_currentScrollable(), findsNothing);
    expect(
      tester
          .state<ScrollableState>(_currentScrollable(skipOffstage: false))
          .position,
      same(position),
    );
    expect(position.pixels, closeTo(offset, .01));

    await tester.tap(find.byKey(next));
    await tester.pumpAndSettle();
    expect(find.descendant(of: active, matching: empty), findsNothing);
    expect(registry.at(dateHeaderCenter)?.region, BackgroundRegionId.dates);
    expect(
      tester.state<ScrollableState>(_currentScrollable()).position,
      same(position),
    );
    expect(position.pixels, closeTo(offset, .01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('nearest lessons preview the far week before committing it', (
    tester,
  ) async {
    final start = DateTime(2026, 8, 31);
    final target = start.add(const Duration(days: 22));
    final session = _session(target, 'Nearest');
    final container = await _pumpGrid(tester, start, [session]);
    final l10n = lookupL10n(defaultLocale);
    final current = find.byKey(currentPage);
    final preview = find.byKey(jumpPage);
    await tester.tap(find.text(l10n.scheduleJumpToNearestCourse).hitTestable());
    await tester.pump();
    _expectToolbarWeek(tester, target);
    await tester.pump(const Duration(milliseconds: 72));
    expect(container.read(selectedScheduleDateProvider), start);
    expect(
      find.descendant(
        of: current,
        matching: find.text(l10n.gridNoSessionsThisWeek),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: preview, matching: find.byKey(ValueKey(session.id))),
      findsOneWidget,
    );
    expect(
      tester.widget<Transform>(preview).transform.getTranslation().x,
      inExclusiveRange(0, 56),
    );
    expect(
      tester
          .widget<Opacity>(
            find.descendant(of: preview, matching: find.byType(Opacity)).first,
          )
          .opacity,
      inExclusiveRange(0, 1),
    );
    await tester.pumpAndSettle();
    expect(container.read(selectedScheduleDateProvider), target);
    expect(preview, findsNothing);
    expect(
      find.descendant(of: current, matching: find.byKey(ValueKey(session.id))),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'far Today jump travels backwards and retains the scroll offset',
    (tester) async {
      final target = DateTime(2026, 8, 24);
      final start = target.add(const Duration(days: 28));
      final container = await _pumpGrid(tester, start, [
        _session(start, 'Current', endHour: 23),
        _session(target, 'Today', endHour: 23),
      ]);
      final scroll = tester
          .state<ScrollableState>(_currentScrollable())
          .position;
      scroll.jumpTo(170);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(today));
      await tester.pump();
      _expectToolbarWeek(tester, target);
      expect(tester.widget<IconButton>(find.byKey(today)).onPressed, isNull);
      await tester.pump(const Duration(milliseconds: 72));
      final preview = find.byKey(jumpPage);
      expect(container.read(selectedScheduleDateProvider), start);
      expect(
        tester.widget<Transform>(preview).transform.getTranslation().x,
        inExclusiveRange(-56, 0),
      );
      await tester.pumpAndSettle();
      expect(container.read(selectedScheduleDateProvider), target);
      expect(preview, findsNothing);
      expect(
        tester.state<ScrollableState>(_currentScrollable()).position,
        same(scroll),
      );
      expect(scroll.pixels, closeTo(170, .01));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('adjacent Today uses the pager and commits the exact day', (
    tester,
  ) async {
    final start = DateTime(2026, 8, 31);
    final target = DateTime(2026, 8, 26);
    final container = await _pumpGrid(tester, start, [
      _session(start, 'Current'),
      _session(target, 'Today'),
    ], now: target);
    await tester.tap(find.byKey(today));
    await tester.pump();
    _expectToolbarWeek(tester, target);
    await tester.pump(const Duration(milliseconds: 72));
    expect(container.read(selectedScheduleDateProvider), start);
    expect(find.byKey(jumpPage), findsNothing);
    final previousPage = find.byKey(const Key('adjacent-page-previous'));
    expect(
      tester.widget<Transform>(previousPage).transform.getTranslation().x,
      inExclusiveRange(-320, 0),
    );
    await tester.pumpAndSettle();
    expect(container.read(selectedScheduleDateProvider), target);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion commits far jumps without a preview layer', (
    tester,
  ) async {
    final start = DateTime(2026, 8, 31);
    final target = start.add(const Duration(days: 22));
    final container = await _pumpGrid(tester, start, [
      _session(target, 'Nearest'),
    ], reduceMotion: true);
    final l10n = lookupL10n(defaultLocale);
    await tester.tap(find.text(l10n.scheduleJumpToNearestCourse).hitTestable());
    await tester.pump();
    expect(container.read(selectedScheduleDateProvider), target);
    expect(find.byKey(jumpPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final rebaseBeforeToday in [false, true]) {
    testWidgets('Today keeps its absolute destination with an arrow in flight'
        '${rebaseBeforeToday ? ' after rebasing' : ''}', (tester) async {
      final start = DateTime(2026, 8, 31);
      final target = DateTime(2026, 8, 26);
      final pending = start.add(const Duration(days: 7));
      final container = await _pumpGrid(tester, start, [
        _session(start, 'Current'),
        _session(target, 'Today'),
        _session(pending, 'Arrow'),
      ], now: target);
      await tester.tap(find.byKey(next));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      if (rebaseBeforeToday) await tester.tap(find.byKey(next));

      final committed = rebaseBeforeToday ? pending : start;
      expect(container.read(selectedScheduleDateProvider), committed);
      await tester.tap(find.byKey(today));
      expect(container.read(selectedScheduleDateProvider), committed);
      await tester.pump();
      _expectToolbarWeek(tester, target);
      await tester.pump(const Duration(milliseconds: 80));
      final preview = rebaseBeforeToday
          ? jumpPage
          : const Key('adjacent-page-previous');
      final todayOnScreen = find.descendant(
        of: find.byKey(preview),
        matching: find.text('Course Today'),
      );
      expect(todayOnScreen, findsOneWidget);
      await tester.pumpAndSettle();
      expect(container.read(selectedScheduleDateProvider), target);
      expect(tester.takeException(), isNull);
    });
  }
}
