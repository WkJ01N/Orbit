import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/features/settings/account_sync_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/services/webdav_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final (locale, connectLabel) in const [
    (Locale('en'), 'Connect WebDAV'),
    (Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'), '连接 WebDAV'),
    (Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), '連線 WebDAV'),
  ]) {
    testWidgets('WebDAV connection fits a 320 px screen in $locale', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _openPage(tester, _TestAccountSyncNotifier(), locale: locale);

      await tester.tap(find.text(connectLabel));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.byType(TextField), findsNWidgets(4));
      final password = tester.widget<TextField>(find.byType(TextField).last);
      expect(password.obscureText, isTrue);
      expect(password.enableSuggestions, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('desktop connection form stays centered and constrained', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _openPage(tester, _TestAccountSyncNotifier());

    await tester.tap(find.text('Connect WebDAV'));
    await tester.pumpAndSettle();

    final form = find.byType(TextField).first;
    expect(tester.getSize(form).width, lessThanOrEqualTo(420));
    expect(tester.getCenter(form).dx, closeTo(700, 1));
  });

  testWidgets('HTTP connection requires opt-in and preserves entered fields', (
    tester,
  ) async {
    final notifier = _TestAccountSyncNotifier();
    await _openPage(tester, notifier);
    await tester.tap(find.text('Connect WebDAV'));
    await tester.pumpAndSettle();
    await _fillConnection(tester, 'http://nas.example/dav/');
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    expect(find.text('http://nas.example/dav/'), findsOneWidget);
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();

    expect(notifier.tested, isNull);
    expect(
      find.text('Check the server URL, folder, and username.'),
      findsOneWidget,
    );
    final insecure = find.widgetWithText(
      CheckboxListTile,
      'Allow insecure HTTP',
    );
    await tester.ensureVisible(insecure);
    await tester.tap(insecure);
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();

    expect(notifier.tested?.config.allowInsecureHttp, isTrue);
    expect(notifier.tested?.config.normalizedRemotePath, '/CourseSync');
    expect(notifier.tested?.password, ' local-token ');
    expect(find.text('Connection successful'), findsOneWidget);
  });

  testWidgets('connection failures use safe, localized messages', (
    tester,
  ) async {
    final notifier = _TestAccountSyncNotifier()
      ..connectionError = const WebDavException(
        WebDavErrorCode.unauthorized,
        'Test error includes sensitive-server-content',
      );
    await _openPage(tester, notifier);
    await tester.tap(find.text('Connect WebDAV'));
    await tester.pumpAndSettle();
    await _fillConnection(tester, 'https://nas.example/dav/');
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Authentication failed. Check your WebDAV username and password.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('sensitive-server-content'), findsNothing);
  });

  testWidgets('connect, synchronize, and confirm disconnect', (tester) async {
    final notifier = _TestAccountSyncNotifier();
    await tester.binding.setSurfaceSize(const Size(420, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _openPage(tester, notifier);
    await tester.tap(find.text('Connect WebDAV'));
    await tester.pumpAndSettle();
    await _fillConnection(tester, 'https://nas.example/dav/');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(
      notifier.connected?.config.normalizedServerUrl,
      'https://nas.example/dav/',
    );
    expect(find.text('nas.example'), findsOneWidget);
    expect(find.text('user-name'), findsOneWidget);
    expect(find.textContaining('local-token'), findsNothing);
    expect(find.text('Sync content'), findsOneWidget);
    expect(find.text('Automatic sync'), findsOneWidget);
    expect(find.text('When Orbit starts'), findsOneWidget);
    expect(find.text('Any network'), findsOneWidget);

    await tester.tap(find.byTooltip('Sync now'));
    await tester.pumpAndSettle();
    expect(notifier.syncCount, 1);

    final disconnect = find.widgetWithText(ListTile, 'Disconnect WebDAV');
    await tester.ensureVisible(disconnect);
    await tester.tap(disconnect);
    await tester.pumpAndSettle();
    expect(notifier.disconnectCount, 0);
    expect(
      find.text(
        'Sync will stop. Courses, DDLs, and statistics stay on this device.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Disconnect WebDAV'));
    await tester.pumpAndSettle();

    expect(notifier.disconnectCount, 1);
    expect(find.text('Connect WebDAV'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _openPage(
  WidgetTester tester,
  _TestAccountSyncNotifier notifier, {
  Locale locale = const Locale('en'),
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [accountSyncProvider.overrideWith(() => notifier)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const AccountSyncPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _fillConnection(WidgetTester tester, String serverUrl) async {
  await tester.enterText(
    find.widgetWithText(TextField, 'Server URL'),
    serverUrl,
  );
  await tester.enterText(
    find.widgetWithText(TextField, 'Remote folder'),
    '/CourseSync',
  );
  await tester.enterText(
    find.widgetWithText(TextField, 'Username'),
    'user-name',
  );
  await tester.enterText(
    find.widgetWithText(TextField, 'Password'),
    ' local-token ',
  );
  await tester.pumpAndSettle();
}

class _TestAccountSyncNotifier extends AccountSyncNotifier {
  WebDavCredentials? tested;
  WebDavCredentials? connected;
  WebDavException? connectionError;
  int syncCount = 0;
  int disconnectCount = 0;

  @override
  Future<SyncStatus> build() async => const SyncStatus();

  @override
  Future<void> testWebDavConnection(WebDavCredentials credentials) async {
    if (connectionError case final error?) throw error;
    tested = credentials;
  }

  @override
  Future<InitialSyncPreview?> connectWebDav(
    WebDavCredentials credentials,
  ) async {
    connected = credentials;
    state = AsyncData(
      SyncStatus(
        phase: SyncPhase.idle,
        account: credentials.config.toSyncAccount(),
      ),
    );
    return null;
  }

  @override
  Future<void> synchronizeNow() async => syncCount++;

  @override
  Future<void> disconnectWebDav() async {
    disconnectCount++;
    state = const AsyncData(SyncStatus());
  }
}
