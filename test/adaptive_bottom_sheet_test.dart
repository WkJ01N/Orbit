import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/core/widgets/orbit_scroll_behavior.dart';
import 'package:orbit/features/session/semester_field.dart';
import 'package:orbit/features/session/session_edit_sheet.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _panel = Key('adaptive-panel');
const _open = Key('open-adaptive-panel');
const _close = Key('close-adaptive-panel');

Future<void> _openPanel(
  WidgetTester tester, {
  required double width,
  bool disableAnimations = false,
  double panelHeight = 240,
  WidgetBuilder? panelBuilder,
  ValueChanged<int?>? onResult,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 800);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.android),
      scrollBehavior: const OrbitScrollBehavior(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: disableAnimations),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            key: _open,
            onPressed: () async {
              final result = await showAdaptiveBottomSheet<int>(
                context: context,
                isScrollControlled: true,
                builder:
                    panelBuilder ??
                    (context) => SizedBox(
                      key: _panel,
                      width: 520,
                      height: panelHeight,
                      child: Center(
                        child: TextButton(
                          key: _close,
                          onPressed: () => Navigator.pop(context, 42),
                          child: const Text('Close'),
                        ),
                      ),
                    ),
              );
              onResult?.call(result);
            },
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(_open));
  await tester.pump();
}

void _expectHandle(WidgetTester tester, Finder content) {
  final sheet = find.byType(BottomSheet);
  final handle = find.byType(OrbitBottomSheetHandle);
  final bar = find.descendant(of: handle, matching: find.byType(DecoratedBox));
  expect(handle, findsOneWidget);
  expect(tester.widget<BottomSheet>(sheet).showDragHandle, isFalse);
  expect(tester.getSize(bar), const Size(36, 4));
  expect(tester.getCenter(bar).dx, tester.getCenter(sheet).dx);
  expect(tester.getTopLeft(bar).dy - tester.getTopLeft(sheet).dy, 10);
  expect(tester.getTopLeft(content).dy - tester.getBottomLeft(bar).dy, 12);
  final decoration =
      tester.widget<DecoratedBox>(bar).decoration as ShapeDecoration;
  expect(decoration.shape, const StadiumBorder());
  expect(
    decoration.color,
    Theme.of(tester.element(bar)).colorScheme.outlineVariant,
  );
}

