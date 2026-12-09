import 'dart:ui' show SemanticsHitTestBehavior;

import 'package:flutter/material.dart';
import 'package:orbit/core/theme/layout_breakpoints.dart';

const _sheetMotion = AnimationStyle(
  duration: Duration(milliseconds: 280),
  reverseDuration: Duration(milliseconds: 210),
  curve: Curves.easeOutCubic,
  reverseCurve: Curves.easeInCubic,
);

/// Shows a bottom sheet on narrow screens and a centred [Dialog] on wider
/// ones (width >= [kNarrowDialogBreakpoint]).
///
/// [isScrollControlled] and [showDragHandle] only apply on narrow screens.
/// Both presentations keep the content above the keyboard.
Future<T?> showAdaptiveBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool? showDragHandle,
  double maxDialogWidth = 480,
}) {
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  final size = MediaQuery.sizeOf(context);
  if (size.width >= kNarrowDialogBreakpoint) {
    final navigator = Navigator.of(context, rootNavigator: true);
    final themes = InheritedTheme.capture(from: context, to: navigator.context);
    return navigator.push(
      _AdaptiveDialogRoute<T>(
        reduceMotion: reduceMotion,
        barrierColor:
            DialogTheme.of(context).barrierColor ??
            Theme.of(context).dialogTheme.barrierColor ??
            Colors.black54,
        barrierLabel: MaterialLocalizations.of(
          context,
        ).modalBarrierDismissLabel,
        pageBuilder: (context, animation, secondaryAnimation) => SafeArea(
          child: Semantics(
            hitTestBehavior: SemanticsHitTestBehavior.opaque,
            child: themes.wrap(
              Dialog(
                insetPadding: const EdgeInsets.symmetric(
                  horizontal: 40,
                  vertical: 32,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxDialogWidth),
                  child: Builder(builder: builder),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    useSafeArea: true,
    showDragHandle: showDragHandle,
    constraints: BoxConstraints(maxHeight: size.height * 0.88),
    sheetAnimationStyle: reduceMotion
        ? AnimationStyle.noAnimation
        : _sheetMotion,
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: MediaQuery.removeViewInsets(
        context: context,
        removeBottom: true,
        child: Builder(builder: builder),
      ),
    ),
  );
}

// showGeneralDialog uses RawDialogRoute but shares one duration in both
// directions. Give the exit its own duration so the barrier clears with it.
class _AdaptiveDialogRoute<T> extends RawDialogRoute<T> {
  _AdaptiveDialogRoute({
    required this.reduceMotion,
    required super.pageBuilder,
    required super.barrierColor,
    required super.barrierLabel,
  }) : super(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop);

  final bool reduceMotion;

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : const Duration(milliseconds: 220);

  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : const Duration(milliseconds: 160);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (reduceMotion || MediaQuery.disableAnimationsOf(context)) return child;
    final progress = animation.drive(CurveTween(curve: Curves.easeOutCubic));
    return FadeTransition(
      opacity: progress,
      child: ScaleTransition(
        scale: progress.drive(Tween<double>(begin: 0.94, end: 1)),
        child: child,
      ),
    );
  }
}
