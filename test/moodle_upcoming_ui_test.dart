import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/orbit_scroll_behavior.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/settings/settings_page.dart';
import 'package:orbit/features/notices/campus_notices_page.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/portable_settings.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/wemust_timetable_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _searchKey = Key('upcoming-search');
const _locale = Locale('en');
final _l10n = lookupAppLocalizations(_locale);
final _now = DateTime(2026, 12, 9, 13);
final _deadline = Deadline(
  id: 'moodle:fixture-assignment',
  subject: 'Algorithms',
  title: 'Problem set',
  dueAt: _now.add(const Duration(days: 1)),
  leadMinutes: const [1440, 60],
);

class _DeadlineDatabase implements AppDatabase {
  List<Deadline> deadlines = const [];
  int reads = 0;

  @override
  Future<List<Deadline>> getDeadlines({bool includeDeleted = false}) async {
    reads++;
    return deadlines;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

class _MoodleNotifier extends WemustSyncNotifier {
  _MoodleNotifier({
    this.signedIn = true,
    this.enabled = true,
    this.timetableSyncing = false,
    this.importsDeadline = false,
    this.error,
  });

  final bool signedIn;
  final bool enabled;
  final bool timetableSyncing;
  final bool importsDeadline;
  final WemustClientException? error;
  final database = _DeadlineDatabase();
  final finish = Completer<void>();
  int calls = 0;
  bool? manual;

  @override
  Future<WemustSyncState> build() async => WemustSyncState(
    isSignedIn: signedIn,
    isSyncing: timetableSyncing,
    settings: WemustSyncSettings(moodleSyncEnabled: enabled),
  );

  @override
  Future<void> syncMoodleOnly({bool manual = true}) async {
    calls++;
    this.manual = manual;
    final settings = state.requireValue.settings;
    state = AsyncData(
      WemustSyncState(
        isSignedIn: true,
        isMoodleSyncing: true,
        settings: settings,
      ),
    );
    await finish.future;

    final failure = error;
    if (failure != null) {
      state = AsyncData(
        WemustSyncState(
          isSignedIn: true,
          settings: settings,
          moodleLastError: failure,
          moodleLastErrorWasManual: manual,
        ),
      );
      throw failure;
    }

    if (importsDeadline) {
      database.deadlines = [_deadline];
      ref.read(deadlinesRefreshProvider.notifier).state++;
    }
    state = AsyncData(
      WemustSyncState(
        isSignedIn: true,
        settings: settings.copyWith(
          moodleLastSummary: MoodleSyncSummary(
            added: importsDeadline ? 1 : 0,
            updated: 0,
            completed: 0,
            total: database.deadlines.length,
            syncedAt: _now,
          ),
        ),
      ),
    );
  }
}

const _wallpaper = BackgroundSettings(
  enabled: true,
  assets: {
    'fixture': BackgroundAsset(
      id: 'fixture',
      name: 'Fixture',
      kind: BackgroundMediaKind.image,
      width: 720,
      height: 1280,
    ),
  },
  pages: {
    BackgroundPage.upcoming: PageBackgroundSettings(
      assetId: 'fixture',
      surfaceOpacity: .6,
    ),
  },
);

Future<void> _pumpUpcoming(
  WidgetTester tester,
  _MoodleNotifier notifier, {
  Size size = const Size(540, 850),
  Locale locale = _locale,
  bool narrow = false,
  bool showBackButton = false,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        wemustSyncProvider.overrideWith(() => notifier),
        appDatabaseProvider.overrideWithValue(notifier.database),
        upcomingSessionsProvider.overrideWith((ref) async => []),
        appNavIndexProvider.overrideWith((ref) => AppTab.upcoming.index),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: (narrow ? AppTheme.dark() : AppTheme.light()).copyWith(
          platform: TargetPlatform.android,
        ),
        scrollBehavior: const OrbitScrollBehavior(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(narrow ? 1.5 : 1),
            disableAnimations: narrow,
          ),
          child: BackgroundPageTheme(
            owner: BackgroundPage.upcoming,
            settings: narrow ? _wallpaper : const BackgroundSettings(),
            child: child!,
          ),
        ),
        home: UpcomingPage(showBackButton: showBackButton || narrow),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _snackText(String message) => find.descendant(
  of: find.byWidgetPredicate((widget) => widget is SnackBar),
  matching: find.text(message),
);

Future<void> _pull(WidgetTester tester) async {
  await tester.drag(find.byType(RefreshIndicator), const Offset(0, 220));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _saveAction(UpcomingPullRefreshAction action) =>
    SettingsService().saveScheduleDisplaySettings(
      ScheduleDisplaySettings(upcomingPullRefreshAction: action),
    );

Future<UpcomingPullRefreshAction> _savedAction() async =>
    (await SettingsService().loadScheduleDisplaySettings())
        .upcomingPullRefreshAction;

class _Reminders extends ReminderSettingsNotifier {
  @override
  Future<ReminderSettings> build() async => const ReminderSettings();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'signed-out users can open notices without a simulated new notice',
    (tester) async {
      await _pumpUpcoming(tester, _MoodleNotifier());
      expect(find.byIcon(Icons.bug_report_outlined), findsNothing);
      final hint = find.byKey(const Key('upcoming-new-notices'));
      expect(hint, findsNothing);
      await tester.tap(find.byKey(const Key('upcoming-notices')));
      await tester.pumpAndSettle();
      expect(find.byType(CampusNoticesPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(hint, findsNothing);
    },
  );

  test(
    'notice pull distance survives backup, migration and invalid values',
    () {
      for (final (input, expected) in <(Object?, int)>[
        (null, 400),
        ('broken', 400),
        (100, 240),
        (297, 300),
        (460, 460),
        (710, 560),
      ]) {
        final settings = PortableSettings.fromJson({
          'reminders': <String, dynamic>{},
          'courseColorOverrides': <String, dynamic>{},
          'scheduleDisplay': <String, dynamic>{'noticePullDistance': ?input},
        });
        expect(settings.scheduleDisplay.noticePullDistance, expected);
        final restored = PortableSettings.fromJson(settings.toJson());
        expect(restored.scheduleDisplay.noticePullDistance, expected);
      }
    },
  );

  testWidgets('deep pull reveals notices without running the refresh action', (
    tester,
  ) async {
    final notifier = _MoodleNotifier();
    await _pumpUpcoming(tester, notifier);
    final before = notifier.database.reads;
    final title = find.text(_l10n.upcomingTitle);
    final start = tester.getTopLeft(title).dy;
    final toolbarCenter = tester.getCenter(title);
    final add = find.byKey(const Key('upcoming-add-session'));
    final search = find.byKey(_searchKey);
    double opacityOf(Finder finder) => tester
        .widget<Opacity>(
          find.ancestor(of: finder, matching: find.byType(Opacity)).first,
        )
        .opacity;
    final originalAdd = tester.getCenter(add);
    final originalSearch = tester.getCenter(search);
    final surface = find.descendant(
      of: find.byKey(const Key('upcoming-surface')),
      matching: find.byType(RefreshIndicator),
    );
    final bodyStart = tester.getTopLeft(surface).dy;
    final gesture = await tester.startGesture(const Offset(180, 130));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 170));
    await tester.pump();
    expect(find.byKey(const Key('pull-refresh-icon')), findsOneWidget);
    expect(find.byKey(const Key('pull-notices-icon')), findsNothing);
    expect(tester.getTopLeft(title).dy, start);
    expect(tester.getTopLeft(surface).dy, greaterThan(bodyStart));
    await gesture.moveBy(const Offset(0, 130));
    await tester.pump();
    final opacity = find
        .ancestor(of: title, matching: find.byType(Opacity))
        .first;
    expect(tester.widget<Opacity>(opacity).opacity, inExclusiveRange(0, 1));
    expect(opacityOf(add), inExclusiveRange(0, 1));
    expect(opacityOf(find.byType(BackButtonIcon)), inExclusiveRange(0, 1));
    expect(opacityOf(search), inExclusiveRange(0, 1));
    expect(find.text(_l10n.campusNotices), findsOneWidget);
    expect(find.byKey(const Key('pull-refresh-icon')), findsOneWidget);
    await gesture.moveBy(const Offset(0, 69));
    await tester.pump();
    expect(find.byKey(const Key('pull-notices-icon')), findsNothing);
    await gesture.moveBy(const Offset(0, 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 190));
    // FittedBox can scale the two titles differently on narrow screens.
    expect(tester.getCenter(find.text(_l10n.campusNotices)), toolbarCenter);
    expect(tester.getTopLeft(surface).dy, greaterThan(bodyStart + 100));
    expect(find.byKey(const Key('pull-notices-icon')), findsOneWidget);
    expect(find.byKey(const Key('pull-refresh-icon')), findsNothing);
    expect(opacityOf(add), 0);
    expect(opacityOf(search), 0);
    expect(find.byIcon(Icons.tune), findsNothing);
    expect(tester.getCenter(find.byType(BackButtonIcon)), originalAdd);
    await gesture.moveBy(const Offset(0, 180));
    await tester.pump();
    expect(find.byKey(const Key('pull-notices-icon')), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      tester.widget<CampusNoticesPage>(find.byType(CampusNoticesPage)).preview,
      isFalse,
    );
    expect(notifier.database.reads, before);
    expect(notifier.calls, 0);
    expect(find.byType(SimpleDialog), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title).dy, start);
    expect(tester.getCenter(add.hitTestable()), originalAdd);
    expect(tester.getCenter(search.hitTestable()), originalSearch);
    await tester.tap(find.byKey(const Key('upcoming-notices')));
    await tester.pumpAndSettle();
    expect(find.byType(CampusNoticesPage), findsOneWidget);
  });

  testWidgets('returning a deep drag to the top cancels both actions', (
    tester,
  ) async {
    final notifier = _MoodleNotifier();
    await _pumpUpcoming(tester, notifier);
    final before = notifier.database.reads;
    final gesture = await tester.startGesture(const Offset(180, 130));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 390));
    await tester.pump();
    expect(find.byKey(const Key('pull-notices-icon')), findsOneWidget);
    await gesture.moveBy(const Offset(0, -25));
    await tester.pump();
    expect(find.byKey(const Key('pull-notices-icon')), findsOneWidget);
    await gesture.moveBy(const Offset(0, -95));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 190));
    expect(find.byKey(const Key('pull-refresh-icon')), findsOneWidget);
    expect(find.byKey(const Key('pull-notices-icon')), findsNothing);
    await gesture.moveBy(const Offset(0, -275));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(CampusNoticesPage), findsNothing);
    expect(notifier.database.reads, before);
    expect(notifier.calls, 0);
    expect(find.byType(SimpleDialog), findsNothing);
  });

  for (final distance in [320, 480]) {
    testWidgets(
      'the same 370dp pull respects a saved ${distance}dp threshold',
      (tester) async {
        await SettingsService().saveScheduleDisplaySettings(
          ScheduleDisplaySettings(
            noticePullDistance: distance,
            upcomingPullRefreshAction: UpcomingPullRefreshAction.refreshOnly,
          ),
        );
        final notifier = _MoodleNotifier();
        await _pumpUpcoming(tester, notifier);
        final before = notifier.database.reads;
        final gesture = await tester.startGesture(const Offset(170, 120));
        await gesture.moveBy(const Offset(0, 30));
        await tester.pump();
        await gesture.moveBy(const Offset(0, 340));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();
        expect(
          find.byType(CampusNoticesPage),
          distance < 370 ? findsOneWidget : findsNothing,
        );
        expect(notifier.database.reads, before + (distance < 370 ? 0 : 1));
      },
    );
  }

  for (final (signedIn, enabled) in [(false, true), (true, false)]) {
    testWidgets('pull stays local when signedIn=$signedIn, enabled=$enabled', (
      tester,
    ) async {
      final notifier = _MoodleNotifier(signedIn: signedIn, enabled: enabled);
      await _pumpUpcoming(tester, notifier);
      final before = notifier.database.reads;
      await _pull(tester);
      await tester.pumpAndSettle();
      expect(notifier.database.reads, before + 1);
      expect(notifier.calls, 0);
      expect(find.byType(SimpleDialog), findsNothing);
      expect(await _savedAction(), UpcomingPullRefreshAction.ask);
    });
  }

  for (final locale in [
    _locale,
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
  ]) {
    testWidgets('360dp $locale title fits between the app bar buttons', (
      tester,
    ) async {
      final showBackButton = locale.languageCode == 'zh';
      await _pumpUpcoming(
        tester,
        _MoodleNotifier(),
        size: const Size(360, 760),
        locale: locale,
        showBackButton: showBackButton,
      );

      final leading = showBackButton
          ? find.byType(BackButton)
          : find.byKey(const Key('upcoming-add-session'));
      final title = find.text(lookupAppLocalizations(locale).upcomingTitle);
      final titleRect = tester.getRect(title);
      expect(
        tester.renderObject<RenderParagraph>(title).didExceedMaxLines,
        isFalse,
      );
      expect(titleRect.center.dx, closeTo(180, 1));
      expect(titleRect.left, greaterThan(tester.getRect(leading).right));
      expect(
        titleRect.right,
        lessThan(tester.getRect(find.byKey(_searchKey)).left),
      );
      expect(find.byIcon(Icons.cloud_sync_outlined), findsNothing);
      expect(find.byKey(_searchKey), findsOneWidget);
      expect(tester.widget<AppBar>(find.byType(AppBar)).actions, hasLength(1));
      if (showBackButton) {
        final position = tester.getCenter(leading);
        final drag = await tester.startGesture(const Offset(180, 130));
        await drag.moveBy(const Offset(0, 30));
        await tester.pump();
        await drag.moveBy(const Offset(0, 370));
        await tester.pump();
        expect(find.byType(BackButtonIcon), findsOneWidget);
        expect(tester.getCenter(leading), position);
        await drag.cancel();
        await tester.pumpAndSettle();
        expect(tester.getCenter(leading), position);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    '320dp first pull refreshes locally, saves sync choice and imports DDLs',
    (tester) async {
      final notifier = _MoodleNotifier(importsDeadline: true);
      await _pumpUpcoming(
        tester,
        notifier,
        size: const Size(320, 640),
        narrow: true,
      );

      expect(find.text(_l10n.upcomingEmptyTitle), findsOneWidget);
      final beforeReads = notifier.database.reads;
      await _pull(tester);
      expect(notifier.database.reads, beforeReads + 1);
      expect(find.text(_l10n.upcomingPullRefreshTitle), findsOneWidget);
      expect(find.text(_l10n.upcomingPullRefreshOnly), findsOneWidget);
      expect(notifier.calls, 0);

      final refresh = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh;
      unawaited(refresh());
      await tester.tap(find.text(_l10n.upcomingPullRefreshAndSync));
      await tester.pump();
      expect(notifier.calls, 1);
      expect(notifier.manual, isTrue);
      expect(await _savedAction(), UpcomingPullRefreshAction.refreshAndSync);
      notifier.finish.complete();
      await tester.pumpAndSettle();
      expect(find.text(_l10n.upcomingEmptyTitle), findsNothing);
      expect(find.byKey(Key('deadline-${_deadline.id}')), findsOneWidget);
      expect(notifier.database.reads, beforeReads + 2);
      expect(_snackText(_l10n.upcomingPullRefreshSaved), findsOneWidget);
      ScaffoldMessenger.of(
        tester.element(find.byType(UpcomingPage)),
      ).removeCurrentSnackBar();
      await tester.pumpAndSettle();
      expect(_snackText(_l10n.moodleSyncSummary(1, 1, 0, 0)), findsOneWidget);

      final reads = notifier.database.reads;
      await _pull(tester);
      await tester.pumpAndSettle();
      expect(find.byType(SimpleDialog), findsNothing);
      expect(notifier.calls, 2);
      expect(notifier.database.reads, reads + 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('refresh-only choice persists and skips all later syncs', (
    tester,
  ) async {
    final notifier = _MoodleNotifier();
    await _pumpUpcoming(tester, notifier);
    await _pull(tester);
    await tester.tap(find.text(_l10n.upcomingPullRefreshOnly));
    await tester.pumpAndSettle();
    expect(notifier.calls, 0);
    expect(await _savedAction(), UpcomingPullRefreshAction.refreshOnly);
    expect(_snackText(_l10n.upcomingPullRefreshSaved), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    final restarted = _MoodleNotifier();
    await _pumpUpcoming(tester, restarted);
    final before = restarted.database.reads;
    await _pull(tester);
    await tester.pumpAndSettle();
    expect(restarted.calls, 0);
    expect(restarted.database.reads, before + 1);
    expect(find.byType(SimpleDialog), findsNothing);
  });

  testWidgets('refreshing on tab entry stays local with sync preference', (
    tester,
  ) async {
    await _saveAction(UpcomingPullRefreshAction.refreshAndSync);
    final notifier = _MoodleNotifier();
    await _pumpUpcoming(tester, notifier);
    final beforeReads = notifier.database.reads;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(UpcomingPage)),
    );
    final nav = container.read(appNavIndexProvider.notifier);
    nav.state = AppTab.grid.index;
    await tester.pump();
    nav.state = AppTab.upcoming.index;
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(notifier.database.reads, beforeReads + 1);
    expect(notifier.calls, 0);
    expect(find.byType(SimpleDialog), findsNothing);
  });

  testWidgets('pull refresh avoids starting a duplicate Moodle sync', (
    tester,
  ) async {
    await _saveAction(UpcomingPullRefreshAction.refreshAndSync);
    final notifier = _MoodleNotifier(timetableSyncing: true);
    await _pumpUpcoming(tester, notifier);
    final before = notifier.database.reads;
    await _pull(tester);
    await tester.pumpAndSettle();
    expect(notifier.database.reads, before + 1);
    expect(notifier.calls, 0);
  });

  testWidgets('Moodle pull refresh stays quiet when nothing changed', (
    tester,
  ) async {
    await _saveAction(UpcomingPullRefreshAction.refreshAndSync);
    final notifier = _MoodleNotifier()..finish.complete();
    await _pumpUpcoming(tester, notifier);
    await _pull(tester);
    await tester.pumpAndSettle();
    expect(notifier.calls, 1);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('Moodle pull refresh reports a localized failure', (
    tester,
  ) async {
    await _saveAction(UpcomingPullRefreshAction.refreshAndSync);
    final notifier = _MoodleNotifier(
      error: const WemustClientException(
        WemustAuthErrorCode.networkError,
        'internal fixture diagnostics',
      ),
    )..finish.complete();
    await _pumpUpcoming(tester, notifier);
    await _pull(tester);
    await tester.pumpAndSettle();
    expect(_snackText(_l10n.moodleSyncNetworkError), findsOneWidget);
    expect(find.textContaining('internal fixture diagnostics'), findsNothing);
    expect(notifier.calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('schedule settings can change the saved pull action', (
    tester,
  ) async {
    await _saveAction(UpcomingPullRefreshAction.refreshOnly);
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [reminderSettingsProvider.overrideWith(_Reminders.new)],
        child: MaterialApp(
          locale: _locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-category-1')));
    await tester.pumpAndSettle();
    final tile = find.byKey(const Key('upcoming-pull-refresh-setting'));
    final scrollable = find
        .descendant(
          of: find.byKey(const Key('settings-category-content-1')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(tile, 300, scrollable: scrollable);
    final dropdown = find.descendant(
      of: tile,
      matching: find.byType(DropdownButton<UpcomingPullRefreshAction>),
    );
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(_l10n.upcomingPullRefreshAndSync).last);
    await tester.pumpAndSettle();
    expect(await _savedAction(), UpcomingPullRefreshAction.refreshAndSync);
    final slider = find.byKey(const Key('notice-pull-distance'));
    await tester.scrollUntilVisible(slider, 120, scrollable: scrollable);
    await tester.ensureVisible(slider);
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(slider).value, 400);
    final drag = await tester.startGesture(tester.getCenter(slider));
    await drag.moveBy(const Offset(55, 0));
    await tester.pump();
    final intermediate = tester.widget<Slider>(slider).value;
    await drag.moveBy(const Offset(2, 0));
    await tester.pump();
    final moving = tester.widget<Slider>(slider);
    expect(moving.divisions, isNull);
    expect(moving.value, greaterThan(intermediate));
    expect(moving.value - intermediate, lessThan(10));
    final preview = ScheduleDisplaySettings.normalizeNoticePull(moving.value);
    expect(find.text('$preview dp'), findsOneWidget);
    expect(
      (await SettingsService().loadScheduleDisplaySettings())
          .noticePullDistance,
      400,
    );
    await drag.up();
    await tester.pumpAndSettle();
    final setting = (await SettingsService().loadScheduleDisplaySettings())
        .noticePullDistance;
    expect(setting, greaterThan(400));
    expect(setting, preview);
    expect(tester.widget<Slider>(slider).divisions, 32);
    expect(setting % 10, 0);
    expect(find.text('$setting dp'), findsOneWidget);
    await tester.tap(find.byKey(const Key('notice-pull-reset')));
    await tester.pumpAndSettle();
    expect(
      (await SettingsService().loadScheduleDisplaySettings())
          .noticePullDistance,
      400,
    );
    expect(await _savedAction(), UpcomingPullRefreshAction.refreshAndSync);
    expect(tester.takeException(), isNull);
  });
}
