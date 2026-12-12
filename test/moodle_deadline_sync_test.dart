import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/moodle_deadline_client.dart';
import 'package:orbit/services/moodle_deadline_sync_service.dart';
import 'package:orbit/services/must_cas_client.dart' show SchoolSyncRequest;
import 'package:orbit/services/secure_key_value_store.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/settings_sync_codec.dart';
import 'package:orbit/services/wemust_credential_store.dart';
import 'package:orbit/services/wemust_schedule_sync_service.dart';
import 'package:orbit/services/wemust_timetable_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _username = 'example-login';
const _password = 'example-password';
const _cachedMoodleToken = 'example-cached-moodle-token';
const _freshMoodleToken = 'example-fresh-moodle-token';
const _timetableToken = 'example-timetable-token';
const _actionFunction = 'core_calendar_get_action_events_by_timesort';
const _upcomingFunction = 'core_calendar_get_calendar_upcoming_view';
const _term = '2609';
final _now = DateTime(2026, 9, 8, 10);
final _windowStart = _now.subtract(const Duration(days: 7));
final _windowEnd = _now.add(const Duration(days: 180));

class _MemorySecureStore implements SecureKeyValueStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _Database implements AppDatabase {
  _Database({List<Deadline> deadlines = const [], this.sessions = const []})
    : deadlines = {for (final deadline in deadlines) deadline.id: deadline};

  final Map<String, Deadline> deadlines;
  final List<CourseSession> sessions;
  final readsWithDeleted = <bool>[];
  final saves = <List<Deadline>>[];
  Future<void> Function()? beforeSave;

  @override
  Future<List<Deadline>> getDeadlines({bool includeDeleted = false}) async {
    readsWithDeleted.add(includeDeleted);
    return deadlines.values
        .where((deadline) => includeDeleted || !deadline.deleted)
        .toList();
  }

  @override
  Future<List<CourseSession>> getAllSessions({
    bool includeDeleted = false,
  }) async => sessions;

