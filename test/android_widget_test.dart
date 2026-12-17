import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/features/settings/android_widget_settings_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/android_widget_settings.dart';
import 'package:orbit/models/android_widget_text.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/providers/widget_providers.dart';
import 'package:orbit/services/android_widget_service.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingAndroidWidgetService extends AndroidWidgetService {
  _RecordingAndroidWidgetService() : super(isAndroidOverride: true);

  AndroidWidgetStatus status = const AndroidWidgetStatus(
    supported: true,
    canPin: true,
    nextClassCount: 1,
    todayScheduleCount: 0,
  );
  bool acceptsPin = true;
  int refreshCalls = 0;
  int appInfoCalls = 0;
  final pinCalls = <(AndroidWidgetKind, String?)>[];
  (AndroidWidgetKind, String?)? confirmation;

  @override
  Future<AndroidWidgetStatus> getStatus({
    AndroidWidgetKind? kind,
    String? requestId,
  }) async => AndroidWidgetStatus(
    supported: status.supported,
    canPin: status.canPin,
    nextClassCount: status.nextClassCount,
    todayScheduleCount: status.todayScheduleCount,
    pinConfirmed: confirmation != null && confirmation == (kind, requestId),
  );

  @override
  Future<bool> requestPin(AndroidWidgetKind kind, {String? requestId}) async {
    pinCalls.add((kind, requestId));
    return acceptsPin;
  }

  @override
  Future<bool> openAppDetails() async {
    appInfoCalls++;
    return true;
  }

  @override
  Future<void> refreshWidgets() async {
    refreshCalls++;
  }
}

