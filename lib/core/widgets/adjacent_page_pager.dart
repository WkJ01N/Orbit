import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

typedef SwipeAvailability = bool Function();

class AdjacentPagePagerController {
  AdjacentPagePagerState? _state;

  Future<void> animateToPrevious({
    VoidCallback? onCommit,
    Future<void> Function()? onRebased,
  }) async => _state?._navigate(-1, onCommit: onCommit, onRebased: onRebased);

  Future<void> animateToNext({
    VoidCallback? onCommit,
    Future<void> Function()? onRebased,
  }) async => _state?._navigate(1, onCommit: onCommit, onRebased: onRebased);

  /// Previews a destination outside the three adjacent pages and commits it
  /// once the viewport transition is at rest.
  Future<void> animateToPage({
    required Widget child,
    required bool forward,
    required VoidCallback onCommit,
  }) async => _state?._jumpTo(child, forward ? 1 : -1, onCommit);

  void cancelInteraction() => _state?._cancelInteraction();

  void _attach(AdjacentPagePagerState state) => _state = state;

  void _detach(AdjacentPagePagerState state) {
    if (identical(_state, state)) _state = null;
  }
}

/// An interactive three-page viewport for continuous adjacent navigation.
class AdjacentPagePager extends StatefulWidget {
  const AdjacentPagePager({
    super.key,
    required this.pageKey,
    required this.child,
    this.previousChild,
    this.nextChild,
    this.controller,
    this.onSwipeToPrevious,
    this.onSwipeToNext,
    this.canSwipePrevious,
    this.canSwipeNext,
    this.onInteractionStart,
    this.onSwipeNavigationStart,
    this.reduceMotion = false,
  });

  final Object pageKey;
  final Widget child;
  final Widget? previousChild;
  final Widget? nextChild;
  final AdjacentPagePagerController? controller;
  final VoidCallback? onSwipeToPrevious;
  final VoidCallback? onSwipeToNext;
  final SwipeAvailability? canSwipePrevious;
  final SwipeAvailability? canSwipeNext;
  final VoidCallback? onInteractionStart;

  /// Called when a released drag starts navigating to an adjacent page.
  /// The settlement future completes even when navigation is interrupted.
  final void Function(int direction, Future<void> settled)?
  onSwipeNavigationStart;
  final bool reduceMotion;

  @override
  State<AdjacentPagePager> createState() => AdjacentPagePagerState();
}

