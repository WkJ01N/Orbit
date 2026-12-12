import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/widgets/adaptive_action_pair.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/section_header.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/features/settings/webdav_connection_form.dart';
import 'package:orbit/features/settings/webdav_scroll_view.dart';
import 'package:orbit/features/settings/webdav_snapshots_sheet.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/sync_content.dart';
import 'package:orbit/models/sync_update_text.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/database_providers.dart';

class WebDavConflictsSection extends ConsumerStatefulWidget {
  const WebDavConflictsSection({
    super.key,
    required this.status,
    required this.disabled,
  });

  final SyncStatus status;
  final bool disabled;

  @override
  ConsumerState<WebDavConflictsSection> createState() =>
      _WebDavConflictsSectionState();
}

class _WebDavConflictsSectionState
    extends ConsumerState<WebDavConflictsSection> {
  late Future<List<SyncConflict>> _conflicts;
  bool _resolving = false;
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void didUpdateWidget(covariant WebDavConflictsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.status.conflictCount != widget.status.conflictCount ||
        oldWidget.status.lastSyncedAt != widget.status.lastSyncedAt) {
      _reload();
    }
  }

  void _reload() {
    _conflicts = ref.read(accountSyncProvider.notifier).conflicts();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return FutureBuilder<List<SyncConflict>>(
      key: const Key('webdav-conflict-section'),
      future: _conflicts,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _message(
            l10n,
            ListTile(
              title: Text(webDavErrorMessage(l10n, snapshot.error!)),
              trailing: IconButton(
                tooltip: l10n.actionRetry,
                onPressed: () => setState(_reload),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ),
          );
        }
        if (!snapshot.hasData) {
          return _message(
            l10n,
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
          );
        }
        final conflicts = snapshot.requireData;
        if (conflicts.isEmpty) {
          return _message(l10n, ListTile(title: Text(l10n.webdavNoConflicts)));
        }
        final canResolve =
            !_resolving &&
            !widget.disabled &&
            snapshot.connectionState == ConnectionState.done;
        final canFold = conflicts.length > 5;
        final expanded = !canFold || _expanded;
        return SliverMainAxisGroup(
          slivers: [
            SliverToBoxAdapter(
              child: conflicts.length == 1
                  ? PageModule(
                      child: SectionHeader(title: l10n.webdavConflictTitle),
                    )
                  : SettingsGroup(
                      title: l10n.webdavConflictTitle,
                      horizontalMargin: 0,
                      children: [
                        PageModule(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: AdaptiveActionPair(
                              first: OutlinedButton.icon(
                                key: const Key('webdav-conflicts-all-local'),
                                onPressed: canResolve
                                    ? () => _resolve(conflicts, true)
                                    : null,
                                icon: const Icon(Icons.devices_outlined),
                                label: Text(
                                  l10n.webdavMergeAllLocal,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                              second: FilledButton.tonalIcon(
                                key: const Key('webdav-conflicts-all-remote'),
                                onPressed: canResolve
                                    ? () => _resolve(conflicts, false)
                                    : null,
                                icon: const Icon(Icons.cloud_outlined),
                                label: Text(
                                  l10n.webdavMergeAllRemote,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (canFold) ...[
                          const Divider(),
                          PageModule(
                            child: ListTile(
                              key: const Key('webdav-conflicts-toggle-details'),
                              title: Text(
                                expanded
                                    ? l10n.webdavConflictCollapse
                                    : l10n.webdavConflictExpand(
                                        conflicts.length,
                                      ),
                              ),
                              trailing: Icon(
                                expanded
                                    ? Icons.expand_less
                                    : Icons.expand_more,
                              ),
                              onTap: () =>
                                  setState(() => _expanded = !expanded),
                            ),
                          ),
                        ],
                      ],
                    ),
            ),
            if (expanded)
              SliverList.builder(
                itemCount: conflicts.length,
                itemBuilder: (context, index) =>
                    _conflictCard(l10n, conflicts[index], canResolve),
              ),
            SliverToBoxAdapter(child: _historyLink(l10n)),
          ],
        );
      },
    );
  }

  Widget _message(AppLocalizations l10n, Widget message) => SliverToBoxAdapter(
    child: SettingsGroup(
      horizontalMargin: 0,
      title: l10n.webdavConflictTitle,
      children: [message],
    ),
  );

  Widget _conflictCard(
    AppLocalizations l10n,
    SyncConflict conflict,
    bool canResolve,
  ) => PageModule(
    key: ValueKey('webdav-conflict-${conflict.id}'),
    child: Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            WebDavConflictDetails(conflict: conflict),
            AdaptiveActionPair(
              first: OutlinedButton(
                onPressed: canResolve ? () => _resolve([conflict], true) : null,
                child: Text(l10n.webdavKeepLocal, textAlign: TextAlign.center),
              ),
              second: FilledButton.tonal(
                onPressed: canResolve
                    ? () => _resolve([conflict], false)
                    : null,
                child: Text(l10n.webdavUseRemote, textAlign: TextAlign.center),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _historyLink(AppLocalizations l10n) => PageModule(
    child: Card(
      margin: const EdgeInsets.only(bottom: 16),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: const Icon(Icons.history_rounded),
        title: Text(l10n.webdavConflictHistoryTitle),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const _ConflictHistoryPage()),
        ),
      ),
    ),
  );

  Future<void> _resolve(List<SyncConflict> conflicts, bool useLocal) async {
    if (_resolving) return;
    setState(() => _resolving = true);
    try {
      final stale = await ref
          .read(accountSyncProvider.notifier)
          .resolveReviewedConflicts(conflicts, useLocal);
      if (!mounted) return;
      setState(() {
        if (stale.isNotEmpty) _expanded = true;
        _reload();
      });
      if (stale.isNotEmpty) {
        final message = SyncUpdateText.of(context).pick(
          stale.length == 1
              ? 'One item changed. Review it again.'
              : '${stale.length} items changed. Review them again.',
          '${stale.length} 项已变更，请重新核对。',
          '${stale.length} 項已變更，請重新核對。',
        );
        ScaffoldMessenger.of(
          context,
        ).showAppSnackBar(SnackBar(content: Text(message)));
      }
    } catch (error) {
      if (mounted) {
        final l10n = AppLocalizations.of(context)!;
        ScaffoldMessenger.of(context).showAppSnackBar(
          SnackBar(content: Text(webDavErrorMessage(l10n, error))),
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
  }
}

class WebDavConflictDetails extends StatelessWidget {
  const WebDavConflictDetails({super.key, required this.conflict});

  final SyncConflict conflict;

  String _title(SyncEntity entity) {
    for (final field in ['courseName', 'title', 'name']) {
      final value = entity.payload[field];
      if (value is String && value.trim().isNotEmpty) return value;
    }
    return entity.id;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final local = conflict.local.entity;
    final remote = conflict.remote;
    final localDeleted = conflict.local.operation == SyncOperation.delete;
    final remoteDeleted = remote.deleted;
    const visibleFields = [
      'title',
      'courseName',
      'name',
      'room',
      'note',
      'startAt',
      'endAt',
      'dueAt',
    ];
    final differences = [
      for (final key in {...local.payload.keys, ...remote.payload.keys})
        if (canonicalSyncPayload({key: local.payload[key]}) !=
            canonicalSyncPayload({key: remote.payload[key]}))
          key,
    ];
    final field = visibleFields.where(differences.contains).firstOrNull;
    String value(SyncEntity entity) {
      if (field == null) return _title(entity);
      final raw = entity.payload[field];
      if (raw is! String || raw.trim().isEmpty) return _title(entity);
      if (field.endsWith('At')) {
        final time = DateTime.tryParse(raw);
        if (time != null) return formatWebDavTime(context, time);
      }
      return raw;
    }

    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(_title(localDeleted ? remote : local), style: text.titleMedium),
        if (field != null || localDeleted || remoteDeleted) ...[
          Text(
            l10n.webdavConflictLocalValue(
              localDeleted ? l10n.webdavConflictDeleted : value(local),
            ),
          ),
          Text(
            l10n.webdavConflictRemoteValue(
              remoteDeleted ? l10n.webdavConflictDeleted : value(remote),
            ),
          ),
        ],
        if (differences.length > (field == null ? 0 : 1) &&
            !localDeleted &&
            !remoteDeleted)
          Text(
            l10n.webdavConflictFieldsChanged(differences.length),
            style: text.bodySmall,
          ),
        if (differences.isEmpty && !localDeleted && !remoteDeleted)
          Text(l10n.webdavConflictHint, style: text.bodySmall),
      ],
    );
  }
}

class _ConflictHistoryPage extends ConsumerStatefulWidget {
  const _ConflictHistoryPage();

  @override
  ConsumerState<_ConflictHistoryPage> createState() =>
      _ConflictHistoryPageState();
}

class _ConflictHistoryPageState extends ConsumerState<_ConflictHistoryPage> {
  final _scrollController = ScrollController();
  late Future<List<Map<String, Object?>>> _history;

  @override
  void initState() {
    super.initState();
    _history = ref.read(appDatabaseProvider).syncConflictHistory();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final categories = SyncUpdateText.of(context);
    return BackgroundScaffold(
      constrainBody: false,
      appBar: AppBar(
        title: PageModule(child: Text(l10n.webdavConflictHistoryTitle)),
      ),
      body: FutureBuilder(
        future: _history,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Text(webDavErrorMessage(l10n, snapshot.error!)),
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final rows = snapshot.requireData;
          if (rows.isEmpty) {
            return Center(child: Text(l10n.webdavConflictHistoryEmpty));
          }
          return WebDavScrollView(
            controller: _scrollController,
            slivers: [
              SliverList.builder(
                itemCount: rows.length,
                itemBuilder: (context, index) {
                  final row = rows[index];
                  final id = row['entity_id'] as String;
                  final typeName = row['entity_type'] as String;
                  final type = SyncEntityType.values.asNameMap()[typeName];
                  final category = type == null
                      ? null
                      : SyncSelection.categoryFor(
                          SyncEntity(type: type, id: id, payload: const {}),
                        );
                  final typeLabel = category != null
                      ? categories.category(category)
                      : type == SyncEntityType.settingGroup
                      ? l10n.settingsTitle
                      : typeName;
                  final resolved = row['resolved_at'] != null;
                  final time = formatWebDavTime(
                    context,
                    DateTime.parse(row['created_at'] as String),
                  );
                  final status = resolved
                      ? l10n.webdavConflictHistoryResolved
                      : l10n.webdavConflictHistoryPending;
                  return PageModule(
                    child: ListTile(
                      leading: Icon(
                        resolved ? Icons.check_circle_outline : Icons.schedule,
                      ),
                      title: Text(id),
                      subtitle: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          DecoratedBox(
                            decoration: ShapeDecoration(
                              color: BackgroundPageScope.surface(
                                context,
                                theme.colorScheme.secondaryContainer,
                              ),
                              shape: const StadiumBorder(),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              child: Text(
                                typeLabel,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSecondaryContainer,
                                ),
                              ),
                            ),
                          ),
                          Text(time),
                          Text(status),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }
}
