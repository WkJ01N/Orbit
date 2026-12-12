import 'dart:ui' show SemanticsHitTestBehavior;

import 'package:flutter/material.dart';
import 'package:orbit/core/theme/layout_breakpoints.dart';

const _sheetMotion = AnimationStyle(
  duration: Duration(milliseconds: 280),
  reverseDuration: Duration(milliseconds: 210),
  curve: Curves.easeOutCubic,
  reverseCurve: Curves.easeInCubic,
);

const _sheetRadius = Radius.circular(24);

class OrbitBottomSheetHandle extends StatelessWidget {
  const OrbitBottomSheetHandle({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10, bottom: 12),
    child: Center(
      heightFactor: 1,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: Theme.of(context).colorScheme.outlineVariant,
          shape: const StadiumBorder(),
        ),
        child: const SizedBox(width: 36, height: 4),
      ),
    ),
  );
}

/// Shows a bottom sheet on narrow screens and a centred [Dialog] on wider
/// ones (width >= [kNarrowDialogBreakpoint]).
///
/// Both presentations keep the content above the keyboard. The narrow sheet
/// provides its own handle above the content when [showHandle] is true.
/// Set [guardDragDismissal] for forms that use [PopScope] to veto dismissal.
Future<T?> showAdaptiveBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
  bool showHandle = true,
  bool guardDragDismissal = false,
  double maxHeightFactor = 0.88,
  double maxDialogWidth = 480,
  Color? dialogBackgroundColor,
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
                backgroundColor: dialogBackgroundColor,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.all(_sheetRadius),
                ),
                clipBehavior: Clip.antiAlias,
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
    // Flutter's built-in drag closes via Navigator.pop, bypassing PopScope.
    enableDrag: !guardDragDismissal,
    showDragHandle: false,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: _sheetRadius),
    ),
    clipBehavior: Clip.antiAlias,
    constraints: BoxConstraints(maxHeight: size.height * maxHeightFactor),
    sheetAnimationStyle: reduceMotion
        ? AnimationStyle.noAnimation
        : _sheetMotion,
    builder: (context) => _SheetScrollScope(
      guardDragDismissal: guardDragDismissal,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: MediaQuery.removeViewInsets(
          context: context,
          removeBottom: true,
          child: SafeArea(
            top: false,
            left: false,
            right: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showHandle) const OrbitBottomSheetHandle(),
                Flexible(child: Builder(builder: builder)),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _SheetScrollScope extends StatefulWidget {
  const _SheetScrollScope({
    required this.guardDragDismissal,
    required this.child,
  });

  final bool guardDragDismissal;
  final Widget child;

  @override
  State<_SheetScrollScope> createState() => _SheetScrollScopeState();
}

class _SheetScrollScopeState extends State<_SheetScrollScope> {
  BottomSheet? _draggedSheet;
  bool _canPullSheet = false;

  @override
  Widget build(BuildContext context) => ScrollConfiguration(
    behavior: ScrollConfiguration.of(
      context,
    ).copyWith(physics: const ClampingScrollPhysics(), overscroll: false),
    child: NotificationListener<ScrollNotification>(
      onNotification: _handleScroll,
      child: widget.guardDragDismissal
          ? GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onVerticalDragUpdate: (details) =>
                  _moveSheet(-details.delta.dy, details),
              onVerticalDragEnd: (details) =>
                  _finishDrag(details, allowClosing: true),
              onVerticalDragCancel: () =>
                  _finishDrag(DragEndDetails(), allowClosing: false),
              child: widget.child,
            )
          : widget.child,
    ),
  );

  bool _handleScroll(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axisDirection != AxisDirection.down) {
      return false;
    }
    switch (notification) {
      case ScrollStartNotification(
        :final metrics,
        dragDetails: DragStartDetails(),
      ):
        _canPullSheet = metrics.pixels <= metrics.minScrollExtent;
      case OverscrollNotification(
            overscroll: final delta,
            dragDetails: final details?,
          )
          when _canPullSheet && delta < 0:
        _moveSheet(delta, details);
      case ScrollUpdateNotification(dragDetails: final details?):
        _canPullSheet = false;
        _finishDrag(
          DragEndDetails(globalPosition: details.globalPosition),
          allowClosing: false,
        );
      case ScrollEndNotification(:final dragDetails):
        _canPullSheet = false;
        _finishDrag(
          dragDetails ?? DragEndDetails(),
          allowClosing: dragDetails != null,
        );
    }
    return false;
  }

  void _moveSheet(double delta, DragUpdateDetails details) {
    final sheet =
        _draggedSheet ?? context.findAncestorWidgetOfExactType<BottomSheet>();
    final animation = sheet?.animationController;
    final height = context.size?.height ?? 0;
    if (sheet == null ||
        animation == null ||
        height <= 0 ||
        animation.status == AnimationStatus.reverse) {
      return;
    }
    // A long scroll view wins the drag. Pass its clamped top-edge movement
    // to the sheet's own animation once the scroll view cannot move further.
    if (_draggedSheet == null) {
      _draggedSheet = sheet;
      sheet.onDragStart?.call(
        DragStartDetails(globalPosition: details.globalPosition),
      );
    }
    animation.value += delta / height;
  }

  Future<void> _finishDrag(
    DragEndDetails details, {
    required bool allowClosing,
  }) async {
    final sheet = _draggedSheet;
    _draggedSheet = null;
    final animation = sheet?.animationController;
    if (sheet == null ||
        animation == null ||
        animation.status == AnimationStatus.reverse) {
      return;
    }

    // Match Flutter's direct sheet drag: a quick flick or halfway pull closes.
    final velocity = details.velocity.pixelsPerSecond.dy;
    final closing = allowClosing && (velocity > 700 || animation.value < .5);
    sheet.onDragEnd?.call(details, isClosing: closing);
    if (!closing) {
      animation.forward();
    } else if (!widget.guardDragDismissal) {
      sheet.onClosing();
    } else {
      final route = ModalRoute.of(context)!;
      if (route.isCurrent) await Navigator.maybePop(context);
      // maybePop also reports a veto as handled. Restore the sheet beneath
      // any confirmation dialog if the route is still on the stack.
      if (mounted && route.isActive) animation.forward();
    }
  }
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
