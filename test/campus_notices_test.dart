import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/background/background_routes.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/features/notices/campus_notices_page.dart';
import 'package:orbit/features/notices/notice_settings_page.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/campus_notice.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/campus_notice_providers.dart';
import 'package:orbit/providers/permission_providers.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/campus_notice_client.dart';
import 'package:orbit/services/must_cas_client.dart';
import 'package:orbit/services/notification_permission_service.dart';
import 'package:orbit/services/reminder_scheduler.dart';
import 'package:orbit/services/wemust_credential_store.dart';
import 'package:orbit/services/wemust_signature.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Portal implements WemustHttpTransport {
  final requests = <WemustHttpRequest>[];
  final replies = <WemustHttpResponse>[
    const WemustHttpResponse(
      statusCode: 302,
      headers: {
        'location': ['https://student-wmweb.must.edu.mo/'],
        'set-cookie': ['login=only; Path=/; Secure'],
      },
    ),
    const WemustHttpResponse(
      statusCode: 200,
      headers: {
        'set-cookie': ['student=test; Path=/; Secure'],
      },
    ),
  ];
  @override
  Future<WemustHttpResponse> send(WemustHttpRequest request) async {
    requests.add(request);
    return replies.removeAt(0);
  }
}

class _Account extends WemustSyncNotifier {
  String? owner = 'alice';
  WemustSyncState get current => WemustSyncState(
    isSignedIn: owner != null,
    settings: WemustSyncSettings(
      studentNo: owner,
      attendanceMonitoringEnabled: false,
    ),
  );
  @override
  Future<WemustSyncState> build() async => current;
  void switchTo(String? next) {
    owner = next;
    state = AsyncData(current);
  }
}

class _Credentials extends Fake implements WemustCredentialStore {
  String user = 'alice';
  @override
  Future<({String username, String password})?> readCredentials() async =>
      (username: user, password: 'fixture');

  @override
  Future<({String? studentName, String? studentNo})?>
  readStudentIdentity() async => null;
}

class _Scheduler extends ReminderScheduler {
  _Scheduler() : super.forTesting();
  int prompts = 0;
  final deliveries = <String>[];
  @override
  Future<bool> requestNoticePermission() async {
    prompts++;
    return true;
  }

  @override
  Future<void> showCampusNotices({
    required String title,
    required String body,
  }) async {
    deliveries.add(body);
  }

  @override
  Future<void> dismissCampusNotices() async {}
}

class _Permissions extends NotificationPermissionService {
  bool allowed = true;
  @override
  Future<NotificationPermissionState> query() async => allowed
      ? NotificationPermissionState.allowed
      : NotificationPermissionState.denied;
}

CampusNotice _item(
  String id, {
  NoticeChannel c = NoticeChannel.notices,
  String title = '考試安排',
  String department = '學生事務處',
}) => CampusNotice(
  id: id,
  channel: c,
  title: title,
  department: department,
  date: '2026-12-17',
  content: '畢業資格',
);

class _Client extends Fake implements CampusNoticeClient {
  int connections = 0;
  final calls = <(NoticeChannel, int)>[];
  final records = <NoticeChannel, List<CampusNotice>>{
    NoticeChannel.notices: [_item('old')],
  };
  NoticeChannel? failing;
  bool expired = false;
  Completer<void>? gate;
  @override
  Future<void> connect({
    required String username,
    required String password,
  }) async {
    connections++;
  }

  @override
  Future<NoticePage> fetch(
    NoticeChannel channel, {
    required int page,
    required bool english,
  }) async {
    calls.add((channel, page));
    if (expired) {
      expired = false;
      throw const WemustClientException(
        WemustAuthErrorCode.tokenExpired,
        'expired',
      );
    }
    if (failing == channel) {
      throw const WemustClientException(WemustAuthErrorCode.apiError, 'failed');
    }
    await gate?.future;
    return (
      items: page > 1
          ? [_item('older', title: '往期公告')]
          : records[channel] ?? <CampusNotice>[],
      hasMore: channel == NoticeChannel.notices && page == 1,
    );
  }

