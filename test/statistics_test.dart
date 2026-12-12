import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/statistics/statistics_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/statistics.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/import_providers.dart';
import 'package:orbit/providers/statistics_providers.dart';
import 'package:orbit/services/course_color_utils.dart';
import 'package:orbit/services/schedule_backup_service.dart';
import 'package:orbit/services/semester_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

CourseSession lesson(String id, DateTime start) => CourseSession(
  id: id,
  classType: '',
  room: 'A1',
  date: start,
  weekday: start.weekday,
  courseName: 'Math',
  courseCode: 'M',
  section: '1',
  startAt: start,
  endAt: start.add(const Duration(minutes: 90)),
  teachers: const [],
  faculty: '',
  semester: '2026',
);

class _StatisticsConfiguration extends ImportConfigurationNotifier {
  _StatisticsConfiguration(this.initial);

  final ImportConfiguration initial;

  @override
  Future<ImportConfiguration> build() async => initial;

  void show(ImportConfiguration configuration) =>
      state = AsyncData(configuration);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late AppDatabase db;
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('orbit_statistics_');
    db = await AppDatabase.open(dir.path);
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });
  Future<OrbitStatistics> stats() async =>
      OrbitStatistics(records: await db.statisticsRecords());

  test('learned courses use the same appearance key as live sessions', () {
    final course = lesson('sample', DateTime(2025, 9, 1));
    for (final (term, code, name) in [
      ('2609', '  CS120  ', 'Computing'),
      ('named|abcdef', 'M1', 'Math | Applied'),
      ('calendar|2025|autumn', '  ', '  Music | Theory  '),
      ('manual|plan', ' Lab|1 ', 'Lab'),
    ]) {
      final session = course.copyWith(courseCode: code, courseName: name);
      final stats = OrbitStatistics(
        records: [
          {
            'kind': 'course',
            'counted': true,
            'semester': 'Fall',
            'semesterId': term,
            'courseKey': '$term|$code|$name',
            'name': name,
          },
        ],
      );
      expect(stats.learnedCourses.single.iconKey, courseColorKey(session));
    }
  });

  test('renamed terms and legacy keys retain usable course icon keys', () {
    final stats = OrbitStatistics(
      records: [
        for (final key in ['Old term| CS120 |Computing', 'legacy'])
          {
            'kind': 'course',
            'counted': true,
            'semester': 'Renamed',
            'courseKey': key,
            'name': 'Computing',
          },
      ],
    );
    expect(
      stats.learnedCourses.map((course) => course.iconKey),
      unorderedEquals(['CS120', 'Computing']),
    );
  });

  testWidgets(
    'statistics and View all follow icon changes for purged and archived courses',
    (tester) async {
      SharedPreferences.setMockInitialValues({'statistics_semester_v1': 'all'});
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          importConfigurationProvider.overrideWith(
            () => _StatisticsConfiguration(const ImportConfiguration()),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() async {
        await db.upsertSessions([
          lesson('deleted', DateTime(2025, 9, 1)).copyWith(courseCode: ' M '),
          lesson('archived', DateTime(2025, 9, 2)).copyWith(
            courseName: 'Art',
            courseCode: '',
            archivedAt: DateTime(2025, 10),
            archiveHidden: true,
          ),
          lesson(
            'default',
            DateTime(2025, 9, 3),
          ).copyWith(courseName: 'History', courseCode: 'H'),
        ]);
        await db.deleteSessionById('deleted');
        expect(await db.purgeAllDeleted(), 1);
        await container.read(statisticsSnapshotProvider.notifier).refresh();
      });
      final icons = container.read(courseIconOverridesProvider.notifier);
      await icons.setIcon('M', 'calculate');
      await icons.setIcon('Art', 'palette');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: StatisticsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('View all'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      void expectIcon(String title, IconData expected) {
        final row = tester.widget<ListTile>(
          find.widgetWithText(ListTile, title),
        );
        expect((row.leading! as Icon).icon, expected, reason: title);
      }

      void expectCourses() {
        expectIcon('Math', Icons.calculate);
        expectIcon('Art', Icons.palette);
        expectIcon('History', Icons.school_outlined);
      }

      expectCourses();
      await tester.tap(find.text('View all'));
      await tester.pumpAndSettle();
      expect(find.byType(FinishedCoursesPage), findsOneWidget);
      expectCourses();

      await icons.clearIcon('M');
      await tester.pumpAndSettle();
      expectIcon('Math', Icons.school_outlined);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expectIcon('Math', Icons.school_outlined);
      await icons.setIcon('M', 'code');
      await tester.pumpAndSettle();
      expectIcon('Math', Icons.code);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('January preparation cannot steal the current autumn term', () async {
    SharedPreferences.setMockInitialValues({});
    final now = DateTime(2026, 12, 12);
    final courses = [
      lesson('fall', DateTime(2026, 9, 7)).copyWith(semester: '2609'),
      lesson('final', DateTime(2027, 1, 29)).copyWith(semester: '2609'),
      lesson('early', DateTime(2027, 1, 23)).copyWith(semester: '2702'),
      lesson('spring', DateTime(2027, 3)).copyWith(semester: '2702'),
    ];
    for (final sessions in [courses, courses.reversed.toList()]) {
      final terms = SemesterService(sessions: sessions);
      expect(terms.semesters, hasLength(2));
      expect(terms.current(now).name, '2609');
      expect(terms.current(DateTime(2027, 1, 25)).name, '2609');
      final spring = terms.current(DateTime(2027, 2));
      expect(spring.name, '2702');
      expect(spring.start, DateTime(2027, 1, 23));
      expect(spring.contains(now), isFalse);
    }
    final restored = SemesterService(
      plans: [
        SemesterPlan(
          id: 'legacy',
          name: '2702',
          source: 'inferred',
          firstWeekMonday: DateTime(2026, 8, 3),
          rangeStart: DateTime(2026, 8),
          rangeEnd: DateTime(2027, 1, 31),
        ),
      ],
      sessions: courses,
    );
    expect(restored.current(now).name, '2609');
    expect(restored.resolve(id: 'legacy')!.start, DateTime(2027, 1, 23));
    expect(
      SemesterService.namedId('2702', DateTime(2027, 1, 23)),
      SemesterService.namedId('2702', DateTime(2027, 3)),
    );
    await db.upsertSessions(courses);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        currentTimeClockProvider.overrideWithValue(() => now),
        importConfigurationProvider.overrideWith(
          () => _StatisticsConfiguration(const ImportConfiguration()),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container
        .read(statisticsSnapshotProvider.notifier)
        .refresh(reconcile: true);
    final snapshot = container.read(statisticsSnapshotProvider).requireValue;
    expect(snapshot.currentSemester.name, '2609');
    expect(snapshot.totals.attendedSessions, 1);
    expect(snapshot.options, hasLength(2));
  });

  test('session and record spans precede natural month tie breaking', () {
    final terms = SemesterService(
      sessions: [
        lesson('spring', DateTime(2026, 3)).copyWith(semester: '2602'),
        lesson('summer', DateTime(2026, 6, 1)).copyWith(semester: '2606'),
        lesson('outlier', DateTime(2026, 8)).copyWith(semester: '2702'),
      ],
      records: [
        {'kind': 'exam', 'semester': '2606', 'startAt': '2026-07-20'},
        {'kind': 'course', 'semester': '2602', 'startAt': '2026-06-10'},
      ],
    );
    expect(terms.current(DateTime(2026, 6, 9)).name, '2602');
    expect(terms.current(DateTime(2026, 6, 11)).name, '2606');
    expect(terms.currentCode(['2602', '2606'], DateTime(2026, 6, 11)), '2606');
    expect(terms.current(DateTime(2026, 7, 3)).name, '2606');
    expect(terms.resolve(name: '2702')!.start, DateTime(2027, 2));
  });

  testWidgets(
    'the statistics route renders from the background cache on entry and reentry',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'statistics_semester_v1': 'old-plan',
      });
      final clock = DateTime(2026, 10, 1);
      final monday = DateTime(2026, 9, 7);
      ImportConfiguration configuration(String name) => ImportConfiguration(
        semesters: [
          SemesterPlan(id: 'old-plan', name: name, firstWeekMonday: monday),
          SemesterPlan(
            id: 'manual-plan',
            name: name,
            firstWeekMonday: monday,
            source: 'manual',
          ),
        ],
      );
      final config = _StatisticsConfiguration(configuration('2609'));
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          currentTimeClockProvider.overrideWithValue(() => clock),
          importConfigurationProvider.overrideWith(() => config),
        ],
      );
      addTearDown(container.dispose);
      final visible = ValueNotifier(false);
      addTearDown(visible.dispose);
      CourseSession course(String id, String semesterId) =>
          lesson(id, monday).copyWith(semester: '2609', semesterId: semesterId);
      await tester.runAsync(
        () => db.upsertSessions([
          course('imported-class', 'old-plan'),
          course('manual-class', 'manual-plan'),
        ]),
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: StatisticsLifecycleHost(
              child: ValueListenableBuilder(
                valueListenable: visible,
                builder: (_, show, _) => show
                    ? const StatisticsPage()
                    : const Scaffold(body: Text('Other screen')),
              ),
            ),
          ),
        ),
      );

      StatisticsSnapshot? cached() =>
          container.read(statisticsSnapshotProvider).valueOrNull;
      Future<void> waitFor(bool Function(StatisticsSnapshot) condition) async {
        for (var attempt = 0; attempt < 40; attempt++) {
          final snapshot = cached();
          if (snapshot != null && condition(snapshot)) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        fail('The expected statistics snapshot was never published');
      }

      await waitFor((snapshot) => snapshot.totals.activeDays == 1);
      expect(cached()?.selection, 'manual-plan');
      expect(cached()?.totals.attendedSessions, 2);
      expect(cached()?.totals.learnedCourses, hasLength(1));
      visible.value = true;
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Classes attended'), findsOneWidget);
      expect(
        tester
            .widget<DropdownButtonFormField<String>>(
              find.byType(DropdownButtonFormField<String>),
            )
            .initialValue,
        'manual-plan',
      );
      expect(
        cached()?.options.where((option) => option.name == '2609'),
        hasLength(1),
      );

      visible.value = false;
      await tester.pump();
      await tester.runAsync(
        () => db.upsertSessions([course('new-class', 'old-plan')]),
      );
      await waitFor((snapshot) => snapshot.totals.attendedSessions == 3);
      config.show(configuration('Fall term'));
      await waitFor(
        (snapshot) => snapshot.selectedSemester?.name == 'Fall term',
      );

      visible.value = true;
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Fall term'), findsOneWidget);
      expect(cached()?.totals.attendedSessions, 3);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'activity dates deduplicate, first date does not invent activity',
    () async {
      await db.refreshStatistics(
        now: DateTime(2026, 1, 2),
        recordActivity: true,
      );
      await db.refreshStatistics(
        now: DateTime(2026, 1, 2, 23),
        recordActivity: true,
      );
      await db.refreshStatistics(
        now: DateTime(2026, 1, 3),
        recordActivity: true,
      );
      await db.setFirstUsedDate(DateTime(2020, 1, 1));
      expect((await stats()).activeDays, 2);
      expect((await stats()).firstUsedDate, '2020-01-01');
    },
  );
  test(
    'first-use date is stored separately and converges across devices',
    () async {
      await db.setActiveSyncAccount(
        const SyncAccount(uid: 'one', email: 'a@b.c'),
      );
      await db.refreshStatistics(
        now: DateTime(2026, 3, 1),
        recordActivity: true,
      );
      expect(
        (await db.statisticsRecords()).where((r) => r['kind'] == 'profile'),
        hasLength(1),
      );
      await db.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.statistic,
          id: 'profile',
          payload: {
            'kind': 'profile',
            'firstUsedDate': '2026-01-01',
            'firstUsedDateAutomatic': true,
            'updatedAt': '2026-02-01T00:00:00Z',
          },
        ),
      ]);
      expect((await stats()).firstUsedDate, '2026-01-01');
      expect((await stats()).activeDays, 1);
      await db.setFirstUsedDate(DateTime(2026, 2, 1));
      await db.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.statistic,
          id: 'profile',
          payload: {
            'kind': 'profile',
            'firstUsedDate': '2025-01-01',
            'firstUsedDateAutomatic': true,
            'updatedAt': '2099-02-01T00:00:00Z',
          },
        ),
      ]);
      expect((await stats()).firstUsedDate, '2026-02-01');
    },
  );
  test(
    'restored edited courses publish their stable statistics source',
    () async {
      await db.setActiveSyncAccount(
        const SyncAccount(uid: 'one', email: 'a@b.c'),
      );
      await db.restoreUserBackup(
        sessions: [lesson('edited', DateTime(2025, 1, 1, 9))],
        aliases: {'edited': 'original'},
        replace: true,
      );
      final course = (await db.pendingSyncMutations()).firstWhere(
        (m) => m.entity.type == SyncEntityType.courseSession,
      );
      expect(course.entity.payload['statisticsSourceId'], 'original');
      await db.refreshStatistics();
      expect(
        (await db.statisticsRecords())
            .where((r) => r['kind'] == 'course')
            .single['id'],
        'course|original',
      );
    },
  );
  test(
    'editing an ended lesson before reconciliation preserves its completion',
    () async {
      final original = lesson('original', DateTime(2025, 1, 1, 9));
      await db.upsertSessions([original]);
      await db.updateSessionWithIdChange(
        'original',
        lesson('edited', DateTime(2099, 1, 1, 9)),
      );
      await db.refreshStatistics();
      expect((await stats()).attendedSessions, 1);
      expect((await stats()).classMinutes, 90);
    },
  );
  test('legacy remote deletion retires pending course statistics', () async {
    await db.setActiveSyncAccount(
      const SyncAccount(uid: 'one', email: 'a@b.c'),
    );
    await db.upsertSessions([
      lesson('past', DateTime(2025, 1, 1, 9)),
      lesson('future', DateTime(2099, 1, 1, 9)),
    ]);
    await db.refreshStatistics();
    expect((await stats()).learnedCourses, isEmpty);
    await db.applyRemoteEntities([
      const SyncEntity(
        type: SyncEntityType.courseSession,
        id: 'future',
        deleted: true,
        payload: {},
        revision: 1,
      ),
    ]);
    await db.refreshStatistics();
    expect((await stats()).learnedCourses, hasLength(1));
    expect((await stats()).attendedSessions, 1);
  });
  test('backfill, future lessons and stable edited identities', () async {
    final past = lesson('old', DateTime(2025, 1, 1, 9));
    await db.upsertSessions([past]);
    await db.refreshStatistics();
    await db.refreshStatistics();
    expect((await stats()).attendedSessions, 1);
    expect((await stats()).classMinutes, 90);
    expect((await stats()).learnedCourses, hasLength(1));
    await db.updateSessionWithIdChange(
      'old',
      past.copyWith(id: 'changed', room: 'A2'),
    );
    await db.refreshStatistics();
    expect((await stats()).attendedSessions, 1);
    await db.upsertSessions([lesson('future', DateTime(2099, 1, 1, 9))]);
    await db.refreshStatistics();
    expect((await stats()).learnedCourses, isEmpty);
    await db.deleteSessionById('future');
    await db.refreshStatistics();
    expect((await stats()).learnedCourses, hasLength(1));
  });
  test(
    'delete keeps statistics by default, exclusion restores with course',
    () async {
      await db.upsertSessions([lesson('a', DateTime(2025, 1, 1, 9))]);
      await db.deleteSessionById('a');
      expect((await stats()).attendedSessions, 1);
      await db.restoreDeletedSessionIds(['a']);
      await db.deleteSessionById('a', deleteStatistics: true);
      expect((await stats()).attendedSessions, 0);
      await db.refreshStatistics();
      expect((await stats()).attendedSessions, 0);
      await db.restoreDeletedSessionIds(['a']);
      expect((await stats()).attendedSessions, 1);
      await db.deleteSessionById('a', deleteStatistics: true);
      await db.purgeAllDeleted();
      expect((await stats()).attendedSessions, 0);
    },
  );
  test(
    'excluded DDLs never count; reopening and completing only count once',
    () async {
      final d = Deadline(
        id: 'a',
        subject: 'Math',
        title: 'Work',
        dueAt: DateTime(2025),
        leadMinutes: const [60],
        completedAt: DateTime(2025),
      );
      final excluded = Deadline(
        id: 'b',
        subject: 'Math',
        title: 'Copy',
        dueAt: DateTime(2025),
        leadMinutes: const [60],
        completedAt: DateTime(2025),
        countsTowardStatistics: false,
      );
      await db.saveDeadlines([d, excluded]);
      await db.refreshStatistics();
      expect((await stats()).completedDeadlines, 1);
      await db.saveDeadline(d.copyWith(clearCompleted: true));
      // Completion must be recorded without waiting for lifecycle reconciliation.
      expect((await stats()).completedDeadlines, 1);
      await db.refreshStatistics();
      expect((await stats()).completedDeadlines, 1);
      await db.saveDeadline(d.copyWith(completedAt: DateTime(2026)));
      await db.refreshStatistics();
      expect((await stats()).completedDeadlines, 1);
      expect(
        Deadline.fromSyncPayload(
          excluded.toSyncPayload(),
        ).countsTowardStatistics,
        isFalse,
      );
    },
  );
  test(
    'same-name terms combine course, exam and deadline statistics',
    () async {
      await db.upsertSessions([
        lesson(
          'imported',
          DateTime(2026, 9, 9, 9),
        ).copyWith(semester: '2609', semesterId: 'import-plan'),
        lesson('wemust', DateTime(2026, 8, 13, 9)).copyWith(semester: ' 2609 '),
        lesson('exam', DateTime(2026, 12, 17, 9)).copyWith(
          semester: '2609',
          semesterId: 'manual-plan',
          kind: SessionKind.exam,
        ),
      ]);
      final deadlineDates = [
        DateTime(2027, 2, 12, 12),
        DateTime(2027, 4, 4, 12),
      ];
      await db.saveDeadlines([
        for (final date in deadlineDates)
          Deadline(
            id: date.toIso8601String(),
            subject: 'Math',
            title: 'Assignment',
            dueAt: date,
            completedAt: date,
            leadMinutes: const [],
          ),
      ]);
      await db.refreshStatistics(now: DateTime(2027, 5));
      final records = await db.statisticsRecords();
      final semesters = SemesterService(
        plans: [
          SemesterPlan(
            id: 'import-plan',
            name: ' 2609 ',
            firstWeekMonday: DateTime(2026, 9, 7),
            rangeStart: DateTime(2026, 8, 31),
            rangeEnd: DateTime(2027, 2, 14),
          ),
          SemesterPlan(
            id: 'manual-plan',
            name: '2609',
            firstWeekMonday: DateTime(2026, 9, 7),
            rangeStart: DateTime(2026, 9, 7),
            rangeEnd: DateTime(2027, 1, 3),
            source: 'manual',
          ),
        ],
        records: records,
        sessions: await db.getAllSessions(),
      );
      final selected = semesters.semesters.single;
      expect(selected.name, '2609');
      expect(selected.id, 'manual-plan');
      // The August 13 outlier cannot expand an explicitly configured range.
      expect(selected.start, DateTime(2026, 8, 31));
      expect(selected.end, DateTime(2027, 2, 14));
      expect(semesters.canonicalId('import-plan'), selected.id);
      expect(
        semesters.canonicalId(
          SemesterService.namedId('2609', DateTime(2026, 8, 13)),
        ),
        selected.id,
      );
      final combined = OrbitStatistics(
        records: [
          for (final record in records)
            if (semesters.recordSemester(record) == selected.id) record,
        ],
      );
      expect(combined.attendedSessions, 2);
      expect(combined.classMinutes, 180);
      expect(combined.completedExams, 1);
      expect(combined.completedDeadlines, 1);
    },
  );

  test('imported terms outrank inferred variants of the same Chinese name', () {
    final semesters = SemesterService(
      plans: [
        SemesterPlan(
          id: 'a-inferred',
          name: '2026年 秋季学期',
          firstWeekMonday: DateTime(2026, 8, 31),
          rangeStart: DateTime(2026, 8, 20),
          rangeEnd: DateTime(2027, 1, 31),
          source: 'inferred',
        ),
        SemesterPlan(
          id: 'z-imported',
          name: ' 2026年  秋季学期 ',
          firstWeekMonday: DateTime(2026, 9, 7),
          rangeStart: DateTime(2026, 9, 1),
          rangeEnd: DateTime(2027, 2, 7),
          source: 'imported',
        ),
      ],
    );
    final selected = semesters.semesters.single;
    expect(selected.id, 'z-imported');
    expect(selected.start, DateTime(2026, 8, 20));
    expect(selected.end, DateTime(2027, 2, 7));
    expect(semesters.resolve(id: 'a-inferred'), same(selected));
    expect(semesters.resolve(name: '2026年 秋季学期'), same(selected));
    expect(semesters.current(DateTime(2026, 8, 21)), same(selected));
  });

  test(
    'guest and previous account activity carry over without duplicate days',
    () async {
      await db.refreshStatistics(
        now: DateTime(2025, 1, 1),
        recordActivity: true,
      );
      await db.setActiveSyncAccount(
        const SyncAccount(uid: 'one', email: 'a@b.c'),
      );
      await db.mergeGuestStatistics('one');
      expect((await stats()).activeDays, 1);
      await db.refreshStatistics(
        now: DateTime(2025, 1, 2),
        recordActivity: true,
      );
      await db.setActiveSyncAccount(
        const SyncAccount(uid: 'two', email: 'b@b.c'),
        resetState: true,
      );
      await db.refreshStatistics(
        now: DateTime(2025, 1, 3),
        recordActivity: true,
      );
      await db.refreshStatistics(
        now: DateTime(2025, 1, 2),
        recordActivity: true,
      );
      expect(await db.statisticsRecords(owner: 'one'), isEmpty);
      expect((await stats()).activeDays, 3);
      await db.setActiveSyncAccount(
        const SyncAccount(uid: 'one', email: 'a@b.c'),
        resetState: true,
      );
      await db.mergeGuestStatistics('one');
      expect((await stats()).activeDays, 3);
      expect(await db.statisticsRecords(owner: 'two'), isEmpty);
      await db.setActiveSyncAccount(null);
      expect((await stats()).activeDays, 3);
      expect((await stats()).firstUsedDate, '2025-01-01');
      expect(await db.localStatisticsSyncEntities(), isEmpty);
    },
  );
  test(
    'active WebDAV statistics adopt legacy records and source-only claims once',
    () async {
      const account = SyncAccount(uid: 'webdav:account_1', email: 'webdav');
      const legacy = 'legacy_account_uid';
      final start = DateTime(2025, 1, 1, 9);
      await db.setActiveSyncAccount(account);
      await db.upsertSessions([lesson('source-only', start)]);
      await db.refreshStatistics(now: DateTime(2025, 2));
      final pending = await db.pendingSyncMutations();
      await db.acknowledgeSyncMutations({
        for (final mutation in pending) mutation.mutationId: 1,
      });

      final path = db.path;
      await db.close();
      final raw = await databaseFactory.openDatabase(path);
      try {
        await raw.delete('statistics_records');
        final course = {
          'kind': 'course',
          'name': 'Math',
          'semester': '2026',
          'courseKey': '2026|M|Math',
          'minutes': 90,
          'counted': true,
          'updatedAt': '2025-01-02T00:00:00Z',
        };
        Future<void> record(
          String owner,
          String id,
          Map<String, dynamic> payload,
        ) => raw.insert('statistics_records', {
          'owner': owner,
          'id': id,
          'payload': jsonEncode(payload),
        });

        await record('guest', 'course|guest-only', course);
        await record(legacy, 'course|overlap', course);
        await record(account.uid, 'course|overlap', {
          ...course,
          'name': 'Updated Math',
          'counted': false,
          'updatedAt': '2025-01-03T00:00:00Z',
        });
        await record('guest', 'course|excluded', course);
        await record(account.uid, 'course|excluded', {
          ...course,
          'excluded': true,
          'updatedAt': '2025-01-04T00:00:00Z',
        });
        await record(account.uid, 'course|excluded-later', {
          ...course,
          'excluded': true,
        });
        await record(legacy, 'course|excluded-later', {
          ...course,
          'excluded': true,
          'updatedAt': '2025-01-05T00:00:00Z',
        });
        await record(legacy, 'ddl|legacy', {
          'kind': 'ddl',
          'name': 'Completed homework',
          'completedAt': '2025-01-02T00:00:00Z',
          'updatedAt': '2025-01-02T00:00:00Z',
        });
        expect(await raw.update('statistics_sources', {'owner': legacy}), 1);
      } finally {
        await raw.close();
      }
      db = await AppDatabase.open(dir.path);

      final preview = await db.localStatisticsSyncEntities(allOwners: true);
      expect(
        preview.map((entity) => entity.id),
        unorderedEquals([
          'course|guest-only',
          'course|overlap',
          'course|excluded',
          'course|excluded-later',
          'ddl|legacy',
        ]),
      );
      var changes = 0;
      final subscription = db.syncChanges.listen((_) => changes++);
      try {
        await db.refreshStatistics(now: DateTime(2025, 2));
        final healed = await stats();
        expect(healed.attendedSessions, 3);
        expect(healed.completedDeadlines, 1);
        final records = {
          for (final record in healed.records) record['id']: record,
        };
        expect(records['course|overlap'], containsPair('name', 'Updated Math'));
        expect(
          records['course|overlap'],
          containsPair('updatedAt', '2025-01-03T00:00:00Z'),
        );
        expect(records['course|excluded'], containsPair('excluded', true));
        expect(
          records['course|excluded-later'],
          containsPair('updatedAt', '2025-01-05T00:00:00Z'),
        );
        expect(await db.statisticsRecords(owner: 'guest'), isEmpty);
        expect(await db.statisticsRecords(owner: legacy), isEmpty);

        final repairs = await db.pendingSyncMutations();
        expect(
          repairs.map((mutation) => mutation.entity.id),
          unorderedEquals([
            'course|guest-only',
            'course|excluded-later',
            'course|overlap',
            'course|source-only',
            'ddl|legacy',
          ]),
        );
        await db.refreshStatistics(now: DateTime(2025, 2));
        await db.mergeGuestStatistics(account.uid);
        expect((await stats()).records, unorderedEquals(healed.records));
        expect(
          (await db.pendingSyncMutations()).map(
            (mutation) => mutation.mutationId,
          ),
          unorderedEquals(repairs.map((mutation) => mutation.mutationId)),
        );
        expect(changes, 1);
      } finally {
        await subscription.cancel();
      }
    },
  );
  test(
    'sign-out retains history and queues offline statistic changes for the same account',
    () async {
      const account = SyncAccount(uid: 'one', email: 'a@b.c');
      final firstDay = DateTime(2025, 1, 1, 9);
      final later = DateTime(2099, 5, 2, 9);
      Deadline completedDdl(String id, {bool counts = true}) => Deadline(
        id: id,
        subject: 'Math',
        title: id,
        dueAt: firstDay,
        leadMinutes: const [60],
        completedAt: firstDay,
        countsTowardStatistics: counts,
      );
      final pendingDdl = Deadline(
        id: 'pending-ddl',
        subject: 'Math',
        title: 'Pending homework',
        dueAt: later,
        leadMinutes: const [60],
      );
      await db.setActiveSyncAccount(account);
      await db.upsertSessions([
        lesson('old-course', firstDay),
        lesson('old-exam', firstDay).copyWith(kind: SessionKind.exam),
        lesson('pending-course', later),
      ]);
      await db.saveDeadline(completedDdl('old-ddl'));
      await db.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.deadline,
          id: pendingDdl.id,
          payload: pendingDdl.toSyncPayload(),
        ),
      ], accountUid: account.uid);
      await db.refreshStatistics(
        now: firstDay.add(const Duration(hours: 2)),
        recordActivity: true,
      );

      await db.setActiveSyncAccount(null);
      final history = await stats();
      expect(history.activeDays, 1);
      expect(history.attendedSessions, 1);
      expect(history.completedExams, 1);
      expect(history.completedDeadlines, 1);

      await db.upsertSessions([
        lesson('offline-course', firstDay.add(const Duration(days: 1))),
      ]);
      await db.saveDeadlines([
        pendingDdl.copyWith(completedAt: later),
        completedDdl('offline-ddl'),
        completedDdl('not-counted', counts: false),
      ]);
      await db.refreshStatistics(
        now: later.add(const Duration(days: 1)),
        recordActivity: true,
      );
      final offline = await stats();
      expect(offline.activeDays, 2);
      expect(offline.attendedSessions, 3);
      expect(offline.classMinutes, 270);
      expect(offline.completedExams, 1);
      expect(offline.completedDeadlines, 3);
      expect(await db.hasGuestStatistics(), isFalse);
      final pendingStatistics = (await db.pendingSyncMutations())
          .where((m) => m.entity.type == SyncEntityType.statistic)
          .map((m) => m.entity.id);
      expect(
        pendingStatistics,
        containsAll([
          'course|pending-course',
          'course|offline-course',
          'ddl|pending-ddl',
          'ddl|offline-ddl',
        ]),
      );

      await db.setActiveSyncAccount(account);
      await db.refreshStatistics(now: later.add(const Duration(days: 1)));
      expect((await stats()).records, unorderedEquals(offline.records));
    },
  );
  test(
    'offline reconciliation can update a historical claim after its binding is cleared',
    () async {
      const account = SyncAccount(uid: 'one', email: 'a@b.c');
      await db.setActiveSyncAccount(account);
      await db.upsertSessions([lesson('upcoming', DateTime(2099, 5, 1, 9))]);
      await db.refreshStatistics(now: DateTime(2099, 5, 1));
      await db.setActiveSyncAccount(null, clearBinding: true);
      await db.refreshStatistics(now: DateTime(2099, 5, 2));
      expect((await stats()).attendedSessions, 1);
      expect(
        (await db.statisticsRecords(owner: account.uid)).single['counted'],
        isTrue,
      );
      expect(await db.statisticsRecords(owner: 'guest'), isEmpty);
      expect(await db.pendingSyncMutations(), isEmpty);

      await db.deleteSessionById('upcoming', deleteStatistics: true);
      expect((await stats()).attendedSessions, 0);
      await db.restoreDeletedSessionIds(['upcoming']);
      expect((await stats()).attendedSessions, 1);
    },
  );
  test(
    'remote duplicate days union and older changes cannot undo exclusion',
    () async {
      await db.setActiveSyncAccount(
        const SyncAccount(uid: 'one', email: 'a@b.c'),
      );
      final day = SyncEntity(
        type: SyncEntityType.statistic,
        id: 'day|2025-01-01',
        payload: {
          'kind': 'day',
          'date': '2025-01-01',
          'updatedAt': '2025-01-01T00:00:00Z',
        },
      );
      await db.applyRemoteEntities([day, day]);
      expect((await stats()).activeDays, 1);
      final record = {
        'kind': 'course',
        'name': 'Math',
        'semester': '2026',
        'courseKey': 'M',
        'minutes': 90,
        'counted': true,
        'excluded': true,
        'updatedAt': '2026-01-02T00:00:00Z',
      };
      await db.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.statistic,
          id: 'course|a',
          payload: record,
        ),
      ]);
      await db.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.statistic,
          id: 'course|a',
          payload: {...record, 'updatedAt': '2026-01-04T00:00:00Z'},
        ),
      ]);
      await db.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.statistic,
          id: 'course|a',
          payload: {
            ...record,
            'excluded': false,
            'updatedAt': '2026-01-03T00:00:00Z',
          },
        ),
      ]);
      expect((await stats()).attendedSessions, 0);
    },
  );
  test(
    'current backup round trip includes trash and statistics; repeated restore is idempotent',
    () async {
      await db.upsertSessions([lesson('a', DateTime(2025, 1, 1, 9))]);
      await db.deleteSessionById('a');
      final service = ScheduleBackupService();
      final backup = service.decodeBackup(
        service.encodeToJson(
          await db.getAllSessions(includeDeleted: true),
          statistics: await db.statisticsRecords(),
        ),
      );
      expect(backup.version, ScheduleBackupService.backupVersion);
      expect(backup.sessions.single.deletedAt, isNotNull);
      await db.restoreUserBackup(
        sessions: backup.sessions,
        statistics: backup.statistics,
      );
      await db.restoreUserBackup(
        sessions: backup.sessions,
        statistics: backup.statistics,
      );
      expect((await db.getDeletedSessions()), hasLength(1));
      expect((await stats()).attendedSessions, 1);
    },
  );
  test(
    'settings failure rolls back courses, DDLs, statistics and sync mutations',
    () async {
      await db.setActiveSyncAccount(
        const SyncAccount(uid: 'one', email: 'a@b.c'),
      );
      await db.upsertSessions([lesson('a', DateTime(2025, 1, 1, 9))]);
      await db.refreshStatistics();
      final pending = await db.pendingSyncMutationCount();
      await expectLater(
        db.restoreUserBackup(
          sessions: [lesson('b', DateTime(2025, 2, 1, 9))],
          statistics: const [],
          replace: true,
          deleteStatistics: true,
          restoreSettings: () async => throw StateError('test write failure'),
        ),
        throwsStateError,
      );
      expect((await db.getAllSessions()).single.id, 'a');
      expect((await stats()).attendedSessions, 1);
      expect(await db.pendingSyncMutationCount(), pending);
    },
  );
  test(
    'writes publish their own statistics without an extra refresh',
    () async {
      await db.updateSession(lesson('ended', DateTime(2025, 3, 1, 9)));
      expect((await stats()).attendedSessions, 1);
      expect((await stats()).classMinutes, 90);

      await db.updateSession(lesson('later', DateTime(2099, 3, 1, 9)));
      final courses = (await db.statisticsRecords())
          .where((r) => r['kind'] == 'course')
          .toList();
      expect(courses, hasLength(2));
      expect((await stats()).attendedSessions, 1);
    },
  );
  test(
    'replacing the whole timetable publishes statistics for imported rows',
    () async {
      await db.replaceAllActiveSessions([
        lesson('imported', DateTime(2025, 4, 1, 9)),
      ]);
      expect((await stats()).attendedSessions, 1);
      expect((await stats()).learnedCourses, hasLength(1));
    },
  );
  test(
    'signing out does not let guest hijack bound courses or mark them withdrawn',
    () async {
      const account = SyncAccount(uid: 'one', email: 'a@b.c');
      await db.setActiveSyncAccount(account);
      final futureLesson = lesson('future-1', DateTime(2099, 5, 1, 9));
      await db.applyRemoteEntities([
        SyncEntity(
          type: SyncEntityType.courseSession,
          id: futureLesson.id,
          payload: courseSessionSyncPayload(futureLesson),
          revision: 1,
        ),
        SyncEntity(
          type: SyncEntityType.deadline,
          id: 'ddl-1',
          payload: Deadline(
            id: 'ddl-1',
            subject: 'Math',
            title: 'HW1',
            dueAt: DateTime(2099, 5, 2),
            leadMinutes: const [60],
          ).toSyncPayload(),
          revision: 1,
        ),
      ], accountUid: account.uid);
      await db.refreshStatistics(now: DateTime(2026, 1, 1));

      // Sign out without clearing local timetable, then run guest statistics after lesson ends.
      await db.setActiveSyncAccount(null);
      await db.refreshStatistics(
        now: DateTime(2099, 6, 1),
        recordActivity: true,
      );
      expect(
        (await db.statisticsRecords(
          owner: 'guest',
        )).where((r) => r['kind'] == 'course'),
        isEmpty,
      );

      // Re-signing in preserves the lesson previously counted offline.
      await db.setActiveSyncAccount(account);
      await db.refreshStatistics(now: DateTime(2099, 6, 1));
      final courseRecord = (await db.statisticsRecords(
        owner: account.uid,
      )).firstWhere((r) => r['id'] == 'course|future-1');
      expect(courseRecord['counted'], isTrue);
      expect(courseRecord['withdrawn'], isNot(true));
      expect((await stats()).attendedSessions, 1);
    },
  );
  test(
    'refreshStatistics self-heals guest-hijacked source and clears false withdrawn flag',
    () async {
      const account = SyncAccount(uid: 'one', email: 'a@b.c');
      await db.setActiveSyncAccount(account);
      final ended = lesson('healed-1', DateTime(2025, 5, 1, 9));
      await db.upsertSessions([ended]);
      await db.refreshStatistics(now: DateTime(2025, 4, 1));

      // Simulate legacy corruption: guest stole statistics_sources and account got withdrawn=true.
      await db.setActiveSyncAccount(null);
      final dbPath = db.path;
      await db.close();
      final raw = await databaseFactory.openDatabase(dbPath);
      try {
        await raw.update(
          'statistics_sources',
          {'owner': 'guest'},
          where: 'id = ?',
          whereArgs: ['course|healed-1'],
        );
        await raw.insert('statistics_records', {
          'owner': 'guest',
          'id': 'course|healed-1',
          'payload':
              '{"kind":"course","counted":true,"updatedAt":"2025-05-02T00:00:00Z"}',
        });
        await raw.update(
          'statistics_records',
          {
            'payload':
                '{"kind":"course","name":"Math","semester":"2026","courseKey":"2026|M|Math","minutes":90,"counted":false,"withdrawn":true,"updatedAt":"2025-05-03T00:00:00Z"}',
          },
          where: 'owner = ? AND id = ?',
          whereArgs: ['one', 'course|healed-1'],
        );
      } finally {
        await raw.close();
      }
      db = await AppDatabase.open(dir.path);

      await db.setActiveSyncAccount(account);
      await db.refreshStatistics(now: DateTime(2025, 6, 1));
      final healed = (await db.statisticsRecords(
        owner: account.uid,
      )).firstWhere((r) => r['id'] == 'course|healed-1');
      expect(healed['counted'], isTrue);
      expect(healed.containsKey('withdrawn'), isFalse);
      expect((await stats()).attendedSessions, 1);
    },
  );
  test('backup restore claims statistics_sources for exam records', () async {
    const account = SyncAccount(uid: 'one', email: 'a@b.c');
    await db.setActiveSyncAccount(account);
    final exam = lesson(
      'exam-1',
      DateTime(2099, 5, 1, 9),
    ).copyWith(kind: SessionKind.exam);
    await db.restoreUserBackup(
      sessions: [exam],
      statistics: [
        {
          'id': 'exam|exam-1',
          'kind': 'exam',
          'name': 'Math',
          'semester': '2026',
          'counted': false,
          'endAt': exam.endAt.toUtc().toIso8601String(),
          'updatedAt': DateTime.utc(2026, 1, 1).toIso8601String(),
        },
      ],
      replace: true,
    );
    await db.setActiveSyncAccount(null);
    await db.refreshStatistics(now: DateTime(2099, 6, 1));
    expect(
      (await db.statisticsRecords(
        owner: 'guest',
      )).where((r) => r['id'] == 'exam|exam-1'),
      isEmpty,
    );
  });
}
