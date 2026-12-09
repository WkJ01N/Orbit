import 'package:flutter/material.dart';

/// Gives two related actions equal space, with room for large or long labels.
class AdaptiveActionPair extends StatelessWidget {
  const AdaptiveActionPair({
    super.key,
    required this.first,
    required this.second,
  }) : _isDialog = false;

  const AdaptiveActionPair.dialog({
    super.key,
    required this.first,
    required this.second,
  }) : _isDialog = true;

  final Widget first;
  final Widget second;
  final bool _isDialog;

  @override
  Widget build(BuildContext context) {
    const gap = 8.0;
    final buttonWidth = MediaQuery.textScalerOf(context).scale(14) * (160 / 14);
    const preferredWidth = 400.0;
    Widget layout(double width) {
      if (width < buttonWidth * 2 + gap) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            first,
            const SizedBox(height: gap),
            second,
          ],
        );
      }

      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: first),
            const SizedBox(width: gap),
            Expanded(child: second),
          ],
        ),
      );
    }

    if (_isDialog) {
      // AlertDialog intrinsically sizes action children before layout.
      final theme = DialogTheme.of(context);
      final viewport = MediaQuery.sizeOf(context).width;
      final outside = theme.insetPadding?.horizontal ?? 80;
      final inside =
          theme.actionsPadding
              ?.resolve(Directionality.of(context))
              .horizontal ??
          48;
      final width =
          (viewport -
                  outside -
                  inside -
                  MediaQuery.viewInsetsOf(context).horizontal)
              .clamp(0.0, preferredWidth);
      return SizedBox(width: width, child: layout(width));
    }
    return SizedBox(
      width: preferredWidth,
      child: LayoutBuilder(
        builder: (context, constraints) => layout(constraints.maxWidth),
      ),
    );
  }
}
