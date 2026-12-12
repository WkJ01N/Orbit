import 'package:orbit/core/motion/page_entrance.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/launch_settings.dart';

/// The configuration belongs to a route, including while that route exits.
class BackgroundRouteSnapshot {
  const BackgroundRouteSnapshot(this.owner, this.settings);
  final BackgroundPage owner;
  final BackgroundSettings settings;
  bool get hasBackground => settings.asset(owner) != null;
}

class BackgroundRouteObserver extends NavigatorObserver with ChangeNotifier {
  BackgroundPage Function()? mainPage;
  BackgroundSettings Function()? settingsSnapshot;
  final _routes = <Route<dynamic>>[];
  final _paintRoutes = <PageRoute<dynamic>>[];
  final _snapshots = <Route<dynamic>, BackgroundRouteSnapshot>{};
  PageRoute<dynamic>? _primary;
  bool _pending = false;
  bool _disposed = false;

  PageRoute<dynamic>? get _page =>
      _routes.whereType<PageRoute<dynamic>>().lastOrNull;
  bool get secondary => _page != null && _page != _primary;
  BackgroundSettings? get capturedSettings => snapshotFor(_page)?.settings;
  BackgroundPage get owner =>
      snapshotFor(_page)?.owner ?? mainPage?.call() ?? BackgroundPage.grid;

  BackgroundRouteSnapshot? snapshotFor(Route<dynamic>? route) =>
      route == _primary || route?.settings.name == 'orbit-background-editor'
      ? null
      : _snapshots[route];

  /// Navigator.didPop runs before the reverse animation. The media plane must
  /// continue to serve the exiting page until its overlay has been removed.
  BackgroundRouteSnapshot? get paintingSnapshot =>
      snapshotFor(_paintRoutes.lastOrNull);
  bool get editing =>
      _paintRoutes.lastOrNull?.settings.name == 'orbit-background-editor';
  bool get hasPaintedBackground => _paintRoutes.any((route) {
    if (route.settings.name == 'orbit-background-editor') return false;
    if (route == _primary) {
      return settingsSnapshot?.call().asset(
            mainPage?.call() ?? BackgroundPage.grid,
          ) !=
          null;
    }
    return _snapshots[route]?.hasBackground ?? false;
  });

