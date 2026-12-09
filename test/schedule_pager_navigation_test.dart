import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/widgets/adjacent_page_pager.dart';
import 'package:orbit/features/grid/grid_week_view.dart';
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
  @override
  DateTime build() => DateTime(2026, 8, 24, 12);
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
}) async {
  final container = ProviderContainer(
    overrides: [
      selectedScheduleDateProvider.overrideWith((ref) => monday),
      scheduleDisplaySettingsProvider.overrideWith(
        _ScheduleSettingsNotifier.new,
      ),
      gridDensityProvider.overrideWith(_DensityNotifier.new),
      currentTimeProvider.overrideWith(_CurrentTimeNotifier.new),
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

void main() {
  const next = Key('grid-next-period');
  const previous = Key('grid-previous-period');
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
      await tester.tap(nextButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(nextButton);
      expect(
        container.read(selectedScheduleDateProvider),
        monday.add(const Duration(days: 7)),
      );
      for (final button in [
        nextButton,
        nextButton,
        nextButton,
        previousButton,
      ]) {
        await tester.tap(button);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(
        container.read(selectedScheduleDateProvider),
        monday.add(const Duration(days: 28)),
      );
      expect(tester.takeException(), isNull);
    },
  );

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
}
