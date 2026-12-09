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
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/deadline.dart';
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
  await tester.drag(find.byType(RefreshIndicator), const Offset(0, 400));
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
    expect(tester.takeException(), isNull);
  });
}
