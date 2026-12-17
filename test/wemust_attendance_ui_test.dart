import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/orbit_detail_card.dart';
import 'package:orbit/features/grid/grid_page.dart';
import 'package:orbit/features/grid/grid_week_view.dart';
import 'package:orbit/features/import/wemust_import_card.dart';
import 'package:orbit/features/reminder/strong_badge.dart';
import 'package:orbit/features/session/session_detail_sheet.dart';
import 'package:orbit/features/session/wemust_active_checkin_banner.dart';
import 'package:orbit/features/session/wemust_attendance_widgets.dart';
import 'package:orbit/features/session/wemust_session_attendance_card.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/wemust_attendance_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/wemust_checkin_alerts.dart';
import 'package:orbit/services/wemust_credential_store.dart';
import 'package:orbit/services/wemust_launcher.dart';
import 'package:orbit/services/wemust_timetable_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_attendance_cache.dart';

const _hans = Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans');
const _hant = Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant');
final _day = DateTime(2026, 12, 7);
DateTime _time(int hour, int minute, [int second = 0]) =>
    DateTime(2026, 12, 7, hour, minute, second);

final _course = CourseSession(
  id: 'math',
  courseName: 'Discrete Mathematics',
  courseCode: 'MATH101',
  classType: 'Lecture',
  section: 'A',
  date: _day,
  weekday: _day.weekday,
  startAt: _time(8, 30),
  endAt: _time(10, 0),
  room: 'R301',
  teachers: const ['Lee'],
  faculty: '',
  semester: '2609',
);

final _signed = WemustSignHistoryEntry(
  status: 'SIGNED',
  signTime: _time(8, 42),
);
const _unsigned = WemustSignHistoryEntry(status: 'NOT');

class _Store extends Fake implements WemustCredentialStore {
  _Store(this.signedIn);
  final bool signedIn;

  @override
  Future<({String username, String password})?> readCredentials() async =>
      signedIn ? (username: 'fixture', password: 'unused') : null;

  @override
  Future<({String? studentName, String? studentNo})?>
  readStudentIdentity() async => null;

  @override
  Future<String?> readCachedToken({
    Duration ttl = const Duration(minutes: 25),
  }) async => 'fixture';
}

class _Sync extends WemustSyncNotifier {
  int moodleCalls = 0;
  @override
  Future<void> syncMoodleOnly({bool manual = true}) async => moodleCalls++;
}

class _Launcher extends WemustLauncher {
  _Launcher(this.supported);
  @override
  final bool supported;
}

// Keep the real service, TTL, Riverpod notifier and platform channel in the
// widget tests. Only the remote reads and the receiving app are simulated.
class _Client extends Fake implements WemustTimetableClient {
  DateTime now = _time(9, 12, 28);
  DateTime end = _time(9, 20);
  bool active = true;
  bool failLesson = false;
  bool failGlobal = false;
  int globalReads = 0;
  int lessonReads = 0;
  int mappingReads = 0;
  int historyReads = 0;
  Completer<void>? gate;
  Completer<void>? extraHistoryGate;
  CourseSession? extra;
  WemustLessonAttendanceSummary summary = const WemustLessonAttendanceSummary(
    lessonId: 7,
  );

  void history(List<WemustSignHistoryEntry> entries) {
    summary = WemustLessonAttendanceSummary(lessonId: 7, entries: entries);
  }

  WemustSignRecord get record => active
      ? WemustSignRecord(
          lessonId: 7,
          id: 'roll-call',
          status: 'NOT',
          currTimestamp: now
              .add(const Duration(minutes: 3))
              .millisecondsSinceEpoch,
          signStartTimestamp: _time(9, 5).millisecondsSinceEpoch,
          signEndTimestamp: end.millisecondsSinceEpoch,
          room: 'R302',
        )
      : const WemustSignRecord();

  @override
  Future<WemustSignRecord> fetchActiveSignRecord(String token) async {
    globalReads++;
    if (failGlobal) throw StateError('offline');
    return record;
  }

  @override
  Future<List<WemustLesson>> fetchLessonsInRange(
    String token, {
    required DateTime start,
    required DateTime end,
  }) async {
    mappingReads++;
    return [
      WemustLesson(id: 7, session: _course),
      if (extra case final session?) WemustLesson(id: 8, session: session),
    ];
  }

  @override
  Future<WemustSignRecord> fetchLessonSignRecord(
    String token,
    int lessonId,
  ) async {
    lessonReads++;
    await gate?.future;
    if (failLesson) throw StateError('offline');
    return record;
  }

  @override
  Future<WemustLessonAttendanceSummary> fetchLessonAttendance(
    String token,
    int lessonId,
  ) async {
    historyReads++;
    if (lessonId == 8) {
      await extraHistoryGate?.future;
      return const WemustLessonAttendanceSummary(
        lessonId: 8,
        entries: [_unsigned],
      );
    }
    return summary;
  }
}

final _banner = find.byKey(const Key('wemust-active-checkin'));
final _bannerTiming = find.descendant(
  of: _banner,
  matching: find.textContaining('R302  09:05 – 09:20'),
);
final _open = find.byKey(const Key('wemust-banner-open'));
final _detail = find.byType(WemustSessionAttendanceCard);
final _refresh = find.byKey(const Key('wemust-session-refresh'));
final _detailOpen = find.byKey(const Key('wemust-open-timetable'));
final _cards = find.descendant(
  of: find.byType(SessionDetailSheet),
  matching: find.byType(OrbitDetailCard),
);
final _edit = find.ancestor(
  of: find.byIcon(Icons.edit_outlined),
  matching: find.byType(OutlinedButton),
);
final _toggle = find.byKey(const Key('wemust-attendance-toggle'));
final _onlineSettings = find.byKey(const Key('wemust-online-sync-settings'));

Finder _in(Finder root, String text) =>
    find.descendant(of: root, matching: find.text(text));

double _baseline(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderParagraph>(finder);
  final offset = box.getDryBaseline(box.constraints, TextBaseline.alphabetic)!;
  return box.localToGlobal(Offset(0, offset)).dy;
}

void _expectActionGap(WidgetTester tester, Finder action) {
  expect(
    tester.getTopLeft(action).dy - tester.getBottomLeft(_cards.last).dy,
    closeTo(14, .01),
  );
}

class _Fixture {
  final client = _Client();
  final sync = _Sync();
  final cache = MemoryAttendanceCache();
  final calls = <MethodCall>[];
  String launchResult = 'linkLaunched';
  late ProviderContainer container;
  WemustAttendanceState get state => container.read(wemustAttendanceProvider);
  WemustAttendanceNotifier get monitor =>
      container.read(wemustAttendanceProvider.notifier);