  void _changed() {
    if (_pending || _disposed) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (!_disposed) notifyListeners();
    });
  }

  void _forget(Route<dynamic> route) {
    _snapshots.remove(route);
    _paintRoutes.remove(route);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    // Popups keep their own Material surfaces. Track their stack position for
    // didReplace, but leave the underlying wallpaper and page themes alone.
    if (route is! PageRoute<dynamic>) {
      _routes.add(route);
      return;
    }
    final origin = owner;
    final settings = capturedSettings ?? settingsSnapshot?.call();
    _routes.add(route);
    _primary ??= route;
    _paintRoutes.add(route);
    if (settings != null) {
      _snapshots[route] = BackgroundRouteSnapshot(
        route.settings.arguments is BackgroundPage
            ? route.settings.arguments as BackgroundPage
            : origin,
        settings,
      );
    }
    _changed();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    if (route is PageRoute<dynamic>) {
      route.completed.then((_) {
        if (_disposed) return;
        _forget(route);
        _changed();
      });
      _changed();
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    if (route is! PageRoute<dynamic>) return;
    _forget(route);
    _changed();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final snapshot = _snapshots[oldRoute];
    final index = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    final paintIndex = oldRoute is PageRoute<dynamic>
        ? _paintRoutes.indexOf(oldRoute)
        : -1;
    _routes.remove(oldRoute);
    if (oldRoute != null) _forget(oldRoute);
    if (newRoute != null) {
      _routes.insert(index < 0 ? _routes.length : index, newRoute);
      if (newRoute is PageRoute<dynamic>) {
        _paintRoutes.insert(
          paintIndex < 0 ? _paintRoutes.length : paintIndex,
          newRoute,
        );
        if (oldRoute == _primary) _primary = newRoute;
        if (snapshot != null) _snapshots[newRoute] = snapshot;
      }
    }
    if (oldRoute is PageRoute<dynamic> || newRoute is PageRoute<dynamic>) {
      _changed();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// A stable ancestor of Navigator; page-specific themes live inside each route.
class BackgroundRouteBinding
    extends InheritedNotifier<BackgroundRouteObserver> {
  const BackgroundRouteBinding({
    required BackgroundRouteObserver routes,
    required super.child,
    super.key,
  }) : super(notifier: routes);

  static BackgroundRouteObserver? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<BackgroundRouteBinding>()
      ?.notifier;
}

class _BackgroundRouteTheme extends StatefulWidget {
  const _BackgroundRouteTheme({required this.route, required this.child});
  final PageRoute<dynamic> route;
  final Widget child;

  @override
  State<_BackgroundRouteTheme> createState() => _BackgroundRouteThemeState();
}

class _BackgroundRouteThemeState extends State<_BackgroundRouteTheme> {
  BackgroundRouteSnapshot? _snapshot;
  Widget? _content;
  Widget? _wrapped;

  @override
  Widget build(BuildContext context) {
    final snapshot = BackgroundRouteBinding.maybeOf(
      context,
    )?.snapshotFor(widget.route);
    // MaterialPageRoute calls buildTransitions on each animation tick. Reuse
    // its themed content rather than copying ThemeData on every tick.
    if (_wrapped == null ||
        !identical(snapshot, _snapshot) ||
        !identical(widget.child, _content)) {
      _snapshot = snapshot;
      _content = widget.child;
      _wrapped = RepaintBoundary(
        child: snapshot == null
            ? widget.child
            : BackgroundPageTheme(
                settings: snapshot.settings,
                owner: snapshot.owner,
                child: PageEntranceHost(
                  index: snapshot.owner.index,
                  active: true,
                  startup: false,
                  secondary: true,
                  animateNavigationModules: false,
                  route: widget.route,
                  child: widget.child,
                ),
              ),
      );
    }
    return _wrapped!;
  }
}

/// Applies shared-axis motion to one composited page layer and leaves the
/// wallpaper plane beneath Navigator visible throughout the transition.
class BackgroundPageTransitionsBuilder extends PageTransitionsBuilder {
  const BackgroundPageTransitionsBuilder({
    required this.platform,
    this.style,
    this.duration,
    this.suppressed,
  });
  final TargetPlatform platform;
  final PageTransitionStyle Function()? style;
  final Duration? Function()? duration;
  final bool Function()? suppressed;

  PageTransitionStyle get _style =>
      style?.call() ?? PageTransitionStyle.slideFade;

  @override
  Duration get transitionDuration =>
      suppressed?.call() == true || _style == PageTransitionStyle.none
      ? Duration.zero
      : duration?.call() ?? const Duration(milliseconds: 240);

  @override
  Duration get reverseTransitionDuration => transitionDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return _BackgroundRouteMotion(
      route: route,
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      configuration: this,
      child: child,
    );
  }
}

class _BackgroundRouteMotion extends StatefulWidget {
  const _BackgroundRouteMotion({
    required this.route,
    required this.animation,
    required this.secondaryAnimation,
    required this.configuration,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final Animation<double> animation, secondaryAnimation;
  final BackgroundPageTransitionsBuilder configuration;
  final Widget child;

  @override
  State<_BackgroundRouteMotion> createState() => _BackgroundRouteMotionState();
}

class _BackgroundRouteMotionState extends State<_BackgroundRouteMotion>
    with WidgetsBindingObserver {
  final _contentKey = GlobalKey();
  late CurvedAnimation _primary = _curve(widget.animation);
  late CurvedAnimation _secondary = _curve(widget.secondaryAnimation);

  bool get _android => widget.configuration.platform == TargetPlatform.android;
  bool get _reduced =>
      MediaQuery.disableAnimationsOf(context) ||
      widget.configuration.transitionDuration == Duration.zero;
  bool get _nativeSlideGesture =>
      !_reduced && widget.configuration._style == PageTransitionStyle.slideFade;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  // Slide & fade uses Flutter's Android gesture builder below. Fade follows
  // the route's interactive clock, and no motion commits without a preview.
  @override
  bool handleStartBackGesture(PredictiveBackEvent event) {
    final route = widget.route;
    if (!_android ||
        event.isButtonEvent ||
        !route.isCurrent ||
        !route.popGestureEnabled ||
        _nativeSlideGesture) {
      return false;
    }
    route.handleStartBackGesture(progress: _reduced ? 1 : 1 - event.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent event) {
    widget.route.handleUpdateBackGestureProgress(
      progress: _reduced ? 1 : 1 - event.progress,
    );
  }

  @override
  void handleCancelBackGesture() => widget.route.handleCancelBackGesture();

  @override
  void handleCommitBackGesture() => widget.route.handleCommitBackGesture();

  CurvedAnimation _curve(Animation<double> parent) => CurvedAnimation(
    parent: parent,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void didUpdateWidget(_BackgroundRouteMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animation != oldWidget.animation) {
      _primary.dispose();
      _primary = _curve(widget.animation);
    }
    if (widget.secondaryAnimation != oldWidget.secondaryAnimation) {
      _secondary.dispose();
      _secondary = _curve(widget.secondaryAnimation);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduced = _reduced;
    final slides = widget.configuration._style == PageTransitionStyle.slideFade;
    final direction = Directionality.of(context) == TextDirection.ltr ? 1 : -1;
    return AnimatedBuilder(
      animation: Listenable.merge([
        _primary,
        _secondary,
        if (widget.route.navigator case final navigator?)
          navigator.userGestureInProgressNotifier,
      ]),
      child: KeyedSubtree(
        key: _contentKey,
        child: _BackgroundRouteTheme(route: widget.route, child: widget.child),
      ),
      builder: (context, child) {
        final interactive =
            slides && !reduced && widget.route.popGestureInProgress;
        final entering = _primary.value;
        final covering = _secondary.value;
        final hidden =
            widget.secondaryAnimation.status == AnimationStatus.forward ||
            widget.secondaryAnimation.isCompleted ||
            widget.animation.status == AnimationStatus.reverse;
        final opacity = reduced
            ? (hidden ? 0.0 : 1.0)
            : interactive
            ? 1.0
            : entering * (1 - covering);
        final shift = reduced || interactive || !slides
            ? 0.0
            : direction * (12 * (1 - entering) - 6 * covering);
        final content = FadeTransition(
          opacity: AlwaysStoppedAnimation(opacity),
          child: Transform.translate(offset: Offset(shift, 0), child: child),
        );
        if (reduced || !slides || !_android) {
          return content;
        }
        // Keep the system gesture detector mounted. The fallback receives
        // settled clocks so it contributes no extra motion during a normal pop.
        return const PredictiveBackPageTransitionsBuilder(
          fallbackColor: Colors.transparent,
        ).buildTransitions(
          widget.route,
          context,
          interactive ? widget.animation : kAlwaysCompleteAnimation,
          interactive ? widget.secondaryAnimation : kAlwaysDismissedAnimation,
          content,
        );
      },
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _primary.dispose();
    _secondary.dispose();
    super.dispose();
  }
}
