import 'package:flutter/material.dart';
import 'package:orbit/core/widgets/orbit_page_body.dart';

/// Keeps the scroll viewport full-width while the slivers share the page inset.
class WebDavScrollView extends StatelessWidget {
  const WebDavScrollView({
    super.key,
    required this.controller,
    required this.slivers,
  });

  final ScrollController controller;
  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    final desktop = switch (behavior.getPlatform(context)) {
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      _ => false,
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        final extra = (constraints.maxWidth - OrbitPageBody.maxWidth).clamp(
          0.0,
          double.infinity,
        );
        final inset = OrbitPageBody.horizontalPadding + extra / 2;
        return Scrollbar(
          controller: controller,
          thumbVisibility: desktop,
          child: CustomScrollView(
            controller: controller,
            primary: false,
            scrollBehavior: behavior.copyWith(scrollbars: false),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 16, inset, 24),
                sliver: SliverMainAxisGroup(slivers: slivers),
              ),
            ],
          ),
        );
      },
    );
  }
}