  Future<void> show(
    WidgetTester tester,
    Widget home, {
    List<CourseSession>? sessions,
    Locale locale = _hans,
    bool signedIn = true,
    bool android = true,
    bool dark = false,
    bool reduceMotion = false,
    Size size = const Size(1080, 800),
    double scale = 1,
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.binding.setSurfaceSize(size);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(WemustLauncher.channel, (call) async {
      calls.add(call);
      return launchResult;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(WemustLauncher.channel, null);
      return tester.binding.setSurfaceSize(null);
    });
    final courses = sessions ?? [_course];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          wemustSyncProvider.overrideWith(() => sync),
          wemustAttendanceCacheProvider.overrideWithValue(cache),
          wemustTimetableClientProvider.overrideWithValue(client),
          wemustCredentialStoreProvider.overrideWithValue(_Store(signedIn)),
          wemustLauncherProvider.overrideWithValue(_Launcher(android)),
          wemustClockProvider.overrideWithValue(() => client.now),
          currentTimeClockProvider.overrideWithValue(() => client.now),
          sessionsProvider.overrideWith((_) async => courses),
          upcomingSessionsProvider.overrideWith((_) async => courses),
          deadlinesProvider.overrideWith((_) async => []),
          selectedWeekStartProvider.overrideWith((_) => _day),
          selectedScheduleDateProvider.overrideWith((_) => _day),
          strongCourseIdsProvider.overrideWith((_) async => {}),
          appNavIndexProvider.overrideWith(
            (_) => home is UpcomingPage
                ? AppTab.upcoming.index
                : AppTab.grid.index,
          ),
        ],
        child: MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: (dark ? AppTheme.dark() : AppTheme.light()).copyWith(
            platform: android ? TargetPlatform.android : TargetPlatform.windows,
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: reduceMotion,
            ),
            child: child!,
          ),
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
    container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    );
  }

  Future<void> tick(WidgetTester tester, Duration delta) async {
    client.now = client.now.add(delta);
    await tester.pump(delta);
  }

  void expectLaunch() {
    expect(calls.single.method, 'open');
    expect(calls.single.arguments, {'timetable': true, 'fallbackToApp': true});
  }
}

