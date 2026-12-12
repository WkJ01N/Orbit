import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/import/wemust_import_card.dart';
import 'package:orbit/features/settings/custom_reminders_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/notification_copy.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/must_cas_client.dart';
import 'package:orbit/services/reminder_scheduler.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/wemust_schedule_sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Settings extends SettingsService {
  _Settings(this.saved);
  ReminderSettings saved;
  Completer<void>? nextWrite;

  @override
  Future<ReminderSettings> load() async => saved;

  @override
  Future<ImportConfiguration> loadImportConfiguration() async =>
      const ImportConfiguration();

  @override
  Future<void> save(ReminderSettings settings) async {
    final gate = nextWrite;
    nextWrite = null;
    if (gate != null) await gate.future;
    saved = settings;
  }
}

class _Database implements AppDatabase {
  @override
  Future<List<CourseSession>> getAllSessions({
    bool includeDeleted = false,
  }) async => [];
  @override
  Future<List<CourseSession>> getUpcomingSessions(DateTime from) async => [];
  @override
  Future<List<Deadline>> getDeadlines({bool includeDeleted = false}) async =>
      [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Scheduler extends ReminderScheduler {
  _Scheduler() : super.forTesting();
  final plans = <ReminderSettings>[];
  Future<void> Function()? schedule;

  @override
  Future<void> rescheduleAll({
    required List<CourseSession> upcomingSessions,
    required List<CourseSession> allSessions,
    List<Deadline> deadlines = const [],
    required ReminderSettings settings,
    required NotificationCopy copy,
    bool requestPermissions = true,
    List<PeriodTimePlan> periodPlans = const [],
  }) async {
    plans.add(settings);
    await schedule?.call();
  }
}

class _ReviewNotifier extends WemustSyncNotifier {
  final decisions = <WemustRemovalChoice?>[];

  @override
  Future<WemustSyncState> build() async => const WemustSyncState(
    isSignedIn: true,
    settings: WemustSyncSettings(moodleSyncEnabled: false),
  );

  @override
  Future<void> withRemovalPrompt(
    WemustRemovalPrompt prompt,
    Future<void> Function() start,
  ) async {
    decisions.add(await prompt(3, 1));
  }
}

// Keep the real HTTP body reader and redirect logic. Only the sockets are
// simulated, so the clock controls each connection, header and body phase.
class _SocketClient implements HttpClient {
  final opens = <Completer<HttpClientRequest>>[];
  bool forced = false;

  T run<T>(T Function() work) =>
      HttpOverrides.runZoned(work, createHttpClient: (_) => this);

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    final open = Completer<HttpClientRequest>();
    opens.add(open);
    return open.future;
  }

  @override
  void close({bool force = false}) => forced = force;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Headers implements HttpHeaders {
  _Headers([this.location]);
  final String? location;

  @override
  void forEach(void Function(String name, List<String> values) action) {
    if (location != null) action('location', [location!]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  final response = Completer<HttpClientResponse>();
  bool aborted = false;

  @override
  final headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  Future<HttpClientResponse> close() => response.future;
  @override
  void abort([Object? exception, StackTrace? stackTrace]) => aborted = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Response extends StreamView<List<int>> implements HttpClientResponse {
  _Response(super.stream, {String? location, this.contentLength = -1})
    : headers = _Headers(location),
      statusCode = location == null ? 200 : 302;

  @override
  final int statusCode;
  @override
  final HttpHeaders headers;
  @override
  final int contentLength;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _input = WemustHttpRequest(
  method: 'GET',
  uri: Uri.parse('https://login.must.edu.mo/'),
  headers: const {},
);

Matcher _failure(WemustAuthErrorCode code) =>
    throwsA(isA<WemustClientException>().having((e) => e.code, 'code', code));

void main() {
  CustomReminderRule rule() => CustomReminderRule(
    id: 'r',
    name: 'Rule',
    activeFrom: DateTime(2026, 9, 10),
  );
  group('reminder persistence and scheduling', () {
    late _Settings settings;
    late _Scheduler scheduler;
    late ProviderContainer container;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      settings = _Settings(ReminderSettings(customRules: [rule()]));
      scheduler = _Scheduler();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(_Database()),
          settingsServiceProvider.overrideWithValue(settings),
          reminderSchedulerProvider.overrideWithValue(scheduler),
        ],
      );
      addTearDown(container.dispose);
    });

    testWidgets('failed disable and delete restore the rule and allow retry', (
      tester,
    ) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const CustomRemindersPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      bool enabled() => tester.widget<Switch>(find.byType(Switch)).value;
      final disable = settings.nextWrite = Completer<void>();
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(enabled(), isFalse);
      disable.completeError(StateError('disk'));
      await tester.pumpAndSettle();
      expect(enabled(), isTrue);
      expect(settings.saved.customRules.single.enabled, isTrue);
      expect(find.text('Retry'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(enabled(), isFalse);
      expect(settings.saved.customRules.single.enabled, isFalse);

      final deletion = settings.nextWrite = Completer<void>();
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Rule'), findsNothing);
      deletion.completeError(StateError('disk'));
      await tester.pumpAndSettle();
      expect(find.text('Rule'), findsOneWidget);
      expect(enabled(), isFalse);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(settings.saved.customRules, isEmpty);
      expect(scheduler.plans.last.customRules, isEmpty);
    });

    test(
      'queued edits rebase on the last successful write, including fields of the same rule',
      () async {
        final before = await container.read(reminderSettingsProvider.future);
        final notifier = container.read(reminderSettingsProvider.notifier);
        ReminderSettings selection() =>
            container.read(reminderSettingsProvider).requireValue;
        final gate = settings.nextWrite = Completer<void>();
        final first = expectLater(
          notifier.setCustomRules([
            before.customRules.single.copyWith(enabled: false),
          ]),
          throwsStateError,
        );
        await Future<void>.value();
        final second = notifier.setCustomRules([
          selection().customRules.single.copyWith(name: 'Renamed'),
        ]);
        expect(selection().customRules.single.enabled, isFalse);
        gate.completeError(StateError('disk'));
        await first;
        await second;
        expect(selection().customRules.single.name, 'Renamed');
        expect(selection().customRules.single.enabled, isTrue);
        expect(settings.saved, same(selection()));
        expect(scheduler.plans.single, same(selection()));

        final deletion = settings.nextWrite = Completer<void>();
        final third = expectLater(
          notifier.setCustomRules([]),
          throwsStateError,
        );
        await Future<void>.value();
        final fourth = notifier.updateLeadMinutes(45);
        deletion.completeError(StateError('disk'));
        await third;
        await fourth;
        expect(settings.saved.leadMinutes, 45);
        expect(settings.saved.customRules.single.name, 'Renamed');
        expect(scheduler.plans.last, same(selection()));
      },
    );

    testWidgets(
      'batch errors are redacted and late plugin replies cannot clear a timeout',
      (tester) async {
        await container.read(reminderSettingsProvider.future);
        final notifier = container.read(reminderSettingsProvider.notifier);
        final logs = <String>[];
        final previous = debugPrint;
        debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
        try {
          scheduler.schedule = () async => throw const FormatException(
            'Authorization: Bearer marker-4f9',
            'private body',
          );
          expect(await notifier.resyncReminders(), greaterThanOrEqualTo(1));
          expect(container.read(lastRescheduleErrorProvider), 'schedule');
          expect(logs, isNotEmpty);
          expect(
            logs.join(),
            isNot(contains(RegExp('Authorization|marker-4f9|private body'))),
          );
          final pending = Completer<void>();
          scheduler.schedule = () => pending.future;
          final retry = notifier.resyncReminders();
          await tester.pump();
          expect(scheduler.plans, hasLength(2));
          await tester.pump(const Duration(seconds: 31));
          expect(await retry, greaterThanOrEqualTo(1));
          expect(container.read(lastRescheduleErrorProvider), 'timeout');
          pending.complete();
          await tester.pump();
          expect(container.read(lastRescheduleErrorProvider), 'timeout');
          scheduler.schedule = null;
          expect(await notifier.resyncReminders(), 0);
          expect(container.read(lastRescheduleErrorProvider), isNull);
        } finally {
          debugPrint = previous;
        }
      },
    );
  });

  testWidgets(
    'an import requires an explicit decision after showing both counts',
    (tester) async {
      final notifier = _ReviewNotifier();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [wemustSyncProvider.overrideWith(() => notifier)],
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(child: WemustImportCard()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final action in ['取消', '保留旧课', '替换']) {
        await tester.tap(find.byKey(const Key('wemust-update')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.textContaining('移除 3 节、覆盖 1 节'), findsOneWidget);
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
      }
      expect(notifier.decisions, [
        null,
        WemustRemovalChoice.keep,
        WemustRemovalChoice.replace,
      ]);
    },
  );

  testWidgets('CAS shares one deadline across connection, redirect and drip', (
    tester,
  ) async {
    final socket = _SocketClient();
    final cas = MustCasClient();
    final cookies = MustCasCookieJar();
    final cleanup = Completer<void>();
    final body = StreamController<List<int>>(onCancel: () => cleanup.future);
    final failed = expectLater(
      socket.run(() => cas.followRedirects(_input, cookies)),
      _failure(WemustAuthErrorCode.networkError),
    );
    await tester.pump(const Duration(seconds: 9));
    final first = _Request();
    socket.opens.single.complete(first);
    await tester.pump(const Duration(seconds: 10));
    first.response.complete(_Response(const Stream.empty(), location: '/next'));
    await tester.pump();
    expect(first.followRedirects, isFalse);
    expect(socket.opens, hasLength(2));
    final second = _Request();
    socket.opens.last.complete(second);
    second.response.complete(_Response(body.stream));
    for (var i = 0; i < 5; i++) {
      body.add([42]);
      await tester.pump(const Duration(seconds: 2));
    }
    expect(body.hasListener, isTrue);
    expect(socket.forced, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(socket.forced, isTrue);
    expect(body.hasListener, isFalse);
    await failed;
    cleanup.complete();
    body.close();
  });

  testWidgets('connection timeout aborts even a late open', (tester) async {
    final socket = _SocketClient();
    final cas = MustCasClient();
    final failed = expectLater(
      socket.run(() => cas.send(_input)),
      _failure(WemustAuthErrorCode.networkError),
    );
    await tester.pump(cas.timeout);
    expect(socket.forced, isTrue);
    await failed;
    final late = _Request();
    socket.opens.single.complete(late);
    await tester.pump();
    expect(late.aborted, isTrue);
  });

  testWidgets('sign-out aborts pending headers and ignores late redirects', (
    tester,
  ) async {
    final socket = _SocketClient();
    final cas = MustCasClient();
    final request = _Request();
    final failed = expectLater(
      socket.run(() => cas.followRedirects(_input, MustCasCookieJar())),
      _failure(WemustAuthErrorCode.networkError),
    );
    socket.opens.single.complete(request);
    await tester.pump();
    cas.close();
    await tester.pump();
    expect(request.aborted, isTrue);
    expect(socket.forced, isTrue);
    await failed;
    request.response.complete(
      _Response(const Stream.empty(), location: '/late'),
    );
    await tester.pump();
    await expectLater(
      cas.send(_input),
      _failure(WemustAuthErrorCode.networkError),
    );
    expect(socket.opens, hasLength(1));
  });

  testWidgets(
    'HTML counts redirect bytes, JSON counts chunks before decoding',
    (tester) async {
      final cas = MustCasClient(maxHtmlBytes: 4, maxJsonBytes: 6);
      final socket = _SocketClient();
      final body = StreamController<List<int>>();
      final failed = expectLater(
        socket.run(() => cas.followRedirects(_input, MustCasCookieJar())),
        _failure(WemustAuthErrorCode.unexpectedResponse),
      );
      final redirect = _Request()
        ..response.complete(
          _Response(
            Stream.value([42, 42]),
            location: '/page',
            contentLength: 2,
          ),
        );
      socket.opens.single.complete(redirect);
      await tester.pump();
      socket.opens.last.complete(
        _Request()..response.complete(_Response(body.stream)),
      );
      body.add(utf8.encode('课'));
      await tester.pump();
      expect(socket.forced, isTrue);
      expect(body.hasListener, isFalse);
      await failed;
      body.close();

      for (final overLimit in [false, true]) {
        final api = _SocketClient();
        final payload = utf8.encode('课程');
        final chunks = Stream.fromIterable([
          payload.sublist(0, 2),
          payload.sublist(2),
          if (overLimit) [42],
        ]);
        final response = api.run(() => cas.send(_input));
        api.opens.single.complete(
          _Request()..response.complete(_Response(chunks)),
        );
        if (overLimit) {
          await expectLater(
            response,
            _failure(WemustAuthErrorCode.unexpectedResponse),
          );
        } else {
          expect((await response).body, '课程');
        }
        expect(api.forced, isTrue);
      }
    },
  );
}
