import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/data/repositories/schedule_repository.dart';
import 'package:orbit/features/grid/grid_batch_delete_dialog.dart';
import 'package:orbit/features/grid/session_range_utils.dart';
import 'package:orbit/features/grid/week_calendar_utils.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/course_operation.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/xlsx_parser.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

CourseSession _session({
  required String id,
  required DateTime startAt,
  required DateTime endAt,
}) {
  return CourseSession(
    id: id,
    classType: '一般課堂',
    room: 'C508',
    date: DateTime(startAt.year, startAt.month, startAt.day),
    weekday: startAt.weekday,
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

class _ReadOnlyRepository extends ScheduleRepository {
  _ReadOnlyRepository(AppDatabase database) : super(database, XlsxParser());

  @override
  Future<List<CourseSession>> getAllSessions() async => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late AppDatabase database;
  late ScheduleRepository repository;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('orbit_batch_delete_');
    database = await AppDatabase.open(tempDir.path);
    repository = ScheduleRepository(database, XlsxParser());
  });

  tearDown(() async {
    await database.close();
    await tempDir.delete(recursive: true);
  });

  for (final width in [320.0, 1100.0]) {
    testWidgets('both batch delete panels adapt at ${width.toInt()}dp', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 740);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            scheduleRepositoryProvider.overrideWithValue(
              _ReadOnlyRepository(database),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => showGridBatchDeleteDialog(
                    context,
                    ref,
                    displayedWeekStart: DateTime(2026, 6, 1),
                  ),
                  child: const Text('Open batch delete'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open batch delete'));
      await tester.pumpAndSettle();
      final handle = find.byType(OrbitBottomSheetHandle);
      final dialog = find.byType(Dialog);
      if (width == 320) {
        expect(tester.getSize(handle).height, 26);
      } else {
        expect(handle, findsNothing);
        expect(dialog, findsOneWidget);
      }
      await tester.tap(find.byKey(const Key('delete-by-course')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('grid-delete-preview')), findsOneWidget);
      if (width == 320) {
        expect(tester.getSize(handle).height, 26);
      } else {
        expect(handle, findsNothing);
        expect(dialog, findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  group('isSessionFullyInRange', () {
    final rangeStart = DateTime(2026, 6, 2, 8, 0);
    final rangeEnd = DateTime(2026, 6, 8, 18, 0);
    final session = _session(
      id: 'inside',
      startAt: DateTime(2026, 6, 3, 9, 0),
      endAt: DateTime(2026, 6, 3, 10, 0),
    );

    test('returns true when session is fully inside range', () {
      expect(isSessionFullyInRange(session, rangeStart, rangeEnd), isTrue);
    });

    test('returns false when session partially overlaps start', () {
      final partial = _session(
        id: 'partial-start',
        startAt: DateTime(2026, 6, 1, 9, 0),
        endAt: DateTime(2026, 6, 3, 10, 0),
      );
      expect(isSessionFullyInRange(partial, rangeStart, rangeEnd), isFalse);
    });

    test('returns false when session partially overlaps end', () {
      final partial = _session(
        id: 'partial-end',
        startAt: DateTime(2026, 6, 8, 17, 0),
        endAt: DateTime(2026, 6, 9, 10, 0),
      );
      expect(isSessionFullyInRange(partial, rangeStart, rangeEnd), isFalse);
    });

    test('returns false when session is completely outside', () {
      final outside = _session(
        id: 'outside',
        startAt: DateTime(2026, 6, 10, 9, 0),
        endAt: DateTime(2026, 6, 10, 10, 0),
      );
      expect(isSessionFullyInRange(outside, rangeStart, rangeEnd), isFalse);
    });
  });

  group('weeksOverlappingMonth', () {
    test('includes weeks crossing month start and end', () {
      final weeks = weeksOverlappingMonth(2026, 6);
      expect(weeks, isNotEmpty);
      expect(weeks.first, weekStartFor(DateTime(2026, 6, 1)));
      expect(weeks.last.weekday, DateTime.monday);
      expect(!weekEndDate(weeks.last).isBefore(DateTime(2026, 6, 1)), isTrue);
    });

    test('handles January with prior-year overlap week', () {
      final weeks = weeksOverlappingMonth(2026, 1);
      expect(weeks.first, weekStartFor(DateTime(2026, 1, 1)));
    });
  });

  group('weekHasSessions', () {
    test('detects sessions within week boundaries', () {
      final weekStart = weekStartFor(DateTime(2026, 6, 3));
      final sessions = [
        _session(
          id: 'in-week',
          startAt: DateTime(2026, 6, 4, 9, 0),
          endAt: DateTime(2026, 6, 4, 10, 0),
        ),
      ];
      expect(weekHasSessions(weekStart, sessions), isTrue);
    });

    test('returns false when no sessions in week', () {
      final weekStart = weekStartFor(DateTime(2026, 6, 3));
      final sessions = [
        _session(
          id: 'other-week',
          startAt: DateTime(2026, 6, 12, 9, 0),
          endAt: DateTime(2026, 6, 12, 10, 0),
        ),
      ];
      expect(weekHasSessions(weekStart, sessions), isFalse);
    });
  });

  group('defaultBatchDeleteRange', () {
    test('spans Monday 00:00 to Sunday 23:59', () {
      final weekStart = weekStartFor(DateTime(2026, 6, 4));
      final range = defaultBatchDeleteRange(weekStart);
      expect(range.start, DateTime(2026, 6, 1));
      expect(range.end, DateTime(2026, 6, 7, 23, 59));
    });
  });

  test(
    'deleteSessionsFullyInRange removes only fully contained sessions',
    () async {
      final rangeStart = DateTime(2026, 6, 2, 8, 0);
      final rangeEnd = DateTime(2026, 6, 8, 18, 0);
      await database.upsertSessions([
        _session(
          id: 'inside',
          startAt: DateTime(2026, 6, 3, 9, 0),
          endAt: DateTime(2026, 6, 3, 10, 0),
        ),
        _session(
          id: 'partial',
          startAt: DateTime(2026, 6, 1, 9, 0),
          endAt: DateTime(2026, 6, 3, 10, 0),
        ),
        _session(
          id: 'outside',
          startAt: DateTime(2026, 6, 10, 9, 0),
          endAt: DateTime(2026, 6, 10, 10, 0),
        ),
      ]);

      expect(
        await repository.countSessionsFullyInRange(rangeStart, rangeEnd),
        1,
      );

      final deleted = await repository.deleteSessionsFullyInRange(
        rangeStart,
        rangeEnd,
      );
      expect(deleted, 1);

      final remaining = await repository.getAllSessions();
      expect(remaining.map((s) => s.id).toSet(), {'partial', 'outside'});
    },
  );
  test(
    'ID deletion deduplicates, chunks large selections, preserves others and supports restore',
    () async {
      final start = DateTime(2026, 6, 3, 9);
      await database.setActiveSyncAccount(
        const SyncAccount(uid: 'batch-user', email: 'batch@example.com'),
      );
      await database.upsertSessions([
        for (var i = 0; i < 1205; i++)
          _session(
            id: 'large-$i',
            startAt: start.add(Duration(days: i)),
            endAt: start.add(Duration(days: i, hours: 1)),
          ),
        _session(
          id: 'keep',
          startAt: start.add(const Duration(hours: 2)),
          endAt: start.add(const Duration(hours: 3)),
        ),
      ]);
      final ids = [for (var i = 0; i < 1205; i++) 'large-$i'];
      expect(
        await repository.deleteSessionIds([...ids, ids.first, 'missing']),
        1205,
      );
      expect((await repository.getAllSessions()).map((s) => s.id), ['keep']);
      expect(await repository.deleteSessionIds(ids), 0);
      expect((await database.getDeletedSessions()).length, 1205);
      final deletes = (await database.pendingSyncMutations(
        limit: 2000,
        entityTypes: [SyncEntityType.courseSession.name],
      )).where((m) => m.operation == SyncOperation.delete).toList();
      expect(deletes.map((m) => m.entity.id).toSet(), ids.toSet());
      final restored = await repository.restoreDeletedSessions(ids);
      expect(restored.restored, 1205);
      expect(restored.skipped, 0);
      expect((await repository.getAllSessions()).length, 1206);
      expect(await database.restoreDeletedSessionIds(ids), 0);
      final pending = await database.pendingSyncMutations(
        limit: 2000,
        entityTypes: [SyncEntityType.courseSession.name],
      );
      expect(pending.length, 1206);
      expect(pending.every((m) => m.operation == SyncOperation.upsert), isTrue);
    },
  );

  test('batch restore accepts only one session in the same slot', () async {
    final start = DateTime(2026, 6, 3, 9);
    const ids = ['c', 'b', 'a'];
    await database.upsertSessions([
      for (final id in ids)
        _session(
          id: id,
          startAt: start,
          endAt: start.add(const Duration(hours: 1)),
        ),
    ]);
    expect(await repository.deleteSessionIds(ids), 3);

    final result = await repository.restoreDeletedSessions(ids);
    expect(result.restored, 1);
    expect(result.skippedById, {
      'b': RestoreSkipReason.timeConflict,
      'c': RestoreSkipReason.timeConflict,
    });
    expect((await repository.getAllSessions()).single.id, 'a');
    expect((await database.getDeletedSessions()).map((s) => s.id).toSet(), {
      'b',
      'c',
    });
  });
}
