import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/launch_settings.dart';
import 'package:orbit/providers/background_providers.dart';
import 'package:orbit/providers/launch_providers.dart';
import 'package:orbit/providers/navigation_providers.dart';
import 'package:orbit/core/background/background_media.dart';
import 'package:orbit/core/background/background_routes.dart';

export 'package:orbit/core/background/background_routes.dart';

class BackgroundHost extends ConsumerStatefulWidget {
  const BackgroundHost({required this.routes, required this.child, super.key});
  final BackgroundRouteObserver routes;
  final Widget child;
  @override
  ConsumerState<BackgroundHost> createState() => _BackgroundHostState();
}

class _BackgroundHostState extends ConsumerState<BackgroundHost> {
  BackgroundMedia? _media;

  @override
  Widget build(BuildContext context) {
    final routes = widget.routes;
    final savedSettings =
        ref.watch(backgroundSettingsProvider.select((s) => s.valueOrNull)) ??
        const BackgroundSettings();
    final index = ref.watch(appNavIndexProvider);
    final style = ref.watch(pageTransitionSuppressedProvider)
        ? PageTransitionStyle.none
        : ref.watch(
            launchSettingsProvider.select((s) => s.pageTransitionStyle),
          );
    return BackgroundRouteBinding(
      routes: routes,
      child: ListenableBuilder(
        listenable: routes,
        builder: (context, _) {
          final snapshot = routes.paintingSnapshot;
          final settings = snapshot?.settings ?? savedSettings;
          final owner = snapshot != null
              ? snapshot.owner
              : BackgroundPage.values[index.clamp(0, 3)];
          final page = settings.enabled ? settings.resolved(owner) : null;
          final asset = page == null ? null : settings.assets[page.assetId];
          final identity = asset == null
              ? 'none'
              : settings.continuityKey(owner);
          // Shared tabs and captured routes can reuse the exact media subtree.
          // Its own dependencies still handle size, brightness and lifecycle.
          if (asset == null || page == null) {
            _media = null;
          } else {
            final key = ValueKey(identity);
            final service = ref.read(backgroundAssetServiceProvider);
            final active = !routes.editing;
            final old = _media;
            if (old == null ||
                old.key != key ||
                old.asset != asset ||
                old.framing != page.framing ||
                old.service != service ||
                old.animate != settings.animate ||
                old.active != active) {
              _media = BackgroundMedia(
                key: key,
                asset: asset,
                framing: page.framing,
                service: service,
                animate: settings.animate,
                active: active,
              );
            }
          }
          return ColoredBox(
            color: Theme.of(context).colorScheme.surface,
            child: Stack(
              fit: StackFit.expand,
              children: [
                BackgroundTransition(
                  identity: identity,
                  page: owner.index,
                  style: style,
                  child:
                      _media ??
                      const SizedBox.expand(key: ValueKey('background-none')),
                ),
                widget.child,
              ],
            ),
          );
        },
      ),
    );
  }
}

class BackgroundTransition extends StatefulWidget {
  const BackgroundTransition({
    super.key,
    required this.identity,
    required this.page,
    required this.child,
    this.style = PageTransitionStyle.slideFade,
  });
  final String identity;
  final int page;
  final PageTransitionStyle style;
  final Widget child;
  @override
  State<BackgroundTransition> createState() => _BackgroundTransitionState();
}

class _BackgroundTransitionState extends State<BackgroundTransition>
    with SingleTickerProviderStateMixin {
  late final _controller =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 260),
        value: 1,
      )..addStatusListener((s) {
        if (s == AnimationStatus.completed && _previous != null) {
          setState(() => _previous = null);
        }
      });
  Widget? _previous;
  String? _previousIdentity;
  int _direction = 1;
  @override
  void didUpdateWidget(BackgroundTransition old) {
    super.didUpdateWidget(old);
    if (widget.style == PageTransitionStyle.none ||
        MediaQuery.disableAnimationsOf(context)) {
      if (_previous != null || _controller.isAnimating) {
        _previous = null;
        _controller.value = 1;
      }
    } else if (old.identity != widget.identity) {
      _previous = old.child;
      _previousIdentity = old.identity;
      _direction = widget.page >= old.page ? 1 : -1;
      _controller.forward(from: 0);
    } else if (old.page != widget.page && _controller.isAnimating) {
      _previous = null;
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final slides = widget.style == PageTransitionStyle.slideFade;
    // BackgroundMedia already isolates the whole cropped texture and overlay.
    Widget plane(Widget child) =>
        child is BackgroundMedia ? child : RepaintBoundary(child: child);
    final incomingPlane = plane(widget.child);
    final outgoingPlane = _previous == null ? null : plane(_previous!);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final progress = reduceMotion
            ? 1.0
            : Curves.easeOutCubic.transform(_controller.value);
        Widget layer(Widget child, String identity, {required bool incoming}) =>
            KeyedSubtree(
              key: ValueKey(identity),
              child: Opacity(
                opacity: incoming ? 1 : 1 - progress,
                child: Transform.translate(
                  offset: Offset(
                    !slides
                        ? 0
                        : incoming
                        ? _direction * (1 - progress) * 14
                        : -_direction * progress * 6,
                    0,
                  ),
                  child: Transform.scale(
                    scale: incoming && slides ? .996 + progress * .004 : 1,
                    child: child,
                  ),
                ),
              ),
            );
        return Stack(
          fit: StackFit.expand,
          children: [
            layer(incomingPlane, widget.identity, incoming: true),
            if (outgoingPlane != null && progress < 1)
              layer(outgoingPlane, _previousIdentity!, incoming: false),
          ],
        );
      },
    );
  }
}
