import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

const _entryDuration = Duration(milliseconds: 240);
const _exitDuration = Duration(milliseconds: 180);
const _messageAnimationStyle = AnimationStyle(
  duration: _entryDuration,
  reverseDuration: _exitDuration,
);

/// Retains ScaffoldMessenger's queue/timers while advancing motion by painted
/// frames, so a slow course refresh cannot skip its whole animation.
class AppScaffoldMessenger extends ScaffoldMessenger {
  const AppScaffoldMessenger({
    super.key,
    required super.child,
    this.routeObserver,
  });
  final AppMessageRouteObserver? routeObserver;

  @override
  ScaffoldMessengerState createState() => _AppScaffoldMessengerState();
}

/// A dialog's pop future completes before its overlay finishes exiting.
/// Keep feedback's entry clock paused until those overlays are gone.
class AppMessageRouteObserver extends NavigatorObserver {
  final _exiting = <TransitionRoute<dynamic>>{};
  bool get hasExitingOverlay => _exiting.isNotEmpty;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute<dynamic>) {
      _exiting.add(route);
      route.completed.whenComplete(() => _exiting.remove(route));
    }
  }

  Future<void> waitForOverlays() async {
    while (_exiting.isNotEmpty) {
      await Future.wait(_exiting.map((route) => route.completed).toList());
    }
  }
}

class _AppScaffoldMessengerState extends ScaffoldMessengerState {
  AnimationController? _messageAnimation;
  Ticker? _motionTicker;
  Object? _pendingEntry;
  SnackBarClosedReason? _exitReason;
  AppMessageRouteObserver? get _routes =>
      (widget as AppScaffoldMessenger).routeObserver;

  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> _showMessage(
    _AppSnackBar message,
  ) {
    final exitReason = _exitReason;
    if (exitReason != null) removeCurrentSnackBar(reason: exitReason);
    // ScaffoldMessenger shares one controller across the queue. Keep its style
    // stable so a change to reduced motion cannot replace it mid-queue.
    return showSnackBar(
      message,
      snackBarAnimationStyle: _messageAnimationStyle,
    );
  }

  void _attachAnimation(AnimationController motion) {
    if (identical(_messageAnimation, motion)) return;
    _messageAnimation = motion;
    motion.addStatusListener(_pauseEntry);
    _pauseEntry(motion.status);
  }

  void _pauseEntry(AnimationStatus status) {
    final motion = _messageAnimation!;
    if (status != AnimationStatus.forward || !motion.isAnimating) return;
    // The native queue starts forwarding at zero when a message reaches its
    // head. Pause here, before a native frame can advance it.
    motion.stop();
    _pendingEntry = Object();
  }

  void _beginEntry(Object entry) {
    if (!identical(_pendingEntry, entry)) return;
    _pendingEntry = null;
    final motion = _messageAnimation!;
    if (MediaQuery.disableAnimationsOf(context)) {
      motion.value = 1;
      return;
    }
    _play(_entryDuration, (progress) {
      motion.value = Curves.easeOutCubic.transform(progress);
    });
  }

  void _stopMotion() {
    _motionTicker?.dispose();
    _motionTicker = null;
  }

  void _play(Duration duration, ValueChanged<double> update) {
    var previous = Duration.zero;
    var played = Duration.zero;
    _motionTicker = createTicker((elapsed) {
      // An expensive course refresh must not consume the entire animation
      // between two painted frames. Catch up by at most 32 ms per frame.
      final delta = (elapsed - previous).inMicroseconds.clamp(0, 32000);
      previous = elapsed;
      played += Duration(microseconds: delta);
      final progress = MediaQuery.disableAnimationsOf(context)
          ? 1.0
          : (played.inMicroseconds / duration.inMicroseconds).clamp(0.0, 1.0);
      if (progress == 1) _stopMotion();
      if (progress > 0) update(progress);
    })..start();
  }

  @override
  void hideCurrentSnackBar({
    SnackBarClosedReason reason = SnackBarClosedReason.hide,
  }) {
    if (_exitReason != null) return;
    final motion = _messageAnimation;
    if (motion == null || motion.isDismissed) {
      super.hideCurrentSnackBar(reason: reason);
      return;
    }
    if (MediaQuery.disableAnimationsOf(context) || motion.value == 0) {
      removeCurrentSnackBar(reason: reason);
      return;
    }
    // Drive intermediate values without reaching dismissed: remove only after
    // the last exit frame so native closed reasons and queue advancement agree.
    // This also avoids Flutter's immediate-removal assistive-navigation branch.
    _stopMotion();
    _pendingEntry = null;
    _exitReason = reason;
    final initial = motion.value;
    _play(_exitDuration, (progress) {
      if (progress == 1) {
        removeCurrentSnackBar(reason: reason);
      } else {
        motion.value = initial * (1 - Curves.easeInCubic.transform(progress));
      }
    });
  }

  @override
  void removeCurrentSnackBar({
    SnackBarClosedReason reason = SnackBarClosedReason.remove,
  }) {
    _stopMotion();
    _pendingEntry = null;
    _exitReason = null;
    super.removeCurrentSnackBar(reason: reason);
  }

  @override
  void dispose() {
    _stopMotion();
    _messageAnimation?.removeStatusListener(_pauseEntry);
    super.dispose();
  }
}

/// ScaffoldMessenger owns the queue and timers, including cancellation on actions.
extension AppSnackBarMessenger on ScaffoldMessengerState {
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showAppSnackBar(
    SnackBar message, {
    bool isError = false,
  }) {
    final messenger = this;
    if (messenger is _AppScaffoldMessengerState) {
      return messenger._showMessage(
        _AppSnackBar(message, isError: isError, owner: messenger),
      );
    }
    return showSnackBar(
      _AppSnackBar(message, isError: isError),
      snackBarAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : _messageAnimationStyle,
    );
  }
}

