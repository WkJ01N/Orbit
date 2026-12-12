import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/app.dart';
import 'package:orbit/core/desktop/desktop_right_click_back.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/data/repositories/schedule_repository.dart';
import 'package:orbit/features/grid/grid_page.dart';
import 'package:orbit/features/grid/grid_selection.dart';
import 'package:orbit/features/grid/grid_week_view.dart';
import 'package:orbit/features/reminder/strong_badge.dart';
import 'package:orbit/features/session/session_action_menu.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/archive_settings.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/grid_action_text.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/launch_providers.dart';
import 'package:orbit/providers/permission_providers.dart';
import 'package:orbit/providers/statistics_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/notification_permission_service.dart';
import 'package:orbit/services/reminder_scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _home = Text('Home');
final _now = DateTime.now();
final _course = CourseSession(
  id: 'right-click-course',
  classType: 'Lecture',
  room: 'R12',
  date: _now,
  weekday: _now.weekday,
  courseName: 'Context Menu Course',
  courseCode: 'CS1',
  section: '01',
  startAt: _now.add(const Duration(hours: 1)),
  endAt: _now.add(const Duration(hours: 2)),
  teachers: const [],
  faculty: '',
  semester: '2026',
);

Future<GlobalKey<NavigatorState>> _pumpHost(
  WidgetTester tester, {
  Widget home = const Scaffold(body: Center(child: _home)),
  TargetPlatform platform = TargetPlatform.windows,
  Size size = const Size(900, 760),
}) async {
  _configureView(tester, size);
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    ProviderScope(
      overrides: _scheduleOverrides(),
      child: MaterialApp(
        navigatorKey: navigator,
        theme: ThemeData(platform: platform),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => DesktopRightClickBackHost(
          navigatorKey: navigator,
          onRootBack: () {},
          child: child!,
        ),
        home: home,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return navigator;
}

void _configureView(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

List<Override> _scheduleOverrides() => [
  currentTimeClockProvider.overrideWithValue(() => _now),
  sessionsProvider.overrideWith((_) async => [_course]),
  deadlinesProvider.overrideWith((_) async => []),
  upcomingSessionsProvider.overrideWith((_) async => [_course]),
  strongCourseIdsProvider.overrideWith((_) async => {}),
  reminderSettingsProvider.overrideWith(_NoReminders.new),
  wemustSyncProvider.overrideWith(_UnsignedWemust.new),
];

Future<void> _push(
  WidgetTester tester,
  GlobalKey<NavigatorState> navigator,
  Widget page,
) async {
  unawaited(
    navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => page)),
  );
  await tester.pumpAndSettle();
}

Future<void> _rightClick(WidgetTester tester, Finder finder) async {
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(
    finder,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(
    () => SharedPreferences.setMockInitialValues({
      'update_preferences': '{"automatic":false}',
    }),
  );

  testWidgets('desktop right click returns one route at a time on release', (
    tester,
  ) async {
    final navigator = await _pumpHost(tester);
    await _push(
      tester,
      navigator,
      const Scaffold(body: Center(child: Text('Second'))),
    );
    await _push(
      tester,
      navigator,
      const Scaffold(body: Center(child: Text('Third'))),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Third')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('Third'), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('Third'), findsNothing);
    expect(find.text('Second'), findsOneWidget);

    await _rightClick(tester, find.text('Second'));
    expect(navigator.currentState!.canPop(), isFalse);
    await _rightClick(tester, find.text('Home'));
    expect(find.text('Home'), findsOneWidget);
  });

  testWidgets(
    'right click closes a dialog then an adaptive sheet above a page',
    (tester) async {
      final navigator = await _pumpHost(tester, size: const Size(400, 760));
      await _push(
        tester,
        navigator,
        const Scaffold(body: Center(child: Text('Second'))),
      );
      unawaited(
        showAdaptiveBottomSheet<void>(
          context: navigator.currentContext!,
          builder: (_) => const Padding(
            padding: EdgeInsets.all(24),
            child: Text('Sheet body'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(
        showDialog<void>(
          context: navigator.currentContext!,
          barrierDismissible: false,
          builder: (_) => const AlertDialog(title: Text('Dialog body')),
        ),
      );
      await tester.pumpAndSettle();

      await _rightClick(tester, find.text('Dialog body'));
      expect(find.text('Dialog body'), findsNothing);
      expect(find.text('Sheet body'), findsOneWidget);
      await _rightClick(tester, find.text('Sheet body'));
      expect(find.text('Sheet body'), findsNothing);
      expect(find.text('Second'), findsOneWidget);
    },
  );

  testWidgets(
    'right click honors PopScope and ignores moved or canceled gestures',
    (tester) async {
      final navigator = await _pumpHost(tester);
      var blockedPops = 0;
      await _push(
        tester,
        navigator,
        PopScope<void>(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) blockedPops++;
          },
          child: const Scaffold(body: Center(child: Text('Guarded route'))),
        ),
      );
      final label = find.text('Guarded route');
      final gesture = await tester.startGesture(
        tester.getCenter(label),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.moveBy(const Offset(20, 0));
      await gesture.moveBy(const Offset(-20, 0));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(blockedPops, 0);

      final canceled = await tester.startGesture(
        tester.getCenter(label),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await canceled.cancel();
      await tester.pumpAndSettle();
      expect(blockedPops, 0);

      await _rightClick(tester, label);
      expect(blockedPops, 1);
      expect(label, findsOneWidget);
    },
  );

  testWidgets('a mouse secondary click on Android leaves the route open', (
    tester,
  ) async {
    final navigator = await _pumpHost(tester, platform: TargetPlatform.android);
    final label = find.text('Android route');
    await _push(
      tester,
      navigator,
      const Scaffold(body: Center(child: Text('Android route'))),
    );

    await _rightClick(tester, label);
    expect(label, findsOneWidget);
    expect(navigator.currentState!.canPop(), isTrue);
  });

  testWidgets(
    'a grid course opens its popup only when outside batch selection',
    (tester) async {
      final navigator = await _pumpHost(tester);
      await _push(
        tester,
        navigator,
        Scaffold(
          body: Center(
            child: Consumer(
              builder: (context, ref, child) => SizedBox(
                width: 220,
                height: 140,
                child: GridSessionChip(
                  session: _course,
                  colorScheme: Theme.of(context).colorScheme,
                  l10n: AppLocalizations.of(context)!,
                  isSelected: false,
                  onTap: () {},
                  onMenu: (position) => SessionActionMenu.show(
                    context: context,
                    ref: ref,
                    session: _course,
                    position: position,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final chip = find.byType(GridSessionChip);
      final edit = AppLocalizations.of(tester.element(chip))!.editSession;
      final editItem = find.widgetWithText(PopupMenuItem<SessionAction>, edit);

      final drag = await tester.startGesture(
        tester.getCenter(chip),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await drag.moveBy(const Offset(32, 0));
      await drag.up();
      await tester.pumpAndSettle();
      expect(editItem, findsNothing);
      expect(chip, findsOneWidget);

      await _rightClick(tester, chip);

      expect(editItem, findsOneWidget);
      await _rightClick(tester, editItem);
      expect(editItem, findsNothing);
      expect(chip, findsOneWidget);
      expect(navigator.currentState!.canPop(), isTrue);

      ProviderScope.containerOf(
        tester.element(chip),
      ).read(gridSelectionProvider.notifier).enter();
      await tester.pumpAndSettle();
      await _rightClick(tester, chip);
      expect(editItem, findsNothing);
      expect(navigator.currentState!.canPop(), isFalse);
    },
  );

  for (final selectable in [false, true]) {
    testWidgets(
      '${selectable ? 'SelectableText' : 'TextField'} retains its context menu',
      (tester) async {
        final navigator = await _pumpHost(tester);
        final controller = TextEditingController(text: 'Editable content');
        addTearDown(controller.dispose);
        Widget openMenu(BuildContext context, EditableTextState editor) =>
            const Text('Text context menu');
        await _push(
          tester,
          navigator,
          Scaffold(
            body: Center(
              child: SizedBox(
                width: 200,
                child: selectable
                    ? SelectableText(
                        'Selectable content',
                        contextMenuBuilder: openMenu,
                      )
                    : TextField(
                        controller: controller,
                        contextMenuBuilder: openMenu,
                      ),
              ),
            ),
          ),
        );

        await _rightClick(tester, find.byType(EditableText));
        expect(find.text('Text context menu'), findsOneWidget);
        expect(navigator.currentState!.canPop(), isTrue);
        expect(find.byType(EditableText), findsOneWidget);
      },
    );
  }

  testWidgets('TextField decoration also reserves the right click', (
    tester,
  ) async {
    final navigator = await _pumpHost(tester);
    const decoration = Icon(Icons.edit_note);
    await _push(
      tester,
      navigator,
      const Scaffold(
        body: Center(
          child: SizedBox(
            width: 220,
            child: TextField(
              decoration: InputDecoration(suffixIcon: decoration),
            ),
          ),
        ),
      ),
    );

    await _rightClick(tester, find.byWidget(decoration));
    expect(find.byType(TextField), findsOneWidget);
    expect(navigator.currentState!.canPop(), isTrue);
  });

  testWidgets(
    'right-clicking an Upcoming course returns without a course menu',
    (tester) async {
      final navigator = await _pumpHost(tester, home: const UpcomingPage());
      final card = find.byKey(
        const Key('upcoming-course-time-right-click-course'),
      );
      final edit = AppLocalizations.of(tester.element(card))!.editSession;
      await _rightClick(tester, card);
      expect(find.text(edit), findsNothing);
      expect(navigator.currentState!.canPop(), isFalse);

      await _push(tester, navigator, const UpcomingPage(showBackButton: true));
      await _rightClick(tester, card);
      expect(find.text(edit), findsNothing);
      expect(navigator.currentState!.canPop(), isFalse);
      expect(card, findsOneWidget);
    },
  );

  testWidgets(
    'OrbitApp right click cancels only active grid selection at the root',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      _configureView(tester, const Size(900, 760));
      final messenger = tester.binding.defaultBinaryMessenger;
      const tray = MethodChannel('tray_manager');
      messenger.setMockMethodCallHandler(tray, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(tray, null));
      final container = ProviderContainer(
        overrides: [
          ..._scheduleOverrides(),
          accountSyncProvider.overrideWith(_DisabledSync.new),
          launchAnimationsEnabledProvider.overrideWithValue(false),
          notificationPermissionProvider.overrideWith(
            (_) async => NotificationPermissionState.allowed,
          ),
          reminderSchedulerProvider.overrideWithValue(_IdleScheduler()),
          scheduleRepositoryProvider.overrideWithValue(_IdleRepository()),
          statisticsSnapshotProvider.overrideWith(_IdleStatistics.new),
          weekGridProvider.overrideWith((_) => null),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const OrbitApp(),
        ),
      );
      await tester.pumpAndSettle();
      final selection = container.read(gridSelectionProvider.notifier);

      selection.enter();
      await tester.pumpAndSettle();
      await _rightClick(tester, find.byType(GridPage));
      expect(container.read(gridSelectionProvider).active, isFalse);
      expect(container.read(appNavIndexProvider), AppTab.grid.index);

      selection.enter();
      selection.toggle(_course.id);
      await tester.pumpAndSettle();
      await _rightClick(tester, find.byType(GridPage));
      final confirm = find.byType(AlertDialog);
      expect(confirm, findsOneWidget);
      expect(container.read(gridSelectionProvider).active, isTrue);
      await _rightClick(tester, confirm);
      expect(confirm, findsNothing);
      expect(container.read(gridSelectionProvider).active, isTrue);

      await _rightClick(tester, find.byType(GridPage));
      final text = GridActionText.of(tester.element(confirm));
      await tester.tap(find.widgetWithText(TextButton, text.cancelSelection));
      await tester.pumpAndSettle();
      expect(container.read(gridSelectionProvider).active, isFalse);

      container.read(appNavIndexProvider.notifier).state =
          AppTab.upcoming.index;
      await tester.pumpAndSettle();
      await _rightClick(tester, find.byType(UpcomingPage));
      expect(container.read(appNavIndexProvider), AppTab.upcoming.index);
      selection.enter();
      await tester.pumpAndSettle();
      await _rightClick(tester, find.byType(UpcomingPage));
      expect(container.read(gridSelectionProvider).active, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    },
  );
}

class _IdleScheduler extends ReminderScheduler {
  _IdleScheduler() : super.forTesting();

  @override
  Future<String?> getLaunchNotificationPayload() async => null;
}

class _NoReminders extends ReminderSettingsNotifier {
  @override
  Future<ReminderSettings> build() async => const ReminderSettings();
}

class _UnsignedWemust extends WemustSyncNotifier {
  @override
  Future<WemustSyncState> build() async =>
      const WemustSyncState(settings: WemustSyncSettings());
}

class _DisabledSync extends AccountSyncNotifier {
  @override
  Future<SyncStatus> build() async => const SyncStatus();
}

class _IdleStatistics extends StatisticsSnapshotNotifier {
  @override
  AsyncValue<StatisticsSnapshot> build() => const AsyncLoading();

  @override
  Future<void> refresh({
    bool reconcile = false,
    bool recordActivity = false,
  }) async {}
}

class _IdleRepository implements ScheduleRepository {
  @override
  Future<int> runAutoArchive(ArchiveSettings settings, {DateTime? at}) async =>
      0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
