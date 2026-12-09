import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';

const _panel = Key('adaptive-panel');
const _open = Key('open-adaptive-panel');
const _close = Key('close-adaptive-panel');

Future<void> _openPanel(
  WidgetTester tester, {
  required double width,
  bool disableAnimations = false,
  ValueChanged<int?>? onResult,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 800);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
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
                builder: (context) => SizedBox(
                  key: _panel,
                  width: 520,
                  height: 240,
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
    expect(top, closeTo(800 - 240 * Curves.easeOutCubic.transform(.5), 1));
    final barrier = tester.widget<AnimatedModalBarrier>(
      find.byType(AnimatedModalBarrier),
    );
    expect(barrier.color.value!.a, inExclusiveRange(0, Colors.black54.a));

    await tester.pumpAndSettle();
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
