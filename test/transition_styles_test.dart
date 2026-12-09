import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/motion/page_entrance.dart';
import 'package:orbit/core/background/background_host.dart'
    show BackgroundTransition;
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
    for (final json in <Map<String, Object>>[
      {},
      {'onPageSwitch': true},
      {'onPageSwitch': false},
      {'pageTransitionStyle': 'fluid'},
      {'pageTransitionStyle': 'compact'},
      {'pageTransitionStyle': 'future'},
    ]) {
      expect(
        LaunchSettings.fromJson(json).pageTransitionStyle,
        PageTransitionStyle.slideFade,
      );
    }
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
          style == PageTransitionStyle.slideFade,
        );
        expect(
          value.transitionDuration,
          style == PageTransitionStyle.none
              ? Duration.zero
              : Duration(milliseconds: speed.milliseconds),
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

  for (final style in [PageTransitionStyle.fade, PageTransitionStyle.none]) {
    testWidgets('wallpaper switching honors ${style.name}', (tester) async {
      final page = ValueNotifier(0);
      addTearDown(page.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: page,
            builder: (context, index, child) => BackgroundTransition(
              identity: 'wallpaper-$index',
              page: index,
              style: style,
              child: ColoredBox(
                key: ValueKey('plane-$index'),
                color: index == 0 ? Colors.blue : Colors.orange,
              ),
            ),
          ),
        ),
      );
      final outgoing = find.byKey(const ValueKey('plane-0'));
      final incoming = find.byKey(const ValueKey('plane-1'));
      final origin = tester.getTopLeft(outgoing);
      final extent = tester.getSize(outgoing);
      page.value = 1;
      await tester.pump();
      expect(tester.getTopLeft(incoming), origin);
      expect(tester.getSize(incoming), extent);
      if (style == PageTransitionStyle.none) {
        expect(outgoing, findsNothing);
      } else {
        await tester.pump(const Duration(milliseconds: 70));
        expect(tester.getTopLeft(incoming), origin);
        expect(tester.getTopLeft(outgoing), origin);
        final fading = tester.widget<Opacity>(
          find.ancestor(of: outgoing, matching: find.byType(Opacity)).first,
        );
        expect(fading.opacity, inExclusiveRange(0, 1));
        await tester.pumpAndSettle();
        expect(outgoing, findsNothing);
      }
    });
  }

  testWidgets(
    'sliding revisits paint the outgoing page above the cached destination',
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

  for (final style in PageTransitionStyle.values) {
    testWidgets('retained pages honor ${style.name} geometry and visibility', (
      tester,
    ) async {
      final index = ValueNotifier(0);
      addTearDown(index.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: index,
            builder: (_, value, _) => RetainedPageSwitcher(
              index: value,
              itemCount: 2,
              style: style,
              duration: const Duration(milliseconds: 280),
              builder: (_, page, _) => SizedBox.expand(key: Key('page-$page')),
            ),
          ),
        ),
      );
      final oldPage = find.byKey(const Key('page-0'));
      final newPage = find.byKey(const Key('page-1'));
      final resting = tester.getTopLeft(oldPage);
      index.value = 1;
      await tester.pump();
      if (style == PageTransitionStyle.none) {
        expect(oldPage, findsNothing);
        expect(tester.getTopLeft(newPage), resting);
      } else {
        await tester.pump(const Duration(milliseconds: 70));
        expect(oldPage, findsOneWidget);
        expect(
          tester.getTopLeft(newPage).dx,
          style == PageTransitionStyle.fade
              ? resting.dx
              : inExclusiveRange(resting.dx, resting.dx + 12),
        );
        final opacity = tester.widget<Opacity>(
          find.descendant(
            of: find.byKey(const ValueKey('retained-page-1')),
            matching: find.byType(Opacity),
          ),
        );
        expect(opacity.opacity, inExclusiveRange(0, 1));
      }
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(newPage), resting);
      expect(oldPage, findsNothing);
    });
  }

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

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final style in PageTransitionStyle.values) {
      final expectedDuration = style == PageTransitionStyle.none
          ? Duration.zero
          : const Duration(milliseconds: 360);
      testWidgets('$platform secondary routes use one page layer '
          '(${style.name})', (tester) async {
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
                      style: () => style,
                      duration: () => const Duration(milliseconds: 360),
                    ),
                  },
                ),
              ),
              builder: (context, child) =>
                  BackgroundRouteBinding(routes: routes, child: child!),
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
        Future<void> gesture(String method, [double? progress]) async {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'flutter/backgesture',
            const StandardMethodCodec().encodeMethodCall(
              MethodCall(
                method,
                progress == null
                    ? null
                    : {
                        'touchOffset': [5.0 + progress * 300, 300.0],
                        'progress': progress,
                        'swipeEdge': 0,
                      },
              ),
            ),
            (_) {},
          );
          await tester.pump();
        }

        final route = details();
        navigator.currentState!.push(route);
        await tester.pump();
        expect(route.transitionDuration, expectedDuration);

        if (style == PageTransitionStyle.none) {
          expect(x('row-1'), 0);
          expect(route.animation!.isCompleted, isTrue);
          if (platform == TargetPlatform.android) {
            await gesture('startBackGesture', 0);
            await gesture('updateBackGestureProgress', .4);
            expect(route.popGestureInProgress, isTrue);
            expect(route.animation!.value, 1);
            expect(x('row-1'), 0);
            await gesture('commitBackGesture');
          } else {
            navigator.currentState!.pop();
            await tester.pump();
          }
          expect(find.byKey(const Key('row-1')), findsNothing);
          await tester.pumpWidget(const SizedBox());
          return;
        }
        await tester.pump(expectedDuration ~/ 4);
        final covered = x('origin');
        final entering = x('row-1');
        if (style == PageTransitionStyle.fade) {
          expect(covered, 0);
          expect(entering, 0);
        } else {
          expect(covered, inExclusiveRange(-6, 0));
          expect(entering, inExclusiveRange(0, 12));
        }
        final fade = tester.widget<FadeTransition>(
          find.ancestor(
            of: find.byKey(const Key('row-1')),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is FadeTransition &&
                  w.opacity is AlwaysStoppedAnimation<double>,
            ),
          ),
        );
        expect(fade.opacity.value, inExclusiveRange(0, 1));
        expect(x('row-2'), entering);
        navigator.currentState!.pop();
        await tester.pump();
        // A partial reversal preserves both painted positions on its first frame.
        expect(x('origin'), closeTo(covered, .01));
        expect(x('row-1'), closeTo(entering, .01));
        await tester.pumpAndSettle();
        expect(x('origin'), 0);

        final revisit = details();
        navigator.currentState!.push(revisit);
        await tester.pumpAndSettle();
        if (platform == TargetPlatform.android &&
            style == PageTransitionStyle.fade) {
          await gesture('startBackGesture', 0);
          await gesture('updateBackGestureProgress', .4);
          expect(revisit.popGestureInProgress, isTrue);
          expect(revisit.animation!.value, closeTo(.6, .001));
          expect(x('row-1'), 0);
          expect(x('origin'), 0);
          await gesture('cancelBackGesture');
          await tester.pumpAndSettle();
          expect(revisit.isCurrent, isTrue);
        }
        navigator.currentState!.pop();
        await tester.pump();
        await tester.pump(expectedDuration ~/ 4);
        expect(
          x('origin'),
          style == PageTransitionStyle.fade ? 0 : inExclusiveRange(-6, 0),
        );
        await tester.pumpAndSettle();
        expect(x('origin'), 0);
        expect(find.byKey(const Key('row-1')), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
