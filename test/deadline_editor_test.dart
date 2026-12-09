import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/features/deadline/deadline_ui.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/deadline.dart';

class _EditorDatabase implements AppDatabase {
  final saved = <Deadline>[];

  @override
  Future<List<Deadline>> getDeadlines({bool includeDeleted = false}) async => [
    Deadline(
      id: 'template',
      subject: 'Math',
      title: 'Archived template',
      dueAt: DateTime(2025),
      leadMinutes: const [60],
      completedAt: DateTime(2025),
      archivedAt: DateTime(2025),
      countsTowardStatistics: false,
    ),
  ];

  @override
  Future<void> saveDeadlines(List<Deadline> deadlines) async =>
      saved.addAll(deadlines);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Reminders extends ReminderSettingsNotifier {
  @override
  Future<ReminderSettings> build() async => const ReminderSettings();

  @override
  void scheduleResync() {}
}

Future<AppLocalizations> _openEditor(
  WidgetTester tester,
  _EditorDatabase database, {
  Deadline? deadline,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        reminderSettingsProvider.overrideWith(_Reminders.new),
        sessionsProvider.overrideWith((_) async => []),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDeadlineEditor(context, deadline: deadline),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  return AppLocalizations.of(tester.element(find.byType(Dialog)))!;
}

void main() {
  testWidgets(
    'choosing midnight offers a shift and preserves an unshifted save',
    (tester) async {
      final database = _EditorDatabase();
      final strings = await _openEditor(tester, database);
      final deadlineTile = find.widgetWithText(ListTile, 'Deadline');
      expect(find.text(strings.deadlineMidnightHint), findsNothing);
      await tester.enterText(find.byType(TextField).at(0), 'Math');
      await tester.enterText(find.byType(TextField).at(1), 'Exercise');
      await tester.ensureVisible(deadlineTile);
      await tester.tap(deadlineTile);
      await tester.pumpAndSettle();
      final date = tester
          .widget<DatePickerDialog>(find.byType(DatePickerDialog))
          .initialDate!;
      await tester.tap(find.widgetWithText(TextButton, 'OK').last);
      await tester.pumpAndSettle();

      final timePicker = find.byType(TimePickerDialog);
      await tester.tap(
        find.descendant(
          of: timePicker,
          matching: find.byIcon(Icons.keyboard_outlined),
        ),
      );
      await tester.pumpAndSettle();
      final timeFields = find.descendant(
        of: timePicker,
        matching: find.byType(TextFormField),
      );
      expect(timeFields, findsNWidgets(2));
      await tester.enterText(timeFields.at(0), '00');
      await tester.enterText(timeFields.at(1), '00');
      await tester.tap(find.widgetWithText(TextButton, 'OK').last);
      await tester.pumpAndSettle();
      expect(find.text(strings.deadlineMidnightHint), findsOneWidget);
      expect(
        find.widgetWithText(TextButton, strings.deadlineShiftMidnight),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(
        database.saved.single.dueAt,
        DateTime(date.year, date.month, date.day),
      );
    },
  );

  testWidgets('editing a midnight DDL can move it to 23:59 of the prior day', (
    tester,
  ) async {
    final database = _EditorDatabase();
    final midnight = DateTime(DateTime.now().year + 1);
    final strings = await _openEditor(
      tester,
      database,
      deadline: Deadline(
        id: 'midnight',
        subject: 'Math',
        title: 'Exercise',
        dueAt: midnight,
        leadMinutes: const [60],
      ),
    );
    expect(find.text(strings.deadlineMidnightHint), findsOneWidget);
    final shift = find.widgetWithText(
      TextButton,
      strings.deadlineShiftMidnight,
    );
    await tester.ensureVisible(shift);
    await tester.tap(shift);
    await tester.pumpAndSettle();
    expect(shift, findsNothing);
    expect(find.text(strings.deadlineMidnightHint), findsNothing);
    final due = tester.widget<ListTile>(
      find.widgetWithText(ListTile, 'Deadline'),
    );
    expect((due.subtitle as Text).data, endsWith('23:59'));
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(database.saved.single.id, 'midnight');
    expect(
      database.saved.single.dueAt,
      midnight.subtract(const Duration(minutes: 1)),
    );
  });

  testWidgets(
    'reuse resets statistics opt-out to checked and keeps the choice in batch mode',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(_EditorDatabase()),
            sessionsProvider.overrideWith((_) async => []),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (c) => Scaffold(
                body: TextButton(
                  onPressed: () => showDeadlineEditor(c),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      await tester.tap(find.text('Reuse an existing DDL'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Archived template'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      expect(
        tester
            .widgetList<TextField>(find.byType(TextField))
            .map((f) => f.controller?.text),
        contains('Archived template'),
      );
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pump();
      await tester.tap(find.text('Batch'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      expect(find.text('Weeks'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('DDL editor fits a narrow screen and switches subjects', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 32);
    tester.view.viewPadding = const FakeViewPadding(top: 32);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    final date = DateTime(2026, 10, 1);
    final session = CourseSession(
      id: 'math-1',
      classType: 'Lecture',
      room: 'A1',
      date: date,
      weekday: date.weekday,
      courseName: 'Mathematics',
      courseCode: 'MATH101',
      section: '01',
      startAt: DateTime(2026, 10, 1, 9),
      endAt: DateTime(2026, 10, 1, 10),
      teachers: const [],
      faculty: '',
      semester: '2026',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionsProvider.overrideWith((ref) async => [session]),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.4)),
            child: child!,
          ),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showDeadlineEditor(context),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final route = ModalRoute.of(tester.element(find.text('Add DDL')));
    expect(route, isA<ModalBottomSheetRoute>());
    final sheet = find.byType(BottomSheet);
    expect(tester.widget<BottomSheet>(sheet).showDragHandle, isFalse);
    expect(find.byType(OrbitBottomSheetHandle), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Add DDL')).dy - tester.getTopLeft(sheet).dy,
      closeTo(26, .01),
    );
    expect(tester.getTopLeft(find.text('Add DDL')).dy, greaterThan(32));
    expect(find.text('Add DDL'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.byKey(const Key('deadline-course-picker')));
    await tester.tap(find.byKey(const Key('deadline-course-picker')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('view-ended-courses')));
    await tester.tap(find.byKey(const Key('view-ended-courses')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Mathematics').last);
    await tester.tap(find.text('Mathematics').last);
    await tester.pumpAndSettle();
    final fields = tester
        .widgetList<TextField>(find.byType(TextField))
        .toList();
    expect(fields.first.controller?.text, 'Mathematics');
    expect(fields.first.readOnly, isTrue);
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.byKey(const Key('deadline-course-picker')));
    await tester.tap(find.byKey(const Key('deadline-course-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom subject').last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField).first).readOnly,
      isFalse,
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    final save = find.widgetWithText(FilledButton, 'Save');
    expect(save.hitTestable(), findsOneWidget);
    expect(tester.getBottomLeft(save).dy, lessThan(360));
    expect(tester.takeException(), isNull);
  });
}
