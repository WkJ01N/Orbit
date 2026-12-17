import 'package:flutter/material.dart';
import 'package:orbit/core/motion/page_module.dart';

/// The pull preview and the inbox share a toolbar layout. Reserve the same
/// width on both sides so the second action doesn't push the title off centre.
AppBar noticeAppBar({
  required Widget leading,
  required Widget title,
  required Widget search,
  Widget? preferences,
  double reveal = 1,
}) {
  final extra = preferences == null ? 0.0 : reveal;
  return AppBar(
    centerTitle: true,
    titleSpacing: 4,
    leadingWidth: kMinInteractiveDimension * (1 + extra),
    leading: Align(
      alignment: AlignmentDirectional.centerStart,
      child: SizedBox.square(
        dimension: kMinInteractiveDimension,
        child: leading,
      ),
    ),
    title: PageModule(child: title),
    actions: [
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(dimension: kMinInteractiveDimension, child: search),
          if (preferences != null)
            Align(
              widthFactor: extra,
              alignment: AlignmentDirectional.centerEnd,
              child: SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: preferences,
              ),
            ),
        ],
      ),
    ],
  );
}

class NoticeBarTitle extends StatelessWidget {
  const NoticeBarTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Text(text, maxLines: 1, softWrap: false),
  );
}
