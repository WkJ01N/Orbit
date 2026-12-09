import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/deadline/deadline_ui.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/course_color_utils.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _now = DateTime.now();
final _course = CourseSession(
  id: 'course',
  classType: 'Lecture',
  room: 'A101',
  date: _now,
  weekday: _now.weekday,
  courseName: 'Data Structures',
  courseCode: 'CS101',
  section: '01',
  startAt: _now.add(const Duration(hours: 1)),
  endAt: _now.add(const Duration(hours: 2)),
  teachers: const ['Teacher'],
  faculty: 'Engineering',
  semester: '2026',
);
const _courseAccent = Colors.pink;
const _completedHeader = Key('upcoming-completed-deadlines');

Deadline _deadline(
  String id,
  Duration remaining, {
  bool completed = false,
  bool linked = false,
}) => Deadline(
  id: id,
  subject: 'Algorithms',
  title: 'Worksheet $id',
  dueAt: _now.add(remaining),
  leadMinutes: const [1440, 60],
  completedAt: completed ? _now : null,
  courseKey: linked ? deadlineCourseKey(_course) : null,
);

class _Database implements AppDatabase {
  _Database(List<Deadline> values)
    : entries = {for (final value in values) value.id: value};

  final Map<String, Deadline> entries;
  Completer<void>? pendingSave;
  int writes = 0;

  @override
  Future<List<Deadline>> getDeadlines({bool includeDeleted = false}) async =>
      entries.values.toList();

  @override
  Future<Deadline?> getDeadlineById(String id) async => entries[id];

  @override
  Future<void> saveDeadline(Deadline value) async {
    writes++;
    await pendingSave?.future;
    entries[value.id] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Reminders extends ReminderSettingsNotifier {
  int resyncs = 0;

  @override
  Future<ReminderSettings> build() async => const ReminderSettings();

  @override
  void scheduleResync() => resyncs++;
}

Future<void> _pumpUpcoming(
  WidgetTester tester,
  _Database database, {
  List<CourseSession> upcoming = const [],
  bool reduceMotion = false,
  double textScale = 1,
  _Reminders? reminders,
  BackgroundSettings? background,
}) async {
  await tester.binding.setSurfaceSize(const Size(320, 1100));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        currentTimeClockProvider.overrideWithValue(() => _now),
        appDatabaseProvider.overrideWithValue(database),
        sessionsProvider.overrideWith((_) async => [_course]),
        upcomingSessionsProvider.overrideWith((_) async => upcoming),
        reminderSettingsProvider.overrideWith(() => reminders ?? _Reminders()),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reduceMotion,
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: background == null
            ? const UpcomingPage()
            : BackgroundPageTheme(
                settings: background,
                owner: BackgroundPage.upcoming,
                child: const UpcomingPage(),
              ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('deadline card inherits the configured wallpaper opacity once', (
    tester,
  ) async {
    const opacity = .48;
    const background = BackgroundSettings(
      enabled: true,
      assets: {
        'fixture': BackgroundAsset(
          id: 'fixture',
          name: 'Fixture',
          kind: BackgroundMediaKind.image,
          width: 10,
          height: 10,
        ),
      },
      pages: {
        BackgroundPage.upcoming: PageBackgroundSettings(
          assetId: 'fixture',
          surfaceOpacity: opacity,
        ),
      },
    );
    await _pumpUpcoming(
      tester,
      _Database([_deadline('soon', const Duration(hours: 4))]),
      background: background,
    );
    final card = find.descendant(
      of: find.byKey(const Key('deadline-soon')),
      matching: find.byType(Card),
    );
    final material = tester.widget<Material>(
      find.descendant(of: card, matching: find.byType(Material)).first,
    );
    expect(material.color!.a, closeTo(opacity, .001));
  });

  testWidgets('deadline capsules and completed group fit large narrow text', (
    tester,
  ) async {
    await SettingsService().saveCourseColorOverrides({
      courseColorKey(_course): _courseAccent,
    });
    await _pumpUpcoming(
      tester,
      _Database([
        _deadline('late', const Duration(hours: -2), linked: true),
        _deadline('soon', const Duration(hours: 4)),
        _deadline('later', const Duration(days: 3)),
        _deadline('done', const Duration(hours: -4), completed: true),
      ]),
      textScale: 1.8,
      reduceMotion: true,
    );
    final late = find.byKey(const Key('deadline-late'));
    final theme = Theme.of(tester.element(late));
    Color capsule(String id) =>
        (tester
                    .widget<DecoratedBox>(
                      find.byKey(Key('deadline-status-$id')),
                    )
                    .decoration
                as ShapeDecoration)
            .color!;
    expect(capsule('late'), theme.colorScheme.errorContainer);
    expect(capsule('soon'), theme.colorScheme.tertiaryContainer);
    expect(capsule('later'), theme.colorScheme.surfaceContainerHighest);
    expect(find.text('Overdue'), findsOneWidget);
    expect(find.text('4 hours left'), findsOneWidget);
    expect(find.text('3 days left'), findsOneWidget);
    expect(
      find.descendant(
        of: late,
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).color?.toARGB32() ==
                  _courseAccent.toARGB32(),
        ),
      ),
      findsOneWidget,
    );
    expect(find.text('Completed (1)'), findsOneWidget);
    expect(find.text('Worksheet done'), findsNothing);
    await tester.tap(find.byKey(_completedHeader));
    await tester.pump();
    expect(find.text('Worksheet done'), findsOneWidget);
    expect(capsule('done'), theme.colorScheme.secondaryContainer);
    await tester.tap(find.byKey(_completedHeader));
    await tester.pump();
    expect(find.text('Worksheet done'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('completion button switches icon without opening details', (
    tester,
  ) async {
    final database = _Database([_deadline('later', const Duration(days: 3))]);
    final pendingSave = database.pendingSave = Completer<void>();
    final reminders = _Reminders();
    await _pumpUpcoming(tester, database, reminders: reminders);
    final toggle = find.byKey(const Key('deadline-toggle-later'));
    await tester.tap(toggle);
    await tester.pump(const Duration(milliseconds: 80));
    expect(database.writes, 1);
    expect(tester.widget<IconButton>(toggle).onPressed, isNull);
    expect(
      find.descendant(of: toggle, matching: find.byIcon(Icons.check_circle)),
      findsOneWidget,
    );
    expect(find.byType(AlertDialog), findsNothing);
    pendingSave.complete();
    await tester.pumpAndSettle();
    expect(database.entries['later']!.completedAt, _now);
    expect(reminders.resyncs, 1);
    expect(toggle, findsNothing);
    await tester.tap(find.byKey(_completedHeader));
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(database.entries['later']!.completed, isFalse);
    expect(reminders.resyncs, 2);
    await tester.tap(find.text('Worksheet later'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('upcoming course cards show the stored custom course icon', (
    tester,
  ) async {
    await SettingsService().saveCourseIconOverrides({
      courseColorKey(_course): 'code',
    });
    await _pumpUpcoming(
      tester,
      _Database([]),
      upcoming: [_course],
      textScale: 2,
    );
    expect(
      tester
          .widget<Icon>(find.byKey(Key('upcoming-course-icon-${_course.id}')))
          .icon,
      Icons.code,
    );
    expect(tester.takeException(), isNull);
  });
}
