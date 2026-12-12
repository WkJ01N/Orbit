import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/motion/launch_motion.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/motion/retained_page_switcher.dart';
import 'package:orbit/models/launch_settings.dart';

class _PaintCounter extends CustomPainter {
  int paints = 0;
  @override
  void paint(Canvas canvas, Size size) {
    paints++;
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.red);
  }

  @override
  bool shouldRepaint(_PaintCounter oldDelegate) => oldDelegate != this;
}

void main() {
  testWidgets(
    'module moves at 8ms intervals without repainting static content',
    (tester) async {
      final clock = AnimationController(
        vsync: tester,
        value: 1,
        duration: const Duration(milliseconds: 600),
      );
      final motion = ModuleEntrance(clock);
      final painter = _PaintCounter();
      const key = Key('moving-content');
      await tester.pumpWidget(
        ModuleEntranceScope(
          motion: motion,
          child: Center(
            child: PageModule(
              child: CustomPaint(
                key: key,
                size: const Size(100, 100),
                painter: painter,
              ),
            ),
          ),
        ),
      );
      final content = find.byKey(key);
      final target = tester.getTopLeft(content);
      motion.reset();
      motion.start(const Rect.fromLTWH(0, 0, 800, 600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 8));
      var position = tester.getTopLeft(content);
      final baseline = painter.paints;
      for (var frame = 0; frame < 12; frame++) {
        await tester.pump(const Duration(milliseconds: 8));
        final next = tester.getTopLeft(content);
        expect(next.dx, inExclusiveRange(position.dx, target.dx));
        position = next;
      }
      final extra = painter.paints - baseline;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(content), target);
      await tester.pumpWidget(const SizedBox());
      motion.dispose();
      clock.dispose();
      expect(extra, 0);
    },
  );

  testWidgets('composited module pixels match its evolving hit target', (
    tester,
  ) async {
    final clock = AnimationController(
      vsync: tester,
      value: 1,
      duration: const Duration(milliseconds: 600),
    );
    final motion = ModuleEntrance(clock);
    const key = Key('capture');
    final color = ValueNotifier(Colors.red);
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: ModuleEntranceScope(
          motion: motion,
          child: Center(
            child: PageModule(
              distance: 100,
              child: ValueListenableBuilder(
                valueListenable: color,
                builder: (_, value, _) => ColoredBox(
                  color: value,
                  child: const SizedBox.square(dimension: 20),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    motion.reset();
    motion.start(const Rect.fromLTWH(0, 0, 800, 600));
    await tester.pump();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    for (final ms in [20, 80, 140]) {
      if (ms == 140) color.value = Colors.blue;
      await tester.pump(Duration(milliseconds: ms == 20 ? 20 : 60));
      final expected = Curves.easeOutCubic.transform(ms / 420);
      final center = tester.getCenter(find.byType(ColoredBox));
      expect(center.dx, closeTo(300 + 100 * expected, .01));
      final image = (await tester.runAsync(() => boundary.toImage()))!;
      final bytes = (await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      final pixel = (center.dy.round() * image.width + center.dx.round()) * 4;
      expect(bytes.getUint8(pixel + 3), closeTo(expected * 255, 1));
      final red = bytes.getUint8(pixel), blue = bytes.getUint8(pixel + 2);
      expect(blue > red, ms == 140);
      image.dispose();
    }
    await tester.pumpWidget(const SizedBox());
    motion.dispose();
    clock.dispose();
    color.dispose();
  });

  testWidgets('a third, offstage tab keeps its wrapper during a switch', (
    tester,
  ) async {
    final page = ValueNotifier(0);
    addTearDown(page.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ValueListenableBuilder(
          valueListenable: page,
          builder: (_, index, _) => RetainedPageSwitcher(
            index: index,
            itemCount: 3,
            builder: (_, page, _) => SizedBox.expand(key: ValueKey(page)),
          ),
        ),
      ),
    );
    page.value = 1;
    await tester.pumpAndSettle();
    page.value = 2;
    await tester.pump();
    final hidden = find.descendant(
      of: find.byKey(const ValueKey('retained-page-0'), skipOffstage: false),
      matching: find.byType(Offstage, skipOffstage: false),
      skipOffstage: false,
    );
    final wrapper = tester.widget<Offstage>(hidden);
    expect(wrapper.offstage, isTrue);
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.widget(hidden), same(wrapper));
    expect(find.byKey(const ValueKey(1)), findsOneWidget);
    expect(find.byKey(const ValueKey(2)), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey(1)), findsNothing);
  });

  testWidgets('adjacent previews skip both startup clocks', (tester) async {
    final motion = LaunchMotion(
      vsync: tester,
      settings: const LaunchSettings(),
    );
    await tester.pumpWidget(
      LaunchMotionScope(
        motion: motion,
        child: const LaunchEntranceRegion(
          enabled: false,
          child: LaunchReveal(child: LaunchCard(child: SizedBox())),
        ),
      ),
    );
    final wrappers = tester.widgetList<Opacity>(find.byType(Opacity)).toList();
    expect(wrappers, hasLength(2));
    motion.timeline.value = .3;
    motion.cards.value = .4;
    await tester.pump();
    expect(
      tester.widgetList<Opacity>(find.byType(Opacity)),
      orderedEquals(wrappers),
    );
    await tester.pumpWidget(const SizedBox());
    motion.dispose();
  });
}
