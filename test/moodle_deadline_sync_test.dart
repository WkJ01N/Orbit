import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/motion/page_entrance.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/deadline/moodle_deadline_notices.dart';
import 'package:orbit/features/import/wemust_import_card.dart';
import 'package:orbit/features/settings/wemust_debug_page.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/moodle_history.dart';
import 'package:orbit/models/navigation_assist_text.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/navigation_providers.dart';
import 'package:orbit/providers/permission_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/providers/schedule_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/moodle_deadline_client.dart';
import 'package:orbit/services/moodle_deadline_sync_service.dart';
import 'package:orbit/services/must_cas_client.dart' show SchoolSyncRequest;
import 'package:orbit/services/notification_permission_service.dart';
import 'package:orbit/services/reminder_scheduler.dart';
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
  Future<void> saveDeadline(Deadline value) => saveDeadlines([value]);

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
    if (form['wsfunction'] == 'core_calendar_get_calendar_events') {
      return const WemustHttpResponse(statusCode: 200, body: '{"events":[]}');
    }
    if (form['wsfunction'] == 'mod_assign_get_assignments') {
      return const WemustHttpResponse(statusCode: 200, body: '{"courses":[]}');
    }
    expect(form['wsfunction'], _actionFunction);
    return WemustHttpResponse(
      statusCode: 200,
      body: jsonEncode({'events': events(form)}),
    );
  }
}