  @override
  void close() {}
}

class _Harness {
  final account = _Account();
  final credentials = _Credentials();
  DateTime now = DateTime(2026, 12, 17, 12);
  final client = _Client();
  final scheduler = _Scheduler();
  final permissions = _Permissions();
  late final ProviderContainer container = ProviderContainer(
    overrides: [
      campusNoticeClientProvider.overrideWithValue(() => client),
      wemustCredentialStoreProvider.overrideWithValue(credentials),
      wemustClockProvider.overrideWithValue(() => now),
      wemustSyncProvider.overrideWith(() => account),
      notificationPermissionServiceProvider.overrideWithValue(permissions),
      reminderSchedulerProvider.overrideWithValue(scheduler),
      localeProvider.overrideWith(_Locale.new),
      upcomingSessionsProvider.overrideWith((_) async => []),
      deadlinesProvider.overrideWith((_) async => []),
      appNavIndexProvider.overrideWith((_) => AppTab.upcoming.index),
    ],
  );
  CampusNotices get notifier => container.read(campusNoticesProvider.notifier);
  NoticeInbox get state => container.read(campusNoticesProvider);
  Future<void> init() async {
    addTearDown(container.dispose);
    await container.read(wemustSyncProvider.future);
    await notifier.ready;
  }

  Future<void> pump(
    WidgetTester tester, {
    Locale? locale,
    double scale = 1,
  }) async {
    await init();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          locale:
              locale ??
              const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => CampusNoticesPage.show(context),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }
}

