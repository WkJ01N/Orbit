import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/data/repositories/schedule_repository.dart';
import 'package:orbit/features/grid/grid_page.dart';
import 'package:orbit/features/grid/week_calendar_utils.dart';
import 'package:orbit/features/search/session_search_page.dart';
import 'package:orbit/features/session/session_edit_sheet.dart';
import 'package:orbit/features/session/batch_session_edit_sheet.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

CourseSession _session({required DateTime date, required int weekday}) {
  final startAt = DateTime(date.year, date.month, date.day, 9);
  final endAt = DateTime(date.year, date.month, date.day, 10);
  return CourseSession(
    id: '${date.toIso8601String()}|PHYS102|EX1|09:00',
    classType: '一般課堂',
    room: 'C508',
    date: date,
    weekday: weekday,
    courseName: '物理II',
    courseCode: 'PHYS102',
    section: 'EX1',
    startAt: startAt,
    endAt: endAt,
    teachers: const ['Teacher'],
    faculty: 'FIE',
    semester: '2602',
  );
}

class _SearchRepository implements ScheduleRepository {
  _SearchRepository(this.session);

  final CourseSession session;

  @override
  Future<List<CourseSession>> searchSessions(String query) async =>
      query == session.courseCode ? [session] : [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpGridPage(WidgetTester tester, {required double width}) async {
  SharedPreferences.setMockInitialValues({});
  final weekStart = weekStartFor(DateTime(2026, 6, 1));
  final session = _session(date: DateTime(2026, 6, 2), weekday: 2);

  await tester.binding.setSurfaceSize(Size(width, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        deadlinesProvider.overrideWith((ref) async => []),
        sessionsProvider.overrideWith((ref) async => [session]),
        scheduleRepositoryProvider.overrideWithValue(
          _SearchRepository(session),
        ),
        selectedWeekStartProvider.overrideWith((ref) => weekStart),
      ],
      child: MaterialApp(
        locale: defaultLocale,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: const GridPage(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void _expectAppBarControlsDoNotOverlap(WidgetTester tester) {
  final add = find.byKey(const Key('grid-add-session'));
  expect(add, findsOneWidget);
  expect(find.byIcon(Icons.search), findsNothing);
  final menu = find.byKey(const Key('grid-more-actions'));
  expect(menu, findsOneWidget);
  final nextWeek = find.byKey(const Key('grid-next-period'));
  expect(nextWeek, findsOneWidget);
  expect(find.byType(FloatingActionButton), findsNothing);

  final addRect = tester.getRect(add);
  final nextWeekRect = tester.getRect(nextWeek);
  final menuRect = tester.getRect(menu);
  final appBar = find.byType(AppBar);
  final l10n = AppLocalizations.of(tester.element(appBar))!;
  final title = tester.getRect(find.text(l10n.gridTitle));
  final toolbar = tester.widget<Container>(
    find.byKey(const Key('grid-date-toolbar')),
  );
  expect(tester.widget<AppBar>(appBar).backgroundColor, toolbar.color);
  expect(title.center.dx, closeTo(tester.getCenter(appBar).dx, .01));
  expect(title.left, greaterThanOrEqualTo(addRect.right));
  expect(title.right, lessThanOrEqualTo(menuRect.left));

  expect(addRect.width, greaterThanOrEqualTo(48));
  expect(addRect.right, lessThan(nextWeekRect.left));
  expect(addRect.overlaps(menuRect), isFalse);
  final addIcon = tester.widget<Icon>(
    find.descendant(of: add, matching: find.byIcon(Icons.add)),
  );
  expect(addIcon.size, 21);
  expect(nextWeekRect.overlaps(menuRect), isFalse);
}

void main() {
  testWidgets('360dp 窄屏 AppBar 保持标题居中与操作分离', (tester) async {
    await _pumpGridPage(tester, width: 360);
    _expectAppBarControlsDoNotOverlap(tester);
  });

  testWidgets('320dp 极窄屏 AppBar 保持标题居中与操作分离', (tester) async {
    await _pumpGridPage(tester, width: 320);
    _expectAppBarControlsDoNotOverlap(tester);
  });

  testWidgets('从三点菜单首项打开课程搜索并找到课程', (tester) async {
    await _pumpGridPage(tester, width: 320);
    final l10n = AppLocalizations.of(tester.element(find.byType(AppBar)))!;
    expect(find.byIcon(Icons.search), findsNothing);
    await tester.tap(find.byKey(const Key('grid-more-actions')));
    await tester.pumpAndSettle();
    final search = find.text(l10n.searchSessions);
    final delete = find.text(l10n.gridBatchDelete);
    expect(search, findsOneWidget);
    expect(delete, findsOneWidget);
    expect(
      tester.getTopLeft(search).dy,
      lessThan(tester.getTopLeft(delete).dy),
    );

    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(find.byType(SessionSearchPage), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'PHYS102');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final session = _session(date: DateTime(2026, 6, 2), weekday: 2);
    expect(find.text(session.displayName), findsOneWidget);
  });

  testWidgets('课表左上角加号可选择单节或批量添加', (tester) async {
    await _pumpGridPage(tester, width: 360);

    await tester.tap(find.byKey(const Key('grid-add-session')));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.event_outlined), findsOneWidget);
    expect(find.byIcon(Icons.event_repeat_outlined), findsOneWidget);
    expect(find.byIcon(Icons.flag_outlined), findsOneWidget);
    await tester.tap(find.byIcon(Icons.event_outlined));
    await tester.pumpAndSettle();

    expect(find.byType(SessionEditSheet), findsOneWidget);
  });

  testWidgets('批量添加入口在320dp打开可滚动表单', (tester) async {
    await _pumpGridPage(tester, width: 320);

    await tester.tap(find.byKey(const Key('grid-add-session')));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.event_repeat_outlined));
    await tester.pumpAndSettle();

    expect(find.byType(BatchSessionEditSheet), findsOneWidget);
    expect(find.byKey(const Key('batch-create')), findsOneWidget);
    expect(find.byKey(const Key('batch-add-meeting')), findsOneWidget);
    expect(find.byKey(const Key('batch-week-18')), findsOneWidget);
    final meetingTitle = find.byKey(const Key('batch-meeting-title-0'));
    final meetingWeekday = find.byKey(const Key('batch-meeting-weekday-0'));
    await tester.ensureVisible(meetingWeekday);
    expect(
      tester.getTopLeft(meetingWeekday).dy -
          tester.getBottomLeft(meetingTitle).dy,
      greaterThanOrEqualTo(12),
    );
    expect(
      tester.widget<FilterChip>(find.byKey(const Key('batch-week-1'))).selected,
      isTrue,
    );
    final clearWeeks = find.widgetWithText(TextButton, '清空');
    await tester.ensureVisible(clearWeeks);
    await tester.tap(clearWeeks);
    await tester.pump();
    expect(
      tester.widget<FilterChip>(find.byKey(const Key('batch-week-1'))).selected,
      isFalse,
    );
    final oddWeeks = find.widgetWithText(TextButton, '單週');
    await tester.ensureVisible(oddWeeks);
    await tester.tap(oddWeeks);
    await tester.pump();
    expect(
      tester.widget<FilterChip>(find.byKey(const Key('batch-week-1'))).selected,
      isTrue,
    );
    expect(
      tester.widget<FilterChip>(find.byKey(const Key('batch-week-2'))).selected,
      isFalse,
    );
    final addMeeting = find.byKey(const Key('batch-add-meeting'));
    await tester.ensureVisible(addMeeting);
    await tester.tap(addMeeting);
    await tester.pump();
    expect(find.byType(Card), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('课表加载完成前不显示添加课程入口', (tester) async {
    final pending = Completer<List<CourseSession>>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sessionsProvider.overrideWith((ref) => pending.future)],
        child: MaterialApp(
          locale: defaultLocale,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: const GridPage(),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('grid-add-session')), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
  });
}