class _AssignmentTransport implements WemustHttpTransport {
  final calls = <String>[];
  final lookedUp = <int>[];
  bool denyStatus = false;
  bool disappeared = false;
  bool denyCompletion = false;
  bool denyCatalogue = false;
  bool inCalendar = false;
  DateTime? closeAt;
  Completer<void>? holdSubmissions;
  final due = DateTime(2025, 4, 12);
  int seconds(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;

  @override
  Future<WemustHttpResponse> send(WemustHttpRequest request) async {
    expect(request.method, 'POST');
    expect(request.uri.path, '/webservice/rest/server.php');
    final form = Uri.splitQueryString(request.body!);
    final name = form['wsfunction']!;
    calls.add(name);
    Map<String, Object?> event(int id) => {
      'id': 500 + id,
      'name': 'Exercise $id',
      'modulename': 'assign',
      'courseid': 50,
      'instance': id,
      'eventtype': 'due',
      'timestart': seconds(due),
    };
    final Map<String, Object?> response;
    switch (name) {
      case 'mod_assign_get_assignments':
        if (denyCatalogue) {
          return const WemustHttpResponse(
            statusCode: 200,
            body: '{"exception":"permission","errorcode":"nopermissions"}',
          );
        }
        response = {
          'courses': [
            {
              'id': 50,
              'fullname': 'Example Algorithms',
              'shortname': 'CS123',
              'assignments': [
                for (var i = 1; i <= 9; i++)
                  {
                    'id': i,
                    'name': 'Exercise $i',
                    'cmid': 100 + i,
                    'course': 50,
                    if (i == 8) 'gradingduedate': seconds(due),
                    if (i == 8) 'allowsubmissionsfromdate': seconds(due) - 120,
                    if (i == 8 && closeAt != null)
                      'cutoffdate': seconds(closeAt!).toString(),
                    if (i == 1) 'cutoffdate': seconds(due) + 3600,
                    'duedate': i == 8
                        ? 0
                        : i == 9
                        ? seconds(_now) + 30
                        : seconds(due),
                  },
              ],
            },
          ],
        };
      case _actionFunction:
        response = {
          'events': [
            if (inCalendar)
              {
                ...event(8),
                'instance': 108,
                'action': {'actionable': true},
              },
            if (!disappeared)
              {
                ...event(1),
                'instance': 101,
                'action': {'actionable': true},
              },
            {
              ...event(3),
              'instance': 103,
              'action': {'actionable': false},
            },
          ],
        };
      case 'core_calendar_get_calendar_events':
        expect(form['options[ignorehidden]'], '1');
        response = {
          'events': [
            for (var i = 1; i <= 6; i++) event(i),
            if (inCalendar) {...event(8), 'eventtype': 'close'},
            {...event(7), 'eventtype': 'gradingdue'},
          ],
        };
      case 'core_webservice_get_site_info':
        response = {'userid': 301};
      case 'core_completion_get_activities_completion_status':
        if (denyCompletion) {
          return const WemustHttpResponse(
            statusCode: 200,
            body: '{"exception":"forbidden","errorcode":"nopermissions"}',
          );
        }
        expect(form['courseid'], '50');
        expect(form['userid'], '301');
        response = {
          'statuses': [
            if (disappeared)
              {
                'cmid': 101,
                'instance': 1,
                'modname': 'assign',
                'tracking': 1,
                'state': 1,
                'timecompleted': seconds(due) - 120,
              },
            {'cmid': 103, 'instance': 3, 'modname': 'quiz', 'state': 1},
            {'cmid': 103, 'instance': 3, 'modname': 'assign', 'state': 0},
            {'cmid': 107, 'instance': 7, 'modname': 'assign', 'state': 2},
          ],
        };
      case 'mod_assign_get_submission_status':
        final id = int.parse(form['assignid']!);
        lookedUp.add(id);
        if (id >= 5) await holdSubmissions?.future;
        expect(id, inInclusiveRange(1, 8));
        response = denyStatus
            ? {'exception': 'permission', 'errorcode': 'nopermissions'}
            : {
                'lastattempt': {
                  'submission': {
                    'status': id == 2 ? 'submitted' : 'draft',
                    'timemodified': seconds(due) - 60,
                    'plugins': [
                      {
                        'type': 'file',
                        'fileareas': [
                          {
                            'files': [
                              {'filename': 'draft.pdf'},
                            ],
                          },
                        ],
                      },
                    ],
                  },
                  if (id == 4 || id == 5)
                    'teamsubmission': {'status': 'submitted'},
                  if (id == 5) 'submissiongroupmemberswhoneedtosubmit': [301],
                  if (id == 6) 'extensionduedate': seconds(_now) + 600,
                },
              };
      default:
        throw StateError('Unexpected Moodle read $name');
    }
    return WemustHttpResponse(statusCode: 200, body: jsonEncode(response));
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
      'mod_assign_get_assignments' => {'courses': []},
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
    String wstoken, {
    bool history = false,
    MoodleHistoryRun? report,
    Set<String>? pendingIds,
    SchoolSyncRequest? request,
  }) async {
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
    bool history = false,
    MoodleHistoryRun? report,
    SchoolSyncRequest? request,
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
  void scheduleResync() {}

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

class _Permission extends NotificationPermissionService {
  NotificationPermissionState value = NotificationPermissionState.allowed;
  @override
  Future<NotificationPermissionState> query() async => value;
}

class _Scheduler implements ReminderScheduler {
  final messages = <String>[];
  int dismissals = 0;

  @override
  Future<void> dismissNewMoodleDeadlines() async {
    dismissals++;
  }

  @override
  Future<void> showNewMoodleDeadlines({
    required String title,
    required String body,
    required String channelName,
  }) async {
    messages.add('$title\n$body');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Harness {
  _Harness({required this.client, required this.database});

  final MoodleDeadlineClient client;
  final _Database database;
  final secure = _MemorySecureStore();
  final timetable = _TimetableService();
  final reminders = _Reminders();
  final permission = _Permission();
  final scheduler = _Scheduler();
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
      reminderSchedulerProvider.overrideWithValue(scheduler),
      notificationPermissionServiceProvider.overrideWithValue(permission),
      upcomingSessionsProvider.overrideWith((ref) async => []),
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

  Future<WemustSyncNotifier> mount(WidgetTester tester, AppTab tab) async {
    final notifier = await start();
    await notifier.updateSettings(
      (s) => s.copyWith(attendanceMonitoringEnabled: false),
    );
    container.read(appNavIndexProvider.notifier).state = tab.index;
    await tester.binding.setSurfaceSize(const Size(410, 1150));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorObservers: [pageEntranceRoutes],
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.dark(),
          home: MoodleDeadlineNoticeHost(
            child: Consumer(
              builder: (_, ref, _) =>
                  ref.watch(appNavIndexProvider) == AppTab.upcoming.index
                  ? const UpcomingPage()
                  : const Scaffold(
                      body: SingleChildScrollView(child: WemustImportCard()),
                    ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return notifier;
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
  DateTime? completedAt,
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
  completedAt: completedAt,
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

  group('Moodle deadline announcements', () {
    final l = lookupAppLocalizations(const Locale('en'));
    final banner = find.byKey(const Key('moodle-new-banner'));
    final dismiss = find.byKey(const Key('moodle-new-dismiss'));
    Finder badge(String id) => find.byKey(Key('deadline-new-moodle:$id'));

    testWidgets(
      'silent baseline, one global summary, view all and read individual items',
      (tester) async {
        final client = _MoodleClient(_fetchResult(events: [_event('old')]));
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.mount(tester, AppTab.import);
        await notifier.maybeAutoSync();
        await tester.pumpAndSettle();
        expect(find.text(l.moodleNewView), findsNothing);
        expect(harness.scheduler.messages, isEmpty);
        client.result = _fetchResult(
          events: [
            _event('a', title: 'Graph homework'),
            _event(
              'b',
              title: 'Lab report',
              dueAt: _now.add(const Duration(days: 1)),
            ),
          ],
        );
        final button = find.byKey(const Key('wemust-moodle-sync'));
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(
          find.text('${l.moodleNewCount(2)}\nGraph homework'),
          findsOneWidget,
        );
        expect(harness.scheduler.messages, isEmpty);
        await tester.tap(find.text(l.moodleNewView));
        await tester.pumpAndSettle();
        expect(find.byType(UpcomingPage), findsOneWidget);
        expect(find.text(l.moodleNewCount(2)), findsOneWidget);
        expect(find.byType(SnackBarAction), findsNothing);
        expect(badge('old'), findsNothing);
        expect(badge('a'), findsOneWidget);
        expect(badge('b'), findsOneWidget);
        await tester.tap(banner);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Graph homework').last);
        await tester.pumpAndSettle();
        final details = find.byKey(const Key('deadline-details-edit'));
        expect(details, findsOneWidget);
        expect(harness.state.settings.recentNewMoodleDeadlineIds, ['moodle:b']);
        Navigator.of(tester.element(details)).pop();
        await tester.pumpAndSettle();
        expect(badge('a'), findsNothing);
        expect(
          find.descendant(of: banner, matching: find.text('Lab report')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: banner,
            matching: find.text('Example Algorithms'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: banner,
            matching: find.byIcon(Icons.schedule_outlined),
          ),
          findsOneWidget,
        );
        await tester.tap(banner);
        await tester.pumpAndSettle();
        expect(details, findsOneWidget);
        Navigator.of(tester.element(details)).pop();
        await tester.pumpAndSettle();
        expect(banner, findsNothing);
        expect(badge('b'), findsNothing);
        expect(harness.state.settings.recentNewMoodleDeadlineIds, isEmpty);
      },
    );

    testWidgets(
      'viewing a batch preserves the open editor and reuses standalone Upcoming',
      (tester) async {
        final client = _MoodleClient();
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.mount(tester, AppTab.import);
        await notifier.syncMoodleOnly();
        final context = tester.element(find.byType(MoodleDeadlineNoticeHost));
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: TextField()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Draft');
        client.result = _fetchResult(events: [_event('a'), _event('b')]);
        await notifier.syncMoodleOnly();
        await tester.pumpAndSettle();
        await tester.tap(find.text(l.moodleNewView));
        await tester.pumpAndSettle();
        expect(banner, findsOneWidget);
        client.result = _fetchResult(events: [_event('c')]);
        await notifier.syncMoodleOnly();
        await tester.pumpAndSettle();
        expect(find.text(l.moodleNewView), findsNothing);
        expect(find.text(l.moodleNewCount(3)), findsOneWidget);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(find.text('Draft'), findsOneWidget);
      },
    );

    testWidgets(
      'automatic alerts respect permission, acknowledge once and prune on completion',
      (tester) async {
        final client = _MoodleClient();
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.mount(tester, AppTab.upcoming);
        await notifier.syncMoodleOnly();
        client.result = _fetchResult(events: [_event('a'), _event('b')]);
        harness.now = _now.add(const Duration(days: 1));
        await notifier.maybeAutoSync();
        await tester.pumpAndSettle();
        expect(
          harness.scheduler.messages.single,
          contains(l.moodleNewCount(2)),
        );
        expect(banner, findsOneWidget);
        expect(find.text(l.moodleNewView), findsOneWidget);
        await tester.tap(dismiss);
        await tester.pumpAndSettle();
        expect(harness.scheduler.dismissals, 1);
        expect(find.text(l.moodleNewView), findsNothing);
        expect(banner, findsNothing);
        expect(badge('a'), findsNothing);
        expect(badge('b'), findsNothing);
        expect(
          (await SettingsService().loadWemustSyncSettings())
              .recentNewMoodleDeadlineIds,
          isEmpty,
        );
        await tester.pump(const Duration(seconds: 7));
        await tester.pumpAndSettle();
        await notifier.syncMoodleOnly();
        await tester.pumpAndSettle();
        expect(find.text(l.moodleNewView), findsNothing);
        client.result = _fetchResult(events: [_event('third', title: 'Essay')]);
        await notifier.syncMoodleOnly();
        await tester.pumpAndSettle();
        expect(find.text(l.moodleNewView), findsNothing);
        expect(badge('third'), findsOneWidget);
        await tester.tap(find.byKey(const Key('deadline-toggle-moodle:third')));
        await tester.pumpAndSettle();
        expect(banner, findsNothing);
        expect(badge('third'), findsNothing);
        harness.permission.value = NotificationPermissionState.denied;
        harness.now = _now.add(const Duration(days: 2));
        client.result = _fetchResult(
          events: [_event('fourth', title: 'Presentation')],
        );
        await notifier.maybeAutoSync();
        await tester.pumpAndSettle();
        expect(harness.scheduler.messages, hasLength(1));
        expect(find.text(l.moodleNewView), findsOneWidget);
        await tester.tap(find.text(l.moodleNewView));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('deadline-details-edit')), findsOneWidget);
        expect(harness.state.settings.recentNewMoodleDeadlineIds, isEmpty);
      },
    );
  });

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
      expect(original.shiftMidnightDeadlines, isTrue);
      expect(original.moodleKnownActionableIds, isEmpty);
      expect(original.moodleKnownCompletedIds, isEmpty);
      expect(original.recentNewMoodleDeadlineIds, isEmpty);
      final updated = original.copyWith(
        moodleSyncEnabled: false,
        shiftMidnightDeadlines: false,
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
        moodleKnownCompletedIds: const ['moodle:done'],
        recentNewMoodleDeadlineIds: const ['moodle:fixture-event'],
      );
      final decoded = WemustSyncSettings.fromJson(
        jsonDecode(jsonEncode(updated.toJson())) as Map<String, dynamic>,
      );
      expect(decoded.toJson(), updated.toJson());
      expect(decoded.shiftMidnightDeadlines, isFalse);
      expect(decoded.moodleLastSummary?.hasChanges, isTrue);
      expect(
        decoded.copyWith(moodleLastSummary: null).moodleLastSummary,
        isNull,
      );
    });
  });

  group('Moodle synchronization engine', () {
    testWidgets(
      'past assignment button imports history once, silently and without restoring tombstones',
      (tester) async {
        final transport = _AssignmentTransport()
          ..disappeared = true
          ..holdSubmissions = Completer<void>();
        final client = MoodleDeadlineClient(
          transport: transport,
          now: () => _now,
        );
        addTearDown(client.close);
        final db = _Database(
          deadlines: [
            _deadline('moodle:501'),
            _deadline('moodle:505').copyWith(deletedAt: _now),
          ],
        );
        final h = _Harness(client: client, database: db);
        final notifier = await h.mount(tester, AppTab.import);
        await h.store.saveMoodleToken(_cachedMoodleToken);
        final lastCheck = _now.subtract(const Duration(hours: 1));
        await notifier.updateSettings(
          (s) => s.copyWith(moodleLastCheckedAt: lastCheck),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('wemust-online-sync-settings')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('wemust-moodle-history')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final bar = find.byKey(const Key('wemust-moodle-history-progress'));
        expect(tester.widget<LinearProgressIndicator>(bar).value, 3 / 5);
        expect(find.textContaining('Checking submissions'), findsOneWidget);
        transport.holdSubmissions!.complete();
        await tester.pumpAndSettle();
        expect(bar, findsNothing);
        final report = h.state.settings.moodleHistoryDiagnostics!;
        expect(report.source, MoodleHistorySource.assignments);
        expect(report.outcome, MoodleHistoryOutcome.complete);
        expect(report[MoodleCount.courses], 1);
        expect(report[MoodleCount.assignments], 9);
        expect(report[MoodleCount.noDate], 1);
        expect(report[MoodleCount.future], 2);
        expect(report[MoodleCount.past], 6);
        expect(report[MoodleCount.completionRequests], 1);
        expect(report[MoodleCount.completionResponses], 1);
        expect(report[MoodleCount.completionMatches], 3);
        expect(report[MoodleCount.completed], 2);
        expect(report[MoodleCount.manualMatches], 1);
        expect(report[MoodleCount.manuallyCompleted], 1);
        expect(report[MoodleCount.submissionRequests], 5);
        expect(report[MoodleCount.submissionResponses], 5);
        expect(report[MoodleCount.submissionStatuses], 5);
        expect(report[MoodleCount.submitted], 2);
        expect(report[MoodleCount.drafts], 3);
        expect(report[MoodleCount.added], 4);
        expect(report[MoodleCount.markedComplete], 4);
        final persisted = (await SettingsService().loadWemustSyncSettings())
            .moodleHistoryDiagnostics!;
        expect(persisted.toJson(), report.toJson());
        final share = moodleHistoryDiagnosticsText(
          NavigationAssistText(const Locale('en')),
          persisted,
        );
        expect(share, contains('Mark as done  Valid responses 1/1'));
        expect(share, contains('Submission  Valid responses 5/5'));
        for (final secret in [
          _username,
          _password,
          _cachedMoodleToken,
          '301',
          'draft.pdf',
          'CS123',
          'Exercise',
          'Example Algorithms',
          'moodle:',
        ]) {
          expect(share, isNot(contains(secret)));
          expect(jsonEncode(persisted.toJson()), isNot(contains(secret)));
        }
        final summary = h.state.settings.moodleLastSummary!;
        expect(summary.isHistory, isTrue);
        expect(h.state.settings.moodleLastCheckedAt, lastCheck);
        expect(summary.partial, isFalse);
        expect(summary.added, 4);
        expect(summary.completed, 4);
        expect(transport.calls, isNot(contains(_actionFunction)));
        expect(transport.lookedUp, unorderedEquals([2, 3, 4, 5, 6]));
        expect(
          db.deadlines['moodle:501']!.completedAt,
          transport.due.subtract(const Duration(minutes: 2)),
        );
        expect(
          db.deadlines['moodle:502']!.completedAt,
          transport.due.subtract(const Duration(minutes: 1)),
        );
        expect(db.deadlines['moodle:503']!.completed, isFalse);
        expect(
          db.deadlines['moodle:503']!.dueAt,
          transport.due.subtract(const Duration(minutes: 1)),
        );
        expect(db.deadlines['moodle:504']!.completed, isTrue);
        expect(db.deadlines['moodle:505']!.deleted, isTrue);
        expect(db.deadlines.containsKey('moodle:506'), isFalse);
        expect(db.deadlines['moodle:assign:7']!.completed, isTrue);
        expect(h.state.settings.recentNewMoodleDeadlineIds, isEmpty);
        expect(h.state.moodleBatch, isNull);
        expect(h.scheduler.messages, isEmpty);
        expect(h.timetable.syncCalls, 0);
        db.deadlines['moodle:502'] = db.deadlines['moodle:502']!.copyWith(
          clearCompleted: true,
        );
        await notifier.syncMoodleHistory();
        await tester.pumpAndSettle();
        expect(h.state.settings.moodleLastSummary!.hasChanges, isFalse);
        expect(db.deadlines['moodle:502']!.completed, isFalse);
        expect(db.saves, hasLength(1));
        final last = h.state.settings.moodleHistoryDiagnostics;
        await notifier.syncMoodleOnly();
        expect(h.state.settings.moodleHistoryDiagnostics, same(last));
        await tester.pumpAndSettle();
        unawaited(
          Navigator.of(
            tester.element(find.byKey(const Key('wemust-moodle-history'))),
          ).push<void>(
            MaterialPageRoute(builder: (_) => const WemustDebugPage()),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Moodle assignment history'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Submission  Valid responses 5/5'),
          findsOneWidget,
        );
        expect(find.textContaining('Example Algorithms'), findsNothing);
      },
    );

    test(
      'normal refresh confirms a disappeared assignment and ignores a closed draft',
      () async {
        final transport = _AssignmentTransport();
        final client = MoodleDeadlineClient(
          transport: transport,
          now: () => _now,
        );
        addTearDown(client.close);
        final db = _Database(deadlines: [_deadline('moodle:503')]);
        final h = _Harness(client: client, database: db);
        final notifier = await h.start();
        await h.store.saveMoodleToken(_cachedMoodleToken);
        await notifier.updateSettings(
          (s) => s.copyWith(moodleKnownActionableIds: ['503']),
        );
        await notifier.syncMoodleOnly();
        expect(db.deadlines['moodle:501']!.completed, isFalse);
        expect(db.deadlines['moodle:503']!.completed, isFalse);
        transport.disappeared = true;
        await notifier.syncMoodleOnly();
        expect(db.deadlines['moodle:501']!.completed, isTrue);
        expect(db.deadlines['moodle:503']!.completed, isFalse);
        expect(h.state.settings.moodleLastSummary!.completed, 1);
        expect(
          transport.calls.where((f) => f == 'mod_assign_get_assignments'),
          hasLength(2),
        );
        expect(transport.lookedUp, everyElement(anyOf(1, 3)));
      },
    );

    test(
      'past cutoff-only assignments import once, keep explicit due dates and ignore grading dates',
      () async {
        final cutoff = DateTime(2025, 5, 1, 18);
        final transport = _AssignmentTransport()..closeAt = cutoff;
        final client = MoodleDeadlineClient(
          transport: transport,
          now: () => _now,
        );
        addTearDown(client.close);
        final db = _Database();
        final h = _Harness(client: client, database: db);
        final notifier = await h.start();
        await h.store.saveMoodleToken(_cachedMoodleToken);
        await notifier.syncMoodleHistory();
        final report = h.state.settings.moodleHistoryDiagnostics!;
        expect(report[MoodleCount.past], 7);
        expect(report[MoodleCount.cutoff], 1);
        expect(report[MoodleCount.noDate], 0);
        expect(db.deadlines['moodle:assign:8']!.dueAt, cutoff);
        expect(db.deadlines['moodle:assign:8']!.completed, isFalse);
        expect(
          db.deadlines['moodle:501']!.dueAt,
          transport.due.subtract(const Duration(minutes: 1)),
        );
        expect(h.scheduler.messages, isEmpty);
        expect(h.container.read(moodleHistoryProgressProvider), isNull);
        await notifier.syncMoodleHistory();
        expect(h.state.settings.moodleLastSummary!.hasChanges, isFalse);
        expect(db.saves, hasLength(1));
        await notifier.signOut();
        expect(h.state.settings.moodleHistoryDiagnostics, isNull);
        expect(
          (await SettingsService().loadWemustSyncSettings())
              .moodleHistoryDiagnostics,
          isNull,
        );
      },
    );

    test(
      'a calendar close fills a missing date only for a matching assignment',
      () async {
        final transport = _AssignmentTransport()..inCalendar = true;
        final client = MoodleDeadlineClient(
          transport: transport,
          now: () => _now,
        );
        addTearDown(client.close);
        final h = _Harness(client: client, database: _Database());
        final notifier = await h.start();
        await h.store.saveMoodleToken(_cachedMoodleToken);
        await notifier.syncMoodleHistory();
        final report = h.state.settings.moodleHistoryDiagnostics!;
        expect(report[MoodleCount.cutoff], 1);
        expect(report[MoodleCount.noDate], 0);
        expect(
          h.database.deadlines['moodle:508']!.dueAt,
          transport.due.subtract(const Duration(minutes: 1)),
        );
        expect(h.database.deadlines.containsKey('moodle:507'), isFalse);
      },
    );

    test(
      'a normal sync supplements the calendar with in-window cutoffs only',
      () async {
        final cutoff = _now.add(const Duration(days: 5));
        final transport = _AssignmentTransport()..closeAt = cutoff;
        final client = MoodleDeadlineClient(
          transport: transport,
          now: () => _now,
        );
        addTearDown(client.close);
        final db = _Database();
        final h = _Harness(client: client, database: db);
        final notifier = await h.start();
        await h.store.saveMoodleToken(_cachedMoodleToken);
        await notifier.syncMoodleOnly();
        expect(db.deadlines['moodle:assign:8']!.dueAt, cutoff);
        expect(h.state.settings.moodleHistoryDiagnostics, isNull);
        expect(transport.lookedUp, unorderedEquals([1, 3, 8]));
        transport.inCalendar = true;
        await notifier.syncMoodleOnly();
        expect(db.deadlines.containsKey('moodle:508'), isFalse);
        expect(transport.lookedUp.where((i) => i == 8), hasLength(2));
        transport.inCalendar = false;
        transport.closeAt = _now.add(const Duration(days: 181));
        await notifier.syncMoodleOnly();
        expect(transport.lookedUp.where((i) => i == 8), hasLength(2));
        transport.denyCatalogue = true;
        await notifier.syncMoodleOnly();
        expect(h.state.settings.moodleLastSummary!.partial, isTrue);
        expect(db.deadlines.containsKey('moodle:501'), isTrue);
      },
    );

    test(
      'a denied completion service does not mask successful submissions',
      () async {
        final transport = _AssignmentTransport()..denyCompletion = true;
        final client = MoodleDeadlineClient(
          transport: transport,
          now: () => _now,
        );
        addTearDown(client.close);
        final h = _Harness(client: client, database: _Database());
        final notifier = await h.start();
        await h.store.saveMoodleToken(_cachedMoodleToken);
        await notifier.syncMoodleHistory();
        final report = h.state.settings.moodleHistoryDiagnostics!;
        expect(report.outcome, MoodleHistoryOutcome.partial);
        expect(report[MoodleCount.completionRequests], 1);
        expect(report[MoodleCount.completionResponses], 0);
        expect(report[MoodleCount.submissionResponses], 7);
        expect(report[MoodleCount.submitted], 2);
        expect(h.database.deadlines['moodle:502']!.completed, isTrue);
        expect(h.database.deadlines['moodle:assign:7']!.completed, isFalse);
      },
    );

    test(
      'history failure clears progress and only records safe counters',
      () async {
        final client = _MoodleClient()
          ..fetchError = WemustAuthErrorCode.networkError;
        final h = _Harness(client: client, database: _Database());
        final notifier = await h.start();
        await h.store.saveMoodleToken(_cachedMoodleToken);
        await expectLater(
          notifier.syncMoodleHistory(),
          throwsA(isA<WemustClientException>()),
        );
        final report = (await SettingsService().loadWemustSyncSettings())
            .moodleHistoryDiagnostics!;
        expect(report.outcome, MoodleHistoryOutcome.failed);
        expect(h.container.read(moodleHistoryProgressProvider), isNull);
        final json = report.toJson()
          ..addAll({
            'payload': _username,
            'token': _cachedMoodleToken,
            'courses': _password,
          });
        final safe = MoodleHistoryDiagnostics.fromJson(json);
        expect(safe.toJson(), report.toJson());
        expect(
          moodleHistoryDiagnosticsText(
            NavigationAssistText(const Locale('zh')),
            safe,
          ),
          contains('Submission  未查询'),
        );
      },
    );

    test(
      'a disabled submission API preserves valid assignments and reports partial status',
      () async {
        final transport = _AssignmentTransport()..denyStatus = true;
        final client = MoodleDeadlineClient(
          transport: transport,
          now: () => _now,
        );
        addTearDown(client.close);
        final db = _Database();
        final h = _Harness(client: client, database: db);
        await h.store.saveMoodleToken(_cachedMoodleToken);
        final run = MoodleHistoryRun();
        final result = await h.service.sync(
          settings: const WemustSyncSettings(),
          history: true,
          report: run,
        );
        final report = run.snapshot(_now, MoodleHistoryOutcome.partial);
        expect(report[MoodleCount.submissionRequests], greaterThan(0));
        expect(report[MoodleCount.submissionResponses], 0);
        expect(report[MoodleCount.completionResponses], 1);
        expect(report[MoodleCount.completed], 1);
        expect(result.summary.partial, isTrue);
        expect(result.summary.added, 7);
        expect(db.deadlines['moodle:502']!.completed, isFalse);
        expect(db.deadlines['moodle:assign:7']!.completed, isTrue);
      },
    );

    test(
      'a team submission awaiting my confirmation is still pending',
      () async {
        final transport = _AssignmentTransport();
        final client = MoodleDeadlineClient(
          transport: transport,
          now: () => _now,
        );
        addTearDown(client.close);
        final fetched = await client.fetchDeadlinesWithToken(
          _cachedMoodleToken,
          history: true,
        );
        expect(fetched.completions.containsKey('504'), isTrue);
        expect(fetched.completions.containsKey('505'), isFalse);
        expect(fetched.completions.containsKey('503'), isFalse);
      },
    );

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
        expect(
          result.addedDeadlines.single,
          harness.database.saves.single.single,
        );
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

    test(
      'first check is silent, subsequent inserts persist without replay or updates',
      () async {
        final client = _MoodleClient(_fetchResult(events: [_event('old')]));
        final database = _Database();
        final harness = _Harness(client: client, database: database);
        final notifier = await harness.start();
        await notifier.syncMoodleOnly();
        expect(harness.state.settings.recentNewMoodleDeadlineIds, isEmpty);
        expect(harness.state.moodleBatch, isNull);

        client.result = _fetchResult(
          events: [
            _event('old', title: 'Changed'),
            _event('a'),
            _event('b'),
            _event('b'),
            _event('ignored', actionable: false),
          ],
        );
        await notifier.syncNow();
        final batch = harness.state.moodleBatch!;
        expect(batch.automatic, isFalse);
        expect(
          batch.deadlines.map((item) => item.id),
          unorderedEquals(['moodle:a', 'moodle:b']),
        );
        await notifier.markMoodleDeadlinesRead({'moodle:a'});
        await notifier.syncMoodleOnly();
        expect(harness.state.moodleBatch, isNull);
        expect(harness.state.settings.recentNewMoodleDeadlineIds, ['moodle:b']);
        expect(
          (await SettingsService().loadWemustSyncSettings())
              .recentNewMoodleDeadlineIds,
          ['moodle:b'],
        );

        harness.container.invalidate(wemustSyncProvider);
        await harness.container.read(wemustSyncProvider.future);
        expect(harness.state.moodleBatch, isNull);
        expect(harness.state.settings.recentNewMoodleDeadlineIds, ['moodle:b']);
        client.result = _fetchResult(
          events: [
            _event('b', actionable: false, completedAt: _now),
            _event('c'),
          ],
        );
        harness.now = _now.add(const Duration(days: 1));
        await harness.container
            .read(wemustSyncProvider.notifier)
            .maybeAutoSync();
        expect(harness.state.moodleBatch!.automatic, isTrue);
        expect(harness.state.settings.recentNewMoodleDeadlineIds, ['moodle:c']);
        expect(database.deadlines['moodle:b']!.completed, isTrue);
        await harness.container.read(wemustSyncProvider.notifier).signOut();
        expect(harness.state.settings.recentNewMoodleDeadlineIds, isEmpty);
        expect(
          (await SettingsService().loadWemustSyncSettings())
              .recentNewMoodleDeadlineIds,
          isEmpty,
        );
      },
    );

    test(
      'completion, deletion and a concurrent acknowledgement prune only their own IDs',
      () async {
        final client = _MoodleClient();
        final database = _Database();
        final harness = _Harness(client: client, database: database);
        final notifier = await harness.start();
        await notifier.syncMoodleOnly();
        client.result = _fetchResult(
          events: [_event('a'), _event('b'), _event('c')],
        );
        await notifier.syncMoodleOnly();
        expect(harness.state.settings.recentNewMoodleDeadlineIds, hasLength(3));
        database.deadlines['moodle:a'] = database.deadlines['moodle:a']!
            .copyWith(completedAt: _now);
        database.deadlines.remove('moodle:b');
        harness.container.read(deadlinesRefreshProvider.notifier).state++;
        await harness.container.read(deadlinesProvider.future);
        await Future<void>.delayed(Duration.zero);
        expect(harness.state.settings.recentNewMoodleDeadlineIds, ['moodle:c']);
        final gate = Completer<void>();
        client.holdFetch = gate.future;
        client.fetchStarted = Completer<void>();
        client.result = _fetchResult(events: [_event('d')]);
        final sync = notifier.syncMoodleOnly();
        await client.fetchStarted!.future;
        final mark = notifier.markMoodleDeadlinesRead({'moodle:c'});
        gate.complete();
        await Future.wait([sync, mark]);
        expect(harness.state.settings.recentNewMoodleDeadlineIds, ['moodle:d']);
      },
    );

    test(
      'new users import local midnight deadlines at 23:59 by default',
      () async {
        final midnight = DateTime(2026, 9, 10);
        final database = _Database();
        final harness = _Harness(
          client: _MoodleClient(
            _fetchResult(events: [_event('new', dueAt: midnight.toUtc())]),
          ),
          database: database,
        );
        final notifier = await harness.start();
        await harness.store.saveMoodleToken(_cachedMoodleToken);
        await notifier.syncMoodleOnly();
        expect(
          database.deadlines['moodle:new']?.dueAt,
          DateTime(2026, 9, 9, 23, 59),
        );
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

      expect(harness.state.settings.shiftMidnightDeadlines, isTrue);
      await notifier.updateSettings(
        (settings) => settings.copyWith(shiftMidnightDeadlines: false),
      );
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
              _event('submitted', actionable: false, completedAt: _now),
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
            moodleKnownCompletedIds: result.nextKnownCompletedIds,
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

      expect(transport.functions, [
        _actionFunction,
        _upcomingFunction,
        'mod_assign_get_assignments',
      ]);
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
            events: [_event('submitted', actionable: false, completedAt: _now)],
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
    for (final changed in [true, false]) {
      test(
        'automatic timetable sync checks Moodle once even with changes=$changed',
        () async {
          final client = _MoodleClient(_fetchResult(events: [_event('new')]));
          final harness = _Harness(client: client, database: _Database());
          harness.timetable.changes = changed;
          final notifier = await harness.start();
          await harness.store.saveMoodleToken(_cachedMoodleToken);
          await notifier.maybeAutoSync();
          await notifier.maybeAutoSync();

          expect(harness.timetable.syncCalls, 1);
          expect(client.requestedTokens, [_cachedMoodleToken]);
          expect(harness.state.settings.lastSummary?.hasChanges, changed);
          expect(harness.state.settings.moodleLastSummary?.added, 1);
          expect(
            harness.container.read(scheduleRefreshProvider),
            changed ? 1 : 0,
          );
          expect(harness.container.read(deadlinesRefreshProvider), 1);
          expect(harness.reminders.refreshes, 1);
        },
      );
    }

    test(
      'disabling Moodle prevents both automatic paths from requesting deadlines',
      () async {
        final client = _MoodleClient();
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.start();
        await notifier.updateSettings(
          (s) => s.copyWith(moodleSyncEnabled: false),
        );
        await notifier.maybeAutoSync();
        expect(harness.state.settings.lastSummary?.added, 1);
        harness.now = _now.add(const Duration(hours: 12));
        harness.timetable.error = WemustAuthErrorCode.networkError;
        await notifier.maybeAutoSync();
        await notifier.syncMoodleOnly(manual: false);
        expect(harness.timetable.syncCalls, 2);
        expect(harness.state.settings.moodleLastCheckedAt, isNull);
        expect(client.loginCalls, 0);
        expect(client.requestedTokens, isEmpty);
        expect(client.webCalls, 0);
      },
    );

    test(
      'manual-only blocks both automatic paths but permits an explicit update',
      () async {
        final client = _MoodleClient();
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.start();
        await notifier.updateSettings(
          (s) => s.copyWith(
            autoUpdateInterval: WemustAutoUpdateInterval.manualOnly,
          ),
        );
        await notifier.maybeAutoSync();
        await notifier.syncMoodleOnly(manual: false);
        expect(harness.timetable.syncCalls, 0);
        expect(client.loginCalls, 0);
        expect(client.requestedTokens, isEmpty);
        expect(client.webCalls, 0);
        expect(harness.state.settings.lastCheckedAt, isNull);
        expect(harness.state.settings.moodleLastCheckedAt, isNull);
        await notifier.syncNow();
        expect(harness.timetable.syncCalls, 1);
        expect(client.requestedTokens, hasLength(1));
      },
    );

    for (final failure in [
      WemustAuthErrorCode.networkError,
      WemustAuthErrorCode.apiError,
    ]) {
      test(
        'automatic timetable ${failure.name} preserves the error and still saves Moodle deadlines',
        () async {
          final client = _MoodleClient(_fetchResult(events: [_event('new')]));
          final harness = _Harness(client: client, database: _Database());
          final notifier = await harness.start();
          harness.timetable.error = failure;
          await notifier.maybeAutoSync();
          await notifier.maybeAutoSync();
          expect(harness.timetable.syncCalls, 1);
          expect(client.requestedTokens, hasLength(1));
          expect(harness.state.isSyncing, isFalse);
          expect(harness.state.isMoodleSyncing, isFalse);
          expect(harness.state.lastError, _error(failure));
          expect(harness.state.lastErrorWasManual, isFalse);
          expect(harness.state.moodleLastError, isNull);
          expect(harness.database.deadlines, contains('moodle:new'));
          expect(harness.container.read(scheduleRefreshProvider), 0);
          expect(harness.container.read(deadlinesRefreshProvider), 1);
          expect(harness.reminders.refreshes, 1);
          final saved = await SettingsService().loadWemustSyncSettings();
          expect(saved.lastCheckedAt, _now);
          expect(saved.moodleLastCheckedAt, _now);
          expect(saved.moodleLastSummary?.added, 1);
        },
      );
    }

    test(
      'automatic checks keep independent errors until the next successful interval',
      () async {
        final client = _MoodleClient()
          ..fetchError = WemustAuthErrorCode.networkError;
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.start();
        harness.timetable.error = WemustAuthErrorCode.apiError;
        await notifier.maybeAutoSync();
        expect(harness.state.lastError, _error(WemustAuthErrorCode.apiError));
        expect(
          harness.state.moodleLastError,
          _error(WemustAuthErrorCode.networkError),
        );
        expect(harness.state.isSyncing, isFalse);
        expect(harness.state.isMoodleSyncing, isFalse);
        expect(harness.reminders.refreshes, 0);

        harness.now = _now.add(const Duration(hours: 12));
        harness.timetable.error = null;
        client.fetchError = null;
        await notifier.maybeAutoSync();
        expect(harness.state.lastError, isNull);
        expect(harness.state.moodleLastError, isNull);
        expect(harness.state.settings.lastSummary, isNotNull);
        expect(harness.state.settings.moodleLastSummary, isNotNull);
      },
    );

    test(
      'automatic timetable authentication errors do not trigger another sign-in via Moodle',
      () async {
        final client = _MoodleClient();
        final harness = _Harness(client: client, database: _Database());
        final notifier = await harness.start();
        harness.timetable.error = WemustAuthErrorCode.invalidCredentials;
        await notifier.maybeAutoSync();
        expect(
          harness.state.settings.autoUpdatePausedReason,
          'invalid_credentials',
        );
        expect(harness.state.settings.moodleLastCheckedAt, isNull);
        expect(client.loginCalls, 0);
        expect(client.requestedTokens, isEmpty);
        expect(client.webCalls, 0);
      },
    );

    for (final history in [false, true]) {
      test(
        'sign-out frees a blocked refresh and rejects late deadlines and tokens (history=$history)',
        () async {
          final release = Completer<void>();
          final client = _MoodleClient(_fetchResult(events: [_event('late')]))
            ..fetchStarted = Completer<void>()
            ..holdFetch = release.future;
          final harness = _Harness(client: client, database: _Database());
          final notifier = await harness.start();
          final pending = history
              ? notifier.syncMoodleHistory()
              : notifier.syncMoodleOnly();
          try {
            await client.fetchStarted!.future;
            expect(
              harness.container.read(moodleHistoryProgressProvider) != null,
              history,
            );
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
          expect(harness.state.settings.moodleHistoryDiagnostics, isNull);
          expect(harness.container.read(moodleHistoryProgressProvider), isNull);
          expect(harness.reminders.refreshes, 0);
        },
      );
    }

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
      'a manual combined update skips Moodle after timetable failure or when disabled',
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
          (settings) => settings.copyWith(shiftMidnightDeadlines: false),
        );
        await notifier.signOut();

        expect(harness.state.isSignedIn, isFalse);
        expect(harness.state.settings.moodleKnownActionableIds, isEmpty);
        expect(harness.state.settings.moodleLastSummary, isNull);
        expect(harness.state.settings.shiftMidnightDeadlines, isFalse);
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
        (settings) => settings.copyWith(
          moodleLastCheckedAt: _now,
          moodleKnownActionableIds: ['previous-account'],
          moodleHistoryDiagnostics: MoodleHistoryRun().snapshot(
            _now,
            MoodleHistoryOutcome.complete,
          ),
          recentNewMoodleDeadlineIds: ['moodle:previous-account'],
        ),
      );

      await notifier.signInAndImport(
        username: 'example-other-login',
        password: 'example-other-password',
      );

      expect(client.requestedTokens, [_freshMoodleToken]);
      expect(client.loginCalls, 1);
      expect(harness.state.settings.moodleKnownActionableIds, ['new-account']);
      expect(harness.state.settings.moodleHistoryDiagnostics, isNull);
      expect(harness.state.settings.recentNewMoodleDeadlineIds, isEmpty);
      expect(harness.state.moodleBatch, isNull);
      expect(harness.state.settings.moodleLastSummary?.completed, 0);
      expect(harness.database.deadlines[old.id]?.completedAt, isNull);
      expect(await harness.store.readCachedMoodleToken(), _freshMoodleToken);
    });
  });
}
