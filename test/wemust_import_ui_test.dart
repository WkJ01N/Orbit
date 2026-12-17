import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/desktop/desktop_right_click_back.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/core/widgets/settings_subpanel.dart';
import 'package:orbit/features/import/import_page.dart';
import 'package:orbit/features/import/wemust_import_card.dart';
import 'package:orbit/features/import/wemust_sync_settings_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/navigation_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/wemust_timetable_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _studentName = 'Demo Student';
const _studentNo = 'TEST-204';
const _password = ' fixture-password ';
const _en = Locale('en');
final _date = DateTime(2026, 9, 16, 13, 15);
final _l10n = lookupAppLocalizations(_en);

Finder _control(String name) => find.byKey(ValueKey('wemust-$name'));

Finder _editor(String name) =>
    find.descendant(of: _control(name), matching: find.byType(EditableText));

Finder _snackText(String text) => find.descendant(
  of: find.byWidgetPredicate((widget) => widget is SnackBar),
  matching: find.textContaining(text, findRichText: true),
);

WemustSyncSummary _summary({int added = 0, int updated = 0, int removed = 0}) =>
    WemustSyncSummary(
      termCode: '2609',
      total: 18,
      added: added,
      updated: updated,
      removed: removed,
      syncedAt: _date,
    );

final _moodleSummary = MoodleSyncSummary(
  total: 8,
  added: 2,
  updated: 1,
  completed: 3,
  syncedAt: _date,
);

String _moodleSummaryText(AppLocalizations l10n) => l10n.moodleSyncSummary(
  _moodleSummary.total,
  _moodleSummary.added,
  _moodleSummary.updated,
  _moodleSummary.completed,
);

class _FakeWemustNotifier extends WemustSyncNotifier {
  _FakeWemustNotifier({this.signedIn = true, this.pauseReason});

  final _settingsService = SettingsService();
  final bool signedIn;
  final String? pauseReason;
  WemustClientException? automaticError;
  WemustClientException? loginError;
  WemustClientException? moodleError;
  Completer<void>? loginGate;
  Completer<void>? moodleGate;
  Completer<void>? updateGate;
  WemustSyncSummary nextSummary = _summary();
  MoodleSyncSummary? nextMoodleSummary;
  int reminderFailures = 0;
  int loginCalls = 0;
  int moodleSyncCalls = 0;
  int updateCalls = 0;
  int signOutCalls = 0;
  String? submittedUsername;
  bool submittedPasswordMatches = false;
  String? syncedTerm;

  WemustSyncSettings get settings => state.requireValue.settings;

  @override
  Future<WemustSyncState> build() async {
    final saved = await _settingsService.loadWemustSyncSettings();
    return WemustSyncState(
      isSignedIn: signedIn,
      lastError: automaticError,
      settings: saved.copyWith(
        availableTerms: const ['2609', '2602'],
        studentName: signedIn ? _studentName : null,
        studentNo: signedIn ? _studentNo : null,
        lastCheckedAt: signedIn ? _date : null,
        autoUpdatePausedReason: pauseReason,
      ),
    );
  }

  @override
  Future<void> signInAndImport({
    required String username,
    required String password,
    String? termCode,
  }) async {
    loginCalls++;
    submittedUsername = username;
    submittedPasswordMatches = password == _password;
    final before = state.requireValue;
    state = AsyncData(
      WemustSyncState(
        settings: before.settings,
        isSignedIn: before.isSignedIn,
        isSyncing: true,
      ),
    );
    await loginGate?.future;
    final failure = loginError;
    if (failure != null) {
      state = AsyncData(
        WemustSyncState(
          settings: before.settings,
          isSignedIn: before.isSignedIn,
          lastError: failure,
        ),
      );
      throw failure;
    }
    state = AsyncData(
      WemustSyncState(
        isSignedIn: true,
        settings: before.settings.copyWith(
          autoUpdatePausedReason: null,
          studentName: _studentName,
          studentNo: _studentNo,
          lastCheckedAt: _date,
          lastUpdatedAt: _date,
          lastSummary: _summary(added: 18),
        ),
      ),
    );
  }

  @override
  Future<void> syncNow({bool manual = true, String? termCode}) async {
    updateCalls++;
    syncedTerm = termCode ?? settings.selectedTerm;
    state = AsyncData(
      WemustSyncState(settings: settings, isSignedIn: true, isSyncing: true),
    );
    await updateGate?.future;
    final moodleResult = settings.moodleSyncEnabled ? nextMoodleSummary : null;
    final moodleFailure = settings.moodleSyncEnabled ? moodleError : null;
    state = AsyncData(
      WemustSyncState(
        isSignedIn: true,
        reminderFailures: reminderFailures,
        moodleLastError: moodleFailure,
        moodleLastErrorWasManual: manual && moodleFailure != null,
        settings: settings.copyWith(
          lastCheckedAt: _date,
          lastUpdatedAt: nextSummary.hasChanges
              ? _date
              : settings.lastUpdatedAt,
          lastSummary: nextSummary,
          moodleLastCheckedAt: moodleResult != null || moodleFailure != null
              ? _date.add(Duration(seconds: updateCalls))
              : settings.moodleLastCheckedAt,
          moodleLastSummary: moodleFailure == null && moodleResult != null
              ? moodleResult
              : settings.moodleLastSummary,
        ),
      ),
    );
  }

