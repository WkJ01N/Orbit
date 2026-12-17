import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/widgets/orbit_scroll_behavior.dart';
import 'package:orbit/features/notices/campus_notices_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/providers/campus_notice_providers.dart';

const _indicatorHeight = 60.0;

/// A single drag drives the content, title and indicator. The app bar and
/// wallpaper stay outside this layer, including while the inbox is revealed.
class NoticePull extends StatefulWidget {
  const NoticePull({
    super.key,
    required this.child,
    required this.titleBlend,
    required this.threshold,
    required this.onRefresh,
  });
  final Widget child;
  final ValueNotifier<double> titleBlend;
  final int threshold;
  final RefreshCallback onRefresh;

  static ScrollPhysics? physics(BuildContext context) {
    final pull = context.findAncestorStateOfType<_NoticePullState>();
    return pull == null
        ? null
        : _PullPhysics(
            pull,
            parent: OrbitScrollBehavior.refreshPhysics(context),
          );
  }

  @override
  State<NoticePull> createState() => _NoticePullState();
}

// Let the body provide the resistance at the leading edge instead of applying
// both a scroll-position bounce and a translation to the same movement.
class _PullPhysics extends ScrollPhysics {
  const _PullPhysics(this.pull, {super.parent});
  final _NoticePullState pull;
  @override
  _PullPhysics applyTo(ScrollPhysics? ancestor) =>
      _PullPhysics(pull, parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    if (position.pixels <= position.minScrollExtent &&
        (offset > 0 || pull._tracking && pull._offset.value > 0)) {
      return 0;
    }
    return super.applyPhysicsToUserOffset(position, offset);
  }
}

