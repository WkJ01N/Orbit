import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

class OrbitDetailCard extends StatelessWidget {
  const OrbitDetailCard({
    super.key,
    required this.color,
    required this.children,
  });

  final Color color;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: children,
        ),
      ),
    );
  }
}

class OrbitDetailRow extends StatelessWidget {
  const OrbitDetailRow({
    super.key,
    required this.icon,
    required this.child,
    this.label,
    this.textStyle,
  });

  final IconData icon;
  final Widget child;
  final String? label;
  final TextStyle? textStyle;

  static const _iconSize = 18.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = textStyle ?? theme.textTheme.bodyMedium;
    final fontSize = MediaQuery.textScalerOf(
      context,
    ).scale(style?.fontSize ?? 14);
    return Semantics(
      label: label,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          _DetailIconBaseline(
            // Digits, capitals and CJK ink sit about .35 em above the
            // alphabetic baseline. Align to the first line's ink center.
            baseline: _iconSize / 2 + fontSize * .35,
            child: Icon(
              icon,
              size: _iconSize,
              applyTextScaling: false,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: DefaultTextStyle.merge(style: style, child: child),
          ),
        ],
      ),
    );
  }
}

class _DetailIconBaseline extends SingleChildRenderObjectWidget {
  const _DetailIconBaseline({required this.baseline, required super.child});

  final double baseline;

  @override
  _RenderDetailIconBaseline createRenderObject(BuildContext context) =>
      _RenderDetailIconBaseline(baseline);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDetailIconBaseline renderObject,
  ) => renderObject.baseline = baseline;
}

class _RenderDetailIconBaseline extends RenderProxyBox {
  _RenderDetailIconBaseline(this._baseline);

  double _baseline;

  set baseline(double value) {
    if (value == _baseline) return;
    _baseline = value;
    markNeedsLayout();
  }

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) => _baseline;

  @override
  double computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => _baseline;
}
