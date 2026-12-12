import 'package:orbit/core/motion/page_module.dart';
import 'package:flutter/material.dart';
import 'package:orbit/core/widgets/section_header.dart';

/// A single spacing and divider policy for related settings.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    this.title,
    this.titleKey,
    required this.children,
    this.horizontalMargin = 16,
    this.divided = false,
  });
  final String? title;
  final Key? titleKey;
  final List<Widget> children;
  final double horizontalMargin;
  final bool divided;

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
        if (title case final heading?) ...[
          PageModule(
            key: titleKey,
            child: SectionHeader(title: heading),
          ),
          const SizedBox(height: 4),
        ],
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
                  for (final (index, child) in children.indexed) ...[
                    if (divided && index > 0)
                      _divider(context, const Divider(height: 1)),
                    child is Divider ? _divider(context, child) : child,
                  ],
                ],
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

/// SettingsGroup already leaves 16dp below its card.
EdgeInsets settingsListPadding(BuildContext context, {double bottom = 0}) =>
    EdgeInsets.only(
      top: 16,
      bottom: MediaQuery.paddingOf(context).bottom + bottom,
    );

class SettingsDescription extends StatelessWidget {
  const SettingsDescription(this.text, {super.key, this.small = false});

  final String text;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = small
        ? theme.textTheme.bodySmall
        : theme.textTheme.bodyMedium;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
      child: PageModule(
        child: Text(
          text,
          style: style?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

/// Match the inset of adjacent list tiles and keep conditional fields evenly spaced.
class SettingsFormFields extends StatelessWidget {
  const SettingsFormFields({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: children,
    ),
  );
}
