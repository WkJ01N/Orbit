import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/wemust_timetable_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _syncKey = Key('upcoming-moodle-sync');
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
        theme: narrow ? AppTheme.dark() : AppTheme.light(),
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

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('hides Moodle sync when signed out', (tester) async {
    await _pumpUpcoming(tester, _MoodleNotifier(signedIn: false));

    expect(find.byKey(_syncKey), findsNothing);
    expect(find.byIcon(Icons.refresh), findsNothing);
    expect(find.byKey(_searchKey), findsOneWidget);
    expect(find.byType(RefreshIndicator), findsOneWidget);
  });

  testWidgets('hides Moodle sync when disabled', (tester) async {
    await _pumpUpcoming(tester, _MoodleNotifier(enabled: false));

    expect(find.byKey(_syncKey), findsNothing);
    expect(find.byIcon(Icons.refresh), findsNothing);
    expect(find.byKey(_searchKey), findsOneWidget);
  });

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
        lessThan(tester.getRect(find.byKey(_syncKey)).left),
      );
      expect(find.byIcon(Icons.refresh), findsNothing);
      expect(find.byKey(_searchKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    '320dp Moodle sync guards repeated taps and refreshes empty DDLs',
    (tester) async {
      final notifier = _MoodleNotifier(importsDeadline: true);
      await _pumpUpcoming(
        tester,
        notifier,
        size: const Size(320, 640),
        narrow: true,
      );

      final syncButton = find.byKey(_syncKey);
      expect(
        tester.getCenter(syncButton).dx,
        lessThan(tester.getCenter(find.byKey(_searchKey)).dx),
      );
      expect(
        tester.widget<IconButton>(syncButton).tooltip,
        _l10n.moodleSyncTitle,
      );
      expect(find.byIcon(Icons.cloud_sync_outlined), findsOneWidget);
      expect(find.text(_l10n.upcomingEmptyTitle), findsOneWidget);

      final beforeReads = notifier.database.reads;
      await tester.tap(syncButton);
      await tester.tap(syncButton);
      await tester.pump();
      expect(notifier.calls, 1);
      expect(notifier.manual, isTrue);
      expect(tester.widget<IconButton>(syncButton).onPressed, isNull);
      expect(
        tester.widget<IconButton>(syncButton).tooltip,
        _l10n.moodleSyncInProgress,
      );
      final indicator = find.descendant(
        of: syncButton,
        matching: find.byType(CircularProgressIndicator),
      );
      expect(tester.getSize(indicator), const Size(18, 18));
      expect(
        tester.widget<CircularProgressIndicator>(indicator).strokeWidth,
        2,
      );
      expect(
        tester.widget<CircularProgressIndicator>(indicator).value,
        isNotNull,
      );

      notifier.finish.complete();
      await tester.pumpAndSettle();
      expect(_snackText(_l10n.moodleSyncSummary(1, 1, 0, 0)), findsOneWidget);
      expect(find.text(_l10n.upcomingEmptyTitle), findsNothing);
      expect(find.byKey(Key('deadline-${_deadline.id}')), findsOneWidget);
      expect(notifier.database.reads, beforeReads + 1);
      expect(tester.widget<IconButton>(syncButton).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Moodle shortcut is disabled during a timetable sync', (
    tester,
  ) async {
    final notifier = _MoodleNotifier(timetableSyncing: true);
    await _pumpUpcoming(tester, notifier, narrow: true);

    final button = tester.widget<IconButton>(find.byKey(_syncKey));
    expect(button.onPressed, isNull);
    expect(button.tooltip, _l10n.moodleSyncInProgress);
    expect(notifier.calls, 0);
  });

  testWidgets('Moodle shortcut reports an up-to-date list at 1100dp', (
    tester,
  ) async {
    final notifier = _MoodleNotifier();
    await _pumpUpcoming(tester, notifier, size: const Size(1100, 760));

    final beforeReads = notifier.database.reads;
    await tester.tap(find.byKey(_syncKey));
    notifier.finish.complete();
    await tester.pumpAndSettle();
    expect(_snackText(_l10n.moodleSyncLatest), findsOneWidget);
    expect(notifier.database.reads, beforeReads);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Moodle shortcut reports a localized failure and recovers', (
    tester,
  ) async {
    final notifier = _MoodleNotifier(
      error: const WemustClientException(
        WemustAuthErrorCode.networkError,
        'internal fixture diagnostics',
      ),
    );
    await _pumpUpcoming(tester, notifier);

    await tester.tap(find.byKey(_syncKey));
    notifier.finish.complete();
    await tester.pumpAndSettle();
    expect(_snackText(_l10n.moodleSyncNetworkError), findsOneWidget);
    expect(find.textContaining('internal fixture diagnostics'), findsNothing);
    expect(
      tester.widget<IconButton>(find.byKey(_syncKey)).onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });
}