  @override
  Future<void> saveDeadlines(List<Deadline> values) async {
    if (beforeSave != null) await beforeSave!();
    saves.add(List.of(values));
    for (final value in values) {
      deadlines[value.id] = value;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

class _ActionTransport implements WemustHttpTransport {
  _ActionTransport(List<Object?> rows) : this.filtered((_) => rows);

  _ActionTransport.filtered(this.events);

  final List<Object?> Function(Map<String, String> form) events;

  @override
  Future<WemustHttpResponse> send(WemustHttpRequest request) async {
    final form = Uri.splitQueryString(request.body!);
    expect(form['wsfunction'], _actionFunction);
    return WemustHttpResponse(
      statusCode: 200,
      body: jsonEncode({'events': events(form)}),
    );
  }
}

class _UpcomingViewTransport implements WemustHttpTransport {
  _UpcomingViewTransport(this.dueAt);

  final DateTime dueAt;
  final functions = <String?>[];

  @override
  Future<WemustHttpResponse> send(WemustHttpRequest request) async {
    final form = Uri.splitQueryString(request.body!);
    expect(form['wstoken'], _cachedMoodleToken);
    final function = form['wsfunction'];
    functions.add(function);
    final payload = switch (function) {
      _actionFunction => {
        'exception': 'fixture_exception',
        'errorcode': 'invalidfunction',
      },
      _upcomingFunction => {
        'events': [
          {
            'id': 17,
            'name': 'Submit exercise',
            'eventtype': 'due',
            'timestart': dueAt.millisecondsSinceEpoch ~/ 1000,
          },
        ],
      },
      _ => throw StateError('Unexpected Moodle function $function'),
    };
    return WemustHttpResponse(statusCode: 200, body: jsonEncode(payload));
  }
}

class _MoodleClient implements MoodleDeadlineClient {
  _MoodleClient([MoodleDeadlineFetchResult? result])
    : result = result ?? _fetchResult();

  MoodleDeadlineFetchResult result;
  WemustAuthErrorCode? loginError;
  WemustAuthErrorCode? fetchError;
  final requestedTokens = <String>[];
  final expiredTokens = <String>{};
  int loginCalls = 0;
  int webCalls = 0;
  Completer<void>? fetchStarted;
  Future<void>? holdFetch;

  @override
  Future<String> loginAndFetchToken({
    required String username,
    required String password,
  }) async {
    loginCalls++;
    final code = loginError;
    if (code != null) {
      throw WemustClientException(code, 'Fixture sign-in error');
    }
    return _freshMoodleToken;
  }

  @override
  Future<MoodleDeadlineFetchResult> fetchDeadlinesWithToken(
    String wstoken,
  ) async {
    requestedTokens.add(wstoken);
    if (fetchStarted?.isCompleted == false) fetchStarted!.complete();
    await holdFetch;
    final code = expiredTokens.contains(wstoken)
        ? WemustAuthErrorCode.tokenExpired
        : fetchError;
    if (code != null) throw WemustClientException(code, 'Fixture fetch error');
    return result;
  }

  @override
  Future<MoodleDeadlineFetchResult> fetchDeadlinesViaWebSession({
    required String username,
    required String password,
  }) async {
    webCalls++;
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

class _TimetableService implements WemustScheduleSyncService {
  int syncCalls = 0;
  int signInCalls = 0;
  bool changes = true;
  WemustAuthErrorCode? error;

  WemustScheduleSyncResult _result() {
    final failure = error;
    if (failure != null) {
      throw WemustClientException(failure, 'Fixture timetable error');
    }
    return WemustScheduleSyncResult(
      terms: const [_term],
      summary: WemustSyncSummary(
        termCode: _term,
        added: changes ? 1 : 0,
        updated: 0,
        removed: 0,
        total: 1,
        syncedAt: _now,
      ),
    );
  }

  @override
  Future<WemustSignInResult> signInAndImport({
    required String username,
    required String password,
    required WemustSyncSettings settings,
    required bool preferEnglish,
    String? overrideTerm,
    SchoolSyncRequest? request,
    WemustRemovalPrompt? confirmRemoval,
    Future<void> Function(WemustSignInResult)? beforeCommit,
  }) async {
    signInCalls++;
    final result = WemustSignInResult(
      syncResult: _result(),
      token: _timetableToken,
    );
    await beforeCommit?.call(result);
    return result;
  }

  @override
  Future<WemustScheduleSyncResult> sync({
    required WemustSyncSettings settings,
    required bool preferEnglish,
    String? overrideTerm,
    SchoolSyncRequest? request,
    WemustRemovalPrompt? confirmRemoval,
  }) async {
    syncCalls++;
    return _result();
  }
}

class _Reminders extends ReminderSettingsNotifier {
  int refreshes = 0;

  @override
  Future<ReminderSettings> build() async => const ReminderSettings();

  @override
  Future<int> resyncReminders() async {
    refreshes++;
    return 0;
  }
}

class _Locale extends LocaleNotifier {
  @override
  Locale build() => const Locale('en');
}

class _Harness {
  _Harness({required this.client, required this.database});

  final MoodleDeadlineClient client;
  final _Database database;
  final secure = _MemorySecureStore();
  final timetable = _TimetableService();
  final reminders = _Reminders();
  Future<List<ConnectivityResult>>? network;
  DateTime now = _now;
  late final store = FlutterWemustCredentialStore(
    storage: secure,
    now: () => now,
  );
  late final service = MoodleDeadlineSyncService(
    credentialStore: store,
    client: client,
    database: database,
    now: () => now,
  );
  late final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(database),
      localeProvider.overrideWith(_Locale.new),
      reminderSettingsProvider.overrideWith(() => reminders),
      wemustClockProvider.overrideWithValue(() => now),
      wemustConnectivityCheckProvider.overrideWithValue(
        () => network ?? Future.value([ConnectivityResult.wifi]),
      ),
      wemustCredentialStoreProvider.overrideWithValue(store),
      wemustScheduleSyncServiceProvider.overrideWithValue(timetable),
      moodleDeadlineClientProvider.overrideWithValue(client),
    ],
  );

  WemustSyncState get state => container.read(wemustSyncProvider).requireValue;

  Future<WemustSyncNotifier> start({bool signedIn = true}) async {
    if (signedIn) await store.saveCredentials(_username, _password);
    addTearDown(container.dispose);
    await container.read(wemustSyncProvider.future);
    return container.read(wemustSyncProvider.notifier);
  }
}

MoodleDeadlineFetchResult _fetchResult({
  List<MoodleDeadlineEvent> events = const [],
  bool usedActionEventsApi = true,
  bool hasCompleteActionEvents = true,
}) => MoodleDeadlineFetchResult(
  events: events,
  usedActionEventsApi: usedActionEventsApi,
  hasCompleteActionEvents: hasCompleteActionEvents,
  windowStart: _windowStart,
  windowEnd: _windowEnd,
);

MoodleDeadlineEvent _event(
  String id, {
  String title = 'Exercise',
  DateTime? dueAt,
  bool actionable = true,
}) => MoodleDeadlineEvent(
  eventId: id,
  title: title,
  courseName: 'Example Algorithms',
  courseShortName: 'CS123',
  dueAt: dueAt ?? _now.add(const Duration(hours: 1)),
  moduleName: 'assign',
  eventType: 'due',
  actionable: actionable,
);

Deadline _deadline(String id, {DateTime? dueAt}) => Deadline(
  id: id,
  subject: 'Example Algorithms',
  title: 'Exercise',
  dueAt: dueAt ?? _now.add(const Duration(hours: 1)),
  leadMinutes: const [90],
);

CourseSession _course() => CourseSession(
  id: 'sample-course-session',
  classType: '',
  room: '',
  date: _now,
  weekday: _now.weekday,
  courseName: 'Algorithms',
  courseCode: 'CS123',
  section: 'Sample',
  startAt: _now,
  endAt: _now.add(const Duration(hours: 1)),
  teachers: const [],
  faculty: '',
  semester: _term,
);

Matcher _error(WemustAuthErrorCode code) => isA<WemustClientException>().having(
  (exception) => exception.code,
  'code',
  code,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Moodle secure token', () {
    test(
      'uses a 90-day cache and removes old tokens before account switch',
      () async {
        final harness = _Harness(
          client: _MoodleClient(),
          database: _Database(),
        );
        await harness.store.saveCredentials(_username, _password);
        await harness.store.saveMoodleToken(_cachedMoodleToken);
        expect(await harness.store.readCachedMoodleToken(), _cachedMoodleToken);
        harness.now = _now.add(const Duration(days: 90));
        expect(await harness.store.readCachedMoodleToken(), isNull);

        await harness.store.saveMoodleToken(_cachedMoodleToken);
        await harness.store.saveCredentials(
          'example-other-login',
          'example-other-password',
        );
        expect(await harness.store.readCachedMoodleToken(), isNull);
        expect(
          harness.secure.values.keys.where(
            (key) => key.contains('moodle_token'),
          ),
          isEmpty,
        );

        await harness.store.saveMoodleToken(_freshMoodleToken);
        await harness.store.clearAll();
        expect(harness.secure.values, isEmpty);
      },
    );

    test('keeps old settings compatible and round-trips Moodle metadata', () {
      final original = WemustSyncSettings.fromJson({'selectedTerm': _term});
      expect(original.moodleSyncEnabled, isTrue);
      expect(original.shiftMidnightDeadlines, isFalse);
      expect(original.moodleKnownActionableIds, isEmpty);
      final updated = original.copyWith(
        moodleSyncEnabled: false,
        shiftMidnightDeadlines: true,
        moodleLastCheckedAt: _now,
        moodleLastUpdatedAt: _now,
        moodleLastSummary: MoodleSyncSummary(
          added: 0,
          updated: 0,
          completed: 1,
          total: 1,
          syncedAt: _now,
        ),
        moodleKnownActionableIds: const ['fixture-event'],
      );
      final decoded = WemustSyncSettings.fromJson(
        jsonDecode(jsonEncode(updated.toJson())) as Map<String, dynamic>,
      );
      expect(decoded.toJson(), updated.toJson());
      expect(decoded.shiftMidnightDeadlines, isTrue);
      expect(decoded.moodleLastSummary?.hasChanges, isTrue);
      expect(
        decoded.copyWith(moodleLastSummary: null).moodleLastSummary,
        isNull,
      );
    });
  });

  group('Moodle synchronization engine', () {
    test(
      'uses the cached token without CAS and imports only new actionable items',
      () async {
        final client = _MoodleClient(
          _fetchResult(
            events: [
              _event('active'),
              _event('already-done', actionable: false),
            ],
          ),
        );
        final harness = _Harness(client: client, database: _Database());
        await harness.store.saveMoodleToken(_cachedMoodleToken);

        final result = await harness.service.sync(
          settings: const WemustSyncSettings(),
        );

        expect(client.requestedTokens, [_cachedMoodleToken]);
        expect(client.loginCalls, 0);
        expect(client.webCalls, 0);
        expect(result.summary.added, 1);
        expect(result.summary.completed, 0);
        expect(result.nextKnownActionableIds, ['active']);
        expect(harness.database.saves.single.single.id, 'moodle:active');
        expect(harness.database.readsWithDeleted, [true]);
      },
    );

    test(
      'refreshes a rejected cached token once and uses the replacement',
      () async {
        final client = _MoodleClient()..expiredTokens.add(_cachedMoodleToken);
        final harness = _Harness(client: client, database: _Database());
        await harness.store.saveCredentials(_username, _password);
        await harness.store.saveMoodleToken(_cachedMoodleToken);

        final result = await harness.service.sync(
          settings: const WemustSyncSettings(),
        );

        expect(client.requestedTokens, [_cachedMoodleToken, _freshMoodleToken]);
        expect(client.loginCalls, 1);
        expect(client.webCalls, 0);
        expect(result.validatedToken, _freshMoodleToken);
        expect(await harness.store.readCachedMoodleToken(), _freshMoodleToken);
        expect(harness.database.saves, isEmpty);
      },
    );

    test('invalidates a rejected replacement without a second login', () async {
      final client = _MoodleClient()
        ..expiredTokens.addAll([_cachedMoodleToken, _freshMoodleToken]);
      final harness = _Harness(client: client, database: _Database());
      await harness.store.saveCredentials(_username, _password);
      await harness.store.saveMoodleToken(_cachedMoodleToken);

      await expectLater(
        harness.service.sync(settings: const WemustSyncSettings()),
        throwsA(_error(WemustAuthErrorCode.tokenExpired)),
      );

      expect(client.requestedTokens, [_cachedMoodleToken, _freshMoodleToken]);
      expect(client.loginCalls, 1);
      expect(client.webCalls, 0);
      expect(await harness.store.readCachedMoodleToken(), isNull);
    });

    test(
      'refetches a blank cache and never caches an unverified replacement',
      () async {
        final client = _MoodleClient()
          ..fetchError = WemustAuthErrorCode.networkError;
        final harness = _Harness(client: client, database: _Database());
        await harness.store.saveCredentials(_username, _password);
        await harness.store.saveMoodleToken('  ');

        await expectLater(
          harness.service.sync(settings: const WemustSyncSettings()),
          throwsA(_error(WemustAuthErrorCode.networkError)),
        );
        expect(client.requestedTokens, [_freshMoodleToken]);
        expect(await harness.store.readCachedMoodleToken(), isNull);
        expect(harness.database.saves, isEmpty);
      },
    );

    for (final code in [
      WemustAuthErrorCode.pageStructureChanged,
      WemustAuthErrorCode.tokenMissing,
    ]) {
      test(
        'uses the web session when mobile login returns ${code.name}',
        () async {
          final client = _MoodleClient(_fetchResult(events: [_event('web')]))
            ..loginError = code;
          final harness = _Harness(client: client, database: _Database());
          await harness.store.saveCredentials(_username, _password);

          final result = await harness.service.sync(
            settings: const WemustSyncSettings(),
          );

          expect(client.loginCalls, 1);
          expect(client.webCalls, 1);
          expect(client.requestedTokens, isEmpty);
          expect(result.summary.added, 1);
          expect(await harness.store.readCachedMoodleToken(), isNull);
        },
      );
    }

    test(
      'updates only Moodle-controlled fields and preserves local options',
      () async {
        final old = Deadline(
          id: 'moodle:changed',
          subject: 'Old subject',
          title: 'Old title',
          dueAt: _now.subtract(const Duration(days: 1)),
          courseKey: 'old-key',
          completedAt: _now.subtract(const Duration(hours: 4)),
          leadMinutes: const [90, 20],
          strongReminderEnabled: true,
          strongLeadMinutes: const [90],
          disabledReminderLeadMinutes: const [20],
          archivedAt: _now.subtract(const Duration(hours: 5)),
          archiveHidden: true,
          autoArchivePaused: true,
          countsTowardStatistics: false,
          batchId: 'fixture-batch',
        );
        final changedAt = _now.add(const Duration(hours: 12));
        final client = _MoodleClient(
          _fetchResult(
            events: [_event('changed', title: 'New title', dueAt: changedAt)],
          ),
        );
        final database = _Database(deadlines: [old], sessions: [_course()]);
        final harness = _Harness(client: client, database: database);
        await harness.store.saveMoodleToken(_cachedMoodleToken);

        final result = await harness.service.sync(
          settings: const WemustSyncSettings(),
        );

        expect(result.summary.updated, 1);
        expect(result.summary.completed, 0);
        expect(database.saves.single.single.toMap(), {
          ...old.toMap(),
          'title': 'New title',
          'subject': 'Algorithms',
          'course_key': '2609|CS123|Algorithms',
          'due_at': changedAt.toUtc().toIso8601String(),
        });
      },
    );

    test(
      'does not revive local Moodle tombstones or affect manual deadlines',
      () async {
        final removed = _deadline('moodle:deleted').copyWith(deletedAt: _now);
        final manual = _deadline('manual-id');
        final database = _Database(deadlines: [removed, manual]);
        final client = _MoodleClient(
          _fetchResult(events: [_event('deleted', title: 'Server copy')]),
        );
        final harness = _Harness(client: client, database: database);
        await harness.store.saveMoodleToken(_cachedMoodleToken);

        final result = await harness.service.sync(
          settings: const WemustSyncSettings(
            moodleKnownActionableIds: ['deleted', 'manual-id'],
          ),
        );

        expect(result.summary.hasChanges, isFalse);
        expect(database.readsWithDeleted, [true]);
        expect(database.saves, isEmpty);
        expect(database.deadlines.values, [removed, manual]);
      },
    );

    test(
      'partial action data preserves pending state and local course links',
      () async {
        final due = _now.add(const Duration(hours: 1));
        final old = Deadline(
          id: 'moodle:1',
          subject: 'Local subject',
          title: 'Old title',
          dueAt: due,
          leadMinutes: const [30],
          archivedAt: _now,
          courseKey: 'local-course',
        );
        final database = _Database(
          deadlines: [
            old,
            for (final id in [2, 3, 4, 5]) _deadline('moodle:$id'),
          ],
        );
        Map<String, Object?> row(int id) => {
          'id': id,
          'name': 'Exercise',
          'timesort': due.millisecondsSinceEpoch ~/ 1000,
          'eventtype': 'due',
        };
        final transport = _ActionTransport([
          row(1),
          {
            ...row(2),
            'action': {'actionable': 'unrecognized'},
          },
          {...row(3), 'timesort': null},
          {
            ...row(5),
            'action': {'actionable': false},
          },
          {
            ...row(6),
            'action': {'actionable': true},
          },
        ]);
        final client = MoodleDeadlineClient(
          transport: transport,
          now: () => _now,
        );
        addTearDown(client.close);
        final harness = _Harness(client: client, database: database);
        await harness.store.saveMoodleToken(_cachedMoodleToken);
        const settings = WemustSyncSettings(
          moodleKnownActionableIds: ['1', '2', '3', '4', '5'],
        );
        final result = await harness.service.sync(settings: settings);
        expect(result.nextKnownActionableIds, ['1', '2', '3', '4', '6']);
        expect(result.summary.completed, 1);
        expect(database.deadlines[old.id]!.toMap(), {
          ...old.toMap(),
          'title': 'Exercise',
        });
        for (final id in [2, 3, 4]) {
          expect(database.deadlines['moodle:$id']!.completed, isFalse);
        }
        expect(database.deadlines['moodle:5']!.completed, isTrue);
        expect(database.deadlines['moodle:6']!.subject, 'Moodle');
        final replay = await harness.service.sync(
          settings: settings.copyWith(
            moodleKnownActionableIds: result.nextKnownActionableIds,
          ),
        );
        expect(replay.summary.hasChanges, isFalse);
        expect(database.saves, hasLength(1));
      },
    );

    test(
      'a failed save releases the merge queue and the next replay writes once',
      () async {
        final started = Completer<void>();
        final release = Completer<void>();
        final database = _Database();
        database.beforeSave = () async {
          database.beforeSave = null;
          started.complete();
          await release.future;
          throw StateError('fixture database failure');
        };
        final client = _MoodleClient(_fetchResult(events: [_event('new')]));
        final harness = _Harness(client: client, database: database);
        await harness.store.saveMoodleToken(_cachedMoodleToken);
        Future<MoodleDeadlineSyncResult> run() =>
            harness.service.sync(settings: const WemustSyncSettings());
        final failed = expectLater(run(), throwsStateError);
        await started.future;
        final retry = run();
        try {
          await Future<void>.delayed(Duration.zero);
          expect(database.readsWithDeleted, [true]);
        } finally {
          release.complete();
        }
        await failed;
        expect((await retry).summary.added, 1);
        expect((await run()).summary.hasChanges, isFalse);
        expect(database.saves.single.single.id, 'moodle:new');
      },
    );

    test('shifts local midnight on import and incremental updates', () async {
      final midnight = DateTime(2026, 9, 10);
      final shifted = midnight.subtract(const Duration(minutes: 1));
      final afterMidnight = midnight.add(const Duration(minutes: 1));
      final old = _deadline('moodle:existing', dueAt: midnight).copyWith(
        completedAt: _now,
        strongReminderEnabled: true,
        strongLeadMinutes: const [90],
        disabledReminderLeadMinutes: const [90],
        countsTowardStatistics: false,
      );
      final database = _Database(deadlines: [old]);
      final client = _MoodleClient(
        _fetchResult(events: [_event('existing', dueAt: midnight.toUtc())]),
      );
      final harness = _Harness(client: client, database: database);
      final notifier = await harness.start();
      await harness.store.saveMoodleToken(_cachedMoodleToken);

      await notifier.syncMoodleOnly();
      expect(database.saves, isEmpty);
      expect(database.deadlines[old.id]?.dueAt, midnight);

      client.result = _fetchResult(
        events: [
          _event('existing', dueAt: midnight.toUtc()),
          _event('new', dueAt: midnight.toUtc()),
          _event('non-midnight', dueAt: afterMidnight),
        ],
      );
      await notifier.updateSettings(
        (settings) => settings.copyWith(shiftMidnightDeadlines: true),
      );
      await notifier.syncMoodleOnly();
      expect(harness.state.settings.moodleLastSummary?.added, 2);
      expect(harness.state.settings.moodleLastSummary?.updated, 1);
      expect(harness.state.settings.moodleLastSummary?.completed, 0);
      expect(database.deadlines[old.id]?.toMap(), {
        ...old.toMap(),
        'due_at': shifted.toUtc().toIso8601String(),
      });
      expect(database.deadlines['moodle:new']?.dueAt, shifted);
      expect(database.deadlines['moodle:non-midnight']?.dueAt, afterMidnight);
      expect(harness.container.read(deadlinesRefreshProvider), 1);
      expect(harness.reminders.refreshes, 1);

      await notifier.syncMoodleOnly();
      expect(database.saves, hasLength(1));
      expect(harness.state.settings.moodleLastSummary?.hasChanges, isFalse);

      await notifier.updateSettings(
        (settings) => settings.copyWith(shiftMidnightDeadlines: false),
      );
      await notifier.syncMoodleOnly();
      expect(harness.state.settings.moodleLastSummary?.updated, 2);
      expect(database.deadlines[old.id]?.toMap(), old.toMap());
      expect(
        database.deadlines['moodle:new']?.dueAt.isAtSameMomentAs(midnight),
        isTrue,
      );
    });

    test(
      'a deferral beyond 180 days preserves pending work until it returns',
      () async {
        var due = _now.add(const Duration(days: 5));
        var submitted = false;
        final transport = _ActionTransport.filtered((form) {
          final timestamp = due.millisecondsSinceEpoch ~/ 1000;
          if (timestamp > int.parse(form['timesortto']!)) return [];
          return [
            for (final id in [1, 2, 3, 4])
              {
                'id': id,
                'name': 'Exercise $id',
                'timesort': timestamp,
                'eventtype': 'due',
                'action': {'actionable': id != 2 || !submitted},
              },
          ];
        });
        late final _Harness harness;
        final client = MoodleDeadlineClient(
          transport: transport,
          now: () => harness.now,
        );
        addTearDown(client.close);
        final database = _Database();
        harness = _Harness(client: client, database: database);
        final notifier = await harness.start();
        await harness.store.saveMoodleToken(_cachedMoodleToken);
        await notifier.syncMoodleOnly();
        expect(harness.state.settings.moodleLastSummary?.added, 4);
        final original = database.deadlines['moodle:1']!;
        database.deadlines['moodle:3'] = database.deadlines['moodle:3']!
            .copyWith(completedAt: _now);
        final deleted = database.deadlines['moodle:4']!.copyWith(
          deletedAt: _now,
        );
        database.deadlines[deleted.id] = deleted;

        due = _now.add(const Duration(days: 181));
        for (var i = 0; i < 2; i++) {
          await notifier.syncMoodleOnly();
          expect(harness.state.settings.moodleLastSummary?.hasChanges, isFalse);
          expect(
            harness.state.settings.moodleKnownActionableIds,
            containsAll(['1', '2']),
          );
          expect(database.deadlines[original.id], same(original));
          expect(database.deadlines['moodle:2']!.completedAt, isNull);
          expect(database.saves, hasLength(1));
          expect(harness.reminders.refreshes, 1);
        }

        harness.now = _now.add(const Duration(days: 2));
        submitted = true;
        await notifier.syncMoodleOnly();
        expect(harness.state.settings.moodleLastSummary?.completed, 1);
        expect(database.deadlines[original.id]!.dueAt, due);
        expect(database.deadlines[original.id]!.completedAt, isNull);
        expect(database.deadlines['moodle:2']!.completedAt, harness.now);
        expect(database.deadlines['moodle:3']!.completedAt, _now);
        expect(database.deadlines[deleted.id], same(deleted));
        expect(harness.reminders.refreshes, 2);
      },
    );

    test(
      'marks only explicit submissions once and preserves a manual undo',
      () async {
        final database = _Database(
          deadlines: [
            _deadline('moodle:missing'),
            _deadline('moodle:submitted'),
            _deadline(
              'moodle:outside',
              dueAt: _windowEnd.add(const Duration(seconds: 1)),
            ),
          ],
        );
        final client = _MoodleClient(
          _fetchResult(
            events: [
              _event('submitted', actionable: false),
              _event('z-last'),
              _event('a-first'),
            ],
          ),
        );
        final harness = _Harness(client: client, database: database);
        await harness.store.saveMoodleToken(_cachedMoodleToken);

        final result = await harness.service.sync(
          settings: const WemustSyncSettings(
            moodleKnownActionableIds: ['missing', 'submitted', 'outside'],
          ),
        );

        expect(result.summary.completed, 1);
        expect(result.nextKnownActionableIds, [
          'a-first',
          'missing',
          'outside',
          'z-last',
        ]);
        expect(database.deadlines['moodle:missing']?.completedAt, isNull);
        expect(database.deadlines['moodle:submitted']?.completedAt, _now);
        expect(database.deadlines['moodle:outside']?.completedAt, isNull);
        expect(database.saves, hasLength(1));

        database.deadlines['moodle:submitted'] = database
            .deadlines['moodle:submitted']!
            .copyWith(clearCompleted: true);
        final next = await harness.service.sync(
          settings: WemustSyncSettings(
            moodleKnownActionableIds: result.nextKnownActionableIds,
          ),
        );
        expect(next.summary.hasChanges, isFalse);
        expect(database.deadlines['moodle:missing']?.completedAt, isNull);
        expect(database.deadlines['moodle:submitted']?.completedAt, isNull);
        expect(database.saves, hasLength(1));
      },
    );

    test('imports an upcoming due event without action as pending', () async {
      final dueAt = _now.add(const Duration(hours: 1));
      final transport = _UpcomingViewTransport(dueAt);
      final client = MoodleDeadlineClient(
        transport: transport,
        now: () => _now,
      );
      addTearDown(client.close);
      final database = _Database();
      final harness = _Harness(client: client, database: database);
      await harness.store.saveMoodleToken(_cachedMoodleToken);

      final result = await harness.service.sync(
        settings: const WemustSyncSettings(),
      );

      expect(transport.functions, [_actionFunction, _upcomingFunction]);
      expect(result.summary.added, 1);
      expect(result.summary.completed, 0);
      final deadline = database.deadlines.values.single;
      expect(deadline.id, 'moodle:17');
      expect(deadline.title, 'Submit exercise');
      expect(deadline.dueAt, dueAt);
      expect(deadline.completed, isFalse);
    });

    test(
      'upcoming view keeps previous action IDs and never marks completion',
      () async {
        final database = _Database(
          deadlines: [
            _deadline('moodle:missing'),
            _deadline('moodle:nonactionable'),
          ],
        );
        final harness = _Harness(
          client: _MoodleClient(
            _fetchResult(
              events: [_event('nonactionable', actionable: false)],
              usedActionEventsApi: false,
            ),
          ),
          database: database,
        );
        await harness.store.saveMoodleToken(_cachedMoodleToken);

        final result = await harness.service.sync(
          settings: const WemustSyncSettings(
            moodleKnownActionableIds: ['missing', 'nonactionable'],
          ),
        );

        expect(result.summary.completed, 0);
        expect(result.nextKnownActionableIds, ['missing', 'nonactionable']);
        expect(
          database.deadlines.values.every((deadline) => !deadline.completed),
          isTrue,
        );
        expect(database.saves, isEmpty);
      },
    );

    test('a partial action feed confirms observed submissions only', () async {
      final database = _Database(
        deadlines: [_deadline('moodle:missing'), _deadline('moodle:submitted')],
      );
      final harness = _Harness(
        client: _MoodleClient(
          _fetchResult(
            events: [_event('submitted', actionable: false)],
            hasCompleteActionEvents: false,
          ),
        ),
        database: database,
      );
      await harness.store.saveMoodleToken(_cachedMoodleToken);

      final result = await harness.service.sync(
        settings: const WemustSyncSettings(
          moodleKnownActionableIds: ['missing', 'submitted'],
        ),
      );

      expect(result.summary.completed, 1);
      expect(result.nextKnownActionableIds, ['missing']);
      expect(database.deadlines['moodle:missing']?.completedAt, isNull);
      expect(database.deadlines['moodle:submitted']?.completedAt, _now);
      expect(database.saves.single.single.id, 'moodle:submitted');
    });
  });

  group('Moodle sync provider', () {
    test(
      'sign-out frees a blocked refresh and rejects late deadlines and tokens',
      () async {
        final release = Completer<void>();
        final client = _MoodleClient(_fetchResult(events: [_event('late')]))
          ..fetchStarted = Completer<void>()
          ..holdFetch = release.future;
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.start();
        final pending = notifier.syncMoodleOnly();
        try {
          await client.fetchStarted!.future;
          await notifier.signOut().timeout(const Duration(seconds: 2));
          await pending.timeout(const Duration(seconds: 2));
          expect(harness.state.isSignedIn, isFalse);
          expect(await harness.store.readCredentials(), isNull);
        } finally {
          release.complete();
        }
        await Future<void>.delayed(Duration.zero);
        expect(await harness.store.readCachedMoodleToken(), isNull);
        expect(harness.database.saves, isEmpty);
        expect(harness.state.settings.moodleLastSummary, isNull);
        expect(harness.reminders.refreshes, 0);
      },
    );

    test(
      'manual DDL refresh cannot override the timetable Wi-Fi policy',
      () async {
        final client = _MoodleClient(_fetchResult());
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.start();
        await harness.store.saveMoodleToken(_cachedMoodleToken);
        await notifier.updateSettings((s) => s.copyWith(wifiOnly: true));
        final check = Completer<List<ConnectivityResult>>();
        harness.network = check.future;
        final auto = notifier.maybeAutoSync();
        await Future<void>.delayed(Duration.zero);
        final manual = notifier.syncMoodleOnly();
        check.complete([ConnectivityResult.mobile]);
        await Future.wait([manual, auto]);
        expect(harness.timetable.syncCalls, 0);
        expect(client.requestedTokens, [_cachedMoodleToken]);
        expect(harness.state.settings.lastCheckedAt, isNull);
      },
    );

    const authReasons = {
      WemustAuthErrorCode.invalidCredentials: 'invalid_credentials',
      WemustAuthErrorCode.accountLocked: 'account_locked',
      WemustAuthErrorCode.captchaRequired: 'captcha_required',
    };
    for (final entry in authReasons.entries) {
      test(
        '${entry.key.name} pauses automatic syncing without retrying CAS',
        () async {
          final client = _MoodleClient()..loginError = entry.key;
          final harness = _Harness(client: client, database: _Database());
          final notifier = await harness.start();

          await notifier.syncNow();

          expect(client.loginCalls, 1);
          expect(client.webCalls, 0);
          expect(harness.state.settings.lastSummary?.added, 1);
          expect(harness.state.settings.autoUpdatePausedReason, entry.value);
          expect(harness.state.lastError, isNull);
          expect(harness.state.moodleLastError, _error(entry.key));
          expect(harness.state.moodleLastErrorWasManual, isTrue);
          final saved = await SettingsService().loadWemustSyncSettings();
          expect(saved.autoUpdatePausedReason, entry.value);

          harness.now = _now.add(const Duration(days: 1));
          await notifier.maybeAutoSync();
          await notifier.syncMoodleOnly(manual: false);
          expect(client.loginCalls, 1);
          expect(harness.timetable.syncCalls, 1);
        },
      );
    }

    test(
      'a Moodle network failure keeps successful timetable results and reminders',
      () async {
        final client = _MoodleClient()
          ..fetchError = WemustAuthErrorCode.networkError;
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.start();

        await notifier.signInAndImport(
          username: _username,
          password: _password,
        );

        expect(harness.state.isSignedIn, isTrue);
        expect(harness.timetable.signInCalls, 1);
        expect(harness.state.settings.lastSummary?.added, 1);
        expect(harness.state.settings.moodleLastCheckedAt, _now);
        expect(harness.state.settings.moodleLastSummary, isNull);
        expect(harness.state.lastError, isNull);
        expect(
          harness.state.moodleLastError,
          _error(WemustAuthErrorCode.networkError),
        );
        expect(harness.state.settings.autoUpdatePausedReason, isNull);
        expect(harness.state.isMoodleSyncing, isFalse);
        expect(harness.container.read(scheduleRefreshProvider), 1);
        expect(harness.container.read(deadlinesRefreshProvider), 0);
        expect(harness.reminders.refreshes, 1);
      },
    );

    test(
      'a combined update skips Moodle after timetable failure or when disabled',
      () async {
        final client = _MoodleClient();
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.start();
        harness.timetable.error = WemustAuthErrorCode.apiError;

        await expectLater(
          notifier.syncNow(),
          throwsA(_error(WemustAuthErrorCode.apiError)),
        );
        expect(client.loginCalls, 0);

        harness.timetable.error = null;
        await notifier.updateSettings(
          (settings) => settings.copyWith(moodleSyncEnabled: false),
        );
        await notifier.syncNow();
        expect(client.loginCalls, 0);
        expect(harness.state.settings.lastSummary?.added, 1);
      },
    );

    test(
      'DDL-only sync serializes and refreshes only DDL, once per change',
      () async {
        final client = _MoodleClient(_fetchResult(events: [_event('changed')]))
          ..fetchStarted = Completer<void>();
        final gate = Completer<void>();
        client.holdFetch = gate.future;
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.start();
        await harness.store.saveMoodleToken(_cachedMoodleToken);

        final pending = notifier.syncMoodleOnly();
        try {
          await client.fetchStarted!.future;
          expect(harness.state.isMoodleSyncing, isTrue);
          final competing = notifier.syncNow();
          await Future<void>.delayed(Duration.zero);
          expect(harness.timetable.syncCalls, 0);
          expect(client.requestedTokens, [_cachedMoodleToken]);
          gate.complete();
          await Future.wait([pending, competing]);
        } finally {
          if (!gate.isCompleted) gate.complete();
        }

        expect(harness.state.isMoodleSyncing, isFalse);
        expect(harness.state.settings.lastSummary, isNull);
        expect(harness.state.settings.moodleLastSummary?.added, 1);
        expect(harness.state.settings.moodleLastUpdatedAt, _now);
        expect(harness.state.settings.moodleKnownActionableIds, ['changed']);
        expect(harness.container.read(scheduleRefreshProvider), 0);
        expect(harness.container.read(deadlinesRefreshProvider), 1);
        expect(harness.reminders.refreshes, 1);

        await notifier.syncMoodleOnly();
        expect(harness.database.saves, hasLength(1));
        expect(harness.container.read(deadlinesRefreshProvider), 1);
        expect(harness.reminders.refreshes, 1);
      },
    );

    test(
      'combined reminders coalesce, and sign-out clears the private Moodle token',
      () async {
        final client = _MoodleClient(
          _fetchResult(events: [_event('combined')]),
        );
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.start();

        await notifier.syncNow();

        expect(harness.state.settings.lastSummary?.added, 1);
        expect(harness.state.settings.moodleLastSummary?.added, 1);
        expect(harness.reminders.refreshes, 1);
        expect(await harness.store.readCachedMoodleToken(), _freshMoodleToken);
        final prefs = await SharedPreferences.getInstance();
        final persisted = jsonEncode({
          for (final key in prefs.getKeys()) key: prefs.get(key),
        });
        final portable = await SettingsService().exportPortableSettings();
        final backup = jsonEncode(portable.toJson());
        final cloud = jsonEncode(SettingsSyncCodec.groups(portable));
        for (final secret in [
          _freshMoodleToken,
          _username,
          _password,
          _timetableToken,
        ]) {
          expect(persisted, isNot(contains(secret)));
          expect(backup, isNot(contains(secret)));
          expect(cloud, isNot(contains(secret)));
        }

        await notifier.updateSettings(
          (settings) => settings.copyWith(shiftMidnightDeadlines: true),
        );
        await notifier.signOut();

        expect(harness.state.isSignedIn, isFalse);
        expect(harness.state.settings.moodleKnownActionableIds, isEmpty);
        expect(harness.state.settings.moodleLastSummary, isNull);
        expect(harness.state.settings.shiftMidnightDeadlines, isTrue);
        expect(await harness.store.readCachedMoodleToken(), isNull);
        expect(harness.secure.values, isEmpty);
      },
    );

    test('account switch discards the old token and action history', () async {
      final old = _deadline('moodle:previous-account');
      final client = _MoodleClient(
        _fetchResult(events: [_event('new-account')]),
      );
      final harness = _Harness(
        client: client,
        database: _Database(deadlines: [old]),
      );
      final notifier = await harness.start();
      await harness.store.saveMoodleToken(_cachedMoodleToken);
      await notifier.updateSettings(
        (settings) =>
            settings.copyWith(moodleKnownActionableIds: ['previous-account']),
      );

      await notifier.signInAndImport(
        username: 'example-other-login',
        password: 'example-other-password',
      );

      expect(client.requestedTokens, [_freshMoodleToken]);
      expect(client.loginCalls, 1);
      expect(harness.state.settings.moodleKnownActionableIds, ['new-account']);
      expect(harness.state.settings.moodleLastSummary?.completed, 0);
      expect(harness.database.deadlines[old.id]?.completedAt, isNull);
      expect(await harness.store.readCachedMoodleToken(), _freshMoodleToken);
    });
  });
}
