import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Keeps each cached category's scrolling independent of its page transition.
class SettingsCategoryViewport extends StatefulWidget {
  const SettingsCategoryViewport({
    super.key,
    required this.active,
    required this.scrollKey,
    required this.children,
  });

  final bool active;
  final Key scrollKey;
  final List<Widget> children;

  @override
  State<SettingsCategoryViewport> createState() =>
      _SettingsCategoryViewportState();
}

class _SettingsCategoryViewportState extends State<SettingsCategoryViewport> {
  final _pointers = <int>{};

  void _cancelPointers() {
    final pointers = _pointers.toList();
    _pointers.clear();
    for (final pointer in pointers) {
      GestureBinding.instance.cancelPointer(pointer);
    }
  }

  @override
  void didUpdateWidget(SettingsCategoryViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) _cancelPointers();
  }

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    final android = behavior.getPlatform(context) == TargetPlatform.android;
    return Listener(
      onPointerDown: (event) {
        if (widget.active) _pointers.add(event.pointer);
      },
      onPointerUp: (event) => _pointers.remove(event.pointer),
      onPointerCancel: (event) => _pointers.remove(event.pointer),
      child: ScrollConfiguration(
        // Android's stretch shader can drop the outgoing opacity layer on
        // Impeller. A scroll-position spring keeps the same content paintable.
        behavior: android ? behavior.copyWith(overscroll: false) : behavior,
        child: ListView(
          key: widget.scrollKey,
          primary: false,
          physics: android
              ? const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                )
              : null,
          padding: const EdgeInsets.only(bottom: 24),
          children: widget.children,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _cancelPointers();
    super.dispose();
  }
}
