import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/motion/page_entrance.dart';
import 'package:orbit/core/background/background_routes.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/motion/retained_page_switcher.dart';
import 'package:orbit/models/launch_settings.dart';
import 'package:orbit/providers/launch_providers.dart';

class _Fluid extends LaunchSettingsNotifier {
  @override
  LaunchSettings build() => const LaunchSettings(onPageSwitch: true);
}

void main() {
  test('old switches migrate and new style/speed survive serialization', () {
    expect(
      LaunchSettings.fromJson({}).pageTransitionStyle,
      PageTransitionStyle.compact,
    );
    expect(
      LaunchSettings.fromJson({'onPageSwitch': true}).pageTransitionStyle,
      PageTransitionStyle.fluid,
    );
    for (final style in PageTransitionStyle.values) {
      for (final speed in PageTransitionSpeed.values) {
        final value = LaunchSettings.fromJson(
          LaunchSettings(
            pageTransitionStyle: style,
            pageTransitionSpeed: speed,
          ).toJson(),
        );
        expect(value.pageTransitionStyle, style);
        expect(value.pageTransitionSpeed, speed);
        expect(
          value.toJson()['onPageSwitch'],
          style == PageTransitionStyle.fluid,
        );
      }
    }
    expect(
      LaunchSettings.fromJson({
        'onPageSwitch': true,
        'pageTransitionStyle': 'future',
        'pageTransitionSpeed': 'future',
      }).pageTransitionSpeed,
      PageTransitionSpeed.standard,
    );
  });

  testWidgets(
    'compact revisits paint the outgoing page above the cached destination',
    (tester) async {
      final index = ValueNotifier(0);
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: const Key('capture'),
            child: ValueListenableBuilder(
              valueListenable: index,
              builder: (_, value, _) => RetainedPageSwitcher(
                index: value,
                itemCount: 2,
                builder: (_, page, _) =>
                    ColoredBox(color: page == 0 ? Colors.blue : Colors.red),
              ),
            ),
          ),
        ),
      );
      index.value = 1;
      await tester.pumpAndSettle();
      index.value = 0;
      await tester.pump();
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const Key('capture')),
      );
      final image = (await tester.runAsync(() => boundary.toImage()))!;
      final bytes = (await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      final pixel = (100 * image.width + 100) * 4;
      expect(
        bytes.getUint8(pixel),
        244,
      ); // Material red, not the cached blue page.
      expect(bytes.getUint8(pixel + 2), 54);
      image.dispose();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      index.dispose();
    },
  );

  for (final speed in PageTransitionSpeed.values) {
    testWidgets(
      '${speed.name}: modules start immediately and finish with the navigation clock',
      (tester) async {
        final index = ValueNotifier(0);
        final duration = Duration(milliseconds: speed.milliseconds);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [launchSettingsProvider.overrideWith(_Fluid.new)],
            child: MaterialApp(
              home: ValueListenableBuilder(
                valueListenable: index,
                builder: (_, value, _) => RetainedPageSwitcher(
                  index: value,
                  itemCount: 3,
                  fluid: true,
                  duration: duration,
                  builder: (_, page, transition) => PageEntranceHost(
                    index: page,
                    active: transition.active,
                    startup: transition.epoch == 0,
                    transition: transition,
                    navigation: transition.animation,
                    navigationEpoch: transition.epoch,
                    direction: transition.direction,
                    continuing: transition.continuing,
                    child: Column(
                      children: [
                        for (var row = 0; row < 3; row++)
                          PageModule(
                            child: SizedBox(
                              key: Key('row-$page-$row'),
                              width: 100,
                              height: 50,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        index.value = 1;
        await tester.pump();
        final row = find.byKey(const Key('row-1-0'));
        final first = tester.getTopLeft(row);
        await tester.pump(
          Duration(milliseconds: (speed.milliseconds * .2).round()),
        );
        final moving = tester.getTopLeft(row);
        expect(moving.dx, lessThan(first.dx));
        expect(moving.dx, greaterThan(first.dx - 12));
        index.value = 2;
        await tester.pump();
        final reverse = tester.getTopLeft(find.byKey(const Key('row-2-0')));
        await tester.pump(const Duration(milliseconds: 25));
        index.value = 1;
        final before = tester.getTopLeft(row);
        await tester.pump();
        expect(tester.getTopLeft(row).dx, closeTo(before.dx, .001));
        await tester.pump(duration);
        await tester.pump();
        for (var rowIndex = 0; rowIndex < 3; rowIndex++) {
          expect(
            tester.getTopLeft(find.byKey(Key('row-1-$rowIndex'))).dx,
            closeTo(first.dx - 12, .001),
          );
        }
        expect(reverse.dx.isFinite, isTrue);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        index.dispose();
      },
    );
  }

  testWidgets(
    'late modules finish with the transition without rewinding visible rows',
    (tester) async {
      final local = AnimationController(
        vsync: tester,
        value: 1,
        duration: const Duration(milliseconds: 600),
      );
      final navigation = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 360),
      );
      final motion = ModuleEntrance(local);
      final loaded = ValueNotifier(false);
      await tester.pumpWidget(
        MaterialApp(
          home: ModuleEntranceScope(
            motion: motion,
            child: ValueListenableBuilder(
              valueListenable: loaded,
              builder: (_, ready, _) => Column(
                children: [
                  const PageModule(
                    child: SizedBox(
                      key: Key('first-late'),
                      width: 100,
                      height: 50,
                    ),
                  ),
                  if (ready)
                    const PageModule(
                      child: SizedBox(
                        key: Key('last-late'),
                        width: 100,
                        height: 50,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      motion.follow(
        navigation,
        duration: const Duration(milliseconds: 360),
        fromDirection: 1,
      );
      motion.start(const Rect.fromLTWH(0, 0, 800, 600));
      navigation.forward();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final before = tester.getTopLeft(find.byKey(const Key('first-late')));
      loaded.value = true;
      await tester.pump();
      await tester.pump();
      expect(
        tester.getTopLeft(find.byKey(const Key('first-late'))).dx,
        closeTo(before.dx, .001),
      );
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pump();
      expect(
        tester.getTopLeft(find.byKey(const Key('last-late'))).dx,
        closeTo(350, .001),
      );
      await tester.pumpWidget(const SizedBox());
      motion.dispose();
      local.dispose();
      navigation.dispose();
      loaded.dispose();
    },
  );

  for (final variant in [
    (platform: TargetPlatform.android, duration: null, reduced: false),
    (
      platform: TargetPlatform.android,
      duration: const Duration(milliseconds: 360),
      reduced: false,
    ),
    (platform: TargetPlatform.windows, duration: null, reduced: false),
    (platform: TargetPlatform.android, duration: null, reduced: true),
  ]) {
    final (:platform, :duration, :reduced) = variant;
    final expectedDuration = duration ?? const Duration(milliseconds: 240);
    testWidgets('$platform secondary routes use one page layer '
        '(duration=$expectedDuration, reduced=$reduced)', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      final routes = BackgroundRouteObserver();
      routes.mainPage = () => BackgroundPage.upcoming;
      routes.settingsSnapshot = () => const BackgroundSettings();
      addTearDown(routes.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [launchSettingsProvider.overrideWith(_Fluid.new)],
          child: MaterialApp(
            navigatorKey: navigator,
            navigatorObservers: [routes, pageEntranceRoutes],
            theme: ThemeData(
              platform: platform,
              pageTransitionsTheme: PageTransitionsTheme(
                builders: {
                  platform: BackgroundPageTransitionsBuilder(
                    platform: platform,
                    fluidDuration: () => duration,
                  ),
                },
              ),
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
              child: BackgroundRouteBinding(routes: routes, child: child!),
            ),
            home: const PageEntranceHost(
              index: 1,
              active: true,
              startup: false,
              animateNavigationModules: false,
              child: Scaffold(
                body: PageModule(
                  child: SizedBox(key: Key('origin'), width: 100, height: 50),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      PageRoute<void> details() => MaterialPageRoute<void>(
        builder: (_) => const Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PageModule(
                child: SizedBox(key: Key('row-1'), width: 100, height: 50),
              ),
              PageModule(
                child: SizedBox(key: Key('row-2'), width: 100, height: 50),
              ),
            ],
          ),
        ),
      );

      double x(String key) =>
          tester.getTopLeft(find.byKey(Key(key), skipOffstage: false)).dx;
      final route = details();
      navigator.currentState!.push(route);
      await tester.pump();
      expect(route.transitionDuration, expectedDuration);

      await tester.pump(expectedDuration ~/ 4);
      final covered = x('origin');
      final entering = x('row-1');
      if (reduced) {
        expect(covered, 0);
        expect(entering, 0);
      } else {
        expect(covered, inExclusiveRange(-6, 0));
        expect(entering, inExclusiveRange(0, 12));
      }
      expect(x('row-2'), entering);
      navigator.currentState!.pop();
      await tester.pump();
      // A partial reversal preserves both painted positions on its first frame.
      expect(x('origin'), closeTo(covered, .01));
      expect(x('row-1'), closeTo(entering, .01));
      await tester.pumpAndSettle();
      expect(x('origin'), 0);

      navigator.currentState!.push(details());
      await tester.pumpAndSettle();
      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(expectedDuration ~/ 4);
      expect(x('origin'), reduced ? 0 : inExclusiveRange(-6, 0));
      await tester.pumpAndSettle();
      expect(x('origin'), 0);
      expect(find.byKey(const Key('row-1')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