  @override
  Future<void> syncMoodleOnly({bool manual = true}) async {
    moodleSyncCalls++;
    final before = settings;
    state = AsyncData(
      WemustSyncState(
        settings: before,
        isSignedIn: true,
        isMoodleSyncing: true,
      ),
    );
    await moodleGate?.future;
    final failure = moodleError;
    state = AsyncData(
      WemustSyncState(
        isSignedIn: true,
        moodleLastError: failure,
        moodleLastErrorWasManual: manual && failure != null,
        settings: before.copyWith(
          moodleLastCheckedAt: _date.add(Duration(seconds: moodleSyncCalls)),
          moodleLastSummary: failure == null
              ? nextMoodleSummary ?? _moodleSummary
              : before.moodleLastSummary,
        ),
      ),
    );
    if (failure != null) throw failure;
  }

  @override
  Future<void> updateSettings(
    WemustSyncSettings Function(WemustSyncSettings) update,
  ) async {
    final before = state.requireValue;
    final updated = update(before.settings);
    await _settingsService.saveWemustSyncSettings(updated);
    state = AsyncData(
      WemustSyncState(
        settings: updated,
        isSignedIn: before.isSignedIn,
        lastError: before.lastError,
        moodleLastError: before.moodleLastError,
        moodleLastErrorWasManual: before.moodleLastErrorWasManual,
      ),
    );
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
    state = const AsyncData(WemustSyncState(settings: WemustSyncSettings()));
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
    BackgroundPage.import: PageBackgroundSettings(
      assetId: 'fixture',
      surfaceOpacity: .6,
    ),
  },
);

