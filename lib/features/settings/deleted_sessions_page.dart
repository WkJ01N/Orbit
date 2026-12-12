import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/widgets/statistics_deletion_choice.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/formatters/date_time_formatters.dart';
import 'package:orbit/core/widgets/empty_state.dart';
import 'package:orbit/core/widgets/error_state.dart';
import 'package:orbit/core/widgets/step_confirm_dialog.dart';
import 'package:orbit/features/session/deletion_feedback.dart';
import 'package:orbit/features/session/session_metadata.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_operation.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/providers/app_providers.dart';

class DeletedSessionsPage extends ConsumerStatefulWidget {
  const DeletedSessionsPage({super.key});

  @override
  ConsumerState<DeletedSessionsPage> createState() =>
      _DeletedSessionsPageState();
}

class _DeletedSessionsPageState extends ConsumerState<DeletedSessionsPage> {
  final Set<String> _selectedIds = {};
  Map<String, RestoreSkipReason> _skipped = const {};
  bool _restoring = false;
  late Future<List<CourseSession>> _sessions = _load();

  Future<List<CourseSession>> _load() async {
    final repository = ref.read(scheduleRepositoryProvider);
    await repository.purgeExpiredDeletedSessions();
    return repository.getDeletedSessions();
  }

  void _reload([Map<String, RestoreSkipReason> skipped = const {}]) {
    setState(() {
      _skipped = skipped;
      _selectedIds.clear();
      _sessions = _load();
    });
  }

  Future<void> _restore(List<String> ids) async {
    if (_restoring || ids.isEmpty) return;
    final l10n = AppLocalizations.of(context)!;
    final container = ProviderScope.containerOf(context);
    setState(() => _restoring = true);
    try {
      final result = await restoreDeletedWithRefresh(container, ids);
      if (!mounted) return;
      final message =
          result.skippedById.containsValue(RestoreSkipReason.unavailable)
          ? pickLocalized(
              Localizations.localeOf(context),
              'Restored ${result.restored}, skipped ${result.skipped}. Some items are no longer in Trash.',
              '已恢复 ${result.restored} 节，跳过 ${result.skipped} 节。部分课次已不在回收站。',
              '已還原 ${result.restored} 節，略過 ${result.skipped} 節。部分課次已不在回收筒。',
            )
          : l10n.trashRestoreResult(result.restored, result.skipped);
      ScaffoldMessenger.of(
        context,
      ).showAppSnackBar(SnackBar(content: PageModule(child: Text(message))));
      _reload(result.skippedById);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(
          content: Text(l10n.sessionSaveFailed(l10n.errorDetail(error))),
        ),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _emptyTrash() async {
    final l10n = AppLocalizations.of(context)!;
    var deleteStatistics = false;
    final confirmed = await confirmWithSteps(
      context,
      finalContent: StatisticsDeletionChoice(
        onChanged: (v) => deleteStatistics = v,
      ),
      steps: [
        (l10n.trashEmptyConfirm1Title, l10n.trashEmptyConfirm1Content),
        (l10n.trashEmptyConfirm2Title, l10n.trashEmptyConfirm2Content),
      ],
    );
    if (!confirmed || !mounted) return;
    await ref
        .read(scheduleRepositoryProvider)
        .purgeAllDeletedSessions(deleteStatistics: deleteStatistics);
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BackgroundScaffold(
      appBar: AppBar(
        title: PageModule(child: Text(l10n.trashTitle)),
        actions: [
          if (_selectedIds.isNotEmpty)
            PageModule(
              child: IconButton(
                tooltip: l10n.trashRestoreSelected,
                icon: const Icon(Icons.restore),
                onPressed: _restoring
                    ? null
                    : () => _restore(_selectedIds.toList()),
              ),
            ),
          PageModule(
            child: IconButton(
              tooltip: l10n.trashEmptyAction,
              icon: const Icon(Icons.delete_forever_outlined),
              onPressed: _restoring ? null : _emptyTrash,
            ),
          ),
        ],
      ),
      body: FutureBuilder<List<CourseSession>>(
        future: _sessions,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return PageModule(
              child: ErrorState(
                message: l10n.gridLoadFailed(l10n.errorDetail(snapshot.error)),
                retryLabel: l10n.actionRetry,
                onRetry: _reload,
              ),
            );
          }
          final sessions = snapshot.data ?? const [];
          if (sessions.isEmpty) {
            return PageModule(
              child: EmptyState(
                icon: Icons.delete_sweep_outlined,
                title: l10n.trashEmpty,
              ),
            );
          }
          return Column(
            children: [
              Expanded(
                child: ListView.separated(
                  padding: EdgeInsets.only(
                    top: 16,
                    bottom: 16 + MediaQuery.paddingOf(context).bottom,
                  ),
                  itemCount: sessions.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final session = sessions[index];
                    final selected = _selectedIds.contains(session.id);
                    final locale = Localizations.localeOf(context);
                    final conflict = switch (_skipped[session.id]) {
                      RestoreSkipReason.stableIdentity => pickLocalized(
                        locale,
                        'This class is already scheduled at another time.',
                        '这节课已调至其他时段。',
                        '這節課已調至其他時段。',
                      ),
                      RestoreSkipReason.timeConflict => pickLocalized(
                        locale,
                        'Time conflict',
                        '时间冲突',
                        '時間衝突',
                      ),
                      _ => null,
                    };
                    return PageModule(
                      child: CheckboxListTile(
                        value: selected,
                        onChanged: (value) => setState(() {
                          if (value == true) {
                            _selectedIds.add(session.id);
                          } else {
                            _selectedIds.remove(session.id);
                          }
                        }),
                        title: Text(session.courseName),
                        subtitle: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 2,
                          children: [
                            Text(sessionScheduleLabel(session)),
                            if (conflict != null)
                              Text(
                                conflict,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            if (session.room.trim().isNotEmpty)
                              Text(session.room),
                            Text(
                              l10n.trashDeletedAt(
                                formatDateTimeMinute(session.deletedAt!),
                              ),
                            ),
                          ],
                        ),
                        isThreeLine: true,
                        secondary: IconButton(
                          tooltip: l10n.trashRestoreSelected,
                          icon: const Icon(Icons.restore),
                          onPressed: _restoring
                              ? null
                              : () => _restore([session.id]),
                        ),
                      ),
                    );
                  },
                ),
              ),
              SafeArea(
                minimum: const EdgeInsets.symmetric(vertical: 16),
                child: SizedBox(
                  width: double.infinity,
                  child: PageModule(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.restore),
                      label: Text(l10n.trashRestoreAll),
                      onPressed: _restoring
                          ? null
                          : () => _restore(
                              sessions.map((session) => session.id).toList(),
                            ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