Future<void> _openWidgetSettings(
  WidgetTester tester,
  _RecordingAndroidWidgetService service, {
  bool compact = false,
}) async {
  if (compact) {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [androidWidgetServiceProvider.overrideWithValue(service)],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: compact
            ? (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(1.6)),
                child: child!,
              )
            : null,
        home: const AndroidWidgetSettingsPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _pinButton(AndroidWidgetKind kind) => find.descendant(
  of: find.byKey(
    Key(switch (kind) {
      AndroidWidgetKind.nextClass => 'pin-next-class-widget',
      AndroidWidgetKind.todaySchedule => 'pin-today-schedule-widget',
    }),
  ),
  matching: find.byType(FilledButton),
);

Future<void> _reveal(
  WidgetTester tester,
  Finder finder, {
  double delta = 160,
}) async {
  await tester.scrollUntilVisible(finder, delta);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  expect(finder.hitTestable(), findsOneWidget);
}

Future<void> _tapPin(WidgetTester tester, AndroidWidgetKind kind) async {
  final button = _pinButton(kind);
  await _reveal(tester, button);
  await tester.tap(button);
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'AndroidWidgetSettings normalizes bounds, defaults, and JSON round-trip',
    () {
      const defaults = AndroidWidgetSettings();
      expect(defaults.showDeadlines, isTrue);
      expect(defaults.deadlineLookaheadDays, 3);
      expect(defaults.backgroundOpacity, 92);

      final normalized = AndroidWidgetSettings.fromJson({
        'showDeadlines': false,
        'deadlineLookaheadDays': 5,
        'backgroundOpacity': 10,
      });
      expect(normalized.showDeadlines, isFalse);
      expect(normalized.deadlineLookaheadDays, 3);
      expect(normalized.backgroundOpacity, AndroidWidgetSettings.minOpacity);

      final roundTrip = AndroidWidgetSettings.fromJson(
        defaults
            .copyWith(
              showDeadlines: false,
              deadlineLookaheadDays: 7,
              backgroundOpacity: 120,
            )
            .toJson(),
      );
      expect(roundTrip.showDeadlines, isFalse);
      expect(roundTrip.deadlineLookaheadDays, 7);
      expect(roundTrip.backgroundOpacity, AndroidWidgetSettings.maxOpacity);
    },
  );

  test(
    'buildAndroidWidgetSyncPayload maps palettes, course overrides, and locale',
    () {
      final session = CourseSession(
        id: '2026-11-27|CS101|A|09:00',
        classType: 'Lecture',
        room: 'A204',
        date: DateTime(2026, 11, 27),
        weekday: 5,
        courseName: 'Algorithms',
        courseCode: 'CS101',
        section: 'A',
        startAt: DateTime(2026, 11, 27, 9, 0),
        endAt: DateTime(2026, 11, 27, 10, 30),
        teachers: const ['Dr. Lin'],
        faculty: 'FIE',
        semester: '2026',
      );
      const customOverride = Color(0xFFE91E63);
      final payload = buildAndroidWidgetSyncPayload(
        databasePath: '/data/user/0/com.must.orbit.orbit/files/orbit.db',
        locale: const Locale.fromSubtags(
          languageCode: 'zh',
          scriptCode: 'Hans',
        ),
        themeMode: ThemeMode.dark,
        themeStyle: AppThemeStyle.colorful,
        seedColor: kDefaultThemeColor,
        colorScheme: AppColorScheme.original,
        multicolor: const MulticolorSettings(),
        widgetSettings: const AndroidWidgetSettings(
          showDeadlines: false,
          deadlineLookaheadDays: 7,
          backgroundOpacity: 80,
        ),
        sessions: [
          session,
          session.copyWith(
            id: 'wemust_exam:42',
            kind: SessionKind.exam,
            linkedCourseKey: 'code:cs101|section:a',
          ),
        ],
        courseColorOverrides: {'CS101': customOverride},
        automaticColorIds: const {},
      );

      expect(payload['databasePath'], contains('orbit.db'));
      expect(payload['localeTag'], 'zh_Hans');
      expect(payload['themeMode'], 'dark');
      expect(payload['themeStyle'], 'colorful');
      expect(payload['backgroundOpacity'], 80);
      expect(payload['showDeadlines'], isFalse);
      expect(payload['deadlineLookaheadDays'], 7);
      for (final (key, theme) in [
        ('paletteLight', AppTheme.light(style: AppThemeStyle.colorful)),
        ('paletteDark', AppTheme.dark(style: AppThemeStyle.colorful)),
      ]) {
        final palette = payload[key] as Map<String, int>;
        final colors = theme.colorScheme;
        final dark = colors.brightness == Brightness.dark;
        expect(palette['surface'], colors.surface.toARGB32());
        expect(palette['primaryContainer'], colors.primaryContainer.toARGB32());
        expect(
          palette['surfaceContainerHighest'],
          colors.surfaceContainerHighest.toARGB32(),
        );
        expect(palette['tertiary'], colors.tertiary.toARGB32());
        expect(
          palette['tertiaryContainer'],
          colors.tertiaryContainer.toARGB32(),
        );
        expect(
          palette['onTertiaryContainer'],
          colors.onTertiaryContainer.toARGB32(),
        );
        expect(palette['amber'], dark ? 0xFFF5C34F : 0xFFB77900);
        expect(palette['amberContainer'], dark ? 0xFF423308 : 0xFFFFF3CC);
        expect(palette['onAmberContainer'], dark ? 0xFFF5CF6B : 0xFF7A5300);
      }
      expect(
        (payload['courseColorsLight'] as Map<String, int>)['CS101'],
        customOverride.toARGB32(),
      );
      expect(
        (payload['courseColorsDark']
            as Map<String, int>)['code:cs101|section:a'],
        customOverride.toARGB32(),
      );
      expect(
        (payload['courseColorsDark']
            as Map<String, int>)['exam|wemust_exam:42'],
        customOverride.toARGB32(),
      );
    },
  );

  test('AndroidWidgetService forwards methods over MethodChannel', () async {
    const channel = MethodChannel('orbit_widget_test_channel');
    final recorded = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          recorded.add(call);
          if (call.method == 'widgetStatus') {
            final arguments = call.arguments as Map<Object?, Object?>?;
            return {
              'canPin': true,
              'nextClassCount': 2,
              'todayScheduleCount': 1,
              'pinConfirmed': arguments?['requestId'] == 'pin-id',
            };
          }
          if (call.method == 'requestPinWidget' ||
              call.method == 'openAppDetails') {
            return true;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final service = AndroidWidgetService(
      channel: channel,
      isAndroidOverride: true,
    );
    await service.syncConfig({'themeMode': 'light'});
    await service.refreshWidgets();
    final status = await service.getStatus();
    final accepted = await service.requestPin(
      AndroidWidgetKind.todaySchedule,
      requestId: 'pin-id',
    );
    final confirmed = await service.getStatus(
      kind: AndroidWidgetKind.todaySchedule,
      requestId: 'pin-id',
    );
    final opened = await service.openAppDetails();

    expect(recorded.map((c) => c.method), [
      'syncConfig',
      'refreshWidgets',
      'widgetStatus',
      'requestPinWidget',
      'widgetStatus',
      'openAppDetails',
    ]);
    expect(status.canPin, isTrue);
    expect(status.nextClassCount, 2);
    expect(status.todayScheduleCount, 1);
    expect(status.pinConfirmed, isFalse);
    expect(accepted, isTrue);
    expect(confirmed.pinConfirmed, isTrue);
    expect(opened, isTrue);
    for (final call in recorded.skip(3).take(2)) {
      expect(call.arguments, {'kind': 'todaySchedule', 'requestId': 'pin-id'});
    }
  });

  final l = lookupAppLocalizations(const Locale('en'));
  const next = AndroidWidgetKind.nextClass;
  const today = AndroidWidgetKind.todaySchedule;

  testWidgets(
    'native pin receipt confirms placement and prevents repeat taps',
    (tester) async {
      final service = _RecordingAndroidWidgetService();
      await _openWidgetSettings(tester, service);
      await _tapPin(tester, next);
      expect(service.pinCalls.single.$1, next);
      expect(service.pinCalls.single.$2, isNotEmpty);
      expect(tester.widget<FilledButton>(_pinButton(next)).onPressed, isNull);
      expect(find.text(l.widgetPinAdded), findsNothing);
      service.confirmation = service.pinCalls.single;

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text(l.widgetPinAdded), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        tester.widget<FilledButton>(_pinButton(next)).onPressed,
        isNotNull,
      );
    },
  );

  testWidgets('widget count is rechecked when returning from the launcher', (
    tester,
  ) async {
    final service = _RecordingAndroidWidgetService();
    await _openWidgetSettings(tester, service);
    await _tapPin(tester, today);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text(l.widgetPinAdded), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);

    service.status = const AndroidWidgetStatus(
      supported: true,
      canPin: true,
      nextClassCount: 1,
      todayScheduleCount: 1,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(find.text(l.widgetPinAdded), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('silent launcher opens the manual guide and app info action', (
    tester,
  ) async {
    final service = _RecordingAndroidWidgetService();
    await _openWidgetSettings(tester, service, compact: true);
    await _tapPin(tester, next);
    service.status = const AndroidWidgetStatus(
      supported: true,
      canPin: true,
      nextClassCount: 1,
      todayScheduleCount: 1,
    );

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text(l.widgetPinAdded), findsNothing);
    expect(find.text(l.widgetPinGuideTitle), findsOneWidget);
    expect(find.textContaining(l.widgetPinGuideInstructions), findsOneWidget);
    expect(find.textContaining(l.widgetPinPermissionsHint), findsOneWidget);

    await tester.tap(find.text(l.widgetPinOpenAppInfo));
    await tester.pumpAndSettle();
    expect(service.appInfoCalls, 1);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final canPin in [false, true]) {
    testWidgets('unsupported or refused pin opens the guide (canPin=$canPin)', (
      tester,
    ) async {
      final service = _RecordingAndroidWidgetService()
        ..status = AndroidWidgetStatus(supported: true, canPin: canPin)
        ..acceptsPin = false;
      await _openWidgetSettings(tester, service);
      await _tapPin(tester, next);
      await tester.pumpAndSettle();
      expect(service.pinCalls, hasLength(canPin ? 1 : 0));
      expect(find.text(l.widgetPinGuideTitle), findsOneWidget);
    });
  }

  testWidgets(
    'AndroidWidgetSettingsPage persists toggles, lookahead window, opacity, and refresh',
    (tester) async {
      final service = _RecordingAndroidWidgetService();
      final settingsService = SettingsService();
      final container = ProviderContainer(
        overrides: [
          settingsServiceProvider.overrideWithValue(settingsService),
          androidWidgetServiceProvider.overrideWithValue(service),
        ],
      );
      addTearDown(container.dispose);

      const hans = Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans');
      const text = AndroidWidgetText(hans);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: hans,
            localizationsDelegates: [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            home: AndroidWidgetSettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining(text.addedCount(1)), findsOneWidget);
      const ddlPreview = Key('widget-preview-deadline');
      expect(find.byKey(ddlPreview), findsOneWidget);

      final toggle = find.byKey(const Key('widget-show-deadlines-switch'));
      await _reveal(tester, toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(
        container.read(androidWidgetSettingsProvider).showDeadlines,
        isFalse,
      );
      expect(
        tester
            .widget<DropdownButton<int>>(
              find.byKey(const Key('widget-lookahead-dropdown')),
            )
            .onChanged,
        isNull,
      );

      final schedule = find.byKey(const Key('widget-preview-today-schedule'));
      await _reveal(tester, schedule, delta: -160);
      expect(find.byKey(ddlPreview), findsNothing);

      await _reveal(tester, toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(
        container.read(androidWidgetSettingsProvider).showDeadlines,
        isTrue,
      );

      final lookahead = find.byKey(const Key('widget-lookahead-dropdown'));
      await _reveal(tester, lookahead);
      await tester.tap(lookahead);
      await tester.pumpAndSettle();
      await tester.tap(find.text(text.lookaheadDaysLabel(7)).last);
      await tester.pumpAndSettle();
      expect(
        container.read(androidWidgetSettingsProvider).deadlineLookaheadDays,
        7,
      );

      final opacity = find.byKey(const Key('widget-opacity-slider'));
      await _reveal(tester, opacity);
      final updates = <int>[];
      final subscription = container.listen(
        androidWidgetSettingsProvider.select((s) => s.backgroundOpacity),
        (_, value) => updates.add(value),
      );
      addTearDown(subscription.close);
      final drag = await tester.startGesture(tester.getCenter(opacity));
      for (var i = 0; i < 3; i++) {
        await drag.moveBy(const Offset(-24, 0));
        await tester.pump();
      }
      final preview = tester.widget<Slider>(opacity).value.round();
      expect(preview, lessThan(92));
      expect(find.text(text.opacitySubtitle(preview)), findsOneWidget);
      expect(updates, isEmpty);
      await drag.up();
      await tester.pumpAndSettle();
      expect(updates, [preview]);

      final refresh = find.byKey(const Key('widget-refresh-now'));
      await _reveal(tester, refresh);
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(service.refreshCalls, 1);

      final persisted = await settingsService.loadAndroidWidgetSettings();
      expect(persisted.deadlineLookaheadDays, 7);
      expect(persisted.backgroundOpacity, preview);
    },
  );
}
