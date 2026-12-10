import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/motion/category_entrance.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/motion/retained_page_switcher.dart';
import 'package:orbit/core/widgets/orbit_scroll_behavior.dart';
import 'package:orbit/features/grid/grid_page.dart';
import 'package:orbit/features/settings/settings_category_viewport.dart';
import 'package:orbit/features/settings/settings_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/launch_settings.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/launch_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Reminders extends ReminderSettingsNotifier {
  @override
  Future<ReminderSettings> build() async => const ReminderSettings();
}

class _Motion extends LaunchSettingsNotifier {
  _Motion(this.settings);
  final LaunchSettings settings;
  @override
  LaunchSettings build() => settings;
}

Finder _category(int category, {bool skipOffstage = true}) => find.byKey(
  Key('settings-category-content-$category'),
  skipOffstage: skipOffstage,
);
Finder _scrollable(int category) => find
    .descendant(of: _category(category), matching: find.byType(Scrollable))
    .first;

bool _tickersEnabled(WidgetTester tester, Finder finder) =>
    TickerMode.getValuesNotifier(tester.element(finder)).value.enabled;

double _layerOpacity(WidgetTester tester, int category) => tester
    .widget<Opacity>(
      find
          .descendant(
            of: find.byKey(ValueKey('settings-category-layer-$category')),
            matching: find.byType(Opacity),
          )
          .first,
    )
    .opacity;