class _AppSnackBar extends SnackBar {
  _AppSnackBar(
    SnackBar source, {
    Animation<double>? motion,
    Key? fallbackKey,
    bool isError = false,
    this.owner,
  }) : super(
         key: source.key ?? fallbackKey,
         content: source.content,
         action: source.action,
         backgroundColor: source.backgroundColor,
         elevation: source.elevation,
         shape: source.shape,
         margin: source.margin,
         padding: source.padding,
         width: source.width,
         behavior: SnackBarBehavior.floating,
         showCloseIcon: source.showCloseIcon ?? true,
         closeIconColor: source.closeIconColor,
         duration: Duration(
           seconds:
               source.action != null ||
                   isError ||
                   source.duration == const Duration(seconds: 6)
               ? 6
               : 4,
         ),
         persist: false,
         animation: motion,
         actionOverflowThreshold: source.actionOverflowThreshold,
         dismissDirection: source.dismissDirection,
         clipBehavior: source.clipBehavior,
         hitTestBehavior: source.hitTestBehavior,
         onVisible: source.onVisible,
       );
  final _AppScaffoldMessengerState? owner;

  @override
  SnackBar withAnimation(Animation<double> newAnimation, {Key? fallbackKey}) {
    if (newAnimation is AnimationController) {
      owner?._attachAnimation(newAnimation);
    }
    return _AppSnackBar(
      this,
      motion: newAnimation,
      fallbackKey: fallbackKey,
      owner: owner,
    );
  }

  @override
  State<SnackBar> createState() => _AppMessageState();
}

class _AppMessageState extends State<SnackBar> {
  var _dismissKey = UniqueKey();

  @override
  void initState() {
    super.initState();
    _scheduleEntry();
  }

  @override
  void didUpdateWidget(SnackBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _dismissKey = UniqueKey();
    _scheduleEntry();
  }

  void _scheduleEntry() {
    final message = widget as _AppSnackBar;
    final owner = message.owner;
    final entry = owner?._pendingEntry;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !identical(widget, message)) return;
      message.onVisible?.call();
      if (entry == null || owner == null) return;
      await owner._routes?.waitForOverlays();
      if (mounted && identical(widget, message)) owner._beginEntry(entry);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bar = theme.snackBarTheme;
    final colors = theme.colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    void close(SnackBarClosedReason reason) =>
        ScaffoldMessenger.of(context).hideCurrentSnackBar(reason: reason);
    final controls = [
      if (widget.action != null)
        TextButtonTheme(
          data: TextButtonThemeData(
            style: TextButton.styleFrom(
              foregroundColor: bar.actionTextColor ?? colors.inversePrimary,
            ),
          ),
          child: widget.action!,
        ),
      if (widget.showCloseIcon ?? true)
        IconButton(
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          color:
              widget.closeIconColor ??
              bar.closeIconColor ??
              bar.contentTextStyle?.color ??
              colors.onInverseSurface,
          onPressed: () => close(SnackBarClosedReason.dismiss),
          icon: const Icon(Icons.close),
        ),
    ];
    final surface = Material(
      color:
          widget.backgroundColor ??
          bar.backgroundColor ??
          colors.inverseSurface,
      elevation: widget.elevation ?? bar.elevation ?? 3,
      shape:
          widget.shape ??
          bar.shape ??
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      clipBehavior: widget.clipBehavior,
      child: Padding(
        padding: widget.padding ?? const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final content = DefaultTextStyle(
              style:
                  bar.contentTextStyle ??
                  TextStyle(color: colors.onInverseSurface),
              child: widget.content,
            );
            final actions = Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: controls,
            );
            return constraints.maxWidth < 360 && widget.action != null
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [content, actions],
                  )
                : Row(
                    children: [
                      Expanded(child: content),
                      actions,
                    ],
                  );
          },
        ),
      ),
    );
    final message = Semantics(
      container: true,
      liveRegion: true,
      onDismiss: () => close(SnackBarClosedReason.dismiss),
      child: Dismissible(
        key: _dismissKey,
        direction:
            widget.dismissDirection ??
            bar.dismissDirection ??
            DismissDirection.down,
        resizeDuration: null,
        onDismissed: (_) => ScaffoldMessenger.of(
          context,
        ).removeCurrentSnackBar(reason: SnackBarClosedReason.swipe),
        child: surface,
      ),
    );
    final framed = Padding(
      padding:
          widget.margin ??
          bar.insetPadding ??
          const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: widget.width == null
          ? message
          : SizedBox(width: widget.width, child: message),
    );
    if (reduce) return framed;
    final animation = widget.animation!;
    final owner = (widget as _AppSnackBar).owner;
    return AnimatedBuilder(
      animation: animation,
      child: framed,
      builder: (context, child) {
        final progress = owner != null
            ? animation.value
            : switch (animation.status) {
                AnimationStatus.reverse => Curves.easeInCubic.flipped.transform(
                  animation.value,
                ),
                _ => Curves.easeOutCubic.transform(animation.value),
              };
        return Opacity(
          // Paint the initial surface almost transparently to warm its first
          // raster frame before starting the animation clock.
          // At .001, the renderer rounds alpha to zero and skips paint.
          opacity: owner?._pendingEntry != null && progress == 0
              ? .01
              : progress,
          child: Transform.translate(
            offset: Offset(0, 16 * (1 - progress)),
            child: child,
          ),
        );
      },
    );
  }
}
