import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/background/background_host.dart';
import 'package:orbit/core/background/background_image.dart';
import 'package:orbit/core/background/background_media.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/services/background_asset_service.dart';
import 'package:orbit/services/component_service.dart';

BackgroundAsset _asset(BackgroundMediaKind kind) => BackgroundAsset(
  id: 'wallpaper',
  name: 'wallpaper',
  kind: kind,
  width: 1080,
  height: 1080,
);

class _Components extends ComponentService {
  int attempts = 0;

  @override
  Future<String> ensureVideo() async {
    attempts++;
    throw const ComponentMissing('video');
  }
}

class _Assets extends BackgroundAssetService {
  _Assets({super.components});
  int posters = 0;

  @override
  Future<File> file(BackgroundAsset asset) =>
      SynchronousFuture(File('assets/icons/orbit.png'));

  @override
  Future<File> poster(BackgroundAsset asset) {
    posters++;
    return file(asset);
  }
}

class _Settings extends BackgroundSettings {
  _Settings()
    : super(
        enabled: true,
        assets: {'wallpaper': _asset(BackgroundMediaKind.image)},
        pages: const {
          BackgroundPage.grid: PageBackgroundSettings(assetId: 'wallpaper'),
          BackgroundPage.upcoming: PageBackgroundSettings(
            followGrid: true,
            surfaceOpacity: .6,
          ),
        },
      );

  int resolutions = 0;

  @override
  PageBackgroundSettings resolved(BackgroundPage owner) {
    resolutions++;
    return super.resolved(owner);
  }
}

void main() {
  test('wallpaper decode covers the physical crop without upscaling', () {
    final source = FileImage(File('8k.png'));
    const landscape = Size(7680, 4320);
    const portrait = Size(4320, 7680);
    ImageProvider sizeFor(Size natural, Size viewport, {double zoom = 1}) =>
        backgroundImageProvider(
          source,
          intrinsic: natural,
          rendered: backgroundRect(
            viewport,
            natural,
            BackgroundFraming(zoom: zoom),
          ).size,
          pixelRatio: 3,
        );
    const phone = Size(360, 800);
    final resized = sizeFor(landscape, phone) as ResizeImage;
    expect(resized.width, 4352);
    expect(resized.height, isNull);
    expect(sizeFor(landscape, const Size(360, 801)), resized);
    expect((sizeFor(portrait, phone) as ResizeImage).height, 2432);
    expect(sizeFor(landscape, phone, zoom: 2), same(source));
    expect(sizeFor(const Size(640, 480), phone), same(source));
  });

  testWidgets(
    'blur and crop share a cover-sized image and preserve light fade',
    (tester) async {
      final service = _Assets();
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 2),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                width: 120,
                height: 240,
                child: BackgroundMedia(
                  service: service,
                  asset: _asset(BackgroundMediaKind.image),
                  framing: const BackgroundFraming(
                    zoom: .5,
                    allowEdges: true,
                    fill: BackgroundEdgeFill.blur,
                    lightFade: .62,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images, hasLength(2));
      expect(images.first.image, images.last.image);
      expect((images.first.image as ResizeImage).width, 512);
      expect(service.posters, 0);
      expect(
        tester.widget<ColoredBox>(find.byType(ColoredBox)).color,
        Colors.white.withValues(alpha: .62),
      );
    },
  );

  testWidgets(
    'video waits for visibility, motion and foreground before opening',
    (tester) async {
      final components = _Components();
      final service = _Assets(components: components);
      Future<void> show({
        bool tickers = true,
        bool active = true,
        bool animate = true,
        bool reduced = false,
      }) async {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: TickerMode(
                enabled: tickers,
                child: BackgroundMedia(
                  asset: _asset(BackgroundMediaKind.video),
                  service: service,
                  active: active,
                  animate: animate,
                  framing: const BackgroundFraming(),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 1));
      }

      await show(tickers: false);
      await show(active: false);
      await show(animate: false);
      await show(reduced: true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await show();
      expect(components.attempts, 0);
      expect(service.posters, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 1));
      await show();
      expect(components.attempts, 1);
    },
  );

  testWidgets(
    'GIF stops listening when inactive and resumes without reloading',
    (tester) async {
      final service = _Assets();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: BackgroundMedia(
            asset: _asset(BackgroundMediaKind.gif),
            service: service,
            framing: const BackgroundFraming(),
          ),
        ),
      );
      final ticker = find.descendant(
        of: find.byType(BackgroundMedia),
        matching: find.byType(TickerMode),
      );
      final image = tester.widget<Image>(find.byType(Image)).image;
      expect(tester.widget<TickerMode>(ticker).enabled, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(tester.widget<TickerMode>(ticker).enabled, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(tester.widget<TickerMode>(ticker).enabled, isTrue);
      expect(tester.widget<Image>(find.byType(Image)).image, image);
      expect(service.posters, 0);
    },
  );

  testWidgets('popup push and pop do not notify wallpaper listeners', (
    tester,
  ) async {
    final routes = BackgroundRouteObserver();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        navigatorObservers: [routes],
        home: const SizedBox(),
      ),
    );
    await tester.pumpAndSettle();
    var changes = 0;
    routes.addListener(() => changes++);
    showDialog<void>(
      context: navigator.currentContext!,
      builder: (_) => const Dialog(child: SizedBox()),
    );
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(changes, 0);
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const SizedBox()),
    );
    await tester.pumpAndSettle();
    expect(changes, 1);
    await tester.pumpWidget(const SizedBox());
    routes.dispose();
  });

  testWidgets('all card surfaces share one resolved page configuration', (
    tester,
  ) async {
    final settings = _Settings();
    await tester.pumpWidget(
      BackgroundPageTheme(
        settings: settings,
        owner: BackgroundPage.upcoming,
        child: Builder(
          builder: (context) {
            for (var n = 0; n < 50; n++) {
              expect(BackgroundPageScope.surface(context, Colors.white).a, .6);
            }
            return const SizedBox();
          },
        ),
      ),
    );
    expect(settings.resolutions, 1);
  });

  testWidgets('unchanged protection does not rebuild themed descendants', (
    tester,
  ) async {
    var builds = 0;
    var dim = .1;
    late StateSetter update;
    final reader = Builder(
      builder: (context) {
        builds++;
        return Text('card', style: Theme.of(context).textTheme.bodyLarge);
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return BackgroundTextProtection(
              enabled: true,
              dim: dim,
              child: reader,
            );
          },
        ),
      ),
    );
    final initial = builds;
    for (var n = 0; n < 10; n++) {
      update(() {});
      await tester.pump();
    }
    expect(builds, initial);
    update(() => dim = .2);
    await tester.pump();
    expect(builds, initial + 1);
  });
}