Future<void> _pump(
  WidgetTester tester,
  LaunchSettings settings, {
  bool reduced = false,
  bool enabled = true,
}) async {
  await tester.binding.setSurfaceSize(const Size(400, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        launchSettingsProvider.overrideWith(() => _Motion(settings)),
        launchAnimationsEnabledProvider.overrideWithValue(enabled),
        reminderSettingsProvider.overrideWith(_Reminders.new),
      ],
      child: MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android, useMaterial3: true),
        scrollBehavior: const OrbitScrollBehavior(),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: child!,
        ),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const SettingsPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final settings in [
    const LaunchSettings(
      onStartup: false,
      pageTransitionStyle: PageTransitionStyle.fade,
    ),
    for (final speed in PageTransitionSpeed.values)
      LaunchSettings(
        onStartup: false,
        pageTransitionStyle: PageTransitionStyle.slideFade,
        pageTransitionSpeed: speed,
      ),
  ]) {
    final style = settings.pageTransitionStyle;
    for (final bottom in [false, true]) {
      for (final held in [false, true]) {
        testWidgets(
          '${style.name}/${settings.pageTransitionSpeed.name}: ${bottom ? 'bottom' : 'top'} ${held ? 'held' : 'released'} overscroll preserves the full exit fade',
          (tester) async {
            await _pump(tester, settings);
            expect(
              find.descendant(
                of: _category(0),
                matching: find.byType(StretchEffect),
              ),
              findsNothing,
            );
            final scrollable = _scrollable(0);
            final state = tester.state<ScrollableState>(scrollable);
            if (bottom) {
              state.position.jumpTo(state.position.maxScrollExtent);
              await tester.pumpAndSettle();
            }
            final offset = state.position.pixels;
            final pointer = await tester.startGesture(
              tester.getCenter(scrollable),
              pointer: 1,
            );
            await pointer.moveBy(Offset(0, bottom ? -170 : 170));
            await tester.pump(const Duration(milliseconds: 16));
            await pointer.moveBy(Offset(0, bottom ? -90 : 90));
            await tester.pump(const Duration(milliseconds: 16));
            double distanceFromEdge() => (state.position.pixels - offset).abs();
            final peak = distanceFromEdge();
            expect(peak, greaterThan(1));
            if (!held) {
              await pointer.up();
              await tester.pump(const Duration(milliseconds: 16));
              await tester.pump(const Duration(milliseconds: 48));
              expect(distanceFromEdge(), lessThan(peak));
            }
            final atSwitch = distanceFromEdge();
            expect(atSwitch, greaterThan(1));
            await tester.tap(
              find.byKey(const Key('settings-category-1')),
              pointer: 2,
            );
            await tester.pump();
            expect(tester.state(scrollable), same(state));
            expect(_layerOpacity(tester, 0), 1);
            expect(_tickersEnabled(tester, scrollable), isTrue);
            expect(distanceFromEdge(), closeTo(atSwitch, .01));
            if (held) {
              await pointer.moveBy(Offset(0, bottom ? -60 : 60));
              expect(distanceFromEdge(), closeTo(atSwitch, .01));
              await pointer.up();
            }
            await tester.pump();
            final duration = settings.transitionDurationFor(3);
            var elapsed = Duration.zero;
            for (final time in [
              duration ~/ 4,
              duration ~/ 2,
              duration * 3 ~/ 4,
              duration - const Duration(milliseconds: 1),
            ]) {
              await tester.pump(time - elapsed);
              elapsed = time;
              final progress = time.inMicroseconds / duration.inMicroseconds;
              expect(_category(0), findsOneWidget);
              expect(
                _layerOpacity(tester, 0),
                closeTo(1 - Curves.easeOutCubic.transform(progress), .0001),
              );
              expect(distanceFromEdge(), lessThan(atSwitch));
            }
            await tester.pump(const Duration(milliseconds: 1));
            expect(_category(0), findsNothing);
            expect(
              _tickersEnabled(tester, _category(0, skipOffstage: false)),
              isFalse,
            );
            await tester.tap(find.byKey(const Key('settings-category-0')));
            await tester.pumpAndSettle();
            expect(tester.state(_scrollable(0)), same(state));
            expect(state.position.pixels, closeTo(offset, .01));
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  for (final reduced in [false, true]) {
    testWidgets(
      '${reduced ? 'reduced motion' : 'disabled animations'}: changing category ends the held drag immediately',
      (tester) async {
        await _pump(
          tester,
          const LaunchSettings(onPageSwitch: true),
          reduced: reduced,
          enabled: reduced,
        );
        final scrollable = _scrollable(0);
        final state = tester.state<ScrollableState>(scrollable);
        final gesture = await tester.startGesture(
          tester.getCenter(scrollable),
          pointer: 1,
        );
        await gesture.moveBy(const Offset(0, 120));
        await tester.pump();
        await gesture.moveBy(const Offset(0, 90));
        await tester.pump();
        final atSwitch = state.position.pixels;
        expect(atSwitch, lessThan(state.position.minScrollExtent));
        await tester.tap(
          find.byKey(const Key('settings-category-1')),
          pointer: 2,
        );
        await tester.pump();
        await tester.pump();
        expect(_category(0), findsNothing);
        expect(_category(1), findsOneWidget);
        await gesture.moveBy(const Offset(0, 60));
        expect(state.position.pixels, closeTo(atSwitch, .01));
        expect(
          _tickersEnabled(tester, _category(0, skipOffstage: false)),
          isFalse,
        );
        await gesture.up();
        await tester.tap(find.byKey(const Key('settings-category-0')));
        await tester.pumpAndSettle();
        expect(state.position.outOfRange, isFalse);
        expect(state.position.isScrollingNotifier.value, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'other retained switchers still mute outgoing tickers by default',
    (tester) async {
      final selected = ValueNotifier(0);
      await tester.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: selected,
            builder: (_, index, _) => RetainedPageSwitcher(
              index: index,
              itemCount: 2,
              builder: (_, page, _) =>
                  SizedBox(key: ValueKey('default-page-$page')),
            ),
          ),
        ),
      );
      selected.value = 1;
      await tester.pump();
      expect(
        _tickersEnabled(tester, find.byKey(const ValueKey('default-page-0'))),
        isFalse,
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      selected.dispose();
    },
  );

  testWidgets(
    'overscrolled layers remain painted through reversal and three-category interruption',
    (tester) async {
      final selected = ValueNotifier(0);
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            launchSettingsProvider.overrideWith(
              () => _Motion(
                const LaunchSettings(onStartup: false, onPageSwitch: true),
              ),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.android),
            scrollBehavior: const OrbitScrollBehavior(),
            home: Scaffold(
              body: RepaintBoundary(
                key: const Key('overscroll-pixels'),
                child: ValueListenableBuilder(
                  valueListenable: selected,
                  builder: (_, page, _) => RetainedPageSwitcher(
                    index: page,
                    itemCount: 3,
                    fluid: true,
                    keepOutgoingTickers: true,
                    duration: const Duration(milliseconds: 360),
                    builder: (_, category, transition) => CategoryEntranceHost(
                      transition: transition,
                      child: SettingsCategoryViewport(
                        key: ValueKey('viewport-$category'),
                        active: transition.active,
                        scrollKey: PageStorageKey('pixel-scroll-$category'),
                        children: [
                          for (var i = 0; i < 30; i++)
                            PageModule(
                              child: SizedBox(
                                height: 80,
                                child: ColoredBox(
                                  color: [
                                    Colors.blue,
                                    Colors.red,
                                    Colors.green,
                                  ][category],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<List<int>> pixel() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const Key('overscroll-pixels')),
        );
        final image = (await tester.runAsync(() => boundary.toImage()))!;
        final data = (await tester.runAsync(
          () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
        ))!;
        final offset = (300 * image.width + 100) * 4;
        final result = [for (var c = 0; c < 4; c++) data.getUint8(offset + c)];
        image.dispose();
        return result;
      }

      final gesture = await tester.startGesture(const Offset(100, 300));
      await gesture.moveBy(const Offset(0, 140));
      await tester.pump();
      await gesture.moveBy(const Offset(0, 100));
      await tester.pump();
      final scrollable = find.descendant(
        of: find.byKey(const ValueKey('viewport-0')),
        matching: find.byType(Scrollable),
      );
      final state = tester.state<ScrollableState>(scrollable);
      expect(state.position.outOfRange, isTrue);
      final before = await pixel();
      selected.value = 1;
      await tester.pump();
      expect(
        await pixel(),
        before,
        reason: 'No blank frame when the overscrolled category starts exiting',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      final blend = await pixel();
      expect(blend[0], greaterThan(before[0]));
      expect(
        blend[2],
        greaterThan(0),
        reason: 'Outgoing blue content still contributes during fade',
      );
      selected.value = 0;
      await tester.pump();
      expect(
        await pixel(),
        blend,
        reason: 'Reversal preserves actual composited pixels',
      );
      expect(tester.state(scrollable), same(state));
      selected.value = 2;
      await tester.pump();
      expect(await pixel(), blend);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(await pixel(), [76, 175, 80, 255]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      selected.dispose();
    },
  );

  testWidgets('the grid uses default Android scrolling only on its route', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionsProvider.overrideWith((_) async => []),
          deadlinesProvider.overrideWith((_) async => []),
        ],
        child: MaterialApp(
          theme: ThemeData(
            platform: TargetPlatform.android,
            useMaterial3: true,
          ),
          scrollBehavior: const OrbitScrollBehavior(),
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: const GridPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final gridScroll = find.byType(Scrollable);
    expect(gridScroll, findsOneWidget);
    expect(
      tester.state<ScrollableState>(gridScroll).position.physics,
      isA<ClampingScrollPhysics>(),
    );
    expect(find.byType(StretchingOverscrollIndicator), findsOneWidget);

    Navigator.of(tester.element(gridScroll)).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          body: ListView(
            primary: false,
            children: const [ListTile(title: Text('Short list'))],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final otherScroll = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(otherScroll.position.physics, isA<BouncingScrollPhysics>());
    expect(otherScroll.position.maxScrollExtent, 0);
    expect(
      otherScroll.position.physics.shouldAcceptUserOffset(otherScroll.position),
      isFalse,
    );
    expect(find.byType(StretchingOverscrollIndicator), findsNothing);
  });

  testWidgets(
    'short Android primary lists stay still during drags and flings',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          scrollBehavior: const OrbitScrollBehavior(),
          home: Scaffold(
            body: ListView(
              children: const [ListTile(title: Text('Short list'))],
            ),
          ),
        ),
      );
      final list = find.byType(ListView);
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      expect(position.maxScrollExtent, 0);

      final gesture = await tester.startGesture(tester.getCenter(list));
      await gesture.moveBy(const Offset(0, 120));
      await tester.pump();
      expect(position.pixels, 0);
      await gesture.up();
      await tester.fling(list, const Offset(0, -160), 1500);
      await tester.pump(const Duration(milliseconds: 60));
      expect(position.pixels, 0);
    },
  );

  testWidgets('the Windows app keeps clamped scrolling and a scrollbar', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        scrollBehavior: const OrbitScrollBehavior(),
        home: Scaffold(
          body: ListView(
            primary: false,
            children: const [SizedBox(height: 1200)],
          ),
        ),
      ),
    );
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.physics, isA<ClampingScrollPhysics>());
    expect(find.byType(Scrollbar), findsOneWidget);
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: Offset(200, 200),
        scrollDelta: Offset(0, 120),
      ),
    );
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, 120);
  });
}