void main() {
  testWidgets('narrow sheet eases up, fades the barrier and follows a drag', (
    tester,
  ) async {
    await _openPanel(tester, width: 320);
    final panel = find.byKey(_panel);
    final route = ModalRoute.of(tester.element(panel))!;
    expect(route, isA<ModalBottomSheetRoute<int>>());
    expect(route.transitionDuration, const Duration(milliseconds: 280));
    expect(route.reverseTransitionDuration, const Duration(milliseconds: 210));

    await tester.pump(const Duration(milliseconds: 140));
    final top = tester.getTopLeft(panel).dy;
    expect(top, closeTo(800 - 266 * Curves.easeOutCubic.transform(.5) + 26, 1));
    final barrier = tester.widget<AnimatedModalBarrier>(
      find.byType(AnimatedModalBarrier),
    );
    expect(barrier.color.value!.a, inExclusiveRange(0, Colors.black54.a));

    await tester.pumpAndSettle();
    _expectHandle(tester, panel);
    final gesture = await tester.startGesture(
      tester.getTopLeft(panel) + const Offset(120, 24),
    );
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    final beforeDrag = tester.getTopLeft(panel).dy;
    await gesture.moveBy(const Offset(0, 70));
    await tester.pump();
    expect(tester.getTopLeft(panel).dy, closeTo(beforeDrag + 70, 1));
    await gesture.moveBy(const Offset(0, 70));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
  });

  for (final list in [false, true]) {
    testWidgets(
      'short Android ${list ? 'list' : 'scroll view'} lets the sheet drag close',
      (tester) async {
        const content = SizedBox(
          height: 240,
          child: Center(child: Text('Short content')),
        );
        await _openPanel(
          tester,
          width: 320,
          panelBuilder: (_) => list
              ? ListView(
                  key: _panel,
                  primary: false,
                  shrinkWrap: true,
                  children: const [content],
                )
              : const SingleChildScrollView(key: _panel, child: content),
        );
        await tester.pumpAndSettle();

        final panel = find.byKey(_panel);
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable))
            .position;
        expect(position.maxScrollExtent, 0);
        expect(position.physics, isA<ClampingScrollPhysics>());
        expect(position.physics.shouldAcceptUserOffset(position), isFalse);
        expect(find.byType(StretchingOverscrollIndicator), findsNothing);

        await tester.drag(panel, const Offset(0, 180));
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
      },
    );
  }

  testWidgets(
    'long Android sheet scrolls, then follows a drag from its top edge',
    (tester) async {
      await _openPanel(
        tester,
        width: 320,
        panelBuilder: (_) => const SingleChildScrollView(
          key: _panel,
          child: SizedBox(height: 1400, child: Text('Long content')),
        ),
      );
      await tester.pumpAndSettle();

      final panel = find.byKey(_panel);
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      final top = tester.getTopLeft(panel).dy;
      expect(position.maxScrollExtent, greaterThan(0));

      await tester.drag(panel, const Offset(0, -220));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
      expect(tester.getTopLeft(panel).dy, top);

      await tester.drag(panel, const Offset(0, 240));
      await tester.pumpAndSettle();
      expect(position.pixels, 0);
      expect(tester.getTopLeft(panel).dy, top);

      final gesture = await tester.startGesture(tester.getCenter(panel));
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump();
      final before = tester.getTopLeft(panel).dy;
      await gesture.moveBy(const Offset(0, 70));
      await tester.pump();
      expect(position.pixels, 0);
      expect(tester.getTopLeft(panel).dy, closeTo(before + 70, 1));
      await gesture.moveBy(const Offset(0, 300));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
    },
  );

  testWidgets(
    'wide dialog scales and fades, then removes its barrier on exit',
    (tester) async {
      int? result;
      await _openPanel(
        tester,
        width: 1100,
        onResult: (value) => result = value,
      );
      final panel = find.byKey(_panel);
      final route = ModalRoute.of(tester.element(panel))!;
      expect(route, isA<RawDialogRoute<int>>());
      expect(route.transitionDuration, const Duration(milliseconds: 220));
      expect(
        route.reverseTransitionDuration,
        const Duration(milliseconds: 160),
      );
      final dialog = find.byType(Dialog);
      final scale = tester.widget<ScaleTransition>(
        find.ancestor(of: dialog, matching: find.byType(ScaleTransition)),
      );
      final fade = tester.widget<FadeTransition>(
        find.ancestor(of: dialog, matching: find.byType(FadeTransition)).first,
      );
      expect(scale.scale.value, closeTo(.94, .001));
      expect(fade.opacity.value, 0);

      await tester.pump(const Duration(milliseconds: 110));
      expect(
        fade.opacity.value,
        closeTo(Curves.easeOutCubic.transform(.5), .001),
      );
      expect(scale.scale.value, inExclusiveRange(.94, 1));
      await tester.pumpAndSettle();
      expect(tester.getSize(panel).width, 480);
      expect(find.byType(OrbitBottomSheetHandle), findsNothing);

      await tester.tap(find.byKey(_close));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 159));
      expect(panel, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 2));
      await tester.pump();
      expect(panel, findsNothing);
      expect(find.byType(AnimatedModalBarrier), findsNothing);
      expect(result, 42);
    },
  );

  testWidgets(
    'narrow sheet caps its height and applies the keyboard inset once',
    (tester) async {
      tester.view.padding = const FakeViewPadding(top: 34);
      tester.view.viewPadding = const FakeViewPadding(top: 34);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await _openPanel(tester, width: 320, panelHeight: 1200);
      await tester.pumpAndSettle();

      final panel = find.byKey(_panel);
      final bottomSheet = tester.widget<BottomSheet>(find.byType(BottomSheet));
      _expectHandle(tester, panel);
      expect(bottomSheet.constraints?.maxHeight, closeTo(800 * .88, .01));
      expect(tester.getTopLeft(panel).dy, greaterThan(34));
      expect(tester.getBottomLeft(panel).dy, 800);

      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(panel).dy, 540);
      expect(MediaQuery.viewInsetsOf(tester.element(panel)).bottom, 0);
      expect(tester.takeException(), isNull);
    },
  );

  for (final exam in [false, true]) {
    testWidgets('add ${exam ? 'exam' : 'course'} uses a safe narrow sheet', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 650);
      tester.view.padding = const FakeViewPadding(top: 36, bottom: 20);
      tester.view.viewPadding = const FakeViewPadding(top: 36, bottom: 20);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionsProvider.overrideWith((_) async => []),
            formSemesterRecordsProvider.overrideWith((_) async => []),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.35)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => exam
                      ? SessionEditSheet.showCreateExam(context)
                      : SessionEditSheet.showCreate(context),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final editor = find.byType(SessionEditSheet);
      expect(tester.widget<SessionEditSheet>(editor).isExam, exam);
      expect(
        ModalRoute.of(tester.element(editor)),
        isA<ModalBottomSheetRoute>(),
      );
      _expectHandle(tester, editor);
      expect(tester.getTopLeft(editor).dy, greaterThan(36));

      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(editor).dy, lessThanOrEqualTo(390));
      final create = find.widgetWithText(FilledButton, 'Create');
      await tester.ensureVisible(create);
      expect(create.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final width in [320.0, 1100.0]) {
    testWidgets(
      'adaptive panel at ${width.toInt()}dp respects reduced motion',
      (tester) async {
        await _openPanel(tester, width: width, disableAnimations: true);
        final panel = find.byKey(_panel);
        final route = ModalRoute.of(tester.element(panel))!;
        expect(route.transitionDuration, Duration.zero);
        expect(route.reverseTransitionDuration, Duration.zero);
        expect(route.animation!.isCompleted, isTrue);
        await tester.tap(find.byKey(_close));
        await tester.pump();
        expect(panel, findsNothing);
      },
    );
  }
}