Widget _sheet([CourseSession? session]) =>
    Scaffold(body: SessionDetailSheet(session: session ?? _course));

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('attendance card layout', () {
    setUpAll(() async {
      final latin = FontLoader('AttendanceLatin')
        ..addFont(rootBundle.load('assets/fonts/Nunito.ttf'));
      await latin.load();
      final bytes = await File(
        'resources/fonts/ResourceHanRoundedCN-Regular.ttf',
      ).readAsBytes();
      final cjk = FontLoader('AttendanceCjk')
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await cjk.load();
    });

    ThemeData mixedFonts() => AppTheme.dark(
      fontFamily: 'AttendanceLatin',
      fontFallback: const ['AttendanceCjk'],
    );

    Rect expectCenteredLabel(WidgetTester tester, Finder label) {
      final text = tester.widget<Text>(label);
      expect(text.style!.height, 1.2);
      expect(text.style!.leadingDistribution, TextLeadingDistribution.even);
      expect(text.textHeightBehavior!.applyHeightToFirstAscent, isFalse);
      expect(text.textHeightBehavior!.applyHeightToLastDescent, isFalse);
      final pill = find.ancestor(
        of: label,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is ShapeDecoration &&
              (widget.decoration as ShapeDecoration).shape is StadiumBorder,
        ),
      );
      final rect = tester.getRect(pill);
      expect(tester.getCenter(label).dy, closeTo(rect.center.dy, .01));
      return rect;
    }

    for (final scale in [1.0, 1.8]) {
      testWidgets(
        'exam tags align across scripts and show teachers at ${scale}x',
        (tester) async {
          final exam = _course.copyWith(
            kind: SessionKind.exam,
            courseCode: 'CS120',
            section: 'EX1',
            teachers: const ['林老师', '陈老师'],
          );
          await _Fixture().show(
            tester,
            Theme(data: mixedFonts(), child: _sheet(exam)),
            size: const Size(430, 850),
            scale: scale,
          );
          final code = expectCenteredLabel(tester, find.text('CS120'));
          for (final label in ['EX1', '考试']) {
            final rect = expectCenteredLabel(tester, find.text(label));
            expect(rect.top, code.top);
            expect(rect.height, code.height);
          }
          expect(code.height, scale == 1 ? 20 : greaterThan(20));
          expect(find.byIcon(Icons.person_outline_rounded), findsOneWidget);
          expect(find.text('林老师、陈老师'), findsOneWidget);
          expect(_detail, findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('exam without teachers or faculty omits the staff card', (
      tester,
    ) async {
      final exam = _course.copyWith(kind: SessionKind.exam, teachers: const []);
      await _Fixture().show(tester, _sheet(exam));
      expect(find.byIcon(Icons.person_outline_rounded), findsNothing);
      expect(_cards, findsOneWidget);
    });

    test('five distinct high-contrast palettes in both themes', () {
      for (final theme in [AppTheme.light(), AppTheme.dark()]) {
        final scheme = theme.colorScheme;
        final palette = {
          for (final kind in WemustAttendanceKind.values)
            kind: attendanceColors(scheme, kind),
        };
        expect(palette.values.map((p) => p.fill).toSet(), hasLength(5));
        final blue = palette[WemustAttendanceKind.active]!.ink;
        final amber = palette[WemustAttendanceKind.partial]!.ink;
        expect(blue.b, greaterThan(blue.r));
        expect(
          amber,
          theme.brightness == Brightness.dark
              ? const Color(0xFFF5CF6B)
              : const Color(0xFF7A5300),
        );
        for (final p in palette.values) {
          final a = p.ink.computeLuminance() + .05;
          final b = p.fill.computeLuminance() + .05;
          expect(a > b ? a / b : b / a, greaterThanOrEqualTo(4.5));
        }
      }
    });

    for (final (locale, status) in [
      (_hans, '未签满 1/2 次'),
      (_hant, '未簽滿 1/2 次'),
      (const Locale('en'), 'Partial 1/2'),
    ]) {
      testWidgets('partial detail includes the last check-in in $locale', (
        tester,
      ) async {
        final f = _Fixture();
        f.client
          ..active = false
          ..history([_signed, _unsigned]);
        await f.show(tester, _sheet(), locale: locale);
        final pill = find.widgetWithText(AttendancePill, status);
        expect(
          tester.widget<AttendancePill>(pill).kind,
          WemustAttendanceKind.partial,
        );
        expect(find.textContaining('08:42'), findsNWidgets(2));
      });
    }
    const background = BackgroundSettings(
      enabled: true,
      assets: {
        'photo': BackgroundAsset(
          id: 'photo',
          name: 'fixture',
          kind: BackgroundMediaKind.image,
          width: 640,
          height: 960,
        ),
      },
      pages: {
        BackgroundPage.grid: PageBackgroundSettings(
          assetId: 'photo',
          surfaceOpacity: .2,
        ),
      },
    );
    for (final dark in [false, true]) {
      for (final wide in [false, true]) {
        testWidgets(
          'consistent card surfaces and gaps, dark=$dark wide=$wide',
          (tester) async {
            final f = _Fixture();
            f.client
              ..active = false
              ..history([_signed]);
            await f.show(
              tester,
              BackgroundPageTheme(
                settings: wide || dark
                    ? background
                    : const BackgroundSettings(),
                owner: BackgroundPage.grid,
                child: Scaffold(
                  body: Builder(
                    builder: (context) => TextButton(
                      onPressed: () =>
                          SessionDetailSheet.show(context, _course),
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
              dark: dark,
              reduceMotion: wide,
              size: Size(wide ? 900 : 390, 850),
            );
            await _tap(tester, find.text('Open'));
            expect(_cards, findsNWidgets(3));
            final theme = Theme.of(tester.element(_detail));
            final scheme = theme.colorScheme;
            if (wide || dark) {
              expect(theme.cardTheme.color!.a, closeTo(.2, .01));
            }
            final sheetColor = wide
                ? tester.widget<Dialog>(find.byType(Dialog)).backgroundColor
                : theme.bottomSheetTheme.backgroundColor;
            expect(sheetColor, scheme.surfaceContainerLow);
            final ink = scheme.onSurfaceVariant.computeLuminance() + .05;
            final fill = scheme.surfaceContainerHigh.computeLuminance() + .05;
            expect(dark ? ink / fill : fill / ink, greaterThanOrEqualTo(4.5));
            for (final card in tester.widgetList<OrbitDetailCard>(_cards)) {
              expect(card.color, scheme.surfaceContainerHigh);
              expect(card.color.a, 1);
              expect(card.color, isNot(sheetColor));
            }
            for (var i = 1; i < 3; i++) {
              final before = tester.getRect(_cards.at(i - 1));
              final after = tester.getRect(_cards.at(i));
              expect(after.top - before.bottom, closeTo(8, .01));
              expect(after.left, before.left);
              expect(after.width, before.width);
            }
            final refresh = tester.getRect(_refresh);
            expect(refresh.height, 20);
            expect(refresh.width, greaterThanOrEqualTo(36));
            final title = _in(_detail, '课堂考勤');
            final inset =
                tester.getTopLeft(title).dy - tester.getTopLeft(_cards.last).dy;
            expect(inset, 10);
            for (final (index, label) in ['2026-12-07', 'Lee'].indexed) {
              final card = _cards.at(index);
              final row = find.ancestor(
                of: _in(card, label),
                matching: find.byType(OrbitDetailRow),
              );
              expect(
                tester.getTopLeft(row).dy - tester.getTopLeft(card).dy,
                inset,
              );
              // The baseline-aligned 18dp icon can offset the text slightly.
              final top = tester.getTopLeft(_in(card, label)).dy;
              expect(inset, closeTo(top - tester.getTopLeft(card).dy, .5));
            }
            expect(refresh.center.dy, tester.getCenter(title).dy);
            expect(_refresh.hitTestable(), findsOneWidget);
            expect(_detailOpen, findsNothing);
            _expectActionGap(tester, _edit);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets('roll calls share one alphabetic line across fallback fonts', (
      tester,
    ) async {
      final f = _Fixture();
      f.client
        ..active = false
        ..history([
          WemustSignHistoryEntry(status: 'SIGNED', signTime: _time(15, 22)),
          WemustSignHistoryEntry(status: 'SIGNED', signTime: _time(18, 18)),
        ]);
      final theme = mixedFonts();
      await f.show(
        tester,
        Theme(
          data: theme,
          child: _sheet(_course.copyWith(endAt: _time(11, 20))),
        ),
        size: const Size(390, 850),
      );
      final status = expectCenteredLabel(tester, _in(_detail, '已签 2/2 次'));
      expect(
        status.height,
        expectCenteredLabel(tester, find.text('MATH101')).height,
      );
      expect(
        _baseline(tester, find.text('170 分钟')),
        closeTo(_baseline(tester, find.textContaining('08:30 – 11:20')), .5),
      );
      for (final (index, time) in ['15:22', '18:18'].indexed) {
        final row = _in(_detail, '第 ${index + 1} 次点名  已签到  $time');
        final text = tester.widget<Text>(row);
        expect(text.style?.textBaseline, TextBaseline.alphabetic);
        final spans = (text.textSpan! as TextSpan).children!;
        expect(spans, everyElement(isA<TextSpan>()));
        final status = spans.singleWhere((span) => span.toPlainText() == '已签到');
        expect(status.style?.fontWeight, FontWeight.w600);
        expect(spans.last.toPlainText().trim(), time);
        expect(spans.last.style?.color, theme.colorScheme.onSurfaceVariant);
        final paragraph = tester.renderObject<RenderParagraph>(row);
        final painter = TextPainter(
          text: paragraph.text,
          textDirection: paragraph.textDirection,
          textScaler: paragraph.textScaler,
          textHeightBehavior: paragraph.textHeightBehavior,
        )..layout(maxWidth: paragraph.constraints.maxWidth);
        final lines = painter.computeLineMetrics();
        painter.dispose();
        expect(lines, hasLength(1));
        expect(
          _baseline(tester, row) - tester.getTopLeft(row).dy,
          closeTo(lines.single.baseline, .5),
        );
      }
      expect(tester.takeException(), isNull);
    });
  });

  group('historical attendance', () {
    final later = _course.copyWith(
      id: 'later',
      startAt: _time(11, 0),
      endAt: _time(12, 30),
    );
    final nextWeek = _course.copyWith(
      id: 'other-week',
      date: _day.add(const Duration(days: 7)),
      startAt: _time(8, 30).add(const Duration(days: 7)),
      endAt: _time(10, 0).add(const Duration(days: 7)),
    );
    final menu = find.byKey(const Key('grid-more-actions'));
    testWidgets('campus notices are reachable without attendance or a login', (
      tester,
    ) async {
      final f = _Fixture();
      await f.show(tester, const GridPage(), signedIn: false);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('grid-campus-notices')));
      await tester.pumpAndSettle();
      expect(find.text('校园公告'), findsOneWidget);
      expect(find.text('请先在「导入课表」登录 WeMUST'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
    });
    final gridToggle = find.byKey(const Key('grid-show-attendance'));
    final history = find.byKey(const Key('wemust-check-history'));
    final progress = find.byKey(const Key('attendance-check-progress'));
    const importPage = Scaffold(
      body: SingleChildScrollView(child: WemustImportCard()),
    );

    final previous = _course.copyWith(
      id: 'previous',
      semester: '2602',
      date: DateTime(2026, 5, 4),
      startAt: DateTime(2026, 5, 4, 8, 30),
      endAt: DateTime(2026, 5, 4, 10),
    );

    testWidgets(
      'grid attendance switch hides and restores live status without checking or disabling monitoring',
      (tester) async {
        final f = _Fixture();
        await f.show(tester, const GridPage());
        final chip = find.byType(GridSessionChip);
        final activeColor = attendanceActiveStroke(
          Theme.of(tester.element(chip)).colorScheme,
        );
        Color border() {
          final material = tester.widget<Material>(
            find.descendant(of: chip, matching: find.byType(Material)).first,
          );
          return (material.shape! as RoundedRectangleBorder).side.color;
        }

        final reads = f.client.historyReads;
        expect(_banner, findsOneWidget);
        expect(_in(chip, '签到中'), findsOneWidget);
        expect(border(), activeColor);
        for (final show in [false, true]) {
          await _tap(tester, menu);
          await _tap(tester, find.text('检查考勤'));
          expect(_in(gridToggle, '在课表页显示签到'), findsOneWidget);
          expect(tester.widget<SwitchListTile>(gridToggle).value, !show);
          await _tap(tester, gridToggle);
          expect(tester.widget<SwitchListTile>(gridToggle).value, show);
          await _tap(tester, find.text('关闭'));
          expect(_banner, show ? findsOneWidget : findsNothing);
          expect(_in(chip, '签到中'), show ? findsOneWidget : findsNothing);
          expect(border() == activeColor, show);
          expect(f.state.isMonitoring, isTrue);
          expect(
            f.state.bySession[_course.id]?.kind,
            WemustAttendanceKind.active,
          );
          expect(f.state.batchProgress, isNull);
          expect(f.client.historyReads, reads);
          expect(
            (await SettingsService().loadScheduleDisplaySettings())
                .showGridAttendance,
            show,
          );
        }
      },
    );

    testWidgets(
      'hidden grid attendance still allows checks and viewing results in details',
      (tester) async {
        await SettingsService().saveScheduleDisplaySettings(
          const ScheduleDisplaySettings(showGridAttendance: false),
        );
        final f = _Fixture();
        f.client
          ..now = _day.add(const Duration(days: 10))
          ..active = false
          ..history([_signed, _unsigned]);
        await f.show(
          tester,
          const GridPage(),
          size: const Size(320, 700),
          scale: 1.6,
        );
        await _tap(tester, menu);
        await _tap(tester, find.text('检查考勤'));
        expect(tester.widget<SwitchListTile>(gridToggle).value, isFalse);
        await _tap(tester, find.text('检查本周已结束课程'));
        expect(f.state.batchProgress!.partialCount, 1);
        expect(find.byType(AttendancePill), findsNothing);
        await _tap(tester, find.byType(GridSessionChip));
        expect(_in(_detail, '未签满 1/2 次'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('grid visibility setting leaves Upcoming attendance visible', (
      tester,
    ) async {
      await SettingsService().saveScheduleDisplaySettings(
        const ScheduleDisplaySettings(showGridAttendance: false),
      );
      await _Fixture().show(tester, const UpcomingPage());
      expect(_banner, findsOneWidget);
      expect(
        _in(find.byKey(const Key('upcoming-session-math')), '签到中'),
        findsOneWidget,
      );
    });

    testWidgets(
      'automatic scope checks only this term until all terms is selected',
      (tester) async {
        final f = _Fixture();
        f.client
          ..now = DateTime(2026, 12, 12)
          ..active = false
          ..extra = previous
          ..history([_signed]);
        await f.show(
          tester,
          importPage,
          sessions: [
            previous,
            _course,
            nextWeek.copyWith(
              semester: '2702',
              startAt: DateTime(2027, 1, 26),
              date: DateTime(2027, 1, 26),
              endAt: DateTime(2027, 1, 26, 12),
            ),
          ],
          size: const Size(550, 1050),
        );
        expect(history, findsNothing);
        await _tap(tester, _onlineSettings);
        await _tap(tester, history);
        expect(gridToggle, findsNothing);
        expect(_in(find.byType(SimpleDialog), '2609'), findsOneWidget);
        await _tap(tester, find.text('检查当前学期已结束课程'));
        expect(f.state.batchProgress!.total, 1);
        expect(f.cache.rows.keys, ['math']);
        expect(f.client.historyReads, 1);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await _tap(tester, history);
        await _tap(tester, find.text('检查全部学期已结束课程'));
        expect(
          f.state.batchProgress!.scope,
          WemustAttendanceBatchScope.allTerms,
        );
        expect(f.state.batchProgress!.total, 2);
        expect(f.cache.rows.keys, unorderedEquals(['math', 'previous']));
        expect(f.client.historyReads, 3);
      },
    );

    testWidgets(
      'explicit term wins over settings, including renamed and source-only courses',
      (tester) async {
        await SettingsService().saveWemustSyncSettings(
          const WemustSyncSettings(selectedTerm: '2609'),
        );
        final f = _Fixture();
        final historical = previous.copyWith(
          semester: '',
          sourceFile: 'wemust:2602:owner',
        );
        f.client
          ..now = DateTime(2026, 12, 12)
          ..active = false
          ..extra = historical;
        await f.show(
          tester,
          importPage,
          sessions: [
            _course.copyWith(
              semester: 'Autumn',
              sourceFile: 'wemust:2609:owner',
            ),
            historical,
          ],
        );
        await _tap(tester, _onlineSettings);
        final run = f.monitor.runBatchCheck(
          scope: WemustAttendanceBatchScope.term,
          termCode: ' 2602 ',
        );
        await tester.pumpAndSettle();
        expect((await run)!.total, 1);
        expect(f.cache.rows.keys, ['previous']);
        final selected = f.monitor.runBatchCheck(
          scope: WemustAttendanceBatchScope.term,
          termCode: ' ',
        );
        await tester.pumpAndSettle();
        expect((await selected)!.total, 1);
        expect(f.cache.rows.keys, unorderedEquals(['previous', 'math']));
      },
    );

    testWidgets('stale available terms cannot authorize a history scan', (
      tester,
    ) async {
      await SettingsService().saveWemustSyncSettings(
        const WemustSyncSettings(availableTerms: ['2509', '2602']),
      );
      final f = _Fixture();
      f.client
        ..now = DateTime(2026, 12, 12)
        ..active = false;
      await f.show(tester, const GridPage(), sessions: [previous]);
      await _tap(tester, menu);
      await _tap(tester, find.text('检查考勤'));
      await _tap(tester, find.text('检查当前学期已结束课程'));
      expect(find.text('当前学期没有已结束的课程'), findsOneWidget);
      expect(f.client.mappingReads, 0);
      expect(f.client.historyReads, 0);
    });

    testWidgets(
      'background and strong options expand, persist and update the Android monitor',
      (tester) async {
        final calls = <MethodCall>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          WemustCheckInAlerts.android,
          (call) async {
            calls.add(call);
            return null;
          },
        );
        final f = _Fixture();
        f.client.active = false;
        await f.show(
          tester,
          importPage,
          size: const Size(600, 1280),
          sessions: [
            _course,
            _course.copyWith(id: 'exam', kind: SessionKind.exam),
          ],
        );
        await _tap(tester, _onlineSettings);
        final background = find.byKey(const Key('wemust-background-checkin'));
        final first = find.byKey(const Key('wemust-strong-first'));
        final later = find.byKey(const Key('wemust-strong-later'));
        bool value(Finder finder) =>
            tester.widget<SwitchListTile>(finder).value;
        Map<dynamic, dynamic> configuration() =>
            calls.lastWhere((c) => c.method == 'configure').arguments
                as Map<dynamic, dynamic>;
        expect(value(background), isTrue);
        expect(value(first), isFalse);
        expect(value(later), isFalse);
        expect(configuration()['windows'], [
          {
            'start': _course.startAt.millisecondsSinceEpoch,
            'end': _course.endAt.millisecondsSinceEpoch,
          },
        ]);
        expect(configuration()['token'], 'fixture');
        expect(configuration().keys, isNot(contains('studentNo')));
        expect(configuration().keys, isNot(contains('password')));
        await _tap(tester, first);
        expect(configuration()['strongAlertFirstCheckIn'], isTrue);
        expect(configuration()['strongAlertSubsequentCheckIn'], isFalse);
        await _tap(tester, later);
        expect(configuration()['strongAlertSubsequentCheckIn'], isTrue);
        await _tap(tester, background);
        expect(first, findsNothing);
        expect(later, findsNothing);
        expect(calls.last.method, 'disable');
        final saved = await SettingsService().loadWemustSyncSettings();
        expect(saved.backgroundCheckInAlertEnabled, isFalse);
        expect(saved.strongAlertFirstCheckIn, isTrue);
        expect(saved.strongAlertSubsequentCheckIn, isTrue);
        await _tap(tester, background);
        expect(value(first), isTrue);
        expect(value(later), isTrue);
        await _tap(tester, _toggle);
        expect(background.hitTestable(), findsNothing);
        expect(calls.last.method, 'disable');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'offline startup immediately shows cached signed and missed badges for the displayed week',
      (tester) async {
        final f = _Fixture();
        f.client
          ..failGlobal = true
          ..now = _day.add(const Duration(days: 10));
        for (final course in [_course, later]) {
          f.cache.rows[course.id] = resolveWemustAttendance(
            nowMillis: _time(13, 0).millisecondsSinceEpoch,
            summary: WemustLessonAttendanceSummary(
              lessonId: course == _course ? 7 : 8,
              entries: [course == _course ? _signed : _unsigned],
            ),
          );
        }
        await f.show(tester, const GridPage(), sessions: [_course, later]);
        expect(f.cache.loads, ['fixture']);
        expect(_in(find.byKey(const ValueKey('math')), '已签'), findsOneWidget);
        expect(_in(find.byKey(const ValueKey('later')), '未签'), findsOneWidget);
        expect(f.client.historyReads, 0);
        expect(f.client.mappingReads, 0);
      },
    );

    testWidgets(
      'grid menu checks the displayed week, shows progress, cancels and saves only the finished lesson',
      (tester) async {
        final f = _Fixture();
        final gate = Completer<void>();
        f.client
          ..now = _day.add(const Duration(days: 10))
          ..active = false
          ..extra = later
          ..extraHistoryGate = gate
          ..history([_signed]);
        await f.show(
          tester,
          const GridPage(),
          sessions: [_course, later, nextWeek],
        );
        await _tap(tester, menu);
        await _tap(tester, find.text('检查考勤'));
        expect(find.text('检查当前学期已结束课程'), findsOneWidget);
        expect(find.text('检查全部学期已结束课程'), findsOneWidget);
        expect(_in(find.byType(SimpleDialog), '2609'), findsOneWidget);
        await _tap(tester, find.text('检查本周已结束课程'));
        expect(_in(progress, '正在检查考勤 1/2'), findsOneWidget);
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.descendant(
                  of: progress,
                  matching: find.byType(LinearProgressIndicator),
                ),
              )
              .value,
          0.5,
        );
        expect(_in(find.byKey(const ValueKey('math')), '已签'), findsOneWidget);
        expect(f.client.lessonReads, 0);
        await _tap(tester, find.byKey(const Key('attendance-check-cancel')));
        expect(progress, findsNothing);
        expect(find.text('已取消，已保存 1 节课的结果'), findsOneWidget);
        expect(f.state.batchProgress!.cancelled, isTrue);
        expect(f.cache.rows.keys, ['math']);
        gate.complete();
        await tester.pumpAndSettle();
        expect(f.state.bySession.keys, ['math']);
        expect(f.cache.rows.keys, ['math']);
      },
    );

    testWidgets(
      'import card uses selected term, shares progress and clears saved history on confirmation',
      (tester) async {
        await SettingsService().saveWemustSyncSettings(
          const WemustSyncSettings(selectedTerm: '2609'),
        );
        final f = _Fixture();
        final gate = Completer<void>();
        f.client
          ..now = _day.add(const Duration(days: 10))
          ..active = false
          ..extra = nextWeek
          ..extraHistoryGate = gate
          ..history([_signed, _unsigned]);
        await f.show(
          tester,
          importPage,
          sessions: [
            _course,
            later.copyWith(semester: '2602'),
            nextWeek,
          ],
          size: const Size(550, 1050),
        );
        await _tap(tester, _onlineSettings);
        await _tap(tester, history);
        expect(find.text('检查本周已结束课程'), findsOneWidget);
        expect(find.text('检查全部学期已结束课程'), findsOneWidget);
        await _tap(tester, find.text('检查当前学期已结束课程'));
        expect(_in(progress, '正在检查考勤 1/2'), findsOneWidget);
        expect(f.state.batchProgress!.scope, WemustAttendanceBatchScope.term);
        gate.complete();
        await tester.pumpAndSettle();
        expect(progress, findsNothing);
        expect(find.text('检查完成，已签 0 节，未签满 1 节，未签 1 节，无考勤 0 节'), findsOneWidget);
        expect(f.cache.rows.keys, unorderedEquals(['math', 'other-week']));
        expect(f.cache.writes, 1);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await _tap(tester, find.byTooltip('清除考勤缓存'));
        expect(f.cache.rows, isNotEmpty);
        await _tap(tester, find.text('清除'));
        expect(f.cache.rows, isEmpty);
        expect(f.state.bySession, isEmpty);
        expect(find.text('已清除考勤缓存'), findsOneWidget);
      },
    );

    testWidgets(
      'no finished classes gives feedback without fetching a timetable',
      (tester) async {
        final f = _Fixture();
        f.client
          ..active = false
          ..now = _time(7, 0);
        await f.show(tester, const GridPage());
        await _tap(tester, menu);
        await _tap(tester, find.text('检查考勤'));
        await _tap(tester, find.text('检查本周已结束课程'));
        expect(find.text('所选范围内没有已结束的课程'), findsOneWidget);
        expect(f.client.mappingReads, 0);
        expect(f.client.historyReads, 0);
      },
    );

    for (final signedIn in [true, false]) {
      testWidgets(
        'no grid menu action or hydration with signedIn=$signedIn and monitoring unavailable',
        (tester) async {
          if (signedIn) {
            await SettingsService().saveWemustSyncSettings(
              const WemustSyncSettings(attendanceMonitoringEnabled: false),
            );
          }
          final f = _Fixture();
          await f.show(tester, const GridPage(), signedIn: signedIn);
          await _tap(tester, menu);
          expect(find.text('检查考勤'), findsNothing);
          expect(f.cache.loads, isEmpty);
        },
      );
    }
  });

  testWidgets(
    'grid banner uses the server clock, opens only the official app and reports missing app',
    (tester) async {
      final f = _Fixture()..launchResult = 'notInstalled';
      f.client.history([_signed]);
      await f.show(tester, const GridPage());
      expect(_banner, findsOneWidget);
      expect(_in(_banner, _course.courseName), findsOneWidget);
      expect(_bannerTiming, findsOneWidget);
      final countdown = _in(_banner, '剩余 04:32');
      expect(
        _baseline(tester, countdown),
        closeTo(_baseline(tester, _bannerTiming), .5),
      );
      expect(_in(_banner, '已签 1 次'), findsOneWidget);
      expect(_in(_banner, '新签到进行中'), findsOneWidget);
      expect(_in(_banner, '剩余 04:32'), findsOneWidget);
      expect(
        tester.getBottomLeft(find.byKey(const Key('grid-date-toolbar'))).dy,
        lessThan(tester.getTopLeft(_banner).dy),
      );
      expect(
        tester.getBottomLeft(_banner).dy,
        lessThan(
          tester.getTopLeft(find.byKey(const Key('schedule-date-header'))).dy,
        ),
      );
      await f.tick(tester, const Duration(seconds: 2));
      expect(_in(_banner, '剩余 04:30'), findsOneWidget);
      await _tap(tester, _open);
      f.expectLaunch();
      expect(find.text('尚未安装 WeMust。'), findsOneWidget);
      expect(find.byType(SessionDetailSheet), findsNothing);
    },
  );

  testWidgets(
    'banner opens the mapped sheet once and uses the live cache beyond the usual 30 minutes',
    (tester) async {
      final f = _Fixture();
      f.client.history([_signed]);
      await f.show(tester, const GridPage());
      await _tap(tester, _in(_banner, _course.courseName));
      expect(find.byType(SessionDetailSheet), findsOneWidget);
      expect(_in(_detail, '新签到进行中'), findsOneWidget);
      expect(_in(_detail, '已签 1 次'), findsOneWidget);
      expect(_in(_detail, '剩余 04:32'), findsOneWidget);
      expect(
        find.descendant(
          of: _detail,
          matching: find.textContaining('09:05 – 09:20'),
        ),
        findsOneWidget,
      );
      expect(f.client.historyReads, 1);
      expect(f.client.lessonReads, 0);
      expect(f.calls, isEmpty);
      expect(_in(_detailOpen, '去 WeMust 签到'), findsOneWidget);
      _expectActionGap(tester, _detailOpen);
      await _tap(tester, _detailOpen);
      f.expectLaunch();
    },
  );

  testWidgets(
    'unmatched roll call stays actionable and cannot open an unrelated sheet',
    (tester) async {
      final f = _Fixture()..launchResult = 'failed';
      await f.show(tester, const GridPage(), sessions: []);
      expect(_in(_banner, '签到进行中'), findsOneWidget);
      await _tap(tester, _bannerTiming);
      expect(find.byType(SessionDetailSheet), findsNothing);
      await _tap(tester, _open);
      f.expectLaunch();
      expect(find.text('无法打开 WeMust，请手动打开。'), findsOneWidget);
    },
  );

  testWidgets(
    'refresh on the banner checks the mapping and handles offline errors',
    (tester) async {
      final f = _Fixture();
      await f.show(tester, const GridPage());
      final button = find.byKey(const Key('wemust-banner-refresh'));
      await _tap(tester, button);
      expect(f.client.globalReads, 2);
      expect(f.client.mappingReads, 2);
      f.client.failGlobal = true;
      await _tap(tester, button);
      expect(find.text('无法刷新考勤，请重试。'), findsOneWidget);
      expect(_banner, findsOneWidget);
    },
  );

  for (final grid in [true, false]) {
    testWidgets(
      '${grid ? 'Grid' : 'Upcoming'} renders only the relevant attendance badge and reacts to status changes',
      (tester) async {
        final f = _Fixture();
        await f.show(tester, grid ? const GridPage() : const UpcomingPage());
        final card = grid
            ? find.byType(GridSessionChip)
            : find.byKey(const Key('upcoming-session-math'));
        final pill = find.descendant(
          of: card,
          matching: find.byType(AttendancePill),
        );
        expect(_in(card, '签到中'), findsOneWidget);
        expect(
          tester.widget<AttendancePill>(pill).kind,
          WemustAttendanceKind.active,
        );
        if (grid) {
          final material = tester.widget<Material>(
            find.descendant(of: card, matching: find.byType(Material)).first,
          );
          expect(
            (material.shape! as RoundedRectangleBorder).side.color,
            attendanceActiveStroke(Theme.of(tester.element(card)).colorScheme),
          );
        }
        f.client.active = false;
        Future<void> update(List<WemustSignHistoryEntry> entries) async {
          f.client.history(entries);
          await f.monitor.refreshSession(_course, force: true);
          await tester.pumpAndSettle();
        }

        await update([_signed]);
        expect(_banner, findsNothing);
        expect(_in(card, '已签'), findsOneWidget);
        await update([_signed, _unsigned]);
        expect(_in(card, '1/2'), findsOneWidget);
        expect(
          tester.widget<AttendancePill>(pill).kind,
          WemustAttendanceKind.partial,
        );
        await update([_unsigned]);
        expect(_in(card, '未签'), findsOneWidget);
        expect(
          tester.widget<AttendancePill>(pill).kind,
          WemustAttendanceKind.missed,
        );
        await update([]);
        expect(pill, findsNothing);
        expect(_in(card, '无考勤'), findsNothing);
      },
    );

    testWidgets(
      '${grid ? 'Grid' : 'Upcoming'} only rebuilds the card whose visible badge changed',
      (tester) async {
        final f = _Fixture();
        f.client.active = false;
        final later = _course.copyWith(
          id: 'later',
          startAt: _time(11, 0),
          endAt: _time(12, 30),
        );
        await f.show(
          tester,
          grid ? const GridPage() : const UpcomingPage(),
          sessions: [_course, later],
        );
        final prefix = grid ? '' : 'upcoming-session-';
        final target = ValueKey('${prefix}math');
        final other = ValueKey('${prefix}later');
        expect(find.byKey(other), findsOneWidget);
        final builds = <Key?>[];
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          final key = element.widget.key;
          if (key == target || key == other) builds.add(key);
        };
        try {
          f.client.history([_signed]);
          await f.monitor.refreshSession(_course, force: true);
          await tester.pumpAndSettle();
          expect(builds, [target]);
          builds.clear();
          await f.monitor.refreshSession(_course, force: true);
          await tester.pumpAndSettle();
          expect(builds, isEmpty);
        } finally {
          debugOnRebuildDirtyWidget = previous;
        }
      },
    );

    testWidgets(
      '${grid ? 'Grid' : 'Upcoming'} keeps per-second updates inside the countdown and disposes timers',
      (tester) async {
        final f = _Fixture();
        await f.show(tester, grid ? const GridPage() : const UpcomingPage());
        final builds = <Widget>[];
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          final widget = element.widget;
          if (widget is GridPage ||
              widget is WeekGridView ||
              widget is GridSessionChip ||
              widget is UpcomingPage ||
              widget.key == const Key('upcoming-session-math') ||
              widget is WemustActiveCheckInBanner ||
              widget is WemustAttendanceCountdown) {
            builds.add(widget);
          }
        };
        try {
          for (final seconds in [31, 30, 29]) {
            await f.tick(tester, const Duration(seconds: 1));
            expect(_in(_banner, '剩余 04:$seconds'), findsOneWidget);
          }
          expect(builds, hasLength(3));
          expect(builds, everyElement(isA<WemustAttendanceCountdown>()));
        } finally {
          debugOnRebuildDirtyWidget = previous;
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        // The test binding also checks the fake clock for pending timers.
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('compact grid uses an accessible dot at 320dp with large type', (
    tester,
  ) async {
    final f = _Fixture();
    await f.show(
      tester,
      const GridPage(),
      size: const Size(320, 700),
      locale: _hant,
      scale: 1.6,
      reduceMotion: true,
      dark: true,
    );
    final grid = find.byType(GridSessionChip);
    expect(tester.widget<GridSessionChip>(grid).compact, isTrue);
    final dot = find.descendant(of: grid, matching: find.byIcon(Icons.circle));
    expect(tester.widget<Icon>(dot).semanticLabel, '簽到中');
    expect(_in(grid, '簽到中'), findsNothing);
    expect(_in(_banner, '剩餘 04:32'), findsOneWidget);
    expect(_in(_open, '去 WeMust 簽到'), findsOneWidget);
    f.client
      ..active = false
      ..history([_signed, _unsigned]);
    await f.monitor.refreshSession(_course, force: true);
    await tester.pumpAndSettle();
    final fraction = _in(grid, '1/2');
    expect(tester.widget<Text>(fraction).semanticsLabel, '未簽滿 1/2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('icon-only partial badge retains its localized fraction', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AttendancePill.badge(lookupAppLocalizations(_hant), (
          kind: WemustAttendanceKind.partial,
          fraction: '1/2',
        ), iconOnly: true),
      ),
    );
    final partial = find.byIcon(Icons.timelapse_rounded);
    expect(tester.widget<Icon>(partial).semanticLabel, '未簽滿 1/2');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a partial meeting is recognized on first load without opening details',
    (tester) async {
      final f = _Fixture();
      f.client
        ..active = false
        ..history([_signed, _unsigned]);
      final exam = _course.copyWith(
        id: 'exam',
        kind: SessionKind.exam,
        startAt: _time(8, 0),
        endAt: _time(8, 29),
      );
      await f.show(tester, const GridPage(), sessions: [exam, _course]);
      expect(_banner, findsNothing);
      expect(_in(find.byKey(const ValueKey('math')), '1/2'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('exam')),
          matching: find.byType(AttendancePill),
        ),
        findsNothing,
      );
      expect(f.state.bySession.keys, ['math']);
      expect(f.client.lessonReads, 1);
    },
  );

  testWidgets(
    'Windows banner and detail show the phone hint, timing and history without a launch button',
    (tester) async {
      final f = _Fixture();
      f.client.history([_signed]);
      await f.show(
        tester,
        const UpcomingPage(),
        android: false,
        locale: const Locale('en'),
      );
      const hint = 'Check in using WeMUST on your phone.';
      expect(_in(_banner, hint), findsOneWidget);
      expect(_in(_banner, '04:32 left'), findsOneWidget);
      expect(_in(_banner, 'New check-in open'), findsOneWidget);
      expect(_in(_banner, '1 check-in'), findsOneWidget);
      expect(_open, findsNothing);
      await _tap(tester, _in(_banner, _course.courseName));
      expect(_in(find.byType(SessionDetailSheet), hint), findsOneWidget);
      expect(_in(_detail, 'Roll call 1  Checked in  08:42'), findsOneWidget);
      expect(_in(_detail, '04:32 left'), findsOneWidget);
      expect(_detailOpen, findsNothing);
      expect(f.calls, isEmpty);
    },
  );

  testWidgets(
    'detail auto-loads all calls and shows make-up, notes, teacher and Zoom times',
    (tester) async {
      final f = _Fixture();
      f.client.active = false;
      f.client.summary = WemustLessonAttendanceSummary(
        lessonId: 7,
        entries: [
          _signed,
          _unsigned,
          WemustSignHistoryEntry(
            status: 'RESIGN',
            resignTime: _time(9, 3),
            remark: '补签说明',
          ),
        ],
        teacherResign: true,
        zoomLoginTime: _time(8, 32),
        zoomLogoutTime: _time(9, 7),
      );
      await f.show(
        tester,
        _sheet(),
        android: false,
        size: const Size(320, 700),
        scale: 1.6,
      );
      expect(f.client.lessonReads, 1);
      expect(f.client.historyReads, 1);
      for (final label in [
        '课堂考勤',
        '已签 2/3 次',
        '最近签到 09:03',
        '第 1 次点名  已签到  08:42',
        '第 2 次点名  未签到',
        '第 3 次点名  已补签  09:03',
        '补签说明',
        '教师已补签',
        'Zoom 登录 08:32',
        'Zoom 登出 09:07',
      ]) {
        expect(_in(_detail, label), findsOneWidget, reason: label);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'manual refresh bypasses TTL, disables while loading and updates all detail statuses',
    (tester) async {
      final f = _Fixture();
      f.client.active = false;
      await f.show(tester, _sheet());
      Finder header(String label) => find.descendant(
        of: _detail,
        matching: find.widgetWithText(AttendancePill, label),
      );
      expect(header('无考勤'), findsOneWidget);
      expect(_detailOpen, findsNothing);
      f.client.history([_unsigned, _unsigned]);
      final gate = f.client.gate = Completer<void>();
      final refreshSize = tester.getSize(_refresh);
      await tester.tap(_refresh);
      await tester.pump();
      expect(tester.getSize(_refresh), refreshSize);
      expect(
        find.descendant(
          of: _refresh,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<IconButton>(
              find.descendant(of: _refresh, matching: find.byType(IconButton)),
            )
            .onPressed,
        isNull,
      );
      gate.complete();
      await tester.pumpAndSettle();
      expect(header('未签到'), findsOneWidget);
      expect(_in(_detail, '已点名 2 次，暂无签到记录'), findsOneWidget);
      f.client.history([_signed]);
      await _tap(tester, _refresh);
      expect(header('已签到'), findsOneWidget);
      f.client.history([
        WemustSignHistoryEntry(status: 'RESIGN', resignTime: _time(9, 1)),
      ]);
      await _tap(tester, _refresh);
      expect(header('已补签'), findsOneWidget);
      f.client.summary = const WemustLessonAttendanceSummary(
        lessonId: 7,
        teacherResign: true,
      );
      await _tap(tester, _refresh);
      expect(header('教师已补签'), findsOneWidget);
      f.client.summary = WemustLessonAttendanceSummary(
        lessonId: 7,
        zoomLoginTime: _time(9, 2),
      );
      await _tap(tester, _refresh);
      expect(header('Zoom 已签'), findsOneWidget);
      expect(_in(_detail, 'Zoom 登录 09:02'), findsOneWidget);
      expect(f.client.lessonReads, 6);
      f.client.active = true;
      await _tap(tester, _refresh);
      expect(header('新签到进行中'), findsOneWidget);
      expect(_detailOpen, findsOneWidget);
    },
  );

  testWidgets(
    'a failed read is not no attendance and retry clears only the affected error',
    (tester) async {
      final f = _Fixture();
      f.client
        ..active = false
        ..failLesson = true;
      await f.show(tester, _sheet());
      expect(_in(_detail, '无法刷新考勤，请重试。'), findsOneWidget);
      expect(_in(_detail, '无考勤'), findsNothing);
      f.client
        ..failLesson = false
        ..history([_signed]);
      await _tap(tester, _refresh);
      expect(_in(_detail, '无法刷新考勤，请重试。'), findsNothing);
      expect(_in(_detail, '最近签到 08:42'), findsOneWidget);
      f.client.failLesson = true;
      await _tap(tester, _refresh);
      expect(_in(_detail, '无法刷新考勤，请重试。'), findsOneWidget);
      expect(_in(_detail, '最近签到 08:42'), findsOneWidget);
    },
  );

  testWidgets(
    'the account switch stops polling, clears visible data and persists across reads',
    (tester) async {
      final f = _Fixture();
      await f.show(
        tester,
        const Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [WemustActiveCheckInBanner(), WemustImportCard()],
            ),
          ),
        ),
        size: const Size(550, 900),
      );
      expect(_banner, findsOneWidget);
      expect(f.state.isMonitoring, isTrue);
      expect(_toggle, findsNothing);
      await _tap(tester, _onlineSettings);
      expect(_in(_toggle, '课堂考勤监测'), findsOneWidget);
      await _tap(tester, _toggle);
      expect(tester.widget<SwitchListTile>(_toggle).value, isFalse);
      expect(
        (await SettingsService().loadWemustSyncSettings())
            .attendanceMonitoringEnabled,
        isFalse,
      );
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.textContaining('考勤监测已关闭'), findsOneWidget);
      expect(_banner, findsNothing);
      expect(f.state.isMonitoring, isFalse);
      expect(f.state.bySession, isEmpty);
      final before = f.client.globalReads;
      await f.tick(tester, const Duration(minutes: 6));
      expect(f.client.globalReads, before);
      f.client.end = _time(9, 30);
      await _tap(tester, _onlineSettings);
      await _tap(tester, _toggle);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.textContaining('考勤监测已开启'), findsOneWidget);
      expect(f.state.isMonitoring, isTrue);
      expect(f.client.globalReads, before + 1);
      expect(_banner, findsOneWidget);
    },
  );

  for (final mode in ['signed out', 'disabled', 'exam']) {
    testWidgets('$mode hides the detail card and never reads lesson history', (
      tester,
    ) async {
      final f = _Fixture();
      if (mode == 'disabled') {
        await SettingsService().saveWemustSyncSettings(
          const WemustSyncSettings(attendanceMonitoringEnabled: false),
        );
      }
      final session = mode == 'exam'
          ? _course.copyWith(kind: SessionKind.exam)
          : _course;
      await f.show(tester, _sheet(session), signedIn: mode != 'signed out');
      expect(_detail, findsNothing);
      expect(_detailOpen, findsNothing);
      _expectActionGap(tester, _edit);
      expect(f.client.lessonReads, 0);
      expect(f.client.historyReads, 0);
    });
  }

  for (final action in [
    UpcomingPullRefreshAction.refreshOnly,
    UpcomingPullRefreshAction.refreshAndSync,
  ]) {
    testWidgets('Upcoming $action includes a lightweight attendance refresh', (
      tester,
    ) async {
      await SettingsService().saveScheduleDisplaySettings(
        ScheduleDisplaySettings(upcomingPullRefreshAction: action),
      );
      final f = _Fixture();
      f.client.active = false;
      await f.show(tester, const UpcomingPage(), size: const Size(390, 750));
      expect(_banner, findsNothing);
      f.client.active = true;
      await tester.drag(find.byType(RefreshIndicator), const Offset(0, 220));
      await tester.pumpAndSettle();
      expect(f.client.globalReads, 2);
      expect(f.client.mappingReads, 1);
      expect(_banner, findsOneWidget);
      expect(
        f.sync.moodleCalls,
        action == UpcomingPullRefreshAction.refreshAndSync ? 1 : 0,
      );
    });
  }

  testWidgets('an early close cannot leave a stale action when history fails', (
    tester,
  ) async {
    final f = _Fixture();
    f.client.history([_signed]);
    await f.show(tester, const GridPage());
    await _tap(tester, _in(_banner, _course.courseName));
    expect(_detailOpen, findsOneWidget);
    f.client
      ..active = false
      ..failLesson = true;
    await f.monitor.refreshGlobal();
    await tester.pumpAndSettle();
    expect(_banner, findsNothing);
    expect(_detailOpen, findsNothing);
    expect(_in(_detail, '最近签到 08:42'), findsOneWidget);
    expect(_in(_detail, '无法刷新考勤，请重试。'), findsOneWidget);
  });

  testWidgets(
    'the calibrated deadline removes the call and keeps prior history even offline',
    (tester) async {
      final f = _Fixture();
      f.client
        ..end = _time(9, 15, 30)
        ..history([_signed]);
      await f.show(tester, const GridPage(), reduceMotion: true);
      expect(_in(_banner, '剩余 00:02'), findsOneWidget);
      f.client.failLesson = true;
      await f.tick(tester, const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(_banner, findsNothing);
      expect(_in(find.byType(GridSessionChip), '已签'), findsOneWidget);
      expect(f.client.globalReads, 1);
      expect(f.client.lessonReads, 1);
    },
  );
}
