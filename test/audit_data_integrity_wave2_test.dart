import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/core/widgets/orbit_detail_card.dart';
import 'package:orbit/core/widgets/orbit_scroll_behavior.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/data/repositories/schedule_repository.dart';
import 'package:orbit/features/deadline/deadline_ui.dart';
import 'package:orbit/features/session/semester_field.dart';
import 'package:orbit/features/session/session_edit_sheet.dart';
import 'package:orbit/features/session/session_note_sheet.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/course_operation.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/import_providers.dart';
import 'package:orbit/services/xlsx_parser.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _OfflineConfiguration extends ImportConfigurationNotifier {
  @override
  Future<ImportConfiguration> build() async => const ImportConfiguration();
}

class _OfflineReminders extends ReminderSettingsNotifier {
  @override
  Future<ReminderSettings> build() async => const ReminderSettings();

  @override
  void scheduleResync() {}
}

CourseSession _session({
  String code = 'CS101',
  int hour = 9,
  String note = 'Original',
}) {
  final date = DateTime(2026, 9, 21);
  final start = date.add(Duration(hours: hour));
  return CourseSession(
    id: CourseSession.buildId(
      date: date,
      courseCode: code,
      startAt: start,
      section: 'A',
    ),
    classType: 'Lecture',
    room: 'A101',
    date: date,
    weekday: date.weekday,
    courseName: 'Algorithms',
    courseCode: code,
    section: 'A',
    startAt: start,
    endAt: start.add(const Duration(hours: 1)),
    teachers: const ['Teacher'],
    faculty: 'Science',
    semester: '2608',
    note: note,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late AppDatabase database;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('orbit_integrity_');
    database = await AppDatabase.open(directory.path);
    await database.setActiveSyncAccount(
      const SyncAccount(uid: 'offline', email: ''),
    );
  });
  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  Future<void> reopen() async {
    await database.close();
    database = await AppDatabase.open(directory.path);
  }

  Future<List<SyncMutation>> pendingCourses() => database.pendingSyncMutations(
    entityTypes: [SyncEntityType.courseSession.name],
  );

  ScheduleRepository repository() => ScheduleRepository(database, XlsxParser());

  Future<void> openCourseEditor(
    WidgetTester tester,
    CourseSession course, {
    double height = 500,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(360, height);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(database),
          importConfigurationProvider.overrideWith(_OfflineConfiguration.new),
          reminderSettingsProvider.overrideWith(_OfflineReminders.new),
          sessionsProvider.overrideWith((_) async => [course]),
          formSemesterRecordsProvider.overrideWith((_) async => []),
        ],
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          scrollBehavior: const OrbitScrollBehavior(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => SessionEditSheet.showEdit(context, course),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  group('U01 narrow course editor', () {
    final course = _session();
    testWidgets(
      'course name and room edits guard back and barrier dismissals',
      (tester) async {
        await openCourseEditor(tester, course);
        final editor = find.byType(SessionEditSheet);
        final route = ModalRoute.of(tester.element(editor))!;
        final fields = find.byType(EditableText);
        expect(route.popDisposition, RoutePopDisposition.pop);
        await tester.enterText(fields.first, 'Draft name');
        await tester.pumpAndSettle();
        expect(route.popDisposition, RoutePopDisposition.doNotPop);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Discard changes?'), findsOneWidget);
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect(find.text('Draft name'), findsOneWidget);
        expect(
          tester.widget<EditableText>(fields.first).focusNode.hasFocus,
          isTrue,
        );

        await tester.enterText(fields.first, course.courseName);
        await tester.pumpAndSettle();
        expect(route.popDisposition, RoutePopDisposition.pop);
        await tester.enterText(fields.at(1), 'Draft room');
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(find.text('Discard changes?'), findsOneWidget);
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect(find.text('Draft room'), findsOneWidget);
        expect(
          tester.widget<EditableText>(fields.at(1)).focusNode.hasFocus,
          isTrue,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Discard'));
        await tester.pumpAndSettle();
        expect(editor, findsNothing);
      },
    );

    testWidgets(
      'dirty course editor guards handle and top-edge drag dismissal',
      (tester) async {
        await openCourseEditor(tester, course);
        final editor = find.byType(SessionEditSheet);
        final handle = find.byType(OrbitBottomSheetHandle);
        final room = find.byType(EditableText).at(1);
        final top = tester.getTopLeft(editor).dy;
        final scroll = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        expect(scroll.maxScrollExtent, greaterThan(0));
        await tester.enterText(room, 'Draft room');
        await tester.pumpAndSettle();
        scroll.jumpTo(0);
        await tester.pumpAndSettle();

        for (final fromHandle in [true, false]) {
          if (fromHandle) {
            final gesture = await tester.startGesture(tester.getCenter(handle));
            await gesture.moveBy(const Offset(0, 30));
            await gesture.moveBy(const Offset(0, 520));
            await tester.pump(const Duration(milliseconds: 100));
            expect(ModalRoute.of(tester.element(editor))!.animation!.value, 0);
            await gesture.up();
          } else {
            expect(scroll.pixels, 0);
            await tester.flingFrom(
              tester.getTopLeft(editor) + const Offset(80, 12),
              const Offset(0, 110),
              1600,
            );
          }
          await tester.pumpAndSettle();
          expect(find.text('Discard changes?'), findsOneWidget);
          await tester.tap(find.text('Continue'));
          await tester.pumpAndSettle();
          expect(tester.getTopLeft(editor).dy, top);
          expect(find.text('Draft room'), findsOneWidget);
          expect(tester.widget<EditableText>(room).focusNode.hasFocus, isTrue);
        }

        await tester.enterText(room, course.room);
        await tester.pumpAndSettle();
        await tester.drag(handle, const Offset(0, 320));
        await tester.pumpAndSettle();
        expect(find.text('Discard changes?'), findsNothing);
        expect(editor, findsNothing);
      },
    );
  });

  group('D01 same-day series', () {
    final morning = _session(note: 'Morning');
    final afternoon = _session(hour: 14, note: 'Afternoon').copyWith(
      teachers: ['Second teacher'],
      faculty: 'Engineering',
      startPeriod: 6,
      periodTimePlanId: 'plan',
    );

    setUp(() => database.upsertSessions([morning, afternoon]));

    testWidgets(
      'editing only the room in the sheet applies the reviewed series',
      (tester) async {
        await openCourseEditor(tester, morning, height: 900);
        await tester.enterText(find.byType(TextField).at(1), 'B404');
        final apply = find.widgetWithText(FilledButton, 'Apply');
        await tester.pumpAndSettle();
        expect(tester.widget<FilledButton>(apply).onPressed, isNotNull);
        Future<void> choose(Finder action) async {
          await tester.runAsync(() async {
            await tester.tap(action);
            await database.getAllSessions();
          });
          // The form stays busy behind the scope and confirmation dialogs.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
        }

        await choose(apply);
        await choose(find.text('All matching classes'));
        expect(find.byType(AlertDialog), findsOneWidget);
        await choose(
          find.descendant(of: find.byType(AlertDialog), matching: apply),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SessionEditSheet), findsNothing);
        final rows = await tester.runAsync(() => database.getAllSessions());
        expect(rows!.map((s) => s.toMap()), [
          morning.copyWith(room: 'B404').toMap(),
          afternoon.copyWith(room: 'B404').toMap(),
        ]);
      },
    );

    test(
      'room-only edit survives reopen and outbox replay with two identities',
      () async {
        final repo = repository();
        final preview = await repo.previewCourseSeriesUpdate(
          selected: morning,
          changes: morning.copyWith(
            room: 'B404',
            teachers: [...morning.teachers],
          ),
          scope: CourseOperationScope.all,
        );
        expect(preview.targetCount, 2);
        expect(preview.conflictCount, 0);
        final expected = [
          for (final slot in [morning, afternoon])
            slot.copyWith(room: 'B404').toMap(),
        ];
        expect(preview.updated.map((s) => s.toMap()), expected);
        final result = await repo.applyCourseUpdate(preview);
        expect(result.affectedCount, 2);
        expect(result.identityChanges, {
          morning.id: morning.id,
          afternoon.id: afternoon.id,
        });
        await reopen();
        final sent = await pendingCourses();
        expect(sent, hasLength(2));
        expect(sent.every((m) => m.operation == SyncOperation.upsert), isTrue);
        expect(
          sent.map((m) => m.entity.payload['statisticsSourceId']).toSet(),
          {morning.id, afternoon.id},
        );
        Future<void> verify(AppDatabase db) async {
          expect((await db.getAllSessions()).map((s) => s.toMap()), expected);
          expect(await db.getDeletedSessions(), isEmpty);
          expect(await db.reminderSessionAliases(), result.identityChanges);
          await db.refreshStatistics(now: DateTime(2026, 10));
          final records = (await db.statisticsRecords()).where(
            (r) => r['kind'] == 'course',
          );
          expect(records.map((r) => r['id']).toSet(), {
            'course|${morning.id}',
            'course|${afternoon.id}',
          });
        }

        await verify(database);
        final replica = await AppDatabase.open(
          (await directory.createTemp('replica_')).path,
        );
        try {
          await replica.applyRemoteEntities(sent.map((m) => m.entity).toList());
          await verify(replica);
        } finally {
          await replica.close();
        }
      },
    );

    test(
      'duplicate IDs and overlaps with distinct IDs reject the whole edit',
      () async {
        final repo = repository();
        final before = (await pendingCourses())
            .map((m) => m.mutationId)
            .toSet();
        for (final draft in [
          morning.copyWith(
            startAt: morning.date.add(const Duration(hours: 11)),
            endAt: morning.date.add(const Duration(hours: 12)),
          ),
          morning.copyWith(endAt: afternoon.endAt),
        ]) {
          await expectLater(
            repo.previewCourseSeriesUpdate(
              selected: morning,
              changes: draft,
              scope: CourseOperationScope.all,
            ),
            throwsA(CourseEditConflict.overlap),
          );
          await expectLater(
            repo.updateCourseSeries(
              selected: morning,
              changes: draft,
              scope: CourseOperationScope.all,
              deleteStatistics: true,
            ),
            throwsA(CourseEditConflict.overlap),
          );
        }
        await reopen();
        expect((await database.getAllSessions()).map((s) => s.toMap()), [
          morning.toMap(),
          afternoon.toMap(),
        ]);
        expect(await database.getDeletedSessions(), isEmpty);
        expect(await database.reminderSessionAliases(), isEmpty);
        expect(
          (await pendingCourses()).map((m) => m.mutationId).toSet(),
          before,
        );
      },
    );

    test(
      'a new conflict or deletion after preview cannot be overwritten',
      () async {
        final repo = repository();
        final preview = await repo.previewCourseSeriesUpdate(
          selected: morning,
          changes: morning.copyWith(
            endAt: morning.date.add(const Duration(hours: 11)),
          ),
          scope: CourseOperationScope.single,
        );
        final inserted = _session(code: 'NEW', hour: 10);
        await database.upsertSessions([inserted]);
        await expectLater(
          repo.applyCourseUpdate(preview),
          throwsA(CourseEditConflict.stale),
        );
        expect((await database.getAllSessions()).map((s) => s.id), [
          morning.id,
          inserted.id,
          afternoon.id,
        ]);
        await database.softDeleteSessionIds([inserted.id, morning.id]);
        await expectLater(
          repo.applyCourseUpdate(preview),
          throwsA(CourseEditConflict.stale),
        );
        expect((await database.getAllSessions()).single.id, afternoon.id);
        expect(
          (await pendingCourses())
              .singleWhere((m) => m.entity.id == morning.id)
              .operation,
          SyncOperation.delete,
        );
      },
    );
  });

  test(
    'D08 moved class and its deleted time cannot share an active identity',
    () async {
      final original = _session();
      final moved = _session(hour: 14);
      await database.upsertSessions([original]);
      await repository().updateCourseSeries(
        selected: original,
        changes: moved,
        scope: CourseOperationScope.single,
      );
      await reopen();
      expect((await database.reminderSessionAliases())[moved.id], original.id);
      final result = await repository().restoreDeletedSessions([original.id]);
      expect(result.restored, 0);
      expect(result.skippedById, {
        original.id: RestoreSkipReason.stableIdentity,
      });
      expect(await database.restoreDeletedSessionIds([original.id]), 0);
      expect((await database.getAllSessions()).single.id, moved.id);
      final pending = await pendingCourses();
      expect(
        pending.singleWhere((m) => m.entity.id == original.id).operation,
        SyncOperation.delete,
      );
      expect(
        pending
            .singleWhere((m) => m.entity.id == moved.id)
            .entity
            .payload['statisticsSourceId'],
        original.id,
      );

      await database.deleteSessionById(moved.id);
      final both = await repository().restoreDeletedSessions([
        moved.id,
        original.id,
      ]);
      expect(both.restored, 1);
      expect(both.skippedById, {moved.id: RestoreSkipReason.stableIdentity});
      expect((await database.getAllSessions()).single.id, original.id);
      expect((await database.getDeletedSessions()).single.id, moved.id);
      await database.refreshStatistics();
      expect(
        (await database.statisticsRecords())
            .where((r) => r['kind'] == 'course')
            .single['id'],
        'course|${original.id}',
      );
    },
  );

  test(
    'D09 stable order, adjacent sessions, skips and outbox match actual restores',
    () async {
      final a = _session(code: 'A');
      final b = _session(code: 'B');
      final next = _session(hour: 10);
      final active = _session(hour: 14);
      final ids = [b.id, next.id, a.id];
      await database.upsertSessions([b, a, next, active]);
      await database.softDeleteSessionIds(ids, deleteStatistics: true);
      final result = await repository().restoreDeletedSessions([
        ...ids,
        b.id,
        active.id,
        'missing',
      ]);
      expect(result.restored, 2);
      expect(result.skipped, 3);
      expect(result.skippedById, {
        b.id: RestoreSkipReason.timeConflict,
        active.id: RestoreSkipReason.unavailable,
        'missing': RestoreSkipReason.unavailable,
      });
      await reopen();
      expect((await database.getAllSessions()).map((s) => s.id), [
        a.id,
        next.id,
        active.id,
      ]);
      expect((await database.getDeletedSessions()).single.id, b.id);
      expect(
        {for (final m in await pendingCourses()) m.entity.id: m.operation},
        {
          a.id: SyncOperation.upsert,
          b.id: SyncOperation.delete,
          next.id: SyncOperation.upsert,
          active.id: SyncOperation.upsert,
        },
      );
      final records = await database.statisticsRecords();
      expect(
        records.singleWhere((r) => r['id'] == 'course|${b.id}')['excluded'],
        isTrue,
      );
      expect(
        records.singleWhere((r) => r['id'] == 'course|${a.id}')['excluded'],
        isNot(true),
      );
      await database.softDeleteSessionIds([a.id, next.id]);
      expect(await database.restoreDeletedSessionIds(ids.reversed.toList()), 2);
      expect((await database.getDeletedSessions()).single.id, b.id);
    },
  );

  test(
    'D09 restore checks conflicts across SQL chunks and restores 1205 distinct slots',
    () async {
      final slot = _session();
      final sessions = [
        for (var i = 0; i < 1205; i++)
          slot.copyWith(
            id: 'slot-$i',
            date: slot.date.add(Duration(days: i)),
            weekday: slot.date.add(Duration(days: i)).weekday,
            startAt: slot.startAt.add(Duration(days: i)),
            endAt: slot.endAt.add(Duration(days: i)),
          ),
        slot.copyWith(id: 'z-conflict'),
      ];
      final ids = sessions.map((s) => s.id).toList();
      await database.upsertSessions(sessions);
      await database.softDeleteSessionIds(ids);
      final result = await repository().restoreDeletedSessions(ids);
      expect(result.restored, 1205);
      expect(result.skippedById, {
        'z-conflict': RestoreSkipReason.timeConflict,
      });
      expect((await database.getAllSessions()).length, 1205);
      expect((await database.getDeletedSessions()).single.id, 'z-conflict');
      final changes = await database.pendingSyncMutations(
        limit: 2000,
        entityTypes: [SyncEntityType.courseSession.name],
      );
      expect(
        changes.where((m) => m.operation == SyncOperation.upsert),
        hasLength(1205),
      );
      expect(
        changes
            .singleWhere((m) => m.operation == SyncOperation.delete)
            .entity
            .id,
        'z-conflict',
      );
    },
  );

  group('D03 stale class note sheet', () {
    final original = _session();

    Future<void> pull(
      CourseSession session,
      int revision, {
      bool deleted = false,
    }) => database.applyRemoteEntities([
      SyncEntity(
        type: SyncEntityType.courseSession,
        id: session.id,
        revision: revision,
        deleted: deleted,
        payload: deleted
            ? const {}
            : {
                ...courseSessionSyncPayload(session),
                'statisticsSourceId': 'prior-id',
              },
      ),
    ]);

    test(
      'a matching draft still checks the original note before accepting a no-op',
      () async {
        await pull(original.copyWith(note: 'Same draft'), 2);
        Future<SessionNoteResult> submit(String? expected) =>
            repository().saveNote(
              original.id,
              expectedNote: expected,
              nextNote: 'Same draft',
            );
        expect(
          (await submit(original.note)).status,
          SessionNoteStatus.conflict,
        );
        expect((await submit('Same draft')).status, SessionNoteStatus.saved);
        expect(await pendingCourses(), isEmpty);
      },
    );

    Future<void> edit(WidgetTester tester, String draft) async {
      await tester.runAsync(() => pull(original, 1));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(database)],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => SessionNoteSheet.show(context, original),
                  child: const Text('Edit'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), draft);
    }

    Future<void> submit(WidgetTester tester, [String action = 'Apply']) async {
      await tester.runAsync(() async {
        await tester.tap(find.text(action));
        // Wait on the same SQLite connection behind the save transaction.
        await database.getSessionById(original.id);
      });
      // The underlying sheet keeps its progress indicator while the
      // confirmation dialog is open, so the animation never settles.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }

    for (final note in ['My draft', null]) {
      final operation = note == null ? 'clear' : 'save';
      testWidgets('$operation changes only the note in SQLite and the outbox', (
        tester,
      ) async {
        await edit(tester, '  ${note ?? ''}  ');
        final latest = original.copyWith(
          room: 'B404',
          teachers: ['New teacher'],
        );
        await tester.runAsync(() => pull(latest, 2));
        await submit(tester);
        expect(find.byType(SessionNoteSheet), findsNothing);
        await tester.runAsync(() async {
          await reopen();
          final expected = latest.copyWith(note: note, clearNote: note == null);
          expect(
            (await database.getSessionById(original.id))?.toMap(),
            expected.toMap(),
          );
          final sent = (await pendingCourses()).single;
          expect(sent.baseRevision, 2);
          expect(sent.operation, SyncOperation.upsert);
          expect(sent.entity.payload, {
            ...courseSessionSyncPayload(expected),
            'statisticsSourceId': 'prior-id',
          });
        });
      });
    }

    testWidgets(
      'cancel keeps the draft and confirmation rechecks the displayed note',
      (tester) async {
        await edit(tester, 'My draft');
        await tester.runAsync(() => pull(original.copyWith(note: 'Remote'), 2));
        await submit(tester);
        expect(find.text('Remote'), findsOneWidget);
        await submit(tester, 'Cancel');
        expect(find.text('My draft'), findsOneWidget);
        expect(await tester.runAsync(pendingCourses), isEmpty);

        await submit(tester);
        final latest = original.copyWith(room: 'C310', clearNote: true);
        await tester.runAsync(() => pull(latest, 3));
        await submit(tester, 'Use my draft');
        expect(find.text('Note cleared'), findsOneWidget);
        expect(await tester.runAsync(pendingCourses), isEmpty);
        await submit(tester, 'Use my draft');
        expect(find.byType(SessionNoteSheet), findsNothing);
        await tester.runAsync(() async {
          await reopen();
          final row = (await database.getSessionById(original.id))!;
          expect(row.note, 'My draft');
          expect(row.room, 'C310');
          final sent = (await pendingCourses()).single;
          expect(sent.baseRevision, 3);
          expect(sent.entity.payload['note'], 'My draft');
          expect(sent.entity.payload['room'], 'C310');
        });
      },
    );

    testWidgets(
      'deletion keeps the tombstone and leaves the draft available to copy',
      (tester) async {
        await edit(tester, 'Keep me');
        await tester.runAsync(() => pull(original, 2, deleted: true));
        await submit(tester);
        expect(find.text('Keep me'), findsOneWidget);
        expect(find.textContaining('class was deleted'), findsOneWidget);
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
        await tester.runAsync(() async {
          await reopen();
          expect(await database.getSessionById(original.id), isNull);
          final deleted = (await database.getDeletedSessions()).single;
          expect(deleted.id, original.id);
          expect(deleted.note, original.note);
          expect(await pendingCourses(), isEmpty);
        });
      },
    );
  });

  group('D04 stale DDL sheets', () {
    final now = DateTime.now();
    final original = Deadline(
      id: 'ddl-1',
      subject: 'Algorithms',
      title: 'Project',
      dueAt: now.add(const Duration(days: 5)),
      leadMinutes: const [1440, 60],
    );
    final postponed = Deadline(
      id: original.id,
      subject: 'New subject',
      title: original.title,
      courseKey: 'moodle-course',
      dueAt: original.dueAt.add(const Duration(days: 3)),
      leadMinutes: const [60, 180],
      strongReminderEnabled: true,
      strongLeadMinutes: const [180],
      disabledReminderLeadMinutes: const [60],
      autoArchivePaused: true,
      batchId: 'other-device',
    );

    Future<void> pull(
      Deadline deadline, {
      int revision = 2,
      bool deleted = false,
    }) => database.applyRemoteEntities([
      SyncEntity(
        type: SyncEntityType.deadline,
        id: deadline.id,
        revision: revision,
        deleted: deleted,
        payload: deleted ? const {} : deadline.toSyncPayload(),
      ),
    ]);

    setUpAll(() => initializeDateFormatting('en'));
    setUp(() => pull(original, revision: 1));

    Future<void> open(WidgetTester tester, {bool edit = false}) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(database),
            sessionsProvider.overrideWith((_) async => []),
            currentTimeClockProvider.overrideWithValue(() => now),
            reminderSettingsProvider.overrideWith(_OfflineReminders.new),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showDeadlineDetails(context, original),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      if (edit) {
        await tester.tap(find.byKey(const Key('deadline-details-edit')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).at(1), 'My draft');
      }
    }

    Future<void> submit(WidgetTester tester, {bool edit = false}) async {
      await tester.runAsync(() async {
        await tester.tap(
          edit
              ? find.widgetWithText(FilledButton, 'Save')
              : find.byKey(const Key('deadline-details-completion')),
        );
        // Queue a read on the same SQLite connection after the UI transaction.
        await database.getDeadlineById(original.id);
      });
      await tester.pumpAndSettle();
    }

    Future<void> verifySaved(Map<String, dynamic> expected) async {
      await reopen();
      expect((await database.getDeadlines()).single.toSyncPayload(), expected);
      final sent = (await database.pendingSyncMutations(
        entityTypes: [SyncEntityType.deadline.name],
      )).single;
      expect(sent.operation, SyncOperation.upsert);
      expect(sent.baseRevision, 2);
      expect(sent.entity.payload, expected);
    }

    test(
      'edits preserve remote reminder changes and implicit defaults',
      () async {
        final latest = original.copyWith(disabledReminderLeadMinutes: [60]);
        await pull(latest);
        await database.saveDeadline(
          DeadlineEdit.fields(
            original,
            original.copyWith(strongLeadMinutes: [60]),
          ),
        );
        expect(await database.pendingSyncMutations(), isEmpty);
        await database.saveDeadline(
          DeadlineEdit.fields(
            original,
            original.copyWith(strongLeadMinutes: []),
          ),
        );
        await verifySaved(
          latest.copyWith(strongLeadMinutes: []).toSyncPayload(),
        );
      },
    );

    test('concurrent changes cannot exceed eight reminders', () async {
      Deadline slots(List<int> minutes) => Deadline.fromSyncPayload({
        ...original.toSyncPayload(),
        'leadMinutes': minutes,
      });
      const base = [5, 10, 15, 20, 25, 30, 35];
      final latest = slots([...base, 40]);
      await pull(latest);
      await expectLater(
        database.saveDeadline(
          DeadlineEdit.fields(slots(base), slots([...base, 45])),
        ),
        throwsA(DeadlineEditConflict.changed),
      );
      expect(await database.pendingSyncMutations(), isEmpty);
      expect((await database.getDeadlines()).single.toMap(), latest.toMap());
    });

    test('an in-flight import cannot replace a newer tombstone', () async {
      await pull(original, deleted: true);
      await expectLater(
        database.saveDeadlines([postponed]),
        throwsA(DeadlineEditConflict.deleted),
      );
      expect(await database.getDeadlines(), isEmpty);
      expect(await database.pendingSyncMutations(), isEmpty);
    });

    testWidgets('completion preserves a postponement, reminders and metadata', (
      tester,
    ) async {
      await open(tester);
      await tester.runAsync(() => pull(postponed));
      await submit(tester);
      expect(find.byType(OrbitDetailCard), findsNothing);
      await tester.runAsync(() async {
        await verifySaved({
          ...postponed.toSyncPayload(),
          'completedAt': now.toUtc().toIso8601String(),
        });
        final statistic = (await database.pendingSyncMutations(
          entityTypes: [SyncEntityType.statistic.name],
        )).single;
        expect(statistic.entity.id, 'ddl|${original.id}');
        expect(statistic.entity.payload['name'], postponed.title);
      });
    });

    testWidgets('editing the title keeps remote due, completion and archive', (
      tester,
    ) async {
      await open(tester, edit: true);
      final latest = postponed.copyWith(
        completedAt: now,
        archivedAt: now,
        archiveHidden: true,
        countsTowardStatistics: false,
      );
      await tester.runAsync(() => pull(latest));
      await submit(tester, edit: true);
      expect(find.text('Edit DDL'), findsNothing);
      await tester.runAsync(
        () => verifySaved({...latest.toSyncPayload(), 'title': 'My draft'}),
      );
    });

    for (final edit in [false, true]) {
      final operation = edit ? 'editing' : 'completion';
      testWidgets('deletion during $operation keeps the tombstone', (
        tester,
      ) async {
        await open(tester, edit: edit);
        await tester.runAsync(() => pull(original, deleted: true));
        await submit(tester, edit: edit);
        expect(find.textContaining('DDL was deleted'), findsOneWidget);
        if (edit) expect(find.text('My draft'), findsOneWidget);
        await tester.runAsync(() async {
          await reopen();
          expect(await database.getDeadlines(), isEmpty);
          final row = (await database.localDeadlineSyncEntities(
            includeDeleted: true,
          )).single;
          expect(row.deleted, isTrue);
          expect(row.revision, 2);
          expect(await database.pendingSyncMutations(), isEmpty);
        });
      });

      testWidgets('overlapping $operation changes require review', (
        tester,
      ) async {
        await open(tester, edit: edit);
        final latest = edit
            ? Deadline.fromSyncPayload({
                ...postponed.toSyncPayload(),
                'title': 'Remote draft',
              })
            : postponed.copyWith(
                completedAt: now.subtract(const Duration(hours: 1)),
              );
        await tester.runAsync(() => pull(latest));
        await submit(tester, edit: edit);
        expect(find.textContaining('DDL changed'), findsOneWidget);
        if (edit) expect(find.text('My draft'), findsOneWidget);
        await tester.runAsync(() async {
          await reopen();
          expect(
            (await database.getDeadlines()).single.toSyncPayload(),
            latest.toSyncPayload(),
          );
          expect(await database.pendingSyncMutations(), isEmpty);
        });
      });
    }
  });
}