class _NoticePullState extends State<NoticePull>
    with SingleTickerProviderStateMixin {
  static const _refreshDistance = 120.0;
  static const _resistance = .46;
  final _refresh = GlobalKey<RefreshIndicatorState>();
  late final _offset = AnimationController.unbounded(vsync: this)
    ..addListener(_updateTitle);
  int? _pointer;
  double _start = 0;
  double _travel = 0;
  double _releaseOffset = 0;
  bool _tracking = false;
  bool _armed = false;
  bool _opening = false;
  bool _refreshing = false;
  double get _limit => widget.threshold * _resistance;
  bool get _reduced => MediaQuery.disableAnimationsOf(context);
  Duration _duration(int ms) =>
      _reduced ? Duration.zero : Duration(milliseconds: ms);

  void _updateTitle() {
    final t = ((_offset.value / _limit - .62) / .38).clamp(0.0, 1.0);
    widget.titleBlend.value = Curves.easeInOut.transform(t);
  }

  void _down(PointerDownEvent e) {
    if (_opening || _refreshing) return;
    if (_pointer != null) {
      _end(cancelled: true);
      return;
    }
    _pointer = e.pointer;
    _start = e.position.dy;
    _tracking = false;
    _travel = 0;
  }

  bool _scroll(ScrollNotification n) {
    if (_pointer != null &&
        n.depth == 0 &&
        n.metrics.axis == Axis.vertical &&
        n is ScrollStartNotification &&
        n.dragDetails != null) {
      _tracking = n.metrics.extentBefore == 0;
    }
    return false;
  }

  void _move(PointerMoveEvent e) {
    if (!_tracking || _pointer != e.pointer) return;
    _travel = math.max(0, e.position.dy - _start);
    // Small finger tremors near the switch point should not toggle repeatedly.
    final armed = _travel >= widget.threshold - (_armed ? 14 : 0);
    if (armed && !_armed) unawaited(HapticFeedback.selectionClick());
    _armed = armed;
    final excess = math.max(0.0, _travel - widget.threshold);
    _offset.value = math.min(_travel * _resistance, _limit) + excess * .21;
  }

  void _end({bool cancelled = false}) {
    _pointer = null;
    if (!_tracking) return;
    _tracking = false;
    if (!cancelled && _armed) {
      unawaited(_open());
      return;
    }
    _armed = false;
    if (!cancelled && _travel >= _refreshDistance) {
      unawaited(_runRefresh());
    } else {
      _settle();
    }
  }

  TickerFuture _settle() => _offset.animateTo(
    0,
    duration: _duration(230),
    curve: Curves.easeOutCubic,
  );

  Future<void> _runRefresh() async {
    setState(() => _refreshing = true);
    _offset.animateTo(
      _indicatorHeight,
      duration: _duration(170),
      curve: Curves.easeOutCubic,
    );
    try {
      await _refresh.currentState?.show();
    } finally {
      if (mounted) {
        // Keep the spinner while retracting, without flashing the pull arrow.
        _settle().whenCompleteOrCancel(() => _refreshing = false);
      }
    }
  }

  Future<void> _open() async {
    _opening = true;
    _releaseOffset = _offset.value;
    try {
      await _offset
          .animateTo(
            context.size!.height,
            duration: _duration(275),
            curve: Curves.easeOutCubic,
          )
          .orCancel;
      if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
      final route = CampusNoticesPage.show(context, revealed: true);
      _offset.value = 0;
      await route;
    } on TickerCanceled {
      // The page was disposed while releasing the drag.
    } finally {
      _opening = false;
      _armed = false;
      if (mounted) _offset.value = 0;
    }
  }

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: (e) {
        if (e.pointer == _pointer) _end();
      },
      onPointerCancel: (e) {
        if (e.pointer == _pointer) _end(cancelled: true);
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: _scroll,
        child: AnimatedBuilder(
          animation: _offset,
          child: RefreshIndicator.noSpinner(
            key: _refresh,
            // Only release at the first stop may start a refresh. The native
            // viewport threshold would also arm on a deep drag or a rebound.
            notificationPredicate: (_) => false,
            onRefresh: widget.onRefresh,
            child: widget.child,
          ),
          builder: (context, child) {
            final y = _offset.value;
            final blend = widget.titleBlend.value;
            // The action must remain visible for as long as the finger is down,
            // including when the user pulls far beyond a low threshold.
            final fade = _opening
                ? ((y - _releaseOffset) / 100).clamp(0.0, 1.0)
                : 0.0;
            final indicatorSpace = _indicatorHeight * (1 - fade);
            return ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (blend > 0)
                    ClipRect(
                      clipper: _RevealedArea(math.max(0, y - indicatorSpace)),
                      child: Opacity(
                        opacity: blend,
                        child: Transform.translate(
                          offset: Offset(0, _reduced ? 0 : -12 * (1 - blend)),
                          child: const PrimaryScrollController.none(
                            child: IgnorePointer(
                              child: ExcludeSemantics(
                                child: CampusNoticesPage(preview: true),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (y > 0 && fade < 1)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: math.max(0, y - _indicatorHeight),
                      child: Center(
                        child: Opacity(
                          opacity: (y / 44).clamp(0.0, 1.0) * (1 - fade),
                          child: _PullIndicator(
                            progress: (y / (_refreshDistance * _resistance))
                                .clamp(0.0, 1.0),
                            armed: _armed,
                            refreshing: _refreshing,
                          ),
                        ),
                      ),
                    ),
                  Transform.translate(
                    key: const ValueKey('upcoming-surface'),
                    offset: Offset(0, y),
                    child: ClipRRect(
                      clipBehavior: y == 0 ? Clip.none : Clip.antiAlias,
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(math.min(20, y * .16)),
                      ),
                      child: child,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PullIndicator extends StatelessWidget {
  const _PullIndicator({
    required this.progress,
    required this.armed,
    required this.refreshing,
  });
  final double progress;
  final bool armed, refreshing;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final duration = reduced
        ? Duration.zero
        : const Duration(milliseconds: 160);
    return Semantics(
      liveRegion: true,
      label: armed
          ? l.noticeRelease
          : progress == 1 && !refreshing
          ? l.noticePull
          : MaterialLocalizations.of(context).refreshIndicatorSemanticLabel,
      child: SizedBox(
        height: _indicatorHeight,
        child: Center(
          child: AnimatedContainer(
            duration: duration,
            curve: Curves.easeOut,
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: armed
                  ? colors.primaryContainer
                  : colors.surfaceContainerHigh,
            ),
            child: AnimatedSwitcher(
              duration: duration,
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeIn,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: ScaleTransition(
                  scale: Tween(begin: .86, end: 1.0).animate(animation),
                  child: child,
                ),
              ),
              child: armed
                  ? Icon(
                      Icons.campaign_outlined,
                      key: const Key('pull-notices-icon'),
                      size: 28,
                      color: colors.onPrimaryContainer,
                    )
                  : SizedBox.square(
                      key: const Key('pull-refresh-icon'),
                      dimension: 41,
                      child: refreshing
                          ? _RefreshSpin(
                              color: colors.primary,
                              reduced: reduced,
                            )
                          : RefreshProgressIndicator(
                              value: progress * .75,
                              elevation: 0,
                              color: colors.primary,
                              backgroundColor: Colors.transparent,
                              indicatorMargin: EdgeInsets.zero,
                              indicatorPadding: const EdgeInsets.all(9.5),
                            ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RefreshSpin extends StatefulWidget {
  const _RefreshSpin({required this.color, required this.reduced});
  final Color color;
  final bool reduced;

  @override
  State<_RefreshSpin> createState() => _RefreshSpinState();
}

class _RefreshSpinState extends State<_RefreshSpin>
    with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1360),
    animationBehavior: AnimationBehavior.preserve,
  )..repeat();

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(9.5),
    child: RepaintBoundary(
      child: CustomPaint(
        key: const Key('pull-refresh-spin'),
        painter: _SpinPainter(_phase, widget.color, widget.reduced),
      ),
    ),
  );
}

// The centre advances at constant speed. Both ends keep moving clockwise
// through the minimum arc and across the wrap from phase 1 to 0.
@visibleForTesting
({double start, double sweep}) refreshArc(
  double phase, {
  bool reduced = false,
}) {
  const tau = 2 * math.pi;
  const full = .7875; // Same sweep as the fully drawn pull arrow.
  final length = reduced ? full : full - .33 * (1 - math.cos(tau * phase));
  // Material's pull arrow at value .75 starts near 202 degrees.
  final centre = 202 / 360 + full / 2 + (reduced ? 1 : 2) * phase;
  return (start: tau * (centre - length / 2), sweep: tau * length);
}

class _SpinPainter extends CustomPainter {
  _SpinPainter(this.phase, this.color, this.reduced) : super(repaint: phase);
  final Animation<double> phase;
  final Color color;
  final bool reduced;

  @override
  void paint(Canvas canvas, Size size) {
    final arc = refreshArc(phase.value, reduced: reduced);
    canvas.drawArc(
      Offset.zero & size,
      arc.start,
      arc.sweep,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_SpinPainter old) =>
      old.color != color || old.reduced != reduced || old.phase != phase;
}

class NewNoticeHint extends ConsumerWidget {
  const NewNoticeHint({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final visible = ref.watch(
      campusNoticesProvider.select((v) => v.newIds.isNotEmpty),
    );
    final reduced = MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: visible ? 1 : 0),
      duration: reduced ? Duration.zero : const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) {
        if (t == 0) return const SizedBox.shrink();
        return ClipRect(
          child: Align(
            heightFactor: t,
            alignment: Alignment.topCenter,
            child: FractionalTranslation(
              translation: Offset(0, t - 1),
              child: Opacity(opacity: t, child: child),
            ),
          ),
        );
      },
      child: Center(
        child: TextButton.icon(
          key: const Key('upcoming-new-notices'),
          onPressed: () => CampusNoticesPage.show(context),
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
          label: Text(AppLocalizations.of(context)!.noticeNewHint),
        ),
      ),
    );
  }
}

class _RevealedArea extends CustomClipper<Rect> {
  const _RevealedArea(this.height);
  final double height;
  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width, height);

  @override
  bool shouldReclip(_RevealedArea previous) => height != previous.height;
}
