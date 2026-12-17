import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/orbit_detail_card.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/deadline/deadline_ui.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/archive_settings.dart';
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
  final archivedBatches = <List<String>>[];

  @override
  Future<int> updateArchive({
    List<String> sessionIds = const [],
    List<String> deadlineIds = const [],
    required ArchiveMutation action,
    bool hide = true,
    DateTime? at,
  }) async {
    expect(action, ArchiveMutation.archive);
    expect(sessionIds, isEmpty);
    archivedBatches.add(deadlineIds);
    var count = 0;
    for (final id in deadlineIds) {
      final d = entries[id]!;
      if (!d.completed || d.archived || d.deleted) continue;
      entries[id] = d.copyWith(archivedAt: _now, archiveHidden: hide);
      count++;
    }
    return count;
  }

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

  testWidgets(
    'bulk archive confirms once and skips reopened or already archived deadlines',
    (tester) async {
      final db = _Database([
        _deadline('open', Duration.zero),
        for (final id in ['a', 'b', 'c'])
          _deadline(id, Duration.zero, completed: true),
        _deadline(
          'kept',
          Duration.zero,
          completed: true,
        ).copyWith(archivedAt: _now),
      ]);
      final reminders = _Reminders();
      await _pumpUpcoming(tester, db, reminders: reminders);
      final archive = find.byKey(const Key('upcoming-archive-completed'));
      await tester.tap(archive);
      await tester.pumpAndSettle();
      expect(find.text('3 records'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(db.archivedBatches, isEmpty);
      await tester.tap(archive);
      await tester.pumpAndSettle();
      db.entries['c'] = db.entries['c']!.copyWith(clearCompleted: true);
      await tester.tap(find.text('Archive'));
      await tester.pumpAndSettle();
      expect(db.archivedBatches.single, ['a', 'b', 'c']);
      expect(reminders.resyncs, 1);
      expect(db.entries['a']!.archiveHidden, isTrue);
      expect(db.entries['b']!.archiveHidden, isTrue);
      expect(db.entries['kept']!.visible, isTrue);
      expect(db.entries['c']!.archived, isFalse);
      expect(archive, findsNothing);
      expect(find.text('Completed (1)'), findsOneWidget);
    },
  );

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
    final localDateTime = DateFormat.yMd(
      'en',
    ).add_Hm().format(_now.subtract(const Duration(hours: 2)));
    expect(
      find.descendant(of: late, matching: find.text('Algorithms')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: late, matching: find.text(localDateTime)),
      findsOneWidget,
    );
    Color capsule(String id) =>
        (tester
                    .widget<DecoratedBox>(
                      find.byKey(Key('deadline-status-$id')),
                    )
                    .decoration
                as ShapeDecoration)
            .color!;
    expect(capsule('late'), theme.colorScheme.errorContainer);
    expect(capsule('soon'), const Color(0xFF423308));
    expect(capsule('later'), theme.colorScheme.tertiaryContainer);
    expect(find.text('Overdue'), findsOneWidget);
    expect(find.text('4 hours left'), findsOneWidget);
    expect(find.text('3 days left'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('deadline-toggle-late'))).dx,
      greaterThan(
        tester.getTopRight(find.byKey(const Key('deadline-status-late'))).dx,
      ),
    );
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

  testWidgets(
    'completion keeps its slot through reordered data and fills the gap smoothly',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final haptics = <Object?>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          haptics.add(call.arguments);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final database = _Database([
        _deadline('first', const Duration(days: 2)),
        _deadline('later', const Duration(days: 3)),
        _deadline('last', const Duration(days: 4)),
      ]);
      final pendingSave = database.pendingSave = Completer<void>();
      final reminders = _Reminders();
      await _pumpUpcoming(
        tester,
        database,
        reminders: reminders,
        upcoming: [_course],
      );
      final toggle = find.byKey(const Key('deadline-toggle-later'));
      final title = find.text('Worksheet later');
      final activeCard = find.byKey(const Key('upcoming-deadline-later'));
      final previous = find.text('Worksheet first');
      final following = find.text('Worksheet last');
      final course = find.byKey(const Key('upcoming-session-course'));
      final before = tester.getTopLeft(previous);
      final original = tester.getTopLeft(activeCard);
      final next = tester.getTopLeft(following);
      final courseStart = tester.getTopLeft(course);
      final heldHeight = tester.getSize(activeCard).height;
      final button = tester.getRect(toggle);
      final card = tester.getRect(
        find.descendant(of: activeCard, matching: find.byType(Material)).first,
      );
      expect(button.width, greaterThanOrEqualTo(44));
      expect(button.height, greaterThanOrEqualTo(44));
      expect(button.left, greaterThan(tester.getTopRight(title).dx));
      expect(button.center.dy, closeTo(card.center.dy, .01));
      expect(card.right - button.right, closeTo(12, .01));
      await tester.tapAt(Offset(button.right - 2, button.center.dy));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(database.writes, 1);
      expect(haptics, ['HapticFeedbackType.lightImpact']);
      expect(tester.widget<IconButton>(toggle).onPressed, isNull);
      expect(
        find.descendant(of: toggle, matching: find.byIcon(Icons.check_circle)),
        findsOneWidget,
      );
      expect(
        tester.widget<Text>(title).style?.decoration,
        TextDecoration.lineThrough,
      );
      expect(
        find.byKey(const Key('deadline-details-completion')),
        findsNothing,
      );
      final entry = database.entries.remove('later')!;
      database.entries['later'] = entry;
      final container = ProviderScope.containerOf(tester.element(toggle));
      container.read(deadlinesRefreshProvider.notifier).state++;
      await tester.pump();
      await tester.pump();
      expect(tester.getTopLeft(previous), before);
      expect(tester.getTopLeft(activeCard), original);
      expect(tester.getTopLeft(following), next);
      expect(tester.getTopLeft(course), courseStart);

      pendingSave.complete();
      await tester.pump();
      await tester.pump();
      expect(database.entries['later']!.completedAt, _now);
      expect(reminders.resyncs, 1);
      expect(tester.widget<IconButton>(toggle).onPressed, isNull);
      expect(find.byKey(_completedHeader), findsNothing);
      await tester.pump(const Duration(milliseconds: 159));
      expect(tester.getTopLeft(activeCard), original);
      expect(tester.getSize(activeCard).height, heldHeight);
      await tester.pump(const Duration(milliseconds: 2));
      await tester.pump();
      var lastHeight = heldHeight;
      for (final elapsed in [65, 65, 65]) {
        await tester.pump(Duration(milliseconds: elapsed));
        final height = tester.getSize(activeCard).height;
        expect(height, inExclusiveRange(0, lastHeight));
        expect(tester.getTopLeft(activeCard), original);
        expect(
          tester.getTopLeft(following).dy,
          closeTo(next.dy - heldHeight + height, .01),
        );
        expect(
          tester.getTopLeft(course).dy,
          closeTo(courseStart.dy - heldHeight + height, .01),
        );
        final transition = tester.widget<SizeTransition>(
          find.descendant(
            of: activeCard,
            matching: find.byType(SizeTransition),
          ),
        );
        final fade = transition.child! as FadeTransition;
        final scale = fade.child! as ScaleTransition;
        expect(fade.opacity.value, closeTo(height / heldHeight, .01));
        expect(scale.scale.value, inExclusiveRange(.96, 1));
        lastHeight = height;
      }
      expect(find.byKey(_completedHeader), findsNothing);
      await tester.pump(const Duration(milliseconds: 66));
      await tester.pumpAndSettle();
      expect(toggle, findsNothing);
      final last = database.entries.remove('last')!;
      database.entries['last'] = last;
      await tester.tap(find.byKey(_completedHeader));
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump();
      expect(database.entries['later']!.completed, isFalse);
      expect(reminders.resyncs, 2);
      expect(haptics, List.filled(2, 'HapticFeedbackType.lightImpact'));
      expect(find.byKey(_completedHeader), findsOneWidget);
      expect(tester.widget<IconButton>(toggle).onPressed, isNull);
      expect(
        find.descendant(
          of: toggle,
          matching: find.byIcon(Icons.radio_button_unchecked),
        ),
        findsOneWidget,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(_completedHeader), findsNothing);
      expect(
        tester.getTopLeft(title).dy,
        lessThan(tester.getTopLeft(following).dy),
      );
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('deadline-details-completion')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reduced motion moves a completed card as soon as it saves', (
    tester,
  ) async {
    final database = _Database([_deadline('later', const Duration(days: 3))]);
    await _pumpUpcoming(tester, database, reduceMotion: true);
    final toggle = find.byKey(const Key('deadline-toggle-later'));
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump();
    expect(database.entries['later']!.completed, isTrue);
    expect(toggle, findsNothing);
    expect(find.text('Completed (1)'), findsOneWidget);
    await tester.tap(find.byKey(_completedHeader));
    await tester.pump();
    expect(toggle, findsOneWidget);
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump();
    expect(database.entries['later']!.completed, isFalse);
    expect(find.byKey(_completedHeader), findsNothing);
    expect(toggle, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed completion restores the active deadline', (
    tester,
  ) async {
    final database = _Database([_deadline('later', const Duration(days: 3))]);
    final pendingSave = database.pendingSave = Completer<void>();
    await _pumpUpcoming(tester, database);
    final toggle = find.byKey(const Key('deadline-toggle-later'));
    await tester.tap(toggle);
    await tester.pump();
    pendingSave.completeError(StateError('Save failed'));
    await tester.pumpAndSettle();
    expect(database.entries['later']!.completed, isFalse);
    expect(tester.widget<IconButton>(toggle).onPressed, isNotNull);
    expect(find.byKey(_completedHeader), findsNothing);
    expect(find.bySubtype<SnackBar>(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a late save failure expands the collapsed card in its slot', (
    tester,
  ) async {
    final database = _Database([
      _deadline('later', const Duration(days: 3)),
      _deadline('last', const Duration(days: 4)),
    ]);
    final pendingSave = database.pendingSave = Completer<void>();
    await _pumpUpcoming(tester, database);
    final card = find.byKey(const Key('upcoming-deadline-later'));
    final toggle = find.byKey(const Key('deadline-toggle-later'));
    final following = find.text('Worksheet last');
    final initial = tester.getRect(card);
    final nextTop = tester.getTopLeft(following).dy;

    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 241));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 261));
    expect(tester.getSize(card).height, 0);
    expect(
      tester.getTopLeft(following).dy,
      closeTo(nextTop - initial.height, .01),
    );
    expect(find.byKey(_completedHeader), findsNothing);

    pendingSave.completeError(StateError('Save failed'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));
    final restoringHeight = tester.getSize(card).height;
    expect(restoringHeight, inExclusiveRange(0, initial.height));
    expect(
      tester.getTopLeft(following).dy,
      closeTo(nextTop - initial.height + restoringHeight, .01),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(card), initial);
    expect(tester.widget<IconButton>(toggle).onPressed, isNotNull);
    expect(database.entries['later']!.completed, isFalse);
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

  testWidgets(
    'linked deadlines follow the course icon in the card and details',
    (tester) async {
      await _pumpUpcoming(
        tester,
        _Database([
          _deadline('linked', const Duration(hours: 4), linked: true),
          _deadline('unlinked', const Duration(hours: 5)),
        ]),
      );
      final linked = find.byKey(const Key('deadline-linked'));
      final unlinked = find.byKey(const Key('deadline-unlinked'));
      Finder iconIn(Finder parent, IconData icon) =>
          find.descendant(of: parent, matching: find.byIcon(icon));

      expect(iconIn(linked, Icons.school_outlined), findsOneWidget);
      expect(iconIn(unlinked, Icons.school_outlined), findsOneWidget);

      final container = ProviderScope.containerOf(tester.element(linked));
      final appearance = container.read(courseIconOverridesProvider.notifier);
      final courseKey = courseColorKey(_course);
      await appearance.setIcon(courseKey, 'code');
      await tester.pumpAndSettle();

      expect(iconIn(linked, Icons.code), findsOneWidget);
      expect(iconIn(linked, Icons.school_outlined), findsNothing);
      expect(iconIn(unlinked, Icons.school_outlined), findsOneWidget);
      expect(iconIn(unlinked, Icons.code), findsNothing);

      await tester.tap(find.text('Worksheet linked'));
      await tester.pumpAndSettle();
      final details = find.byType(OrbitDetailCard);
      expect(iconIn(details, Icons.code), findsOneWidget);
      expect(iconIn(details, Icons.school_outlined), findsNothing);

      await appearance.clearIcon(courseKey);
      await tester.pumpAndSettle();
      expect(iconIn(details, Icons.school_outlined), findsOneWidget);
      expect(iconIn(details, Icons.code), findsNothing);

      Navigator.of(tester.element(details)).pop();
      await tester.pumpAndSettle();
      expect(iconIn(linked, Icons.school_outlined), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
