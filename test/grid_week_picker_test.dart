import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/features/grid/grid_week_picker.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/providers/app_providers.dart';

const _trigger = Key('week-picker-trigger');
const _panel = Key('grid-week-picker-panel');
const _weeks = Key('grid-week-picker-weeks');
const _backToThisWeek = Key('grid-week-picker-this-week');
final _thisWeek = DateTime(2026, 12, 6);
final _thisMonth = DateTime(2026, 12, 13);

class _SundayStart extends WeekStartDayNotifier {
  @override
  int build() => DateTime.sunday;
}

CourseSession _session(String id, DateTime date) => CourseSession(
  id: id,
  classType: 'Lecture',
  room: 'C508',
  date: date,
  weekday: date.weekday,
  courseName: 'Physics',
  courseCode: 'PHYS102',
  section: 'EX1',
  startAt: date.add(const Duration(hours: 9)),
  endAt: date.add(const Duration(hours: 10)),
  teachers: const [],
  faculty: 'FIE',
  semester: '2609',
);

Future<void> _pumpPicker(
  WidgetTester tester, {
  required double width,
  required ValueChanged<DateTime> onChanged,
  DateTime? selectedWeek,
  Future<List<CourseSession>>? sessions,
  double height = 720,
  double scale = 1,
  bool reduceMotion = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        currentTimeClockProvider.overrideWithValue(
          () => DateTime(2026, 12, 9, 10),
        ),
        weekStartDayProvider.overrideWith(_SundayStart.new),
        sessionsProvider.overrideWith(
          (ref) =>
              sessions ??
              Future.value([
                _session('sunday', _thisMonth),
                _session('monday', DateTime(2026, 12, 14)),
              ]),
        ),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        theme: AppTheme.light(),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduceMotion,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Center(
            child: GridWeekPicker(
              key: _trigger,
              weekStart: selectedWeek ?? _thisMonth,
              onChanged: onChanged,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  const periodTooltips = [
    'Previous year',
    'Next year',
    'Previous month',
    'Next month',
  ];

  for (final (width, scale) in [(320.0, 2.0), (1100.0, 1.0)]) {
    testWidgets('week picker controls stay fixed at ${width.toInt()}dp', (
      tester,
    ) async {
      await _pumpPicker(
        tester,
        width: width,
        scale: scale,
        selectedWeek: DateTime(2026, 2, 1),
        onChanged: (_) {},
      );
      await tester.tap(find.byKey(_trigger));
      await tester.pumpAndSettle();

      final controls = <String, Rect>{
        for (final tooltip in periodTooltips)
          tooltip: tester.getRect(find.byTooltip(tooltip)),
      };
      final panelRect = tester.getRect(find.byKey(_panel));
      final listRect = tester.getRect(find.byKey(_weeks));
      int? weekCount() => tester
          .widgetList<ListView>(
            find.descendant(
              of: find.byKey(_weeks),
              matching: find.byType(ListView),
            ),
          )
          .last
          .childrenDelegate
          .estimatedChildCount;
      void expectFixedPositions() {
        for (final MapEntry(:key, :value) in controls.entries) {
          expect(tester.getRect(find.byTooltip(key)), value);
        }
        expect(tester.getRect(find.byKey(_panel)), panelRect);
        expect(tester.getRect(find.byKey(_weeks)), listRect);
      }

      expect(weekCount(), 4);
      for (final count in [5, 5, 6]) {
        await tester.tapAt(controls['Next month']!.center);
        await tester.pump(const Duration(milliseconds: 16));
        expect(weekCount(), count);
        expectFixedPositions();
      }
      await tester.tapAt(controls['Next year']!.center);
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.text('May'), findsOneWidget);
      expect(find.text('2027'), findsOneWidget);
      expectFixedPositions();
      await tester.pumpAndSettle();
      expectFixedPositions();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('short picker scrolls weeks below the fixed header', (
    tester,
  ) async {
    final selected = <DateTime>[];
    await _pumpPicker(
      tester,
      width: 320,
      height: 440,
      scale: 2,
      reduceMotion: true,
      selectedWeek: DateTime(2026, 5, 3),
      onChanged: selected.add,
    );
    await tester.tap(find.byKey(_trigger));
    await tester.pumpAndSettle();
    final nextMonth = find.byTooltip('Next month');
    final position = tester.getRect(nextMonth);
    expect(find.byType(AnimatedSwitcher), findsNothing);
    final lastWeek = find.text('May 31 - Jun 6');
    await tester.scrollUntilVisible(lastWeek, 120);
    await tester.pumpAndSettle();
    expect(tester.getRect(nextMonth), position);
    await tester.tap(lastWeek);
    await tester.pumpAndSettle();
    expect(selected, [DateTime(2026, 5, 31)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '320dp large text sheet marks selection, current week and classes',
    (tester) async {
      final selected = <DateTime>[];
      await _pumpPicker(tester, width: 320, scale: 2, onChanged: selected.add);
      await tester.tap(find.byKey(_trigger));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      for (final tooltip in periodTooltips) {
        final button = find.byTooltip(tooltip);
        expect(tester.getSize(button).width, greaterThanOrEqualTo(40));
        expect(tester.getSize(button).height, greaterThanOrEqualTo(40));
      }
      final row = find.text('Dec 13 - Dec 19');
      final primaryContainer = Theme.of(
        tester.element(row),
      ).colorScheme.primaryContainer;
      expect(
        find.ancestor(
          of: row,
          matching: find.byWidgetPredicate(
            (widget) => widget is Material && widget.color == primaryContainer,
          ),
        ),
        findsOneWidget,
      );
      expect(tester.widget<Text>(row).style?.fontWeight, FontWeight.w600);
      expect(find.text('2 classes'), findsOneWidget);
      expect(find.text('This week'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(_backToThisWeek));
      await tester.pumpAndSettle();
      expect(selected, [_thisWeek]);
      expect(find.byKey(_panel), findsNothing);
    },
  );

  testWidgets(
    'all weeks reserve equal single-line rows at 320dp with large text',
    (tester) async {
      await _pumpPicker(
        tester,
        width: 320,
        scale: 2,
        selectedWeek: _thisWeek,
        sessions: Future.value([
          _session('first', _thisWeek),
          _session('second', _thisWeek.add(const Duration(days: 1))),
        ]),
        onChanged: (_) {},
      );
      await tester.tap(find.byKey(_trigger));
      await tester.pumpAndSettle();

      final rows = find.descendant(
        of: find.byKey(_weeks),
        matching: find.byType(InkWell),
      );
      expect(rows, findsNWidgets(5));
      final rects = [
        for (var index = 0; index < 5; index++) tester.getRect(rows.at(index)),
      ];
      expect(rects.map((rect) => rect.height), everyElement(46));
      for (var index = 1; index < rects.length; index++) {
        expect(rects[index].top - rects[index - 1].top, 50);
      }
      expect(tester.getSize(find.byKey(_weeks)).height, 6 * 50);

      final content = [
        find.text('Dec 6 - Dec 12'),
        find.text('This week'),
        find.text('2 classes'),
        find.byIcon(Icons.check),
      ].map(tester.getRect).toList();
      for (var index = 0; index < content.length; index++) {
        final item = content[index];
        expect(item.center.dy, closeTo(rects[1].center.dy, .1));
        expect(item.left, greaterThan(rects[1].left));
        expect(item.right, lessThan(rects[1].right));
        if (index > 0) expect(item.left, greaterThan(content[index - 1].right));
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'desktop dialog supports keyboard activation and month rollover',
    (tester) async {
      final selected = <DateTime>[];
      await _pumpPicker(tester, width: 1100, onChanged: selected.add);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);

      await tester.tap(find.byTooltip('Next year'));
      await tester.pumpAndSettle();
      expect(find.text('2027'), findsOneWidget);
      await tester.tap(find.byTooltip('Previous year'));
      await tester.tap(find.byTooltip('Next month'));
      await tester.pumpAndSettle();
      expect(find.text('2027'), findsOneWidget);
      expect(find.text('Jan'), findsOneWidget);
      final week = find.text('Jan 3 - Jan 9');
      Focus.of(tester.element(week)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, [DateTime(2027, 1, 3)]);
      expect(find.byKey(_panel), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('week selection stays available while class counts load', (
    tester,
  ) async {
    final sessions = Completer<List<CourseSession>>();
    final selected = <DateTime>[];
    await _pumpPicker(
      tester,
      width: 320,
      onChanged: selected.add,
      sessions: sessions.future,
    );
    await tester.tap(find.byKey(_trigger));
    await tester.pumpAndSettle();
    expect(find.byKey(_panel), findsOneWidget);
    expect(find.textContaining('classes'), findsNothing);

    sessions.complete([
      _session('sunday', _thisMonth),
      _session('monday', DateTime(2026, 12, 14)),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('2 classes'), findsOneWidget);
    await tester.tap(find.text('Dec 13 - Dec 19'));
    await tester.pumpAndSettle();
    expect(selected, [_thisMonth]);
  });
}
