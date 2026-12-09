import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/routing/app_shell.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/features/settings/settings_page.dart';
import 'package:orbit/features/upcoming/upcoming_page.dart';
import 'package:orbit/features/import/import_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/launch_settings.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/launch_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<Override> _testOverrides() => [
  localeProvider.overrideWith(() => _FixedLocaleNotifier()),
  reminderSettingsProvider.overrideWith(() => _FixedReminderSettingsNotifier()),
  deadlinesProvider.overrideWith((ref) async => []),
  sessionsProvider.overrideWith((ref) async => []),
  weekGridProvider.overrideWith((ref) => null),
  upcomingSessionsProvider.overrideWith((ref) async => []),
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets(
    'startup builds only the selected page and retains visited state',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: _testOverrides(),
          child: MaterialApp(
            locale: defaultLocale,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            home: const AppShell(),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(SettingsPage, skipOffstage: false), findsNothing);
      expect(find.byType(UpcomingPage, skipOffstage: false), findsNothing);
      expect(find.byType(ImportPage, skipOffstage: false), findsNothing);
      await tester.tap(find.text('設置').last);
      await tester.pumpAndSettle();
      final settings = tester.element(find.byType(SettingsPage));
      await tester.tap(find.text('接下來').last);
      await tester.pumpAndSettle();
      expect(
        tester.element(find.byType(SettingsPage, skipOffstage: false)),
        same(settings),
      );
      await tester.tap(find.text('設置').last);
      await tester.pumpAndSettle();
      expect(tester.element(find.byType(SettingsPage)), same(settings));
    },
  );

  testWidgets('AppShell 顯示四個導航分頁', (WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: _testOverrides(),
        child: MaterialApp(
          locale: defaultLocale,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: const AppShell(),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('課表'), findsWidgets);
    expect(find.text('接下來'), findsWidgets);
    expect(find.text('匯入'), findsWidgets);
    expect(find.text('設置'), findsWidgets);
  });

  testWidgets('課表空態「立即匯入」跳轉至匯入分頁', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: _testOverrides(),
        child: MaterialApp(
          locale: defaultLocale,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: const AppShell(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('立即匯入'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('選擇 XLSX / CSV 課表檔案'), findsOneWidget);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      AppTab.import.index,
    );
  });

  testWidgets('主導航快速切換時平滑落在最後選擇的頁面', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: _testOverrides(),
        child: MaterialApp(
          locale: defaultLocale,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: const AppShell(),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('設置').last);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.text('接下來').last);
    await tester.pumpAndSettle();

    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      AppTab.upcoming.index,
    );
    expect(find.text('接下來的課程'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in [400.0, 900.0]) {
    for (final (style, reduceMotion) in [
      (PageTransitionStyle.slideFade, false),
      (PageTransitionStyle.fade, false),
      (PageTransitionStyle.none, false),
      (PageTransitionStyle.slideFade, true),
    ]) {
      testWidgets(
        'navigation selection at $width, $style, reduced=$reduceMotion',
        (tester) async {
          await tester.binding.setSurfaceSize(Size(width, 800));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                ..._testOverrides(),
                launchSettingsProvider.overrideWith(
                  () => _FixedLaunchSettings(style),
                ),
              ],
              child: MaterialApp(
                locale: defaultLocale,
                localizationsDelegates: const [
                  AppLocalizations.delegate,
                  GlobalMaterialLocalizations.delegate,
                  GlobalWidgetsLocalizations.delegate,
                  GlobalCupertinoLocalizations.delegate,
                ],
                supportedLocales: AppLocalizations.supportedLocales,
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(disableAnimations: reduceMotion),
                  child: child!,
                ),
                home: const AppShell(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final nav = find.byType(width < 720 ? NavigationBar : NavigationRail);
          Finder navIcon(IconData icon) =>
              find.descendant(of: nav, matching: find.byIcon(icon));
          double pillWidth(Finder icon) {
            final iconStack = find
                .ancestor(of: icon, matching: find.byType(Stack))
                .last;
            final pill = find.descendant(
              of: iconStack,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is DecoratedBox &&
                    widget.decoration is ShapeDecoration,
              ),
            );
            expect(pill, findsOneWidget);
            return tester.getSize(pill).width;
          }

          final gridSelected = navIcon(Icons.grid_view);
          final gridNormal = navIcon(Icons.grid_view_outlined);
          final upcomingSelected = navIcon(Icons.schedule);
          final upcomingNormal = navIcon(Icons.schedule_outlined);
          final fullWidth = pillWidth(gridSelected);
          await tester.tap(upcomingNormal);
          await tester.pump();
          if (style != PageTransitionStyle.none && !reduceMotion) {
            expect(gridSelected, findsOneWidget);
            expect(upcomingSelected, findsNothing);
            await tester.pump(const Duration(milliseconds: 50));
            expect(gridNormal, findsOneWidget);
            expect(upcomingNormal, findsOneWidget);
            for (final icon in [gridSelected, upcomingSelected]) {
              expect(pillWidth(icon), inExclusiveRange(0, fullWidth));
            }
            await tester.pump(const Duration(milliseconds: 150));
          }
          expect(gridSelected, findsNothing);
          expect(upcomingNormal, findsNothing);
          expect(pillWidth(upcomingSelected), fullWidth);
          await tester.pumpAndSettle();
        },
      );
    }
  }
}

class _FixedLaunchSettings extends LaunchSettingsNotifier {
  _FixedLaunchSettings(this.style);

  final PageTransitionStyle style;

  @override
  LaunchSettings build() => LaunchSettings(pageTransitionStyle: style);
}

class _FixedLocaleNotifier extends LocaleNotifier {
  @override
  Locale build() => defaultLocale;
}

class _FixedReminderSettingsNotifier extends ReminderSettingsNotifier {
  @override
  Future<ReminderSettings> build() async => const ReminderSettings();
}
