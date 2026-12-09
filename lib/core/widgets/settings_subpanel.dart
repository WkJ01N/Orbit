import 'package:flutter/material.dart';
import 'package:orbit/core/background/background_scope.dart';

/// Inset surface for controls governed by a preceding setting.
class SettingsSubpanel extends StatelessWidget {
  const SettingsSubpanel({
    super.key,
    required this.child,
    this.expanded = true,
    this.enabled = true,
    this.margin = const EdgeInsets.fromLTRB(12, 4, 12, 12),
    this.padding = const EdgeInsets.symmetric(vertical: 8),
  });

  final Widget child;
  final bool expanded;
  final bool enabled;
  final EdgeInsetsGeometry margin;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (reduceMotion && !expanded) return const SizedBox.shrink();

    const duration = Duration(milliseconds: 180);
    final opacity = expanded ? (enabled ? 1.0 : .62) : 0.0;
    final surface = Theme.of(
      context,
    ).colorScheme.surfaceContainerHighest.withValues(alpha: .45);
    final panel = IgnorePointer(
      ignoring: !expanded || !enabled,
      child: ExcludeFocus(
        excluding: !expanded || !enabled,
        child: ExcludeSemantics(
          excluding: !expanded,
          child: Padding(
            padding: margin,
            child: Material(
              color: BackgroundPageScope.surface(context, surface),
              borderRadius: const BorderRadius.all(Radius.circular(12)),
              clipBehavior: Clip.antiAlias,
              child: Padding(padding: padding, child: child),
            ),
          ),
        ),
      ),
    );
    if (reduceMotion) return Opacity(opacity: opacity, child: panel);

    // Align changes the target height while retaining the outgoing controls
    // long enough to fade them. Clip at the interpolated outer height.
    return ClipRect(
      child: AnimatedSize(
        duration: duration,
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: expanded ? 1 : 0,
          child: AnimatedOpacity(
            duration: duration,
            curve: Curves.easeOutCubic,
            opacity: opacity,
            child: panel,
          ),
        ),
      ),
    );
  }
}