class _Locale extends LocaleNotifier {
  @override
  Locale build() => const Locale('en');
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'portal scopes cookies and uses the student list contract, paging and safe offline text',
    () async {
      final http = _Portal();
      final client = CampusNoticeClient(transport: http);
      addTearDown(client.close);
      await client.connect(username: 'fixture', password: 'fixture');
      expect(
        http.requests.first.uri.queryParameters['service'],
        'https://student-wmweb.must.edu.mo/',
      );
      http.replies.addAll([
        const WemustHttpResponse(
          statusCode: 200,
          body: '{"success":false,"errorCode":"NO_EXISTS"}',
        ),
        WemustHttpResponse(
          statusCode: 200,
          body: jsonEncode({
            'total': 41,
            'data': [
              {
                'id': 123,
                'title': '測試',
                'sourceGroupName': '學生事務處',
                'postDate': '2026-12-17',
                'postTime': '10:00',
                'readInd': 'Y',
                'content': '<p>一 &amp; 二</p><script>bad()</script><div>三</div>',
                'showInvalidDateInd': 'Y',
                'invalidDate': '2026-12-31',
                'attachments': [
                  {
                    'fileName': '表.pdf',
                    'fileUrl': 'https://invalid.example/secret',
                  },
                ],
              },
            ],
          }),
        ),
        const WemustHttpResponse(
          statusCode: 200,
          body: '{"model":{"id":"pin","title":"Important"}}',
        ),
        const WemustHttpResponse(
          statusCode: 302,
          headers: {
            'location': ['https://invalid.example/'],
          },
        ),
      ]);
      expect(
        (await client.fetch(
          NoticeChannel.important,
          page: 1,
          english: false,
        )).items,
        isEmpty,
      );
      final result = await client.fetch(
        NoticeChannel.defenses,
        page: 2,
        english: false,
      );
      final req = http.requests.last;
      expect(req.method, 'GET');
      expect(req.headers['cookie'], 'student=test');
      expect(req.headers.containsKey('authorization'), isFalse);
      expect(req.uri.path, '/x-info-portal-api/article-portals');
      final params = Map.of(req.uri.queryParameters);
      final signature = params.remove('signature');
      expect(signature, createWemustSignature(params, salt: 'wm-info-portal'));
      expect(params, containsPair('lang', 'zh_MO'));
      expect(
        params,
        containsPair('category', 'info.dict.category.defense.notice'),
      );
      expect(params, containsPair('offsetStart', '2'));
      expect(params, containsPair('maxPageItems', '20'));
      expect(result.hasMore, isTrue);
      final n = result.items.single;
      expect(n.id, '123');
      expect(n.read, isTrue);
      expect(n.content, '一 & 二\n三');
      expect(n.expires, '2026-12-31');
      expect(n.attachments, ['表.pdf']);
      expect(jsonEncode(n.toJson()), isNot(contains('secret')));
      expect(n.original(english: true).host, 'infoportal-web.must.edu.mo');
      expect(
        (await client.fetch(
          NoticeChannel.important,
          page: 1,
          english: true,
        )).items.single.id,
        'pin',
      );
      expect(http.requests.last.uri.path, endsWith('/top-notice'));
      await expectLater(
        client.fetch(NoticeChannel.news, page: 1, english: true),
        throwsA(isA<WemustClientException>()),
      );
      expect(
        http.requests.every((r) => r.uri.host.endsWith('.must.edu.mo')),
        isTrue,
      );
    },
  );

  test(
    'bidirectional Chinese matching handles mixed script, English and grouped filters',
    () {
      const prefs = NoticePreferences(
        enabled: true,
        departments: '图书馆，学生事务处',
        keywords: '奖学金、考试',
        channels: [NoticeChannel.notices],
      );
      expect(prefs.accepts(_item('a')), isTrue);
      expect(prefs.accepts(_item('a', department: '研究生院')), isFalse);
      expect(prefs.accepts(_item('a', title: '其他')), isFalse);
      expect(prefs.accepts(_item('a', c: NoticeChannel.news)), isFalse);
      expect(
        prefs
            .copyWith(departments: '學生事務處', keywords: '報名; IELTS')
            .accepts(_item('b', title: '报名', department: '学生事务处')),
        isTrue,
      );
      expect(prefs.copyWith(keywords: '畢業').accepts(_item('c')), isTrue);
      expect(
        _item('d', title: 'ielts').matches(noticeSearchKey(' IELTS ')),
        isTrue,
      );
      expect(_item('e').matches(noticeSearchKey('毕业资格')), isTrue);
      expect(_item('e').matches(noticeSearchKey('学生事务处')), isTrue);
    },
  );

  test(
    'first sync, repeated checks and history are silent; new duplicates alert once and only on opt-in',
    () async {
      final f = _Harness();
      await f.init();
      await f.notifier.checkAutomatically();
      expect(f.client.connections, 0);
      await f.notifier.configure(
        f.state.preferences.copyWith(
          enabled: true,
          keywords: '考试',
          departments: '学生事务处',
        ),
      );
      await f.notifier.checkAutomatically();
      expect(f.client.calls.map((c) => c.$1), NoticeChannel.values);
      expect(f.scheduler.deliveries, isEmpty);
      f.client.records[NoticeChannel.important] = [
        _item('new', c: NoticeChannel.important),
      ];
      f.client.records[NoticeChannel.notices] = [
        _item('new'),
        _item('unrelated', title: '電影'),
        _item('old'),
      ];
      await Future.wait([f.notifier.refresh(), f.notifier.refresh()]);
      expect(f.client.connections, 2);
      expect(f.scheduler.deliveries, ['New campus notices (1)']);
      expect(f.state.visible(null, '').first.channel, NoticeChannel.important);
      expect(f.state.visible(null, '考试'), hasLength(2));
      await f.notifier.refresh(more: true, channel: NoticeChannel.notices);
      expect(f.client.calls.last, (NoticeChannel.notices, 2));
      expect(f.state.visible(null, '往期'), hasLength(1));
      await f.notifier.refresh();
      f.permissions.allowed = false;
      f.client.records[NoticeChannel.notices] = [_item('next')];
      await f.notifier.refresh();
      await f.notifier.configure(f.state.preferences.copyWith(enabled: false));
      f.permissions.allowed = true;
      f.client.records[NoticeChannel.notices] = [_item('off')];
      await f.notifier.refresh();
      expect(f.scheduler.deliveries, hasLength(1));
    },
  );

  test(
    'partial failures retain offline data and a failed category never floods its first load',
    () async {
      final f = _Harness();
      await f.init();
      f.client.failing = NoticeChannel.news;
      await f.notifier.configure(f.state.preferences.copyWith(enabled: true));
      await f.notifier.refresh();
      expect(f.state.failed, isTrue);
      f.client.expired = true;
      f.client.failing = NoticeChannel.notices;
      f.client.records[NoticeChannel.news] = [
        _item('news', c: NoticeChannel.news),
      ];
      await f.notifier.refresh();
      expect(f.client.connections, 3);
      expect(f.state.visible(null, ''), hasLength(2));
      expect(f.scheduler.deliveries, isEmpty);
      f.notifier.markRead(f.state.visible(null, ''));
      await f.notifier.configure(f.state.preferences.copyWith(keywords: '课程'));
      f.account.switchTo('bob');
      await f.notifier.ready;
      expect(f.state.visible(null, ''), isEmpty);
      expect(f.state.preferences.asked, isFalse);
      expect(f.state.preferences.enabled, isFalse);
      f.account.switchTo('alice');
      await f.notifier.ready;
      expect(f.state.hasUnread, isFalse);
      expect(f.state.visible(null, ''), hasLength(2));
      expect(f.state.preferences.keywords, '课程');
      f.client.gate = Completer<void>();
      final old = f.notifier.refresh();
      await Future<void>.delayed(Duration.zero);
      f.account.switchTo(null);
      await f.notifier.ready;
      f.client.gate!.complete();
      await old;
      expect(f.state.signedIn, isFalse);
      expect(f.state.feeds, isEmpty);
    },
  );

  test(
    'new notices can update silently after a decline; automatic checks have a cooldown',
    () async {
      final f = _Harness();
      await f.init();
      await f.notifier.checkAutomatically();
      expect(f.client.calls, isEmpty);
      await f.notifier.configure(f.state.preferences.copyWith(enabled: false));
      await f.notifier.checkAutomatically();
      expect(f.state.hasUnread, isTrue);
      f.notifier.markRead(f.state.visible(null, ''));
      f.client.records[NoticeChannel.news] = [
        _item('second', c: NoticeChannel.news),
      ];
      await f.notifier.checkAutomatically();
      expect(f.state.hasUnread, isFalse);
      f.now = f.now.add(const Duration(minutes: 30));
      await f.notifier.checkAutomatically();
      expect(f.state.hasUnread, isTrue);
      expect(f.scheduler.deliveries, isEmpty);
    },
  );

  testWidgets(
    'opening either way keeps the wallpaper and clears only the new notice hint',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final f = _Harness();
      await f.init();
      await f.notifier.configure(f.state.preferences.copyWith(enabled: false));
      await f.notifier.refresh();
      expect(f.state.hasUnread, isTrue);
      expect(f.state.newIds, isEmpty);
      const wallpaper = BackgroundSettings(
        enabled: true,
        assets: {
          'local': BackgroundAsset(
            id: 'local',
            name: 'local',
            kind: BackgroundMediaKind.image,
            width: 720,
            height: 1280,
          ),
        },
        pages: {
          BackgroundPage.upcoming: PageBackgroundSettings(
            assetId: 'local',
            surfaceOpacity: .6,
            regions: {BackgroundRegionId.header, BackgroundRegionId.content},
          ),
        },
      );
      final routes = BackgroundRouteObserver()
        ..mainPage = (() => BackgroundPage.upcoming)
        ..settingsSnapshot = () => wallpaper;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: f.container,
          child: MaterialApp(
            navigatorObservers: [routes],
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              platform: TargetPlatform.android,
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: {
                  TargetPlatform.android: BackgroundPageTransitionsBuilder(
                    platform: TargetPlatform.android,
                  ),
                },
              ),
            ),
            builder: (_, child) =>
                BackgroundRouteBinding(routes: routes, child: child!),
            home: const BackgroundPageTheme(
              owner: BackgroundPage.upcoming,
              settings: wallpaper,
              child: UpcomingPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final hint = find.byKey(const Key('upcoming-new-notices'));
      expect(hint, findsNothing);
      expect(find.byIcon(Icons.bug_report_outlined), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('upcoming-notices')),
          matching: find.byType(Badge),
        ),
        findsNothing,
      );
      f.client.records[NoticeChannel.notices] = [_item('recent'), _item('old')];
      await f.notifier.refresh();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final firstTop = tester.getTopLeft(hint).dy;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(hint).dy, greaterThan(firstTop));
      expect(
        find.descendant(
          of: hint,
          matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
        ),
        findsOneWidget,
      );
      expect(f.state.newIds, {'recent'});
      final cached = f.client.connections;
      final search = find.byKey(const Key('upcoming-search'));
      final original = tester.getCenter(search);
      final leading = find.byType(BackButtonIcon);
      final tune = find.byIcon(Icons.tune);
      final title = find.text(
        lookupAppLocalizations(const Locale('en')).campusNotices,
      );
      expect(tune, findsNothing);
      final peek = await tester.startGesture(const Offset(180, 150));
      await peek.moveBy(const Offset(0, 30));
      await tester.pump();
      await peek.moveBy(const Offset(0, 308));
      await tester.pump();
      final midway = tester.getCenter(search);
      expect(midway.dx, inExclusiveRange(original.dx - 48, original.dx));
      expect(midway.dy, original.dy);
      expect(tester.getCenter(tune), original);
      expect(search.hitTestable(), findsNothing);
      await peek.moveBy(const Offset(0, -60));
      await tester.pump();
      expect(tester.getCenter(search).dx, greaterThan(midway.dx));
      await peek.moveBy(const Offset(0, 152));
      await tester.pump();
      final revealedSearch = tester.getCenter(search);
      final revealedBack = tester.getCenter(leading);
      final revealedTitle = tester.getCenter(title);
      expect(revealedSearch, original - const Offset(48, 0));
      expect(tester.getCenter(tune), original);
      expect(find.byKey(const Key('notice-preferences')), findsNothing);
      expect(
        tester
            .widget<CampusNoticesPage>(find.byType(CampusNoticesPage))
            .preview,
        isTrue,
      );
      expect(f.state.newIds, {'recent'});
      await peek.cancel();
      await tester.pumpAndSettle();
      expect(tester.getCenter(search.hitTestable()), original);
      expect(leading, findsNothing);
      expect(tune, findsNothing);
      expect(hint, findsOneWidget);
      expect(f.client.connections, cached);

      void expectWallpaper() {
        final page = tester.element(find.byType(CampusNoticesPage));
        final scope = page.getInheritedWidgetOfExactType<BackgroundPageScope>();
        expect(scope?.owner, BackgroundPage.upcoming);
        expect(scope?.visible(BackgroundRegionId.content), isTrue);
        expect(scope?.visible(BackgroundRegionId.header), isTrue);
        expect(Theme.of(page).scaffoldBackgroundColor, Colors.transparent);
      }

      await tester.tap(hint);
      await tester.pumpAndSettle();
      expectWallpaper();
      expect(f.state.newIds, isEmpty);
      expect(f.state.hasUnread, isTrue);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(hint, findsNothing);
      await f.notifier.refresh();
      await tester.pumpAndSettle();
      expect(hint, findsNothing);
      f.client.records[NoticeChannel.news] = [
        _item('later', c: NoticeChannel.news),
      ];
      await f.notifier.refresh();
      await tester.pumpAndSettle();
      expect(hint, findsOneWidget);
      await tester.dragFrom(const Offset(200, 120), const Offset(0, 430));
      await tester.pumpAndSettle();
      expectWallpaper();
      expect(
        tester.getCenter(find.byKey(const Key('notice-search'))),
        revealedSearch,
      );
      expect(
        tester.getCenter(find.byKey(const Key('notice-preferences'))),
        original,
      );
      expect(tester.getCenter(leading), revealedBack);
      expect(tester.getCenter(title), revealedTitle);
      expect(f.state.newIds, isEmpty);
      expect(f.state.hasUnread, isTrue);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(hint, findsNothing);
      f.account.switchTo('bob');
      await tester.pumpAndSettle();
      f.account.switchTo('alice');
      await tester.pumpAndSettle();
      expect(f.state.newIds, isEmpty);
      expect(f.state.hasUnread, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  test('a pending account change cannot populate the old inbox', () async {
    final f = _Harness();
    await f.init();
    f.credentials.user = 'another';
    await f.notifier.refresh();
    expect(f.client.connections, 0);
    expect(f.state.feeds, isEmpty);
    expect(f.state.needsLogin, isTrue);
  });

  for (final locale in [
    const Locale('en'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
  ]) {
    testWidgets('narrow notice list and settings fit large text in $locale', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final f = _Harness();
      await f.pump(tester, locale: locale, scale: 1.5);
      final labels = lookupAppLocalizations(locale);
      expect(find.text(labels.noticeAsk), findsOneWidget);
      await tester.tap(find.byKey(const Key('notice-allow')));
      await tester.pumpAndSettle();
      expect(find.text(labels.campusNotices), findsOneWidget);
      await tester.tap(find.byKey(const Key('notice-preferences')));
      await tester.pumpAndSettle();
      expect(find.text(labels.noticeAlerts), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'declining asks only once; preferences, channel and department persist',
    (tester) async {
      final f = _Harness();
      await f.pump(tester);
      await tester.tap(find.byKey(const Key('notice-decline')));
      await tester.pumpAndSettle();
      expect(f.scheduler.prompts, 0);
      expect(f.state.preferences.asked, isTrue);
      expect(f.state.preferences.enabled, isFalse);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.byKey(const Key('notice-preferences')));
      await tester.pumpAndSettle();
      expect(find.byType(NoticeSettingsPage), findsOneWidget);
      await tester.tap(find.byKey(const Key('notice-alert-toggle')));
      await tester.pumpAndSettle();
      expect(f.scheduler.prompts, 1);
      expect(f.state.preferences.enabled, isTrue);
      await tester.tap(find.text('校外资讯'));
      await tester.pumpAndSettle();
      expect(
        f.state.preferences.channels,
        isNot(contains(NoticeChannel.offCampus)),
      );
      for (final (key, value) in [
        ('departments', '学生事务处'),
        ('keywords', '考试'),
      ]) {
        final tile = find.byKey(Key('notice-$key'));
        await tester.ensureVisible(tile);
        await tester.tap(tile);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField), value);
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
      }
      expect(f.state.preferences.departments, '学生事务处');
      expect(f.state.preferences.keywords, '考试');
      await tester.tap(find.byKey(const Key('notice-alert-toggle')));
      await tester.pumpAndSettle();
      expect(f.state.preferences.enabled, isFalse);
    },
  );

  testWidgets(
    'accepting asks for permission, shows cached text and marks read locally',
    (tester) async {
      final f = _Harness();
      await f.pump(tester);
      await tester.tap(find.byKey(const Key('notice-allow')));
      await tester.pumpAndSettle();
      expect(f.scheduler.prompts, 1);
      expect(f.state.preferences.enabled, isTrue);
      expect(f.scheduler.deliveries, isEmpty);
      expect(f.state.hasUnread, isTrue);
      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '考试');
      await tester.pumpAndSettle();
      await tester.tap(find.text('考試安排'));
      await tester.pumpAndSettle();
      expect(f.state.hasUnread, isFalse);
      expect(find.text('畢業資格'), findsOneWidget);
      expect(find.text('查看原文与附件'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
