import 'package:flutter/material.dart';

/// Keep Latin and fallback CJK line boxes centered in the same pill.
class SessionPillLabel extends StatelessWidget {
  const SessionPillLabel(
    this.label, {
    super.key,
    required this.color,
    this.fontWeight,
    this.compact = false,
    this.semanticLabel,
  });

  final String label;
  final Color color;
  final FontWeight? fontWeight;
  final bool compact;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall!;
    final size = MediaQuery.textScalerOf(context).scale(style.fontSize!);
    // 20dp at the default 11sp, or 16dp inside a compact grid cell.
    // A minimum lets longer labels wrap at accessibility text sizes.
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 8),
      constraints: BoxConstraints(
        minHeight: size * 16 / 11 + (compact ? 0 : 4),
      ),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          label,
          semanticsLabel: semanticLabel,
          textAlign: TextAlign.center,
          style: style.copyWith(
            color: color,
            fontWeight: fontWeight,
            height: 1.2,
            leadingDistribution: TextLeadingDistribution.even,
          ),
          textHeightBehavior: const TextHeightBehavior(
            applyHeightToFirstAscent: false,
            applyHeightToLastDescent: false,
            leadingDistribution: TextLeadingDistribution.even,
          ),
        ),
      ),
    );
  }
}