class AdjacentPagePagerState extends State<AdjacentPagePager>
    with SingleTickerProviderStateMixin {
  static const _commitFraction = 0.25;
  static const _minFlingVelocity = 400.0;
  static const _spring = SpringDescription(
    mass: 1,
    stiffness: 400,
    damping: 38,
  );

  late final AnimationController _position = AnimationController.unbounded(
    vsync: this,
  );
  double _viewportWidth = 0;
  bool _settling = false;
  bool _ignoreDrag = false;
  int _generation = 0;
  int _settleDirection = 0;
  VoidCallback? _settleCommit;
  ({Widget child, int direction, Completer<void> finished})? _jump;
  bool _committingPageChange = false;
  Future<void>? _pageChangeFrame;
  int _navigationEpoch = 0;

  bool get _canGoPrevious =>
      widget.previousChild != null &&
      widget.onSwipeToPrevious != null &&
      (widget.canSwipePrevious?.call() ?? true);

  bool get _canGoNext =>
      widget.nextChild != null &&
      widget.onSwipeToNext != null &&
      (widget.canSwipeNext?.call() ?? true);

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
  }

  @override
  void didUpdateWidget(covariant AdjacentPagePager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
    if (oldWidget.pageKey != widget.pageKey) {
      if (!_committingPageChange) _cancelInteraction();
      _committingPageChange = false;
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    _position.dispose();
    super.dispose();
  }

  void _onDragStart(DragStartDetails details) {
    _ignoreDrag = _jump != null;
    if (_ignoreDrag) return;
    _navigationEpoch++;
    _generation++;
    _position.stop();
    // Rebase an almost-completed page before accepting a fresh drag. Both the
    // entering page and its neighbor keep their exact on-screen positions.
    if (_settling &&
        _settleDirection != 0 &&
        -_position.value * _settleDirection >= _viewportWidth * .5) {
      final direction = _settleDirection;
      _commit(direction, onCommit: _settleCommit);
      _position.value += direction * _viewportWidth;
    }
    _settling = false;
    _settleDirection = 0;
    _settleCommit = null;
    widget.onInteractionStart?.call();
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_ignoreDrag || _jump != null || _viewportWidth <= 0) return;
    var target = (_position.value + details.delta.dx).clamp(
      -_viewportWidth,
      _viewportWidth,
    );
    if (target > 0 && !_canGoPrevious) {
      target = math.min(32, target * 0.18);
    } else if (target < 0 && !_canGoNext) {
      target = math.max(-32, target * 0.18);
    }
    _position.value = target;
  }

  Future<void> _onDragEnd(DragEndDetails details) async {
    if (_ignoreDrag || _jump != null || _viewportWidth <= 0) return;
    final threshold = _viewportWidth * _commitFraction;
    final velocity = details.velocity.pixelsPerSecond.dx;
    // A decisive fling takes precedence over distance, including reversal.
    final direction = velocity.abs() >= _minFlingVelocity
        ? (velocity < 0 ? 1 : -1)
        : (_position.value.abs() >= threshold
              ? (_position.value < 0 ? 1 : -1)
              : 0);
    if (direction > 0 && _canGoNext || direction < 0 && _canGoPrevious) {
      final settled = _animate(direction, velocity: velocity);
      widget.onSwipeNavigationStart?.call(direction, settled);
      await settled;
    } else {
      await _animate(0, velocity: velocity);
    }
  }

  Future<void> _navigate(
    int direction, {
    VoidCallback? onCommit,
    Future<void> Function()? onRebased,
  }) async {
    final epoch = _navigationEpoch;
    final origin = widget.pageKey;
    while (mounted && epoch == _navigationEpoch && _viewportWidth > 0) {
      if (_jump case final jump?) {
        if (onRebased != null) return onRebased();
        await jump.finished.future;
        continue;
      }
      if (_pageChangeFrame case final frame?) {
        await frame;
        if (mounted &&
            epoch == _navigationEpoch &&
            widget.pageKey != origin &&
            onRebased != null) {
          return onRebased();
        }
        continue;
      }
      if (_settling && _settleDirection != 0 && onCommit == null) {
        // Rebase to the entering page without moving either visible page.
        // Clamp bursts to the three pages available in the viewport.
        final pendingDirection = _settleDirection;
        _generation++;
        _position.stop();
        _commit(pendingDirection, onCommit: _settleCommit);
        _settling = false;
        _settleDirection = 0;
        _settleCommit = null;
        _position.value = (_position.value + pendingDirection * _viewportWidth)
            .clamp(-_viewportWidth, _viewportWidth);
        continue;
      }
      if (direction < 0 && !_canGoPrevious || direction > 0 && !_canGoNext) {
        if (onRebased != null) return onRebased();
        await _animate(0);
        return;
      }
      widget.onInteractionStart?.call();
      // An absolute target belongs to the committed page. Retarget an active
      // spring without rebasing to the relative step it was about to commit.
      await _animate(
        direction,
        velocity: onCommit == null ? 0 : _position.velocity,
        onCommit: onCommit,
      );
      return;
    }
  }

  Future<void> _jumpTo(
    Widget child,
    int direction,
    VoidCallback onCommit,
  ) async {
    _cancelInteraction();
    widget.onInteractionStart?.call();
    if (widget.reduceMotion || _viewportWidth <= 0) {
      _commit(direction, onCommit: onCommit);
      return;
    }

    final jump = (
      child: _preview(child)!,
      direction: direction,
      finished: Completer<void>(),
    );
    _jump = jump;
    _settling = true;
    try {
      await _position
          .animateTo(
            1,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
          )
          .orCancel;
      if (mounted && identical(_jump?.finished, jump.finished)) {
        _commit(direction, onCommit: onCommit);
      }
    } on TickerCanceled {
      // This target was replaced or the viewport was disposed.
    } finally {
      if (mounted && identical(_jump?.finished, jump.finished)) {
        _jump = null;
        _resetPosition();
      }
      jump.finished.complete();
    }
  }

  Future<void> _animate(
    int direction, {
    double velocity = 0,
    VoidCallback? onCommit,
  }) async {
    final generation = ++_generation;
    _position.stop();
    _settling = true;
    _settleDirection = direction;
    _settleCommit = onCommit;
    final target = -direction * _viewportWidth;
    if (!widget.reduceMotion && (_position.value - target).abs() > .1) {
      try {
        await _position
            .animateWith(
              SpringSimulation(
                _spring,
                _position.value,
                target,
                velocity.clamp(-2400, 2400),
                tolerance: const Tolerance(distance: .2, velocity: 2),
              ),
            )
            .orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (!mounted || generation != _generation) return;
    if (direction != 0) _commit(direction, onCommit: onCommit);
    _resetPosition();
  }

  void _commit(int direction, {VoidCallback? onCommit}) {
    _committingPageChange = true;
    // Later requests must read the neighbors of the newly committed page.
    _pageChangeFrame ??= WidgetsBinding.instance.endOfFrame.then((_) {
      _pageChangeFrame = null;
      _committingPageChange = false;
    });
    if (onCommit != null) {
      onCommit();
    } else if (direction < 0) {
      widget.onSwipeToPrevious?.call();
    } else {
      widget.onSwipeToNext?.call();
    }
  }

  void _cancelInteraction() {
    _navigationEpoch++;
    _generation++;
    _position.stop();
    _jump = null;
    _committingPageChange = false;
    _resetPosition();
  }

  void _resetPosition() {
    _settling = false;
    _settleDirection = 0;
    _settleCommit = null;
    _position.value = 0;
  }

  void _onDragCancel() {
    if (!_ignoreDrag && !_settling) _animate(0);
  }

  Widget? _preview(Widget? child) => child == null
      ? null
      : TickerMode(
          enabled: false,
          child: IgnorePointer(
            child: ExcludeFocus(
              child: ExcludeSemantics(child: RepaintBoundary(child: child)),
            ),
          ),
        );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (_viewportWidth > 0 && width != _viewportWidth) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _cancelInteraction();
          });
        }
        _viewportWidth = width;
        final previous = _preview(widget.previousChild);
        final current = RepaintBoundary(child: widget.child);
        final next = _preview(widget.nextChild);
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: _onDragStart,
          onHorizontalDragUpdate: _onDragUpdate,
          onHorizontalDragEnd: _onDragEnd,
          onHorizontalDragCancel: _onDragCancel,
          child: AnimatedBuilder(
            animation: _position,
            builder: (context, _) {
              final jump = _jump;
              final offset = jump == null ? _position.value : 0.0;
              final progress = jump == null ? 0.0 : _position.value;
              final travel = math.min(width * .16, 56.0);
              return IgnorePointer(
                ignoring: _settling,
                child: ClipRect(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (previous != null)
                        Transform.translate(
                          key: const Key('adjacent-page-previous'),
                          offset: Offset(-width + offset, 0),
                          child: previous,
                        ),
                      Transform.translate(
                        key: const Key('adjacent-page-current'),
                        offset: Offset(
                          jump == null
                              ? offset
                              : -jump.direction * travel * progress * .45,
                          0,
                        ),
                        child: Opacity(opacity: 1 - progress, child: current),
                      ),
                      if (next != null)
                        Transform.translate(
                          key: const Key('adjacent-page-next'),
                          offset: Offset(width + offset, 0),
                          child: next,
                        ),
                      if (jump != null)
                        Transform.translate(
                          key: const Key('adjacent-page-jump-target'),
                          offset: Offset(
                            jump.direction * travel * (1 - progress),
                            0,
                          ),
                          child: Opacity(opacity: progress, child: jump.child),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}
