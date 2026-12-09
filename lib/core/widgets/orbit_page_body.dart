import 'package:flutter/material.dart';

class OrbitPageBody extends StatelessWidget {
  const OrbitPageBody({super.key, required this.child});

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
        constraints: const BoxConstraints(maxWidth: 720),
        child: SizedBox(
          width: double.infinity,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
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
