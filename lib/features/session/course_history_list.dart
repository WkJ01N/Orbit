import 'dart:async';
import 'package:flutter/material.dart';
import 'package:orbit/models/v163_text.dart';

/// The history rows are created lazily and never mounted while folded.
class CourseHistoryList<T> extends StatefulWidget {
  const CourseHistoryList({
    super.key,
    required this.items,
    required this.isEnded,
    required this.itemBuilder,
    this.controller,
    this.anchorItem,
    this.onExpanded,
    this.expanded = false,
    this.header,
  });
  final List<T> items;
  final bool Function(T) isEnded;
  final Widget Function(BuildContext, T) itemBuilder;
  final ScrollController? controller;

  /// The item at scroll offset zero. Earlier rows are still scrollable.
  final T? anchorItem;
  final ValueChanged<bool>? onExpanded;
  final bool expanded;
  final Widget? header;
  @override
  State<CourseHistoryList<T>> createState() => _CourseHistoryListState<T>();
}

class _CourseHistoryListState<T> extends State<CourseHistoryList<T>> {
  late bool _expanded = widget.expanded;
  Timer? _clock;
  @override
  void initState() {
    super.initState();
    _scheduleTick();
  }

  void _scheduleTick() {
    final now = DateTime.now();
    _clock = Timer(
      DateTime(
        now.year,
        now.month,
        now.day,
        now.hour,
        now.minute + 1,
      ).difference(now),
      () {
        if (mounted) {
          setState(() {});
          _scheduleTick();
        }
      },
    );
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(CourseHistoryList<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded != oldWidget.expanded) _expanded = widget.expanded;
  }

  @override
  Widget build(BuildContext context) {
    final active = <T>[];
    final ended = <T>[];
    for (final item in widget.items) {
      (widget.isEnded(item) ? ended : active).add(item);
    }
    final headerCount = widget.header == null ? 0 : 1;
    final count =
        headerCount +
        active.length +
        (ended.isEmpty ? 0 : 1 + (_expanded ? ended.length : 0));

    Widget buildRow(BuildContext context, int index) {
      if (widget.header != null && index == 0) return widget.header!;
      index -= headerCount;
      if (index < active.length) {
        return widget.itemBuilder(context, active[index]);
      }
      if (index == active.length) {
        return Semantics(
          expanded: _expanded,
          child: ListTile(
            key: const Key('view-ended-courses'),
            leading: const Icon(Icons.history),
            title: Text(
              V163Text.of(context).endedCourses(ended.length),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: AnimatedRotation(
              turns: _expanded ? .5 : 0,
              duration: const Duration(milliseconds: 180),
              child: const Icon(Icons.expand_more),
            ),
            onTap: () {
              setState(() => _expanded = !_expanded);
              widget.onExpanded?.call(_expanded);
            },
          ),
        );
      }
      return widget.itemBuilder(context, ended[index - active.length - 1]);
    }

    final target = widget.anchorItem;
    if (target == null) {
      return ListView.builder(
        controller: widget.controller,
        itemCount: count,
        itemBuilder: buildRow,
      );
    }
    final activeIndex = active.indexOf(target);
    final historyIndex = activeIndex < 0 ? ended.indexOf(target) : -1;
    final anchor = switch ((activeIndex, historyIndex)) {
      (>= 0, _) => headerCount + activeIndex,
      (_, >= 0) =>
        headerCount + active.length + (_expanded ? 1 + historyIndex : 0),
      _ => 0,
    };

    // The viewport lays out from the target in both directions. Flutter
    // measures the history header and each wrapped row at the current width
    // and text scale, so no prefix heights survive a change in typography.
    const center = ValueKey('course-history-anchor');
    return CustomScrollView(
      key: ValueKey(anchor),
      controller: widget.controller,
      center: center,
      semanticChildCount: count,
      slivers: [
        if (anchor > 0)
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) => buildRow(context, anchor - 1 - i),
              childCount: anchor,
              semanticIndexCallback: (_, i) => anchor - 1 - i,
            ),
          ),
        SliverList.builder(
          key: center,
          itemCount: count - anchor,
          semanticIndexOffset: anchor,
          itemBuilder: (context, i) => buildRow(context, anchor + i),
        ),
      ],
    );
  }
}
