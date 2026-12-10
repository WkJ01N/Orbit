import 'package:flutter/material.dart';

class OrbitScrollBehavior extends MaterialScrollBehavior {
  const OrbitScrollBehavior();

  static ScrollPhysics refreshPhysics(BuildContext context) =>
      ScrollConfiguration.of(context).getPlatform(context) ==
          TargetPlatform.android
      ? const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics())
      : const AlwaysScrollableScrollPhysics();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    if (getPlatform(context) == TargetPlatform.android) {
      return const _ContentBouncingScrollPhysics(
        parent: RangeMaintainingScrollPhysics(),
      );
    }
    return super.getScrollPhysics(context);
  }

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    // Use the scroll-position spring without adding a stretch shader layer.
    if (getPlatform(context) == TargetPlatform.android) return child;
    return super.buildOverscrollIndicator(context, child, details);
  }
}

class _ContentBouncingScrollPhysics extends BouncingScrollPhysics {
  const _ContentBouncingScrollPhysics({super.parent});

  @override
  _ContentBouncingScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _ContentBouncingScrollPhysics(parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    // Primary ListViews can supply AlwaysScrollableScrollPhysics themselves.
    if (position.minScrollExtent == position.maxScrollExtent) return 0;
    return super.applyPhysicsToUserOffset(position, offset);
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (!position.outOfRange &&
        position.minScrollExtent == position.maxScrollExtent) {
      return null;
    }
    return super.createBallisticSimulation(position, velocity);
  }
}