Future<ProviderContainer> _pump(
  WidgetTester tester,
  _FakeWemustNotifier notifier, {
  Size size = const Size(540, 850),
  Locale locale = _en,
  Widget? home,
  bool reducedMotion = false,
  double textScale = 1,
  bool wallpaper = false,
  bool desktop = false,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final routeObserver = AppMessageRouteObserver();
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        wemustSyncProvider.overrideWith(() => notifier),
        appNavIndexProvider.overrideWith((ref) => AppTab.import.index),
      ],
      child: MaterialApp(
        navigatorKey: navigator,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: desktop
            ? AppTheme.light().copyWith(platform: TargetPlatform.windows)
            : wallpaper
            ? AppTheme.dark()
            : AppTheme.light(),
        navigatorObservers: [routeObserver],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reducedMotion,
            textScaler: TextScaler.linear(textScale),
          ),
          child: BackgroundPageTheme(
            owner: BackgroundPage.import,
            settings: wallpaper ? _wallpaper : const BackgroundSettings(),
            child: AppScaffoldMessenger(
              routeObserver: routeObserver,
              child: desktop
                  ? DesktopRightClickBackHost(
                      navigatorKey: navigator,
                      onRootBack: () =>
                          fail('Expected to pop the settings route'),
                      child: child!,
                    )
                  : child!,
            ),
          ),
        ),
        home:
            home ??
            const Scaffold(
              body: SingleChildScrollView(
                padding: EdgeInsets.all(16),
                child: WemustImportCard(),
              ),
            ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(
    tester.element(find.byType(WemustImportCard)),
  );
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('sign-in validates inputs, shows errors and imports once', (
    tester,
  ) async {
    final notifier = _FakeWemustNotifier(signedIn: false);
    final container = await _pump(tester, notifier, size: const Size(390, 800));
    expect(find.text(_l10n.wemustImportTitle), findsOneWidget);
    await _tap(tester, _control('sign-in'));
    expect(find.text(_l10n.wemustSignInTitle), findsOneWidget);
    expect(
      tester.widget<EditableText>(_editor('username')).textInputAction,
      TextInputAction.next,
    );
    expect(
      tester.widget<EditableText>(_editor('password')).obscureText,
      isTrue,
    );
    await _tap(tester, find.byTooltip(_l10n.wemustShowPassword));
    expect(
      tester.widget<EditableText>(_editor('password')).obscureText,
      isFalse,
    );
    for (final name in ['username', 'password']) {
      final field = tester.widget<TextField>(_control(name));
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
      expect(field.enableIMEPersonalizedLearning, isFalse);
      expect(field.autofillHints, isNull);
      expect(field.decoration?.border, isA<OutlineInputBorder>());
    }
    await _tap(tester, find.byTooltip(_l10n.wemustHidePassword));
    expect(
      tester.widget<EditableText>(_editor('password')).obscureText,
      isTrue,
    );

    await _tap(tester, _control('submit'));
    expect(find.text(_l10n.wemustMissingCredentials), findsOneWidget);
    expect(notifier.loginCalls, 0);

    await tester.enterText(_editor('username'), '  $_studentNo  ');
    await tester.enterText(_editor('password'), _password);
    notifier.loginError = const WemustClientException(
      WemustAuthErrorCode.invalidCredentials,
      'Raw failure details',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(notifier.submittedUsername, _studentNo);
    expect(notifier.submittedPasswordMatches, isTrue);
    expect(find.text(_l10n.wemustInvalidCredentials), findsOneWidget);
    expect(find.text('Raw failure details'), findsNothing);
    expect(find.text(_l10n.wemustSignInTitle), findsOneWidget);

    notifier.loginError = null;
    final login = notifier.loginGate = Completer<void>();
    await tester.tap(_control('submit'));
    await tester.pump();
    expect(tester.widget<FilledButton>(_control('submit')).onPressed, isNull);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    await tester.tap(_control('submit'), warnIfMissed: false);
    await tester.pump();
    expect(notifier.loginCalls, 2);
    login.complete();
    await tester.pumpAndSettle();

    expect(find.text(_l10n.wemustSignInTitle), findsNothing);
    expect(find.text(_studentName), findsOneWidget);
    expect(find.text(_l10n.wemustConnected), findsOneWidget);
    expect(_snackText(_l10n.wemustChanges(18, 0, 0)), findsOneWidget);
    await _tap(tester, find.text(_l10n.importViewGrid));
    expect(container.read(appNavIndexProvider), AppTab.grid.index);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp sign-in stays usable above the keyboard at large text', (
    tester,
  ) async {
    final notifier = _FakeWemustNotifier(signedIn: false);
    await _pump(
      tester,
      notifier,
      size: const Size(320, 540),
      textScale: 1.6,
      reducedMotion: true,
      wallpaper: true,
    );
    await _tap(tester, _control('sign-in'));

    tester.view.viewInsets = FakeViewPadding(
      bottom: 260 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.ensureVisible(_control('submit'));
    await tester.pumpAndSettle();
    expect(_control('submit').hitTestable(), findsOneWidget);
    await _tap(tester, _control('submit'));
    expect(find.text(_l10n.wemustMissingCredentials), findsOneWidget);
    expect(notifier.loginCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'selecting a historical term shows only anonymous exam diagnostics',
    (tester) async {
      final notifier = _FakeWemustNotifier()
        ..nextSummary = WemustSyncSummary(
          termCode: '2602',
          added: 2,
          updated: 1,
          removed: 0,
          total: 32,
          syncedAt: _date,
          examDiagnostics: WemustExamDiagnostics(
            start: DateTime(2026, 2),
            end: DateTime(2026, 7, 12),
            windows: 4,
            raw: 0,
            courseRows: 4,
            mapped: 3,
            filtered: 0,
            invalid: 1,
            detailFailures: 2,
          ),
        );
      await _pump(tester, notifier);
      await _tap(tester, _control('term'));
      await _tap(tester, find.text('2602').last);
      await _tap(tester, _control('update'));
      expect(notifier.syncedTerm, '2602');
      await _tap(tester, find.byTooltip(_l10n.wemustExamDiagnostics));
      final text = tester
          .widget<SelectableText>(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(SelectableText),
            ),
          )
          .data!;
      expect(
        text,
        contains(_l10n.wemustExamRange('2602', 4, '2026-02-01', '2026-07-12')),
      );
      expect(text, contains(_l10n.wemustExamSources(0, '4')));
      expect(text, contains(_l10n.wemustExamResults(3, 0, 1, 2)));
      expect(text, isNot(contains(_studentName)));
      expect(text, isNot(contains(_studentNo)));
    },
  );

  testWidgets(
    'manual update uses the selected term and reports reminder failures',
    (tester) async {
      final notifier = _FakeWemustNotifier();
      await _pump(tester, notifier);
      final term = _control('term');
      expect(tester.widget<DropdownButtonFormField<String>>(term), isNotNull);
      expect(tester.state<FormFieldState<String>>(term).value, '');
      await _tap(tester, term);
      await _tap(tester, find.text('2609').last);
      expect(notifier.settings.selectedTerm, '2609');

      await _tap(tester, _control('update'));
      expect(notifier.syncedTerm, '2609');
      expect(_snackText(_l10n.wemustLatest), findsOneWidget);
      ScaffoldMessenger.of(
        tester.element(find.byType(WemustImportCard)),
      ).removeCurrentSnackBar();
      await tester.pumpAndSettle();

      notifier.nextSummary = _summary(added: 2, updated: 3, removed: 1);
      notifier.reminderFailures = 2;
      final update = notifier.updateGate = Completer<void>();
      await tester.tap(_control('update'));
      await tester.pump();
      expect(tester.widget<FilledButton>(_control('update')).onPressed, isNull);
      expect(find.text(_l10n.wemustUpdating), findsOneWidget);
      update.complete();
      await tester.pumpAndSettle();
      expect(_snackText(_l10n.wemustChanges(2, 3, 1)), findsOneWidget);
      expect(_snackText(_l10n.resyncPartialFailed(2)), findsOneWidget);
      expect(notifier.updateCalls, 2);
    },
  );

  testWidgets('Moodle midnight adjustment persists when sync is disabled', (
    tester,
  ) async {
    final notifier = _FakeWemustNotifier();
    await _pump(tester, notifier);
    final toggle = _control('moodle-toggle');
    final shift = _control('moodle-shift-midnight');
    final storedSettings = SettingsService();
    final sync = _control('moodle-sync');
    expect(toggle, findsNothing);
    expect(shift, findsNothing);
    expect(tester.widget<FilledButton>(sync).enabled, isTrue);
    await _tap(tester, _control('online-sync-settings'));
    expect(find.byType(WemustSyncSettingsPage), findsOneWidget);
    expect(find.text(_l10n.wemustOnlineSyncSettings), findsOneWidget);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(tester.widget<SwitchListTile>(shift).value, isTrue);
    expect(_control('moodle-history').hitTestable(), findsOneWidget);
    expect(find.text(_l10n.wemustMoodleShiftMidnight), findsOneWidget);
    expect(sync, findsNothing);

    await _tap(tester, shift);
    expect(tester.widget<SwitchListTile>(shift).value, isFalse);
    expect(
      (await storedSettings.loadWemustSyncSettings()).shiftMidnightDeadlines,
      isFalse,
    );

    await _tap(tester, toggle);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(
      (await storedSettings.loadWemustSyncSettings()).moodleSyncEnabled,
      isFalse,
    );
    expect(shift.hitTestable(), findsNothing);
    expect(_control('moodle-history').hitTestable(), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(sync).enabled, isFalse);
    expect(tester.widget<FilledButton>(_control('update')).enabled, isTrue);
    expect(find.textContaining(_l10n.wemustMoodleDisabled), findsOneWidget);
    expect(find.byTooltip(_l10n.wemustMoodleDisabled), findsOneWidget);
    await tester.tap(sync, warnIfMissed: false);
    expect(notifier.moodleSyncCalls, 0);

    await _tap(tester, _control('online-sync-settings'));
    await _tap(tester, toggle);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(
      (await storedSettings.loadWemustSyncSettings()).moodleSyncEnabled,
      isTrue,
    );
    expect(tester.widget<SwitchListTile>(shift).value, isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(sync).enabled, isTrue);
    expect(find.textContaining(_l10n.wemustMoodleDisabled), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final (width, scale, locale) in [
    (320.0, 1.6, _en),
    (360.0, 1.0, const Locale('zh')),
    (410.0, 1.0, _en),
    (480.0, 1.2, const Locale('zh', 'HK')),
    (860.0, 1.0, const Locale('zh')),
  ]) {
    testWidgets('sync buttons match at ${width}dp and ${scale}x in $locale', (
      tester,
    ) async {
      await _pump(
        tester,
        _FakeWemustNotifier(),
        size: Size(width, 1150),
        textScale: scale,
        locale: locale,
      );
      final update = _control('update');
      final moodle = _control('moodle-sync');
      expect(tester.widget(moodle), isA<FilledButton>());
      expect(tester.getSize(moodle), tester.getSize(update));
      final left = tester.getRect(update);
      final right = tester.getRect(moodle);
      expect(right.top, left.top);
      expect(right.left - left.right, closeTo(8, .01));
      final l = lookupAppLocalizations(locale);
      expect(find.text(l.wemustUpdateSchedule), findsOneWidget);
      expect(find.text(l.wemustUpdateDeadlines), findsOneWidget);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(_control('interval'), findsNothing);
      expect(_control('check-history'), findsNothing);
      final settings = _control('online-sync-settings');
      expect(tester.getTopLeft(settings).dy, greaterThan(left.bottom));
      expect(
        find.text(l.wemustSyncAttendanceOn(l.wemustEveryHours(12))),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(_control('switch-account')).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(settings).dy),
      );
      if (scale == 1) {
        expect(left.height, inInclusiveRange(40, 64));
        expect(
          tester.getSize(find.byType(WemustImportCard)).height,
          lessThan(480),
        );
      }
      expect(
        find.ancestor(of: moodle, matching: find.byType(Tooltip)),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('320dp Moodle-only sync prevents repeat taps and shows totals', (
    tester,
  ) async {
    final notifier = _FakeWemustNotifier();
    await _pump(
      tester,
      notifier,
      size: const Size(320, 640),
      textScale: 1.6,
      reducedMotion: true,
      wallpaper: true,
    );
    final sync = _control('moodle-sync');
    await tester.ensureVisible(sync);
    await tester.pumpAndSettle();
    final gate = notifier.moodleGate = Completer<void>();
    await tester.tap(sync);
    await tester.pump();

    final progress = find.descendant(
      of: sync,
      matching: find.byType(CircularProgressIndicator),
    );
    expect(tester.widget<ButtonStyleButton>(sync).onPressed, isNull);
    expect(tester.getSize(progress), const Size.square(16));
    expect(tester.getSize(sync), tester.getSize(_control('update')));
    expect(tester.widget<CircularProgressIndicator>(progress).value, isNotNull);
    await tester.tap(sync, warnIfMissed: false);
    await tester.pump();
    expect(notifier.moodleSyncCalls, 1);
    expect(notifier.updateCalls, 0);

    gate.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<ButtonStyleButton>(sync).onPressed, isNotNull);
    expect(_snackText(_moodleSummaryText(_l10n)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('combined update distinguishes Moodle success and failure', (
    tester,
  ) async {
    final notifier = _FakeWemustNotifier()
      ..nextSummary = _summary(added: 2)
      ..nextMoodleSummary = _moodleSummary;
    await _pump(
      tester,
      notifier,
      size: const Size(320, 640),
      textScale: 1.5,
      reducedMotion: true,
    );
    final update = _control('update');
    await _tap(tester, update);
    expect(_snackText(_l10n.wemustChanges(2, 0, 0)), findsOneWidget);
    expect(_snackText(_moodleSummaryText(_l10n)), findsOneWidget);
    expect(
      find.textContaining(_l10n.wemustTimetableCount('2609', 18)),
      findsOneWidget,
    );
    expect(find.textContaining(_l10n.wemustDeadlineCount(8)), findsOneWidget);

    ScaffoldMessenger.of(
      tester.element(find.byType(WemustImportCard)),
    ).removeCurrentSnackBar();
    await tester.pumpAndSettle();
    notifier
      ..nextSummary = _summary(updated: 1)
      ..moodleError = const WemustClientException(
        WemustAuthErrorCode.networkError,
        'Raw Moodle error details',
      );
    await _tap(tester, update);

    expect(_snackText(_l10n.wemustChanges(0, 1, 0)), findsOneWidget);
    expect(_snackText(_l10n.moodleSyncNetworkError), findsOneWidget);
    expect(_snackText(_moodleSummaryText(_l10n)), findsNothing);
    expect(find.text(_l10n.moodleSyncNetworkError), findsOneWidget);
    expect(find.textContaining('Raw Moodle error details'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a failed automatic timetable check still shows fresh Moodle results',
    (tester) async {
      await SettingsService().saveWemustSyncSettings(
        WemustSyncSettings(
          lastSummary: _summary(),
          moodleLastSummary: _moodleSummary,
        ),
      );
      final notifier = _FakeWemustNotifier()
        ..automaticError = const WemustClientException(
          WemustAuthErrorCode.networkError,
          'Raw error',
        );
      await _pump(tester, notifier);
      expect(find.textContaining(_l10n.wemustSyncFailed), findsOneWidget);
      expect(
        find.textContaining(_l10n.wemustDeadlineCount(_moodleSummary.total)),
        findsOneWidget,
      );
      expect(
        find.textContaining(_l10n.wemustTimetableCount('2609', 18)),
        findsNothing,
      );
      expect(find.textContaining('Raw error'), findsNothing);
      expect(_control('relogin'), findsNothing);
    },
  );

  testWidgets('standalone Moodle authentication error offers sign in again', (
    tester,
  ) async {
    final notifier = _FakeWemustNotifier()
      ..moodleError = const WemustClientException(
        WemustAuthErrorCode.tokenExpired,
        'Raw Moodle error details',
      );
    await _pump(tester, notifier);
    await _tap(tester, _control('moodle-sync'));
    expect(find.text(_l10n.moodleSyncSessionExpired), findsWidgets);
    final relogin = _control('moodle-relogin');
    expect(relogin, findsOneWidget);
    await _tap(tester, _control('online-sync-settings'));
    expect(find.text(_l10n.moodleSyncSessionExpired), findsWidgets);
    await _tap(tester, relogin);
    expect(find.text(_l10n.wemustSignInTitle), findsOneWidget);
    expect(
      tester.widget<EditableText>(_editor('username')).controller.text,
      _studentNo,
    );
  });

  testWidgets(
    'view schedule returns from a secondary ImportPage to the shell',
    (tester) async {
      final notifier = _FakeWemustNotifier();
      final container = await _pump(tester, notifier);
      final navigator = Navigator.of(
        tester.element(find.byType(WemustImportCard)),
      );
      const parent = Key('fixture-secondary-parent');
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: SizedBox(key: parent)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(
            settings: const RouteSettings(
              name: 'orbit-standalone-tab',
              arguments: BackgroundPage.import,
            ),
            builder: (_) => const ImportPage(showBackButton: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await _tap(tester, _control('update'));
      await _tap(tester, find.text(_l10n.importViewGrid));
      expect(container.read(appNavIndexProvider), AppTab.grid.index);
      expect(find.byType(ImportPage), findsNothing);
      expect(find.byKey(parent), findsNothing);
    },
  );

  testWidgets(
    'sync entry has full dividers and switches meet their panels directly',
    (tester) async {
      await _pump(tester, _FakeWemustNotifier(), size: const Size(540, 1600));
      final entry = _control('online-sync-settings');
      final bounds = tester.getRect(entry);
      final dividers = find.descendant(
        of: find.byType(WemustImportCard),
        matching: find.byType(Divider),
      );
      final lines = [
        for (var i = 0; i < dividers.evaluate().length; i++) dividers.at(i),
      ];
      for (final edge in [bounds.top, bounds.bottom]) {
        final line = lines.singleWhere((finder) {
          final rect = tester.getRect(finder);
          return rect.top == edge || rect.bottom == edge;
        });
        final divider = tester.widget<Divider>(line);
        expect(tester.getSize(line).width, bounds.width);
        expect(divider.height, 1);
        expect(divider.indent ?? 0, 0);
        expect(divider.endIndent ?? 0, 0);
      }

      await _tap(tester, entry);
      expect(find.byType(SettingsGroup), findsNWidgets(4));
      expect(find.byKey(const Key('notice-settings')), findsOneWidget);
      for (final name in [
        'moodle-toggle',
        'auto-update-toggle',
        'attendance-toggle',
      ]) {
        final toggle = _control(name);
        final group = find.ancestor(
          of: toggle,
          matching: find.byType(SettingsGroup),
        );
        final panel = find.descendant(
          of: group,
          matching: find.byType(SettingsSubpanel),
        );
        expect(tester.widget<SettingsGroup>(group).divided, isFalse);
        expect(tester.widget<SettingsSubpanel>(panel).expanded, isTrue);
        expect(tester.getTopLeft(panel).dy, tester.getBottomLeft(toggle).dy);
      }
      final inner = find.descendant(
        of: _control('auto-update'),
        matching: find.byType(Divider),
      );
      expect(tester.widget<Divider>(inner).indent, 16);
      expect(tester.widget<Divider>(inner).endIndent, 16);
      expect(
        tester.getTopLeft(inner).dy,
        greaterThan(tester.getBottomLeft(_control('interval')).dy),
      );
      expect(
        tester.getBottomLeft(inner).dy,
        tester.getTopLeft(_control('wifi-only')).dy,
      );
    },
  );

  testWidgets('legacy manual-only settings resume at twelve hours', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      WemustSyncSettings.storageKey: '{"autoUpdateInterval":"manualOnly"}',
    });
    await _pump(tester, _FakeWemustNotifier());
    await _tap(tester, _control('online-sync-settings'));
    final toggle = _control('auto-update-toggle');
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await _tap(tester, toggle);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(
      (await SettingsService().loadWemustSyncSettings()).autoUpdateInterval,
      WemustAutoUpdateInterval.every12Hours,
    );
  });

  testWidgets('update intervals persist and control the Wi-Fi option', (
    tester,
  ) async {
    final notifier = _FakeWemustNotifier();
    final container = await _pump(
      tester,
      notifier,
      size: const Size(1100, 900),
    );
    final card = find.descendant(
      of: find.byType(WemustImportCard),
      matching: find.byType(Card),
    );
    expect(tester.widget<Card>(card).clipBehavior, Clip.antiAlias);
    final material = tester.widget<Material>(
      find.descendant(of: card, matching: find.byType(Material)).first,
    );
    expect(material.clipBehavior, Clip.antiAlias);
    expect(
      (material.shape! as RoundedRectangleBorder).borderRadius,
      BorderRadius.circular(16),
    );
    final interval = _control('interval');
    final auto = _control('auto-update-toggle');
    final wifi = _control('wifi-only');
    expect(interval, findsNothing);
    await _tap(tester, _control('online-sync-settings'));
    expect(tester.widget<SwitchListTile>(auto).value, isTrue);
    expect(find.text(_l10n.wemustAutoUpdateHint), findsOneWidget);
    final dropdown = find.descendant(
      of: interval,
      matching: find.byWidgetPredicate(
        (w) => w is DropdownButton<WemustAutoUpdateInterval>,
      ),
    );
    expect(
      tester
          .widget<DropdownButton<WemustAutoUpdateInterval>>(dropdown)
          .items!
          .map((item) => item.value),
      [
        WemustAutoUpdateInterval.every6Hours,
        WemustAutoUpdateInterval.every12Hours,
        WemustAutoUpdateInterval.every24Hours,
      ],
    );
    expect(
      tester.state<FormFieldState<WemustAutoUpdateInterval>>(interval).value,
      WemustAutoUpdateInterval.every12Hours,
    );
    expect(tester.getSize(_control('auto-update')).width, 720 - 32);
    await _tap(tester, wifi);
    expect(notifier.settings.wifiOnly, isTrue);
    final stored = SettingsService();
    for (final (hours, value) in const [
      (6, WemustAutoUpdateInterval.every6Hours),
      (24, WemustAutoUpdateInterval.every24Hours),
      (12, WemustAutoUpdateInterval.every12Hours),
      (6, WemustAutoUpdateInterval.every6Hours),
    ]) {
      await _tap(tester, interval);
      final label = _l10n.wemustHours(hours);
      await _tap(tester, find.text(label).last);
      expect(notifier.settings.autoUpdateInterval, value);
      final saved = await stored.loadWemustSyncSettings();
      expect(saved.autoUpdateInterval, value);
      expect(saved.wifiOnly, isTrue);
      expect(tester.widget<SwitchListTile>(wifi).value, isTrue);
    }
    await _tap(tester, auto);
    expect(tester.widget<SwitchListTile>(auto).value, isFalse);
    expect(interval.hitTestable(), findsNothing);
    expect(wifi.hitTestable(), findsNothing);
    expect(
      (await stored.loadWemustSyncSettings()).autoUpdateInterval,
      WemustAutoUpdateInterval.manualOnly,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    container.invalidate(wemustSyncProvider);
    await tester.pumpAndSettle();
    expect(
      find.text(
        _l10n.wemustSyncAttendanceOn(_l10n.wemustManualOnlyDescription),
      ),
      findsOneWidget,
    );
    await _tap(tester, _control('online-sync-settings'));
    expect(tester.widget<SwitchListTile>(auto).value, isFalse);
    await _tap(tester, auto);
    expect(
      tester.state<FormFieldState<WemustAutoUpdateInterval>>(interval).value,
      WemustAutoUpdateInterval.every6Hours,
    );
    expect(tester.widget<SwitchListTile>(wifi).value, isTrue);
    expect(
      (await stored.loadWemustSyncSettings()).autoUpdateInterval,
      WemustAutoUpdateInterval.every6Hours,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      find.text(_l10n.wemustSyncAttendanceOn(_l10n.wemustEveryHours(6))),
      findsOneWidget,
    );
    expect(interval, findsNothing);
    expect(wifi, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'desktop secondary click returns from Moodle status to the card',
    (tester) async {
      final notifier = _FakeWemustNotifier();
      await _pump(tester, notifier, desktop: true, size: const Size(1100, 850));
      await _tap(tester, _control('moodle-sync'));
      await _tap(tester, _control('online-sync-settings'));
      expect(
        find.descendant(
          of: find.byType(SettingsSubpanel),
          matching: find.textContaining(_moodleSummaryText(_l10n)),
        ),
        findsOneWidget,
      );
      expect(find.textContaining(_l10n.moodleLastSynced('')), findsOneWidget);
      await tester.tapAt(
        const Offset(32, 160),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.byType(WemustSyncSettingsPage), findsNothing);
      expect(_control('moodle-sync').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('identity visibility survives a reload and can be restored', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      WemustSyncSettings.storageKey: '{}',
    });
    final notifier = _FakeWemustNotifier();
    final container = await _pump(
      tester,
      notifier,
      size: const Size(320, 640),
      textScale: 1.4,
    );
    final toggle = _control('privacy-toggle');
    final name = find.text(_studentName);
    final number = find.textContaining(_studentNo);
    final checked = find.textContaining(_l10n.wemustLastChecked(''));
    expect(notifier.settings.hideStudentIdentity, isFalse);
    expect(name, findsOneWidget);
    expect(number, findsOneWidget);
    expect(find.byTooltip(_l10n.wemustHideStudentIdentity), findsOneWidget);

    await _tap(tester, toggle);
    expect(name, findsNothing);
    expect(number, findsNothing);
    expect(checked, findsOneWidget);
    expect(find.text(_l10n.wemustAccount), findsOneWidget);
    expect(find.byTooltip(_l10n.wemustShowStudentIdentity), findsOneWidget);
    expect(
      (await SettingsService().loadWemustSyncSettings()).hideStudentIdentity,
      isTrue,
    );

    container.invalidate(wemustSyncProvider);
    await tester.pumpAndSettle();
    expect(name, findsNothing);
    expect(number, findsNothing);
    expect(checked, findsOneWidget);
    await _tap(tester, toggle);
    expect(name, findsOneWidget);
    expect(number, findsOneWidget);
    expect(
      (await SettingsService().loadWemustSyncSettings()).hideStudentIdentity,
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('authentication pause exposes a prefilled sign-in dialog', (
    tester,
  ) async {
    await SettingsService().saveWemustSyncSettings(
      const WemustSyncSettings(hideStudentIdentity: true),
    );
    final notifier = _FakeWemustNotifier(pauseReason: 'account_locked');
    await _pump(tester, notifier);
    expect(find.text(_studentName), findsNothing);
    expect(find.textContaining(_studentNo), findsNothing);
    expect(find.text(_l10n.wemustReconnectRequired), findsOneWidget);
    expect(find.text(_l10n.wemustAccountLocked), findsOneWidget);
    await _tap(tester, _control('relogin'));
    expect(
      tester.widget<EditableText>(_editor('username')).controller.text,
      _studentNo,
    );
    expect(
      tester.widget<EditableText>(_editor('password')).controller.text,
      isEmpty,
    );
  });

  testWidgets('sign-out requires confirmation and restores the import entry', (
    tester,
  ) async {
    final notifier = _FakeWemustNotifier();
    await _pump(tester, notifier);
    await _tap(tester, _control('switch-account'));
    expect(find.text(_l10n.wemustSignOutTitle), findsOneWidget);
    expect(find.text(_l10n.wemustSignOutDescription), findsOneWidget);
    expect(notifier.signOutCalls, 0);
    await _tap(tester, _control('cancel'));
    expect(find.text(_studentName), findsOneWidget);

    await _tap(tester, _control('switch-account'));
    await _tap(tester, _control('sign-out'));
    expect(notifier.signOutCalls, 1);
    expect(_control('sign-in'), findsOneWidget);
    expect(_control('update'), findsNothing);
    expect(find.text(_studentName), findsNothing);
  });

  for (final (width, locale) in const [
    (320.0, Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans')),
    (390.0, Locale('zh')),
    (1100.0, Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant')),
  ]) {
    testWidgets('ImportPage fits at ${width.toInt()} dp in $locale', (
      tester,
    ) async {
      final narrow = width == 320;
      final notifier = _FakeWemustNotifier();
      await _pump(
        tester,
        notifier,
        size: Size(width, narrow ? 640 : 900),
        locale: locale,
        home: ImportPage(showBackButton: narrow),
        reducedMotion: narrow,
        textScale: narrow ? 1.4 : 1,
        wallpaper: narrow,
      );
      final l10n = lookupAppLocalizations(locale);
      expect(
        tester.getSize(_control('update')).width,
        tester.getSize(_control('moodle-sync')).width,
      );
      final scrollable = find
          .descendant(
            of: find.byType(ImportPage),
            matching: find.byType(Scrollable),
          )
          .first;
      if (narrow) {
        expect(find.byType(BackButton), findsOneWidget);
        final card = find.descendant(
          of: find.byType(WemustImportCard),
          matching: find.byType(Card),
        );
        expect(find.text(_studentName).hitTestable(), findsOneWidget);
        final material = tester.widget<Material>(
          find.descendant(of: card, matching: find.byType(Material)).first,
        );
        expect(material.color?.a, closeTo(.6, .001));
        await tester.scrollUntilVisible(
          _control('online-sync-settings').hitTestable(),
          150,
          scrollable: scrollable,
        );
      }
      await _tap(tester, _control('online-sync-settings'));
      expect(find.byType(WemustSyncSettingsPage), findsOneWidget);
      expect(find.text(l10n.wemustOnlineSyncSettings), findsOneWidget);
      final pageScroll = find
          .descendant(
            of: find.byType(WemustSyncSettingsPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        _control('interval'),
        140,
        scrollable: pageScroll,
      );
      expect(
        tester.widget(_control('interval')),
        isA<DropdownButtonFormField<WemustAutoUpdateInterval>>(),
      );
      expect(
        tester.getTopLeft(_control('interval')).dx -
            tester.getTopLeft(_control('wifi-only')).dx,
        16,
      );
      await tester.scrollUntilVisible(
        _control('check-history'),
        180,
        scrollable: pageScroll,
      );
      await tester.pumpAndSettle();
      expect(_control('check-history').hitTestable(), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.scrollUntilVisible(
        find.text(l10n.wemustLocalSection),
        150,
        scrollable: scrollable,
      );
      expect(find.text(l10n.wemustLocalSection), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
