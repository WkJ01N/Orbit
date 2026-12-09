import 'package:orbit/core/motion/page_module.dart';
import 'package:flutter/material.dart';

/// Give choice controls a separate row when they would squeeze the description.
class SettingsChoiceTile extends StatelessWidget {
  const SettingsChoiceTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.trailing,
    this.enabled = true,
    this.onTap,
  });
  final Widget title;
  final Widget? subtitle;
  final Widget trailing;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => PageModule(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth < 480 ||
            MediaQuery.textScalerOf(context).scale(14) > 18;
        final control = enabled
            ? trailing
            : IgnorePointer(
                child: ExcludeFocus(
                  child: Semantics(enabled: false, child: trailing),
                ),
              );
        if (!stacked) {
          return ListTile(
            title: title,
            subtitle: subtitle,
            trailing: control,
            enabled: enabled,
            onTap: enabled ? onTap : null,
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                minTileHeight: 0,
                minVerticalPadding: 0,
                title: title,
                subtitle: subtitle,
                enabled: enabled,
                onTap: enabled ? onTap : null,
              ),
              const SizedBox(height: 4),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: control,
              ),
            ],
          ),
        );
      },
    ),
  );
}
