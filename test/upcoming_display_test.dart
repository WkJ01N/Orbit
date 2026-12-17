import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/accent_card.dart';
import 'package:orbit/core/widgets/orbit_scroll_behavior.dart';
import 'package:orbit/features/reminder/strong_badge.dart';
import 'package:orbit/features/upcoming/notice_pull.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/features/session/session_edit_sheet.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/models/wake_text.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

CourseSession _session(DateTime date, String code) {
  final start = DateTime(date.year, date.month, date.day, 10);
  return CourseSession(
    id: '$code-${date.toIso8601String()}',
    classType: '课堂',
    room: 'A101',
    date: date,
    weekday: date.weekday,
    courseName: '课程 $code',
    courseCode: code,
    section: '1',
    startAt: start,
    endAt: start.add(const Duration(hours: 1)),
    teachers: const ['教师'],
    faculty: '学院',
    semester: '2026',
  );
}

void main() {
  test('refresh arc keeps moving at its shortest point and across cycles', () {
    for (final reduced in [false, true]) {
      var previous = refreshArc(0, reduced: reduced);
      for (var i = 1; i <= 272; i++) {
        final arc = refreshArc((i % 136) / 136, reduced: reduced);
        const tau = 2 * math.pi;
        final tail = (arc.start - previous.start) % tau;
        final head = (tail + arc.sweep - previous.sweep) % tau;
        expect(arc.sweep, greaterThan(.12 * tau));
        expect(tail, inInclusiveRange(.04, .15));
        expect(head, inInclusiveRange(.04, .15));
        previous = arc;
      }
    }
  });
  for (final width in [320.0, 360.0, 1100.0]) {
    testWidgets('course cards fit at ${width.toInt()}dp', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(Size(width, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final narrow = width == 320;
      final today = DateUtils.dateOnly(DateTime.now());
      final now = today.add(const Duration(hours: 9, minutes: 35));
      final soon = _session(today, 'Upcoming Seminar');
      final ongoing = _session(
        today,
        'Research Methods',
      ).copyWith(startAt: today.add(const Duration(hours: 9)));
      final ended = _session(today, 'Financial Mathematics').copyWith(
        startAt: today.add(const Duration(hours: 8)),
        endAt: today.add(const Duration(hours: 9)),
      );
      const locale = Locale('en');
      final l10n = lookupAppLocalizations(locale);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentTimeClockProvider.overrideWithValue(() => now),
            deadlinesProvider.overrideWith((_) async => []),
            upcomingSessionsProvider.overrideWith(
              (_) async => [ended, ongoing, soon],
            ),
          ],
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: narrow ? AppTheme.dark() : AppTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(narrow ? 1.5 : 1),
                disableAnimations: narrow,
              ),
              child: child!,
            ),
            home: const UpcomingPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final schedule = find.byKey(Key('upcoming-course-time-${soon.id}'));
      final title = find.text(soon.displayName);
      final card = find.ancestor(of: schedule, matching: find.byType(Card));
      final startTime = find.descendant(
        of: schedule,
        matching: find.text('10:00'),
      );
      final endTime = find.descendant(
        of: schedule,
        matching: find.text('11:00'),
      );
      final status = find.descendant(
        of: schedule,
        matching: find.text(l10n.upcomingSessionStartsInMinutes(25)),
      );

      expect(card, findsOneWidget);
      expect(
        find.ancestor(of: card, matching: find.byType(AccentCard)),
        findsNothing,
      );
      expect(
        find.byKey(Key('upcoming-course-icon-${soon.id}')),
        findsOneWidget,
      );
      expect(find.text(l10n.inClass), findsOneWidget);
      expect(find.text(l10n.upcomingSessionEnded), findsOneWidget);
      expect(tester.widget<Text>(startTime).style?.fontFeatures, [
        const FontFeature.tabularFigures(),
      ]);
      expect(
        tester.getRect(startTime).bottom,
        lessThanOrEqualTo(tester.getRect(endTime).top),
      );
      expect(
        tester.getRect(endTime).bottom,
        lessThan(tester.getRect(status).top),
      );
      expect(
        tester.getRect(status).right,
        lessThan(tester.getRect(card).right),
      );
      if (narrow) {
        expect(
          tester.getRect(schedule).top,
          greaterThan(tester.getRect(title).bottom),
        );
      } else {
        expect(
          tester.getRect(schedule).left,
          greaterThan(tester.getRect(title).right),
        );
        expect(
          tester.getRect(schedule).top,
          closeTo(tester.getRect(title).top, 1),
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final (width, scale) in [(320.0, 1.5), (440.0, 1.0)]) {
    testWidgets(
      'strong course reminder is inline without changing height at ${width.toInt()}dp',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        await tester.binding.setSurfaceSize(Size(width, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final today = DateUtils.dateOnly(DateTime.now());
        final regular = _session(today, 'Same course');
        final strong = regular.copyWith(id: 'strong-course');
        final theme = AppTheme.light();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              currentTimeClockProvider.overrideWithValue(() => today),
              deadlinesProvider.overrideWith((_) async => []),
              upcomingSessionsProvider.overrideWith(
                (_) async => [regular, strong],
              ),
              strongCourseIdsProvider.overrideWith((_) async => {strong.id}),
            ],
            child: MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: const UpcomingPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        Finder schedule(CourseSession session) =>
            find.byKey(Key('upcoming-course-time-${session.id}'));
        Finder card(CourseSession session) =>
            find.ancestor(of: schedule(session), matching: find.byType(Card));
        final bell = find.descendant(
          of: schedule(strong),
          matching: find.byIcon(Icons.notifications_active_outlined),
        );
        final start = find.descendant(
          of: schedule(strong),
          matching: find.text('10:00'),
        );
        expect(bell, findsOneWidget);
        expect(
          find.byIcon(Icons.notifications_active_outlined),
          findsOneWidget,
        );
        expect(tester.widget<Icon>(bell).size, 14);
        expect(tester.widget<Icon>(bell).color, theme.colorScheme.primary);
        expect(tester.getRect(start).left - tester.getRect(bell).right, 4);
        expect(
          tester.getCenter(bell).dy,
          closeTo(tester.getCenter(start).dy, .01),
        );
        expect(
          tester.getSize(card(strong)).height,
          tester.getSize(card(regular)).height,
        );
        final text = WakeText.of(tester.element(bell));
        expect(find.byTooltip('${text.strong}：${text.guide}'), findsOneWidget);
        expect(
          find.ancestor(
            of: bell,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Semantics && widget.properties.label == text.strong,
            ),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final hasCourses in [false, true]) {
    testWidgets(
      'Android drag moves the body once and refreshes with courses=$hasCourses',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        await SettingsService().saveScheduleDisplaySettings(
          const ScheduleDisplaySettings(
            upcomingPullRefreshAction: UpcomingPullRefreshAction.refreshOnly,
          ),
        );
        await tester.binding.setSurfaceSize(const Size(400, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final tomorrow = DateTime.now().add(const Duration(days: 1));
        final sessions = [if (hasCourses) _session(tomorrow, 'Bounce')];
        final refreshed = Completer<List<CourseSession>>();
        var reads = 0;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              deadlinesProvider.overrideWith((_) async => []),
              upcomingSessionsProvider.overrideWith(
                (_) async => ++reads == 1 ? sessions : refreshed.future,
              ),
            ],
            child: MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.light().copyWith(
                platform: TargetPlatform.android,
              ),
              scrollBehavior: const OrbitScrollBehavior(),
              home: const UpcomingPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollable = find.byType(Scrollable);
        final position = tester.state<ScrollableState>(scrollable).position;
        final viewport = tester.getRect(scrollable);
        final l10n = lookupAppLocalizations(const Locale('en'));
        final gesture = await tester.startGesture(
          hasCourses
              ? Offset(viewport.center.dx, viewport.top + 40)
              : tester.getCenter(find.text(l10n.upcomingEmptyTitle)),
        );
        // Small incremental moves exercise the same resistance as a real drag.
        for (var step = 0; step < 12; step++) {
          await gesture.moveBy(const Offset(0, 15));
          await tester.pump(const Duration(milliseconds: 16));
        }
        // Resistance is applied to the whole body, with no second scroll bounce.
        expect(position.pixels, position.minScrollExtent);
        expect(
          tester.getTopLeft(scrollable).dy,
          greaterThan(viewport.top + 50),
        );
        expect(find.byType(StretchingOverscrollIndicator), findsNothing);
        expect(find.byKey(const Key('pull-refresh-icon')), findsOneWidget);
        final indicator = find.byType(RefreshProgressIndicator);
        final ring = find
            .descendant(of: indicator, matching: find.byType(CustomPaint))
            .last;
        final arrow = tester.getSize(ring);
        expect(arrow, const Size.square(22));
        expect(tester.widget<RefreshProgressIndicator>(indicator).value, .75);
        expect(reads, 1);
        await gesture.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 250));
        expect(reads, 2);
        final spin = find.byKey(const Key('pull-refresh-spin'));
        expect(tester.getSize(spin), arrow);
        expect(indicator, findsNothing);
        expect(
          tester.getTopLeft(scrollable).dy,
          closeTo(viewport.top + 60, .01),
        );
        refreshed.complete(sessions);
        await tester.pumpAndSettle();
        expect(spin, findsNothing);
        expect(find.byType(RefreshProgressIndicator), findsNothing);
        expect(position.pixels, closeTo(position.minScrollExtent, .01));
        expect(tester.getTopLeft(scrollable).dy, closeTo(viewport.top, .01));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('长课程列表到底后按钮位于最后课程下方，点击平滑回顶', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final sessions = List.generate(
      40,
      (index) => _session(
        DateTime.now().add(Duration(days: index + 1)),
        'scroll-$index',
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          upcomingSessionsProvider.overrideWith((ref) async => sessions),
        ],
        child: MaterialApp(
          locale: const Locale('zh', 'Hans'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: const UpcomingPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    // Lazy variable-height cards refine their extent as the end is laid out.
    for (var attempt = 0; attempt < 5; attempt++) {
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      if (position.extentAfter < 0.5) break;
    }
    final footer = find.byKey(const Key('upcoming-back-to-top-footer'));
    expect(footer.hitTestable(), findsOneWidget);
    expect(
      find.byKey(const Key('upcoming-back-to-top-floating')).hitTestable(),
      findsNothing,
    );
    final lastCard = find.ancestor(
      of: find.byKey(Key('upcoming-course-date-${sessions.last.id}')),
      matching: find.byType(Card),
    );
    expect(
      tester.getRect(lastCard).bottom,
      lessThan(tester.getRect(footer).top),
    );
    await tester.tap(footer);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(position.pixels, greaterThan(0));
    await tester.pumpAndSettle();
    expect(position.pixels, 0);
    expect(footer.hitTestable(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('接下来列表为每周首节课显示周日期和课程日期', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final today = DateTime.now();
    final first = _session(today.add(const Duration(days: 2)), 'A');
    final second = _session(today.add(const Duration(days: 8)), 'B');
    final firstMonday = first.date.subtract(
      Duration(days: first.date.weekday - 1),
    );
    final secondMonday = second.date.subtract(
      Duration(days: second.date.weekday - 1),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          upcomingSessionsProvider.overrideWith((ref) async => [first, second]),
        ],
        child: MaterialApp(
          locale: const Locale('zh', 'Hans'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: const UpcomingPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(
        Key(
          'upcoming-week-marker-${firstMonday.year}-${firstMonday.month}-${firstMonday.day}',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(
        Key(
          'upcoming-week-marker-${secondMonday.year}-${secondMonday.month}-${secondMonday.day}',
        ),
      ),
      findsOneWidget,
    );
    expect(find.byKey(Key('upcoming-course-date-${first.id}')), findsOneWidget);
    expect(
      find.byKey(Key('upcoming-course-date-${second.id}')),
      findsOneWidget,
    );
    final add = find.byKey(const Key('upcoming-add-session'));
    expect(add, findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(tester.getRect(add).width, greaterThanOrEqualTo(48));
    final addIcon = tester.widget<Icon>(
      find.descendant(of: add, matching: find.byIcon(Icons.add)),
    );
    expect(addIcon.size, 21);

    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.event_outlined));
    await tester.pumpAndSettle();
    expect(find.byType(SessionEditSheet), findsOneWidget);
  });

  testWidgets('接下来加载完成前不显示添加课程入口', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final pending = Completer<List<CourseSession>>();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          upcomingSessionsProvider.overrideWith((ref) => pending.future),
        ],
        child: MaterialApp(
          locale: const Locale('zh', 'Hans'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: const UpcomingPage(),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('upcoming-add-session')), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
  });
}
