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
  Future<List<CourseSession>>? sessions,
  double scale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 720);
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
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Center(
            child: GridWeekPicker(
              key: _trigger,
              weekStart: _thisMonth,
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
  testWidgets(
    '320dp large text sheet marks selection, current week and classes',
    (tester) async {
      final selected = <DateTime>[];
      await _pumpPicker(tester, width: 320, scale: 2, onChanged: selected.add);
      await tester.tap(find.byKey(_trigger));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      for (final tooltip in [
        'Previous year',
        'Next year',
        'Previous month',
        'Next month',
      ]) {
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
