import 'package:flutter/material.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:flutter/services.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/features/grid/grid_selection.dart';
import 'package:orbit/features/notices/campus_notices_page.dart';
import 'package:orbit/features/grid/grid_delete_confirmation.dart';
import 'package:orbit/models/grid_action_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/routing/app_tab.dart';
import 'package:orbit/core/widgets/empty_state.dart';
import 'package:orbit/core/widgets/error_state.dart';
import 'package:orbit/core/widgets/skeleton_box.dart';
import 'package:orbit/features/grid/grid_batch_delete_dialog.dart';
import 'package:orbit/features/search/session_search_page.dart';
import 'package:orbit/features/session/session_add_action.dart';
import 'package:orbit/features/session/wemust_active_checkin_banner.dart';
import 'package:orbit/features/session/wemust_attendance_batch.dart';
import 'package:orbit/features/grid/grid_week_view.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/wemust_attendance_providers.dart';
import 'package:orbit/core/motion/launch_motion.dart';
import 'package:orbit/core/motion/page_module.dart';

class GridPage extends ConsumerWidget {
  const GridPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final index = ref.watch(scheduleSessionIndexProvider);
    final sessions = index?.sessions;
    final sessionsReady = ref.watch(sessionsProvider.select((s) => s.hasValue));
    final AsyncValue<List<CourseSession>> displayAsync;
    if (sessions != null) {
      displayAsync = AsyncData(sessions);
    } else {
      final sessionsAsync = ref.watch(sessionsProvider);
      final ddlAsync = ref.watch(deadlinesProvider);
      displayAsync = sessionsAsync.hasError
          ? sessionsAsync
          : ddlAsync.hasError
          ? AsyncError(ddlAsync.error!, ddlAsync.stackTrace!)
          : const AsyncLoading();
    }
    void reportRefreshError(
      AsyncValue<dynamic>? previous,
      AsyncValue<dynamic> next,
    ) {
      if (sessions != null && next.hasError && previous?.error != next.error) {
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(
            content: Text(l10n.gridLoadFailed(l10n.errorDetail(next.error))),
          ),
        );
      }
    }

    ref.listen(sessionsProvider, reportRefreshError);
    ref.listen(deadlinesProvider, reportRefreshError);
    final grid = ref.watch(weekGridProvider);
    final selectionActive = ref.watch(
      gridSelectionProvider.select((s) => s.active),
    );
    final interceptBack =
        selectionActive &&
        ref.watch(appNavIndexProvider.select((i) => i == AppTab.grid.index));

    // Only enable batch-delete when data is loaded and a grid is displayed.
    final canBatchDelete = sessionsReady && grid != null;

    final page = PopScope(
      canPop: !interceptBack,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && interceptBack) cancelGridSelection(context, ref);
      },
      child: Focus(
        onKeyEvent: (_, event) {
          if (selectionActive &&
              event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            cancelGridSelection(context, ref);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Scaffold(
          appBar: BackgroundAppBar(
            child: _GridAppBar(
              onCancel: () => cancelGridSelection(context, ref),
              onSubmit: () => _submitManual(context, ref),
              onAdd: sessionsReady ? () => showSessionAddAction(context) : null,
              onBatchDelete: canBatchDelete
                  ? () async {
                      final manual = await showGridBatchDeleteDialog(
                        context,
                        ref,
                        displayedWeekStart: grid.weekStart,
                      );
                      if (manual && context.mounted) {
                        ref.read(gridSelectionProvider.notifier).enter();
                      }
                    }
                  : null,
              onSearch: () => SessionSearchPage.show(context),
            ),
          ),
          body: LaunchReveal(
            startMs: 400,
            pageModule: false,
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 220),
              child: displayAsync.when(
                data: (sessions) {
                  if (grid == null) {
                    final motion = LaunchMotionScope.maybeOf(context);
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (context.mounted) motion?.skipGridEntrance();
                    });
                    return _GridFallbackEntrance(
                      child: BackgroundRegion(
                        region: BackgroundRegionId.content,
                        child: _EmptyState(
                          onImport: () => _goToImport(context, ref),
                        ),
                      ),
                    );
                  }
                  return WeekGridView(
                    grid: grid,
                    sessions: sessions,
                    sessionIndex: index,
                  );
                },
                loading: () => const _GridFallbackEntrance(
                  loading: true,
                  child: _GridSkeleton(),
                ),
                error: (error, _) => _GridFallbackEntrance(
                  child: ErrorState(
                    message: l10n.gridLoadFailed(l10n.errorDetail(error)),
                    retryLabel: l10n.actionRetry,
                    onRetry: () => ref.invalidate(sessionsProvider),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return ScrollConfiguration(
      behavior: const MaterialScrollBehavior(),
      child: page,
    );
  }

  Future<void> _submitManual(BuildContext context, WidgetRef ref) async {
    final selection = ref.read(gridSelectionProvider);
    if (selection.busy || selection.ids.isEmpty) return;
    final notifier = ref.read(gridSelectionProvider.notifier);
    notifier.setBusy(true);
    try {
      final targets =
          (await ref.read(scheduleRepositoryProvider).getAllSessions())
              .where((s) => selection.ids.contains(s.id))
              .toList();
      if (!context.mounted) return;
      notifier.replace(targets.map((s) => s.id).toSet());
      notifier.setBusy(false);
      if (targets.length != selection.ids.length) {
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(content: Text(GridActionText.of(context).changed)),
        );
      }
      if (targets.isEmpty) return;
      final deleted = await confirmGridDeletion(
        context,
        targets: targets,
        onSelectionChanged: notifier.replace,
      );
      if (deleted) notifier.exit();
    } catch (e) {
      if (context.mounted) {
        final l10n = AppLocalizations.of(context)!;
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(
            content: Text(l10n.gridBatchDeleteFailed(l10n.errorDetail(e))),
          ),
        );
      }
    } finally {
      if (context.mounted) notifier.setBusy(false);
    }
  }

  void _goToImport(BuildContext context, WidgetRef ref) {
    navigateToAppTab(ref, AppTab.import, context: context);
  }
}

enum _GridMenuAction { search, notices, attendance, batchDelete }

class _GridAppBar extends ConsumerWidget implements PreferredSizeWidget {
  const _GridAppBar({
    required this.onSearch,
    this.onAdd,
    this.onBatchDelete,
    this.onCancel,
    this.onSubmit,
  });
  final VoidCallback? onCancel;
  final VoidCallback? onSubmit;

  final VoidCallback? onAdd;
  final VoidCallback? onBatchDelete;
  final VoidCallback onSearch;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selection = ref.watch(
      gridSelectionProvider.select(
        (s) => (active: s.active, busy: s.busy, count: s.ids.length),
      ),
    );
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final (showAttendance, checking) = ref.watch(
      wemustAttendanceProvider.select(
        (state) => (state.isMonitoring, state.batchProgress?.running == true),
      ),
    );
    final surface = BackgroundPageScope.color(
      context,
      BackgroundRegionId.header,
      colors.surface,
    );
    if (selection.active) {
      final text = GridActionText.of(context);
      return AppBar(
        backgroundColor: surface,
        scrolledUnderElevation: 0,
        leading: IconButton(
          key: const Key('grid-selection-cancel'),
          icon: const Icon(Icons.close),
          color: colors.primary,
          tooltip: text.cancelSelection,
          onPressed: selection.busy ? null : onCancel,
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(text.chooseCourses),
            Text(
              text.selected(selection.count),
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: IconButton.filled(
              key: const Key('grid-selection-submit'),
              style: IconButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              tooltip: text.preview,
              icon: const Icon(Icons.check),
              onPressed: selection.busy || selection.count == 0
                  ? null
                  : onSubmit,
            ),
          ),
        ],
      );
    }
    return AppBar(
      backgroundColor: surface,
      scrolledUnderElevation: 0,
      centerTitle: true,
      leading: onAdd == null
          ? null
          : LaunchReveal(
              startMs: 350,
              child: IconButton(
                key: const Key('grid-add-session'),
                icon: const Icon(Icons.add, size: 21),
                tooltip: l10n.addSession,
                onPressed: onAdd,
              ),
            ),
      title: LaunchReveal(startMs: 370, child: Text(l10n.gridTitle)),
      actions: [
        LaunchReveal(
          startMs: 395,
          child: PopupMenuButton<_GridMenuAction>(
            key: const Key('grid-more-actions'),
            icon: const Icon(Icons.more_vert),
            tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
            onSelected: (value) {
              switch (value) {
                case _GridMenuAction.search:
                  onSearch();
                case _GridMenuAction.notices:
                  CampusNoticesPage.show(context);
                case _GridMenuAction.attendance:
                  showWemustAttendanceBatch(
                    context,
                    ref,
                    showGridOptions: true,
                    displayedWeekStart: ref.read(weekGridProvider)?.weekStart,
                  );
                case _GridMenuAction.batchDelete:
                  onBatchDelete?.call();
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: _GridMenuAction.search,
                child: Row(
                  children: [
                    const Icon(Icons.search),
                    const SizedBox(width: 12),
                    Expanded(child: Text(l10n.searchSessions)),
                  ],
                ),
              ),
              PopupMenuItem(
                key: const Key('grid-campus-notices'),
                value: _GridMenuAction.notices,
                child: Row(
                  children: [
                    const NoticeIcon(),
                    const SizedBox(width: 12),
                    Expanded(child: Text(l10n.campusNotices)),
                  ],
                ),
              ),
              if (showAttendance)
                PopupMenuItem(
                  value: _GridMenuAction.attendance,
                  enabled: !checking,
                  child: Row(
                    children: [
                      const Icon(Icons.fact_check_outlined),
                      const SizedBox(width: 12),
                      Flexible(child: Text(l10n.attendanceCheck)),
                    ],
                  ),
                ),
              if (onBatchDelete != null)
                PopupMenuItem(
                  value: _GridMenuAction.batchDelete,
                  child: Row(
                    children: [
                      Icon(Icons.delete_sweep_outlined, color: colors.error),
                      const SizedBox(width: 12),
                      Expanded(child: Text(l10n.gridBatchDelete)),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Keep outgoing placeholders on their own clock while asynchronous table
/// modules join the same wave, without toggling an ancestor's opacity.
class _GridFallbackEntrance extends StatelessWidget {
  const _GridFallbackEntrance({required this.child, this.loading = false});
  final Widget child;
  final bool loading;
  @override
  Widget build(BuildContext context) => PageModule(
    enabled: LaunchMotionScope.maybeOf(context)?.startup == false,
    child: loading
        ? child
        : CustomScrollView(
            primary: false,
            slivers: [
              const SliverToBoxAdapter(
                child: WemustActiveCheckInBanner(onGrid: true),
              ),
              const SliverToBoxAdapter(child: WemustAttendanceBatchBar()),
              SliverFillRemaining(hasScrollBody: false, child: child),
            ],
          ),
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onImport});

  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return EmptyState(
      scrollable: false,
      icon: Icons.calendar_today_outlined,
      title: l10n.gridEmptyTitle,
      subtitle: l10n.gridImportHint,
      action: FilledButton.icon(
        onPressed: onImport,
        icon: const Icon(Icons.upload_file),
        label: Text(l10n.gridImportNow),
      ),
    );
  }
}

/// Skeleton loading placeholder that mirrors the rough shape of the grid.
class _GridSkeleton extends ConsumerWidget {
  const _GridSkeleton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;
    final metrics = ref.watch(gridDensityMetricsProvider);
    const cols = 5;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: metrics.tableHeaderExtent,
          color: colorScheme.surfaceContainerHighest,
          child: Row(
            children: [
              SizedBox(width: metrics.timeColumnWidth),
              for (var i = 0; i < cols; i++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 10,
                    ),
                    child: SkeletonBox(height: 14, radius: 4),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            physics: const NeverScrollableScrollPhysics(),
            child: Column(
              children: [
                for (var row = 0; row < 8; row++)
                  SizedBox(
                    height: metrics.rowHeight,
                    child: Row(
                      children: [
                        SizedBox(
                          width: metrics.timeColumnWidth,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 20,
                            ),
                            child: SkeletonBox(height: 12, radius: 4),
                          ),
                        ),
                        for (var col = 0; col < cols; col++)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: col == 1 && (row == 1 || row == 3)
                                  ? SkeletonBox(
                                      height: metrics.rowHeight - 8,
                                      radius: 8,
                                    )
                                  : col == 3 && row == 2
                                  ? SkeletonBox(
                                      height: metrics.rowHeight - 8,
                                      radius: 8,
                                    )
                                  : const SizedBox.shrink(),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
