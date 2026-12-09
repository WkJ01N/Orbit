import 'package:orbit/core/motion/page_module.dart';
import 'package:flutter/material.dart';
import 'package:orbit/core/widgets/section_header.dart';

/// A single spacing and divider policy for related settings.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    required this.title,
    required this.children,
    this.horizontalMargin = 16,
  });
  final String title;
  final List<Widget> children;
  final double horizontalMargin;

  ShapeBorder _contentClip(BuildContext context) {
    final shape =
        Theme.of(context).cardTheme.shape ??
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
    return shape is OutlinedBorder
        ? shape.copyWith(side: BorderSide.none)
        : shape;
  }

  Widget _divider(BuildContext context, Divider divider) => PageModule(
    child: Divider(
      key: divider.key,
      height: divider.height ?? 1,
      thickness: divider.thickness,
      indent: divider.indent ?? 16,
      endIndent: divider.endIndent ?? divider.indent ?? 16,
      color:
          divider.color ??
          Theme.of(context).colorScheme.outlineVariant.withValues(alpha: .7),
      radius: divider.radius,
    ),
  );

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(horizontalMargin, 0, horizontalMargin, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageModule(child: SectionHeader(title: title)),
        const SizedBox(height: 4),
        Stack(
          children: [
            const Positioned.fill(
              child: PageModule(
                surface: true,
                child: Card(
                  margin: EdgeInsets.zero,
                  clipBehavior: Clip.antiAlias,
                  child: SizedBox.expand(),
                ),
              ),
            ),
            Material(
              type: MaterialType.transparency,
              shape: _contentClip(context),
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final child in children)
                    child is Divider ? _divider(context, child) : child,
                ],
              ),
            ),
          ],
        ),
      ],
    ),
  );
}
