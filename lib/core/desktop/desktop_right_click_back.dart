import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Reserves secondary clicks for a control with its own context menu.
class DesktopSecondaryClickOptOut extends SingleChildRenderObjectWidget {
  const DesktopSecondaryClickOptOut({
    super.key,
    required this.enabled,
    required Widget super.child,
  });

  final bool enabled;

  @override
  RenderProxyBox createRenderObject(BuildContext context) =>
      _RenderSecondaryClickOptOut(enabled);

  @override
  void updateRenderObject(BuildContext context, RenderProxyBox renderObject) {
    (renderObject as _RenderSecondaryClickOptOut).enabled = enabled;
  }
}

class _RenderSecondaryClickOptOut extends RenderProxyBox {
  _RenderSecondaryClickOptOut(this.enabled);

  bool enabled;
}

/// Handles mouse right-clicks across the desktop navigator's entire overlay.
class DesktopRightClickBackHost extends StatefulWidget {
  const DesktopRightClickBackHost({
    super.key,
    required this.navigatorKey,
    required this.onRootBack,
    required this.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final VoidCallback onRootBack;
  final Widget child;

  @override
  State<DesktopRightClickBackHost> createState() =>
      _DesktopRightClickBackHostState();
}

class _DesktopRightClickBackHostState extends State<DesktopRightClickBackHost> {
  static const _clickSlop = 12.0;
  ({int pointer, Offset position})? _press;

  void _onDown(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.mouse ||
        event.buttons != kSecondaryMouseButton) {
      return;
    }
    _press = null;
    final hit = HitTestResult();
    WidgetsBinding.instance.hitTestInView(hit, event.position, event.viewId);
    if (hit.path.any(
      (entry) => switch (entry.target) {
        RenderEditable() || _RenderSecondaryClickOptOut(enabled: true) => true,
        // A decorated TextField can receive a context click outside its text.
        RenderTapRegion(:final groupId) when groupId == EditableText => true,
        _ => false,
      },
    )) {
      return;
    }
    _press = (pointer: event.pointer, position: event.position);
  }

  void _onMove(PointerMoveEvent event) {
    final press = _press;
    if (press != null &&
        press.pointer == event.pointer &&
        (event.buttons != kSecondaryMouseButton ||
            (event.position - press.position).distance > _clickSlop)) {
      _press = null;
    }
  }

  void _onCancel(PointerCancelEvent event) {
    if (_press?.pointer == event.pointer) _press = null;
  }

  void _onUp(PointerUpEvent event) {
    final press = _press;
    if (press == null || press.pointer != event.pointer) return;
    _press = null;
    if ((event.position - press.position).distance > _clickSlop) return;

    final navigator = widget.navigatorKey.currentState;
    if (navigator == null) return;
    if (navigator.canPop()) {
      unawaited(navigator.maybePop());
    } else {
      widget.onRootBack();
    }
  }

  @override
  Widget build(BuildContext context) => switch (Theme.of(context).platform) {
    TargetPlatform.windows ||
    TargetPlatform.macOS ||
    TargetPlatform.linux => Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerCancel: _onCancel,
      onPointerUp: _onUp,
      child: widget.child,
    ),
    _ => widget.child,
  };
}
