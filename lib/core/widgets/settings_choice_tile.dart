import 'package:flutter/material.dart';
import 'package:orbit/core/motion/page_module.dart';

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
        // A 360dp settings page gives the tile 328dp inside its group margins.
        final stacked =
            constraints.maxWidth < 328 ||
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
            trailing: constraints.maxWidth < 480
                ? ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * .44,
                    ),
                    child: control,
                  )
                : control,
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

/// Keeps closed settings controls compact while their menu labels can wrap.
class SettingsDropdown<T> extends StatelessWidget {
  const SettingsDropdown({
    super.key,
    required this.value,
    required this.onChanged,
    required this.items,
    this.hint,
  });

  final T? value;
  final ValueChanged<T?>? onChanged;
  final List<DropdownMenuItem<T>> items;
  final Widget? hint;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width < 360 ? 132.0 : 156.0;
    return SizedBox(
      width: width,
      child: DropdownButton<T>(
        value: value,
        hint: hint == null
            ? null
            : DefaultTextStyle.merge(
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                child: hint!,
              ),
        isExpanded: true,
        menuWidth: width,
        itemHeight: null,
        underline: const SizedBox.shrink(),
        onChanged: onChanged,
        items: items,
        selectedItemBuilder: (context) => [
          for (final item in items)
            DropdownMenuItem<T>(
              alignment: item.alignment,
              child: DefaultTextStyle.merge(
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                child: item.child,
              ),
            ),
        ],
      ),
    );
  }
}
