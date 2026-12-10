import 'package:flutter/material.dart';

class OrbitPageBody extends StatelessWidget {
  const OrbitPageBody({super.key, required this.child});

  static const double maxWidth = 720;
  static const double horizontalPadding = 16;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final cards = CardTheme.of(context);
    final margin = (cards.margin ?? const EdgeInsets.all(4)).resolve(
      Directionality.of(context),
    );
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: SizedBox(
          width: double.infinity,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: horizontalPadding),
            child: CardTheme(
              data: cards.copyWith(
                margin: EdgeInsets.only(top: margin.top, bottom: margin.bottom),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
