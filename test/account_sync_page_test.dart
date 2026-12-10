import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/core/widgets/settings_subpanel.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/settings/account_sync_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/auto_sync_settings.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/services/webdav_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

const _credentials = WebDavCredentials(
  config: WebDavConfig(
    serverUrl: 'https://nas.example/dav/',
    remotePath: '/CourseSync',
    username: 'user-name',
  ),
  password: ' local-token ',
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('presets supply the expected address, path and provider hint', (
    tester,
  ) async {
    final l10n = await _openPage(tester, _TestAccountSyncNotifier());
    final jianguoyun = _byKey('webdav-preset-jianguoyun');
    await _tap(tester, jianguoyun);

    expect(tester.widget<ChoiceChip>(jianguoyun).selected, isTrue);
    expect(
      _field(tester, 'webdav-server-url').controller!.text,
      'https://dav.jianguoyun.com/dav/',
    );
    expect(_field(tester, 'webdav-remote-path').controller!.text, '/Orbit');
    await _reveal(tester, find.text(l10n.webdavJianguoyunHint));
    expect(find.text(l10n.webdavJianguoyunHint), findsOneWidget);

    for (final preset in [WebDavPreset.nextcloud, WebDavPreset.alist]) {
      await _tap(tester, _byKey('webdav-preset-${preset.name}'));
      final server = _field(tester, 'webdav-server-url');
      expect(server.controller!.text, isEmpty);
      expect(server.decoration!.hintText, preset.defaultServerUrl);
      expect(find.text(l10n.webdavJianguoyunHint), findsNothing);
    }
  });

  testWidgets('Nutstore setup guide shows all four steps in a sheet', (
    tester,
  ) async {
    await _openPage(
      tester,
      _TestAccountSyncNotifier(),
      size: const Size(360, 760),
    );
    await _tap(tester, _byKey('webdav-preset-jianguoyun'));
    expect(_byKey('webdav-jianguoyun-guide-shortcut'), findsOneWidget);
    await _tap(tester, _byKey('webdav-jianguoyun-guide'));

    expect(_byKey('webdav-jianguoyun-guide-sheet'), findsOneWidget);
    expect(find.byType(OrbitBottomSheetHandle), findsOneWidget);
    for (var step = 1; step <= 4; step++) {
      expect(_byKey('webdav-jianguoyun-guide-step-$step'), findsOneWidget);
    }
    final website = _byKey('webdav-jianguoyun-guide-open-site');
    await _reveal(tester, website);
    expect(website.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'test connection remains busy and reports successful validation',
    (tester) async {
      final waiting = Completer<void>();
      final notifier = _TestAccountSyncNotifier()
        ..connectionGate = waiting.future;
      final l10n = await _openPage(tester, notifier);
      await _fillConnection(tester);
      final testButton = _byKey('webdav-test');
      await _reveal(tester, testButton);
      await tester.tap(testButton);
      await tester.pump();

      expect(notifier.testCount, 1);
      expect(tester.widget<OutlinedButton>(testButton).onPressed, isNull);
      expect(
        tester.widget<FilledButton>(_byKey('webdav-connect')).onPressed,
        isNull,
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(testButton);
      expect(notifier.testCount, 1);

      waiting.complete();
      await tester.pumpAndSettle();
      expect(find.text(l10n.webdavConnectionSucceeded), findsOneWidget);
      expect(notifier.tested?.config.normalizedRemotePath, '/CourseSync');
      expect(notifier.tested?.password, _credentials.password);
    },
  );

  for (final (error, message)
      in <(WebDavErrorCode, String Function(AppLocalizations))>[
        (WebDavErrorCode.unauthorized, (l10n) => l10n.webdavUnauthorized),
        (WebDavErrorCode.forbidden, (l10n) => l10n.webdavForbidden),
        (WebDavErrorCode.rateLimited, (l10n) => l10n.webdavRateLimited),
        (WebDavErrorCode.networkError, (l10n) => l10n.webdavNetworkError),
      ]) {
    testWidgets('connection test localizes ${error.name} without server text', (
      tester,
    ) async {
      final notifier = _TestAccountSyncNotifier()
        ..connectionError = WebDavException(error, 'sensitive-server-content');
      final l10n = await _openPage(tester, notifier);
      await _fillConnection(tester);
      await _tap(tester, _byKey('webdav-test'));

      expect(find.text(message(l10n)), findsOneWidget);
      expect(find.textContaining('sensitive-server-content'), findsNothing);
      expect(notifier.connected, isNull);
    });
  }

  testWidgets('HTTP opt-in and password visibility are limited to the form', (
    tester,
  ) async {
    final notifier = _TestAccountSyncNotifier();
    final l10n = await _openPage(tester, notifier);
    final passwordField = _byKey('webdav-password');
    expect(_field(tester, 'webdav-password').obscureText, isTrue);
    expect(_field(tester, 'webdav-password').enableSuggestions, isFalse);
    expect(
      _field(tester, 'webdav-password').enableIMEPersonalizedLearning,
      isFalse,
    );
    await _reveal(tester, passwordField);
    await _tap(tester, find.byTooltip(l10n.webdavShowPassword));
    expect(_field(tester, 'webdav-password').obscureText, isFalse);
    await _tap(tester, find.byTooltip(l10n.webdavHidePassword));
    expect(_field(tester, 'webdav-password').obscureText, isTrue);
    final insecure = find.text(l10n.webdavAllowHttp);
    expect(insecure, findsNothing);

    await _fillConnection(tester, serverUrl: 'http://nas.example/dav/');
    await _tap(tester, _byKey('webdav-test'));
    expect(notifier.testCount, 0);
    await _tap(tester, insecure);
    await _tap(tester, _byKey('webdav-test'));
    expect(notifier.tested?.config.allowInsecureHttp, isTrue);
    expect(find.text(l10n.webdavConnectionSucceeded), findsOneWidget);

    await _enter(tester, 'webdav-server-url', _credentials.config.serverUrl);
    expect(insecure, findsNothing);
    await _tap(tester, _byKey('webdav-test'));
    expect(notifier.tested?.config.allowInsecureHttp, isFalse);
  });

  testWidgets('connection reviews the initial merge, then syncs on demand', (
    tester,
  ) async {
    final notifier = _TestAccountSyncNotifier(requireMerge: true);
    final l10n = await _openPage(tester, notifier);
    await _fillConnection(tester);
    await _tap(tester, _byKey('webdav-connect'));

    expect(
      notifier.connected?.config.normalizedServerUrl,
      _credentials.config.serverUrl,
    );
    expect(find.text(l10n.webdavMergeTitle), findsOneWidget);
    expect(find.text(l10n.webdavMergeLocal(1)), findsOneWidget);
    expect(find.text(l10n.webdavMergeRemote(1)), findsOneWidget);
    expect(find.text(l10n.webdavMergeIdentical(1)), findsOneWidget);
    final confirm = _byKey('webdav-confirm-merge');
    await _reveal(tester, confirm);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await _tap(tester, find.text(l10n.webdavKeepLocal));
    await _tap(tester, confirm);
    expect(notifier.mergeChoices, {'same-record': true});
    expect(_byKey('webdav-summary-card'), findsOneWidget);
    expect(find.text('nas.example'), findsOneWidget);
    expect(find.text('/CourseSync'), findsOneWidget);
    expect(find.text('user-name'), findsOneWidget);
    expect(find.textContaining('local-token'), findsNothing);

    await _tap(tester, _byKey('webdav-sync-now'));
    expect(notifier.syncCount, 1);
    expect(_byKey('webdav-conflict-section'), findsNothing);
  });

  testWidgets('initial merge can bulk-select either side and refine one item', (
    tester,
  ) async {
    final conflicts = _manyConflicts(3);
    final notifier = _TestAccountSyncNotifier(
      startConnected: true,
      requireMerge: true,
      conflictRows: conflicts,
    );
    final l10n = await _openPage(tester, notifier);
    final confirm = _byKey('webdav-confirm-merge');
    final first = _byKey('webdav-merge-conflict-conflict-0');
    expect(find.text(l10n.webdavMergeProgress(0, 3)), findsOneWidget);
    expect(
      tester.getBottomLeft(confirm).dy,
      lessThan(tester.getTopLeft(first).dy),
    );
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await _tap(tester, _byKey('webdav-merge-all-local'));
    final firstChoices = find.descendant(
      of: first,
      matching: find.byType(RadioGroup<bool>),
    );
    expect(tester.widget<RadioGroup<bool>>(firstChoices).groupValue, isTrue);
    expect(find.text(l10n.webdavMergeProgress(3, 3)), findsOneWidget);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);

    await _tap(tester, _byKey('webdav-merge-all-remote'));
    expect(tester.widget<RadioGroup<bool>>(firstChoices).groupValue, isFalse);
    await _tap(
      tester,
      find.descendant(of: first, matching: find.text(l10n.webdavKeepLocal)),
    );
    tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!
        .jumpTo(0);
    await tester.pumpAndSettle();
    await _tap(tester, confirm);

    expect(notifier.mergeChoices, {
      for (final (index, conflict) in conflicts.indexed)
        conflict.id: index == 0,
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'long initial merge expands lazily and scrolls across the full viewport',
    (tester) async {
      final conflicts = _manyConflicts(24);
      final notifier = _TestAccountSyncNotifier(
        startConnected: true,
        requireMerge: true,
        conflictRows: conflicts,
      );
      final l10n = await _openPage(
        tester,
        notifier,
        size: const Size(1100, 800),
      );
      final scrollView = find.byType(CustomScrollView);
      final scrollbar = find.byType(Scrollbar);
      final toggle = _byKey('webdav-merge-toggle-details');
      final first = _byKey('webdav-merge-conflict-conflict-0');
      final last = _byKey('webdav-merge-conflict-conflict-23');
      expect(scrollView, findsOneWidget);
      expect(scrollbar, findsOneWidget);
      expect(tester.getRect(scrollView).width, 1100);
      expect(tester.getRect(scrollbar).right, 1100);
      expect(find.text(l10n.webdavConflictExpand(24)), findsOneWidget);
      expect(first, findsNothing);
      expect(last, findsNothing);

      await _tap(tester, _byKey('webdav-merge-all-local'));
      expect(_byKey('webdav-confirm-merge').hitTestable(), findsOneWidget);
      await _tap(tester, toggle);
      expect(first, findsOneWidget);
      expect(last, findsNothing);
      expect(find.byType(SliverList), findsWidgets);

      final controller = tester
          .widget<CustomScrollView>(scrollView)
          .controller!;
      final offsetBeforeWheel = controller.offset;
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(28, 360),
          scrollDelta: Offset(0, 300),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(offsetBeforeWheel));

      controller.jumpTo(0);
      await tester.pumpAndSettle();
      final viewport = tester.getRect(scrollbar);
      await tester.dragFrom(
        Offset(viewport.right - 5, viewport.top + 12),
        Offset(0, viewport.height - 40),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(
        controller.offset,
        greaterThan(controller.position.maxScrollExtent * .8),
      );
      await _reveal(tester, last);
      expect(last.hitTestable(), findsOneWidget);
      expect(first, findsNothing);
      await _tap(
        tester,
        find.descendant(of: last, matching: find.text(l10n.webdavUseRemote)),
      );

      controller.jumpTo(0);
      await tester.pumpAndSettle();
      await _tap(tester, toggle);
      expect(first, findsNothing);
      await _tap(tester, _byKey('webdav-confirm-merge'));
      expect(notifier.mergeChoices, {
        for (final (index, conflict) in conflicts.indexed)
          conflict.id: index != 23,
      });
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('connected conflicts are listed and resolved inline', (
    tester,
  ) async {
    final notifier = _TestAccountSyncNotifier(
      startConnected: true,
      startConflicted: true,
    );
    final l10n = await _openPage(tester, notifier);
    expect(_byKey('webdav-conflict-section'), findsOneWidget);
    expect(find.text('Linear algebra'), findsOneWidget);
    expect(find.text(l10n.webdavConflictLocalValue('A100')), findsOneWidget);
    expect(find.text(l10n.webdavConflictRemoteValue('B234')), findsOneWidget);
    await _tap(tester, find.text(l10n.webdavUseRemote));

    expect(notifier.resolution, ('same-record', false));
    expect(_byKey('webdav-conflict-section'), findsNothing);
  });

  testWidgets('connected bulk conflict actions send one batch and sync once', (
    tester,
  ) async {
    final conflicts = _manyConflicts(24);
    final notifier = _TestAccountSyncNotifier(
      startConnected: true,
      startConflicted: true,
      conflictRows: conflicts,
    );
    final l10n = await _openPage(tester, notifier);
    final first = _byKey('webdav-conflict-conflict-0');
    final last = _byKey('webdav-conflict-conflict-23');
    expect(
      find.text(l10n.webdavConflictExpand(conflicts.length)),
      findsOneWidget,
    );
    expect(first, findsNothing);
    expect(_byKey('webdav-conflicts-all-local'), findsOneWidget);
    await _tap(tester, _byKey('webdav-conflicts-toggle-details'));
    expect(first, findsOneWidget);
    expect(last, findsNothing);

    await _tap(tester, _byKey('webdav-conflicts-all-remote'));

    expect(
      notifier.bulkResolution?.$1,
      conflicts.map((conflict) => conflict.id),
    );
    expect(notifier.bulkResolution?.$2, isFalse);
    expect(notifier.syncCount, 1);
    expect(notifier.resolution, isNull);
    expect(_byKey('webdav-conflict-section'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('automatic sync and Wi-Fi only preferences save separately', (
    tester,
  ) async {
    final automatic = _AutoSyncSettings();
    await _openPage(
      tester,
      _TestAccountSyncNotifier(startConnected: true),
      automatic: automatic,
    );
    await _reveal(tester, _byKey('webdav-auto-sync'));
    expect(find.byType(SettingsSubpanel), findsOneWidget);
    await _tap(tester, _byKey('webdav-wifi-only'));
    expect(automatic.value.networkPolicy, SyncNetworkPolicy.unmetered);
    expect(automatic.value.enabled, isTrue);

    await _tap(tester, _byKey('webdav-auto-sync'));
    expect(automatic.value.enabled, isFalse);
    await _tap(tester, _byKey('webdav-auto-sync'));
    expect(automatic.value.enabled, isTrue);
    expect(automatic.value.networkPolicy, SyncNetworkPolicy.unmetered);
  });

  testWidgets('creates, lists and confirms restoration of a snapshot', (
    tester,
  ) async {
    final notifier = _TestAccountSyncNotifier(startConnected: true);
    final l10n = await _openPage(
      tester,
      notifier,
      size: const Size(320, 800),
      textScale: 1.8,
    );
    await _tap(tester, _byKey('webdav-create-snapshot'));
    expect(notifier.createdCount, 1);
    expect(find.text(l10n.webdavSnapshotCreated), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    await _tap(tester, _byKey('webdav-manage-snapshots'));
    expect(notifier.snapshotLists, 1);
    expect(find.byType(OrbitBottomSheetHandle), findsOneWidget);
    final newest = notifier.snapshots.first.fileName;
    final oldest = notifier.snapshots.last.fileName;
    final snapshot = _byKey('webdav-snapshot-$newest');
    expect(snapshot, findsOneWidget);
    expect(
      find.descendant(of: snapshot, matching: find.text('1.5 KiB')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: snapshot, matching: find.textContaining('2026')),
      findsOneWidget,
    );
    expect(_byKey('webdav-snapshot-$oldest'), findsNothing);
    await _tap(tester, snapshot);
    expect(notifier.restoredSnapshot, isNull);
    expect(find.byType(AlertDialog), findsOneWidget);
    await _tap(tester, _byKey('webdav-restore-confirm'));

    expect(notifier.restoredSnapshot, newest);
    expect(find.text(l10n.webdavSnapshotRestored), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop snapshot management uses a centered dialog', (
    tester,
  ) async {
    await _openPage(
      tester,
      _TestAccountSyncNotifier(startConnected: true),
      size: const Size(1100, 900),
    );
    await _tap(tester, _byKey('webdav-manage-snapshots'));

    final dialog = find.byType(Dialog);
    expect(dialog, findsOneWidget);
    expect(tester.getCenter(dialog).dx, closeTo(550, .01));
    expect(find.byType(OrbitBottomSheetHandle), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('edits credentials in a shared sheet and confirms disconnect', (
    tester,
  ) async {
    final notifier = _TestAccountSyncNotifier(startConnected: true);
    final l10n = await _openPage(tester, notifier, size: const Size(420, 1000));
    await _tap(tester, _byKey('webdav-edit'));
    expect(find.byType(OrbitBottomSheetHandle), findsOneWidget);
    expect(
      _field(tester, 'webdav-server-url').controller!.text,
      _credentials.config.serverUrl,
    );
    expect(
      _field(tester, 'webdav-remote-path').controller!.text,
      '/CourseSync',
    );
    expect(_field(tester, 'webdav-username').controller!.text, 'user-name');
    expect(_field(tester, 'webdav-password').obscureText, isTrue);
    expect(_field(tester, 'webdav-password').controller!.text, isEmpty);
    await _enter(tester, 'webdav-password', 'replacement-password');
    await _tap(tester, _byKey('webdav-test'));
    expect(notifier.tested?.password, 'replacement-password');
    await _tap(tester, _byKey('webdav-connect'));
    expect(notifier.connected?.password, 'replacement-password');
    expect(find.byType(OrbitBottomSheetHandle), findsNothing);
    expect(find.textContaining('replacement-password'), findsNothing);

    await _tap(tester, _byKey('webdav-disconnect'));
    expect(notifier.disconnectCount, 0);
    expect(find.text(l10n.webdavDisconnectConfirm), findsOneWidget);
    await _tap(tester, _byKey('webdav-disconnect-confirm'));
    expect(notifier.disconnectCount, 1);
    expect(_byKey('webdav-intro-card'), findsOneWidget);
  });

  for (final locale in const [
    Locale('en'),
    Locale('zh'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
  ]) {
    testWidgets('connection form fits 320dp with enlarged text in $locale', (
      tester,
    ) async {
      await _openPage(
        tester,
        _TestAccountSyncNotifier(),
        locale: locale,
        size: const Size(320, 640),
        textScale: 1.8,
      );
      await _tap(tester, _byKey('webdav-preset-jianguoyun'));
      await _reveal(tester, _byKey('webdav-connect'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('connected cards align to 16dp and center on desktop', (
    tester,
  ) async {
    await _openPage(
      tester,
      _TestAccountSyncNotifier(startConnected: true),
      size: const Size(360, 800),
    );
    final surface = find
        .descendant(
          of: _byKey('webdav-summary-card'),
          matching: find.byWidgetPredicate(
            (widget) => widget is Material && widget.type == MaterialType.card,
          ),
        )
        .first;
    expect(tester.getRect(surface).left, closeTo(16, .01));
    expect(tester.getRect(surface).right, closeTo(344, .01));

    tester.view.physicalSize = const Size(1100, 900);
    await tester.pumpAndSettle();
    expect(tester.getRect(surface).left, closeTo(206, .01));
    expect(tester.getRect(surface).right, closeTo(894, .01));
    expect(tester.takeException(), isNull);
  });
}

Finder _byKey(String name) => find.byKey(ValueKey(name));

TextField _field(WidgetTester tester, String name) =>
    tester.widget<TextField>(_byKey(name));

Future<AppLocalizations> _openPage(
  WidgetTester tester,
  _TestAccountSyncNotifier notifier, {
  _AutoSyncSettings? automatic,
  Locale locale = const Locale('en'),
  Size size = const Size(480, 940),
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(AppDatabase(_EmptyDatabase())),
        accountSyncProvider.overrideWith(() => notifier),
        webDavCredentialsProvider.overrideWith(
          () => _TestCredentials(notifier.startConnected ? _credentials : null),
        ),
        autoSyncSettingsProvider.overrideWith(
          () => automatic ?? _AutoSyncSettings(),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const AccountSyncPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return AppLocalizations.of(tester.element(find.byType(AccountSyncPage)))!;
}

Future<void> _reveal(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    final sheet = find.byType(BottomSheet);
    final scope = sheet.evaluate().isEmpty
        ? find.byType(AccountSyncPage)
        : sheet;
    final scroller = find
        .descendant(of: scope, matching: find.byType(Scrollable))
        .first;
    await tester.scrollUntilVisible(target, 220, scrollable: scroller);
  } else {
    await tester.ensureVisible(target);
  }
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await _reveal(tester, target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String key, String value) async {
  final field = _byKey(key);
  await _reveal(tester, field);
  await tester.enterText(field, value);
  await tester.pumpAndSettle();
}

Future<void> _fillConnection(WidgetTester tester, {String? serverUrl}) async {
  await _enter(
    tester,
    'webdav-server-url',
    serverUrl ?? _credentials.config.serverUrl,
  );
  await _enter(tester, 'webdav-remote-path', _credentials.config.remotePath);
  await _enter(tester, 'webdav-username', _credentials.config.username);
  await _enter(tester, 'webdav-password', _credentials.password);
}

class _TestCredentials extends WebDavCredentialsNotifier {
  _TestCredentials(this.initial);

  final WebDavCredentials? initial;

  @override
  Future<WebDavCredentials?> build() async => initial;

  void replace(WebDavCredentials? value) => state = AsyncData(value);
}

class _EmptyDatabase implements Database {
  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async => [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AutoSyncSettings extends AutoSyncSettingsNotifier {
  AutoSyncSettings value = const AutoSyncSettings();

  @override
  Future<AutoSyncSettings> build() async => value;

  @override
  Future<void> save(AutoSyncSettings value) async {
    this.value = value;
    state = AsyncData(value);
  }
}

final _conflict = SyncConflict(
  id: 'same-record',
  local: const SyncMutation(
    mutationId: 'edit-math',
    entity: SyncEntity(
      type: SyncEntityType.courseSession,
      id: 'math',
      payload: {'courseName': 'Linear algebra', 'room': 'A100'},
    ),
    operation: SyncOperation.upsert,
    baseRevision: 1,
  ),
  remote: const SyncEntity(
    type: SyncEntityType.courseSession,
    id: 'math',
    payload: {'courseName': 'Linear algebra', 'room': 'B234'},
    revision: 2,
  ),
  createdAt: DateTime(2026, 12, 8),
);

final _preview = InitialSyncPreview(
  localOnly: const [
    SyncEntity(type: SyncEntityType.deadline, id: 'local', payload: {}),
  ],
  remoteOnly: const [
    SyncEntity(type: SyncEntityType.deadline, id: 'remote', payload: {}),
  ],
  identical: const [
    SyncEntity(type: SyncEntityType.deadline, id: 'same', payload: {}),
  ],
  conflicts: [_conflict],
);

List<SyncConflict> _manyConflicts(int count) => List.generate(
  count,
  (index) => SyncConflict(
    id: 'conflict-$index',
    local: SyncMutation(
      mutationId: 'edit-$index',
      entity: SyncEntity(
        type: SyncEntityType.courseSession,
        id: 'course-$index',
        payload: {'courseName': 'Course $index', 'room': 'A100'},
      ),
      operation: SyncOperation.upsert,
      baseRevision: 1,
    ),
    remote: SyncEntity(
      type: SyncEntityType.courseSession,
      id: 'course-$index',
      payload: {'courseName': 'Course $index', 'room': 'B234'},
      revision: 2,
    ),
    createdAt: DateTime(2026, 12, 8),
  ),
);

class _TestAccountSyncNotifier extends AccountSyncNotifier {
  _TestAccountSyncNotifier({
    this.requireMerge = false,
    this.startConnected = false,
    this.startConflicted = false,
    List<SyncConflict>? conflictRows,
  }) : conflictRows = conflictRows ?? [_conflict];

  final bool requireMerge;
  final bool startConnected;
  final bool startConflicted;
  final List<SyncConflict> conflictRows;
  WebDavCredentials? tested;
  WebDavCredentials? connected;
  WebDavException? connectionError;
  Future<void>? connectionGate;
  Map<String, bool>? mergeChoices;
  (String, bool)? resolution;
  (List<String>, bool)? bulkResolution;
  int testCount = 0;
  int syncCount = 0;
  int disconnectCount = 0;
  int createdCount = 0;
  int snapshotLists = 0;
  String? restoredSnapshot;

  final snapshots = List.generate(
    6,
    (index) => WebDavSnapshotInfo(
      fileName: 'orbit-snapshot-2026120${9 - index}-110000.json',
      createdAt: DateTime(2026, 12, 9 - index, 11),
      sizeBytes: 1536,
    ),
  );

  @override
  Future<SyncStatus> build() async {
    final stored = await ref.read(webDavCredentialsProvider.future);
    return stored == null
        ? const SyncStatus()
        : SyncStatus(
            phase: requireMerge ? SyncPhase.needsInitialMerge : SyncPhase.idle,
            account: stored.config.toSyncAccount(),
            conflictCount: startConflicted ? conflictRows.length : 0,
          );
  }

  @override
  Future<void> testWebDavConnection(WebDavCredentials credentials) async {
    testCount++;
    await connectionGate;
    if (connectionError case final error?) throw error;
    tested = credentials;
  }

  @override
  Future<InitialSyncPreview?> connectWebDav(
    WebDavCredentials credentials,
  ) async {
    connected = credentials;
    (ref.read(webDavCredentialsProvider.notifier) as _TestCredentials).replace(
      credentials,
    );
    state = AsyncData(
      SyncStatus(
        phase: requireMerge ? SyncPhase.needsInitialMerge : SyncPhase.idle,
        account: credentials.config.toSyncAccount(),
      ),
    );
    return requireMerge ? previewInitialMerge() : null;
  }

  @override
  Future<InitialSyncPreview> previewInitialMerge() async => InitialSyncPreview(
    localOnly: _preview.localOnly,
    remoteOnly: _preview.remoteOnly,
    identical: _preview.identical,
    conflicts: conflictRows,
  );

  @override
  Future<void> confirmInitialMerge(
    InitialSyncPreview preview,
    Map<String, bool> conflictChoices, {
    bool mergeGuestStatistics = false,
  }) async {
    mergeChoices = conflictChoices;
    state = AsyncData(state.requireValue.copyWith(phase: SyncPhase.idle));
  }

  @override
  Future<List<SyncConflict>> conflicts() async =>
      startConflicted && resolution == null && bulkResolution == null
      ? conflictRows
      : [];

  @override
  Future<void> resolveConflict(SyncConflict conflict, bool useLocal) async {
    resolution = (conflict.id, useLocal);
    state = AsyncData(state.requireValue.copyWith(conflictCount: 0));
  }

  @override
  Future<SyncStatus> resolveAllConflicts(
    List<SyncConflict> conflicts,
    bool useLocal,
  ) async {
    bulkResolution = (
      conflicts.map((conflict) => conflict.id).toList(),
      useLocal,
    );
    await synchronizeNow();
    final status = state.requireValue.copyWith(conflictCount: 0);
    state = AsyncData(status);
    return status;
  }

  @override
  Future<void> synchronizeNow() async => syncCount++;

  @override
  Future<WebDavSnapshotInfo> createSnapshotBackup() async {
    createdCount++;
    return snapshots.first;
  }

  @override
  Future<List<WebDavSnapshotInfo>> listSnapshotBackups() async {
    snapshotLists++;
    return snapshots;
  }

  @override
  Future<void> restoreSnapshotBackup(String fileName) async {
    restoredSnapshot = fileName;
  }

  @override
  Future<void> disconnectWebDav() async {
    disconnectCount++;
    (ref.read(webDavCredentialsProvider.notifier) as _TestCredentials).replace(
      null,
    );
    state = const AsyncData(SyncStatus());
  }
}
