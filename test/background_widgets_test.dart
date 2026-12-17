import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/background/background_host.dart';
import 'package:orbit/core/background/background_media.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/features/settings/background_editor_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/background_providers.dart';
import 'package:orbit/services/background_asset_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _QuietReminders extends ReminderSettingsNotifier {
  @override
  Future<ReminderSettings> build() async =>
      const ReminderSettings(enabled: false);
}

class _MediaPicker extends FilePicker {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult([
    PlatformFile(name: 'picked.png', size: 1, path: 'picked.png'),
  ]);
}

class _MediaService extends BackgroundAssetService {
  _MediaService(Directory directory) : super(directory: directory);
  @override
  Future<BackgroundAsset> importFile(File source, {String? name}) async =>
      BackgroundAsset(
        id: 'b' * 64,
        name: 'picked.png',
        kind: BackgroundMediaKind.image,
        width: 800,
        height: 600,
      );
}

class _FailOnceBackgrounds extends BackgroundSettingsNotifier {
  bool failNext = true;
  @override
  Future<void> save(BackgroundSettings value) async {
    if (failNext) {
      failNext = false;
      throw StateError('disk unavailable');
    }
    await super.save(value);
  }
}

class _Probe extends StatefulWidget {
  const _Probe(this.id, {super.key});
  final String id;
  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'Windows editor groups controls with readable spacing at both widths',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final asset = BackgroundAsset(
        id: 'a' * 64,
        name: 'test.png',
        kind: BackgroundMediaKind.image,
        width: 800,
        height: 600,
      );
      final settings = BackgroundSettings(
        enabled: true,
        assets: {asset.id: asset},
        pages: {BackgroundPage.grid: PageBackgroundSettings(assetId: asset.id)},
      );
      if (const bool.fromEnvironment('ORBIT_CAPTURE_EDITOR')) {
        await tester.runAsync(() async {
          for (final entry in {
            'Segoe UI': Platform.environment['ORBIT_SCREENSHOT_FONT'],
            'Roboto': Platform.environment['ORBIT_SCREENSHOT_FONT'],
            'MaterialIcons': Platform.environment['ORBIT_SCREENSHOT_ICON_FONT'],
          }.entries) {
            if (entry.value == null) continue;
            final bytes = await File(entry.value!).readAsBytes();
            await (FontLoader(
              entry.key,
            )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
          }
        });
      }
      for (final width in [800.0, 1200.0]) {
        for (final scale in [1.0, 2.0]) {
          tester.view.physicalSize = Size(width, 900);
          await tester.binding.setSurfaceSize(Size(width, 900));
          final capture = GlobalKey();
          await tester.pumpWidget(
            ProviderScope(
              key: ValueKey('$width-$scale'),
              overrides: [
                backgroundAssetServiceProvider.overrideWithValue(
                  _MediaService(Directory.systemTemp),
                ),
                reminderSettingsProvider.overrideWith(_QuietReminders.new),
                deadlinesProvider.overrideWith((ref) async => []),
                sessionsProvider.overrideWith((ref) async => []),
                weekGridProvider.overrideWith((ref) => null),
                upcomingSessionsProvider.overrideWith((ref) async => []),
              ],
              child: MaterialApp(
                locale: const Locale.fromSubtags(
                  languageCode: 'zh',
                  scriptCode: 'Hans',
                ),
                supportedLocales: AppLocalizations.supportedLocales,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: RepaintBoundary(
                  key: capture,
                  child: BackgroundEditorPage(initial: settings),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('background-next-save')));
          await tester.pumpAndSettle();
          final regions = tester.widget<Wrap>(
            find.byKey(const Key('background-region-controls')),
          );
          expect(regions.spacing, 8);
          expect(regions.runSpacing, 8);
          final framingFinder = find.byKey(
            const Key('background-framing-controls'),
          );
          await tester.ensureVisible(framingFinder);
          await tester.pumpAndSettle();
          final framing = tester.widget<Wrap>(framingFinder);
          expect(framing.spacing, 8);
          expect(framing.runSpacing, 8);
          final zoomGroup = framing.children.first as Row;
          expect(
            find
                .descendant(
                  of: framingFinder,
                  matching: find.byType(IconButton),
                )
                .evaluate()
                .length,
            greaterThanOrEqualTo(2),
          );
          expect(zoomGroup.mainAxisSize, MainAxisSize.min);
          expect(tester.takeException(), isNull);
          if (const bool.fromEnvironment('ORBIT_CAPTURE_EDITOR')) {
            await tester.runAsync(() async {
              final boundary =
                  capture.currentContext!.findRenderObject()
                      as RenderRepaintBoundary;
              final image = await boundary.toImage();
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              await File(
                'build/background-editor-windows-${width.toInt()}-$scale.png',
              ).writeAsBytes(bytes!.buffer.asUint8List());
              image.dispose();
            });
          }
        }
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'shared plane remains stationary and mounted; independent transitions keep at most two states',
    (tester) async {
      Widget app(String id, int page) => MaterialApp(
        home: BackgroundTransition(
          identity: id,
          page: page,
          child: _Probe(id, key: ValueKey(id)),
        ),
      );
      await tester.pumpWidget(app('shared', 0));
      final initial = tester.state(find.byType(_Probe));
      final rect = tester.getRect(find.byType(_Probe));
      await tester.pumpWidget(app('shared', 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.state(find.byType(_Probe)), same(initial));
      expect(tester.getRect(find.byType(_Probe)), rect);
      await tester.pumpWidget(app('independent', 2));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byType(_Probe), findsNWidgets(2));
      expect(
        tester.state(
          find.byWidgetPredicate((w) => w is _Probe && w.id == 'shared'),
        ),
        same(initial),
      );
      expect(
        tester
            .getRect(
              find.byWidgetPredicate((w) => w is _Probe && w.id == 'shared'),
            )
            .left,
        isNot(rect.left),
      );
      await tester.pumpWidget(app('third', 3));
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(_Probe), findsNWidgets(2));
      await tester.pumpAndSettle();
      expect(find.byType(_Probe), findsOneWidget);
      expect(tester.widget<_Probe>(find.byType(_Probe)).id, 'third');
    },
  );

  testWidgets(
    'secondary routes capture source and preserve it across nested routes and underlying tab changes',
    (tester) async {
      final observer = BackgroundRouteObserver();
      var owner = BackgroundPage.settings;
      observer.mainPage = () => owner;
      var sourceSettings = const BackgroundSettings(enabled: true);
      observer.settingsSnapshot = () => sourceSettings;
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          navigatorObservers: [observer],
          home: const SizedBox(),
        ),
      );
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const SizedBox()),
      );
      await tester.pumpAndSettle();
      owner = BackgroundPage.import;
      sourceSettings = const BackgroundSettings();
      expect(observer.owner, BackgroundPage.settings);
      expect(observer.capturedSettings!.enabled, isTrue);
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const SizedBox()),
      );
      await tester.pumpAndSettle();
      expect(observer.owner, BackgroundPage.settings);
      expect(observer.capturedSettings!.enabled, isTrue);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(observer.owner, BackgroundPage.import);
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          settings: const RouteSettings(arguments: BackgroundPage.upcoming),
          builder: (_) => const SizedBox(),
        ),
      );
      await tester.pumpAndSettle();
      expect(observer.owner, BackgroundPage.upcoming);
    },
  );

  testWidgets(
    'preview uses actual region bounds; taps edit draft without triggering page actions or persistence',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      Future<void> resize(Size size) async {
        tester.view.physicalSize = size;
        await tester.binding.setSurfaceSize(size);
      }

      await resize(const Size(400, 900));
      if (const bool.fromEnvironment('ORBIT_CAPTURE_EDITOR')) {
        await tester.runAsync(() async {
          for (final entry in {
            'Roboto': Platform.environment['ORBIT_SCREENSHOT_FONT'],
            'MaterialIcons': Platform.environment['ORBIT_SCREENSHOT_ICON_FONT'],
          }.entries) {
            if (entry.value == null) continue;
            final bytes = await File(entry.value!).readAsBytes();
            await (FontLoader(
              entry.key,
            )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
          }
        });
      }
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final asset = BackgroundAsset(
        id: 'a' * 64,
        name: 'test.png',
        kind: BackgroundMediaKind.image,
        width: 800,
        height: 600,
      );
      final settings = BackgroundSettings(
        enabled: true,
        assets: {asset.id: asset},
        pages: {BackgroundPage.grid: PageBackgroundSettings(assetId: asset.id)},
      );
      final directory =
          await tester.runAsync(
                () => Directory.systemTemp.createTemp('orbit-editor-widget-'),
              )
              as Directory;
      addTearDown(() => directory.delete(recursive: true));
      final container = ProviderContainer(
        overrides: [
          backgroundSettingsProvider.overrideWith(_FailOnceBackgrounds.new),
          backgroundAssetServiceProvider.overrideWithValue(
            _MediaService(directory),
          ),
          reminderSettingsProvider.overrideWith(_QuietReminders.new),
          deadlinesProvider.overrideWith((ref) async => []),
          sessionsProvider.overrideWith((ref) async => []),
          weekGridProvider.overrideWith((ref) => null),
          upcomingSessionsProvider.overrideWith((ref) async => []),
        ],
      );
      addTearDown(container.dispose);
      FilePicker.platform = _MediaPicker();
      final textScale = ValueNotifier<double>(1);
      addTearDown(textScale.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            darkTheme: ThemeData.dark(),
            builder: (context, child) => ValueListenableBuilder<double>(
              valueListenable: textScale,
              builder: (context, scale, _) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
            ),
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => BackgroundEditorPage(initial: settings),
                    ),
                  ),
                  child: const Text('Open backgrounds'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open backgrounds'));
      await tester.pumpAndSettle();
      expect(find.text('Choose a page'), findsOneWidget);
      await tester.tap(find.byKey(const Key('background-next-save')));
      await tester.pumpAndSettle();
      BackgroundPageScope scope() => tester
          .widgetList<BackgroundPageScope>(find.byType(BackgroundPageScope))
          .firstWhere((s) => s.registry != null);
      await tester.ensureVisible(find.text('Change media'));
      await tester.tap(find.text('Change media'));
      await tester.pumpAndSettle();
      expect(scope().settings.resolved(BackgroundPage.grid).assetId, 'b' * 64);
      final header = scope().registry!.registrations.values.firstWhere(
        (r) => r.region == BackgroundRegionId.header,
      );
      await tester.tapAt(header.bounds!.center);
      await tester.pump();
      expect(
        scope().settings.page(BackgroundPage.grid).regions,
        contains(BackgroundRegionId.header),
      );
      expect(
        (await container.read(backgroundSettingsProvider.future)).enabled,
        isFalse,
      );
      // The real grid '+' sits under the editor overlay and cannot open a course editor.
      final add = find.byIcon(Icons.add).first;
      await tester.tapAt(tester.getCenter(add));
      await tester.pumpAndSettle();
      expect(find.byType(BackgroundEditorPage), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      final beforeBrowse = {
        ...scope().settings.page(BackgroundPage.grid).regions,
      };
      final center = scope().registry!.registrations.values
          .firstWhere((r) => r.region == BackgroundRegionId.content)
          .bounds!
          .center;
      final first = await tester.startGesture(
        center - const Offset(25, 0),
        pointer: 1,
      );
      final second = await tester.startGesture(
        center + const Offset(25, 0),
        pointer: 2,
      );
      await tester.pump();
      await first.moveBy(const Offset(-30, 0));
      await second.moveBy(const Offset(30, 0));
      await tester.pump();
      await first.up();
      await second.up();
      await tester.pump();
      expect(
        scope().settings.resolved(BackgroundPage.grid).framing.zoom,
        greaterThan(1),
      );
      expect(scope().settings.page(BackgroundPage.grid).regions, beforeBrowse);
      await tester.ensureVisible(find.text('Browse preview'));
      await tester.tap(find.text('Browse preview'));
      await tester.pump();
      await tester.tapAt(header.bounds!.center);
      await tester.pump();
      expect(scope().settings.page(BackgroundPage.grid).regions, beforeBrowse);
      expect(tester.takeException(), isNull);
      Future<void> capture(String name) async {
        if (!const bool.fromEnvironment('ORBIT_CAPTURE_EDITOR')) return;
        await tester.runAsync(() async {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find
                .ancestor(
                  of: find.byType(BackgroundEditorPage),
                  matching: find.byType(RepaintBoundary),
                )
                .first,
          );
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            'build/background-editor-$name.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      Future<void> next() async {
        await tester.tap(find.text('Next'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
      }

      await next();
      expect(scope().owner, BackgroundPage.grid);
      expect(find.text('Apply to other pages?'), findsNothing);
      await resize(const Size(320, 650));
      textScale.value = 1.6;
      await tester.pumpAndSettle();
      final overlaySlider = find.byKey(const Key('background-overlay-slider'));
      double sliderValue() => tester.widget<Slider>(overlaySlider).value;
      BackgroundFraming previewFrame() =>
          tester.widget<BackgroundMedia>(find.byType(BackgroundMedia)).framing;
      void expectOverlay(Color color) => expect(
        find.descendant(
          of: find.byType(BackgroundMedia),
          matching: find.byWidgetPredicate(
            (widget) => widget is ColoredBox && widget.color == color,
          ),
        ),
        findsOneWidget,
      );

      await tester.ensureVisible(overlaySlider);
      expect(tester.widget<Slider>(overlaySlider).max, .9);
      expect(sliderValue(), .58);
      expect(find.text('Light mode fade 58%'), findsOneWidget);
      expectOverlay(Colors.white.withValues(alpha: .58));
      final originalPage = scope();
      final drag = await tester.startGesture(tester.getCenter(overlaySlider));
      await drag.moveBy(const Offset(-26, 0));
      await tester.pump();
      await drag.moveBy(const Offset(-4, 0));
      await tester.pump();
      final interim = sliderValue();
      expect(interim, lessThan(.45));
      expect(previewFrame().lightFade, interim);
      expectOverlay(Colors.white.withValues(alpha: interim));
      expect(scope(), same(originalPage));
      await drag.up();
      await tester.pumpAndSettle();
      expect(
        scope().settings.resolved(BackgroundPage.grid).framing.lightFade,
        interim,
      );
      await tester.tap(overlaySlider);
      await tester.pumpAndSettle();
      final lightFade = sliderValue();
      expect(lightFade, closeTo(.45, .02));
      expect(previewFrame().lightFade, lightFade);
      expectOverlay(Colors.white.withValues(alpha: lightFade));
      expect(previewFrame().dim, .2);

      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      await tester.ensureVisible(overlaySlider);
      expect(sliderValue(), .2);
      expect(find.text('Dark mode dimming 20%'), findsOneWidget);
      expectOverlay(Colors.black.withValues(alpha: .2));
      await tester.tapAt(tester.getCenter(overlaySlider) + const Offset(28, 0));
      await tester.pumpAndSettle();
      final dim = sliderValue();
      expect(dim, greaterThan(lightFade));
      expectOverlay(Colors.black.withValues(alpha: dim));
      expect(previewFrame().lightFade, lightFade);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await resize(const Size(400, 900));
      textScale.value = 1;
      await tester.pumpAndSettle();
      expect(sliderValue(), lightFade);
      expect(tester.takeException(), isNull);
      await capture('mobile');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Could not save. Please retry.'), findsOneWidget);
      expect(find.textContaining('disk unavailable'), findsNothing);
      expect(find.byType(BackgroundEditorPage), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.byType(BackgroundEditorPage), findsNothing);
      expect(find.text('Open backgrounds'), findsOneWidget);
      final saved = await container.read(backgroundSettingsProvider.future);
      expect(saved.enabled, isTrue);
      expect(saved.resolved(BackgroundPage.grid).assetId, 'b' * 64);
      expect(saved.page(BackgroundPage.upcoming).assetId, isNull);
      expect(saved.resolved(BackgroundPage.grid).framing.zoom, greaterThan(1));
      expect(saved.resolved(BackgroundPage.grid).framing.lightFade, lightFade);
      expect(saved.resolved(BackgroundPage.grid).framing.dim, dim);
      await tester.tap(find.text('Open backgrounds'));
      await tester.pumpAndSettle();
      expect(find.text('Choose a page'), findsOneWidget);
      await tester.tap(find.byKey(const Key('background-next-save')));
      await tester.pumpAndSettle();
      final reopenedHeader = scope().registry!.registrations.values.firstWhere(
        (r) => r.region == BackgroundRegionId.header,
      );
      await tester.tapAt(reopenedHeader.bounds!.center);
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(find.byType(BackgroundEditorPage), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        (await container.read(backgroundSettingsProvider.future)).toJson(),
        saved.toJson(),
      );
      await tester.tap(find.text('Open backgrounds'));
      await tester.pumpAndSettle();
      expect(find.text('Choose a page'), findsOneWidget);
      await tester.tap(find.byKey(const Key('background-next-save')));
      await tester.pumpAndSettle();
      await resize(const Size(320, 600));
      textScale.value = 2;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await resize(const Size(1200, 800));
      textScale.value = 1;
      await tester.pumpAndSettle();
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('background-page-upcoming')));
      await tester.tap(find.byKey(const Key('background-next-save')));
      await tester.pumpAndSettle();
      expect(scope().owner, BackgroundPage.upcoming);
      final follow = find.widgetWithText(
        SwitchListTile,
        'Follow schedule background',
      );
      await tester.ensureVisible(follow);
      await tester.tap(follow);
      await tester.pumpAndSettle();
      expect(scope().settings.page(BackgroundPage.upcoming).followGrid, isTrue);
      final followedHeader = scope().registry!.registrations.values.firstWhere(
        (r) => r.region == BackgroundRegionId.header,
      );
      await tester.tapAt(followedHeader.bounds!.center);
      await tester.pumpAndSettle();
      expect(
        scope().settings.resolved(BackgroundPage.upcoming).regions,
        isNot(contains(BackgroundRegionId.header)),
      );
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      await capture('desktop');
      expect(scope().settings.page(BackgroundPage.grid).framing.zoom, 1);
      expect(
        tester
            .widgetList<Slider>(find.byType(Slider))
            .where((slider) => slider.onChanged == null)
            .length,
        2,
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.byType(BackgroundEditorPage), findsNothing);
      expect(
        (await container.read(
          backgroundSettingsProvider.future,
        )).page(BackgroundPage.upcoming).followGrid,
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
