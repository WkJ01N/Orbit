import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/widgets/adaptive_action_pair.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/features/settings/webdav_connection_form.dart';
import 'package:orbit/features/settings/webdav_snapshots_sheet.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/database_providers.dart';

class WebDavConflictsSection extends ConsumerStatefulWidget {
  const WebDavConflictsSection({super.key, required this.status});

  final SyncStatus status;

  @override
  ConsumerState<WebDavConflictsSection> createState() =>
      _WebDavConflictsSectionState();
}

class _WebDavConflictsSectionState
    extends ConsumerState<WebDavConflictsSection> {
  late Future<List<SyncConflict>> _conflicts;
  bool _resolving = false;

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
    final busy = _resolving || widget.status.phase == SyncPhase.syncing;
    return SettingsGroup(
      key: const Key('webdav-conflict-section'),
      horizontalMargin: 0,
      title: l10n.webdavConflictTitle,
      children: [
        FutureBuilder<List<SyncConflict>>(
          future: _conflicts,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return ListTile(
                title: Text(webDavErrorMessage(l10n, snapshot.error!)),
                trailing: IconButton(
                  tooltip: l10n.actionRetry,
                  onPressed: () => setState(_reload),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              );
            }
            if (!snapshot.hasData) {
              return const Padding(
                padding: EdgeInsets.all(16),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            final conflicts = snapshot.requireData;
            final canResolve =
                !busy && snapshot.connectionState == ConnectionState.done;
            if (conflicts.isEmpty) {
              return ListTile(title: Text(l10n.webdavNoConflicts));
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final conflict in conflicts) ...[
                  if (conflict != conflicts.first)
                    const Divider(height: 1, indent: 16, endIndent: 16),
                  PageModule(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 12,
                        children: [
                          WebDavConflictDetails(conflict: conflict),
                          AdaptiveActionPair(
                            first: OutlinedButton(
                              onPressed: canResolve
                                  ? () => _resolve(conflict, true)
                                  : null,
                              child: Text(
                                l10n.webdavKeepLocal,
                                textAlign: TextAlign.center,
                              ),
                            ),
                            second: FilledButton.tonal(
                              onPressed: canResolve
                                  ? () => _resolve(conflict, false)
                                  : null,
                              child: Text(
                                l10n.webdavUseRemote,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
        const Divider(),
        PageModule(
          child: ListTile(
            leading: const Icon(Icons.history_rounded),
            title: Text(l10n.webdavConflictHistoryTitle),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const _ConflictHistoryPage(),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _resolve(SyncConflict conflict, bool useLocal) async {
    if (_resolving) return;
    setState(() => _resolving = true);
    try {
      await ref
          .read(accountSyncProvider.notifier)
          .resolveConflict(conflict, useLocal);
      if (mounted) setState(_reload);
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
  late Future<List<Map<String, Object?>>> _history;

  @override
  void initState() {
    super.initState();
    _history = ref.read(appDatabaseProvider).syncConflictHistory();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BackgroundScaffold(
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
          return ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 16),
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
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
                  title: Text('${row['entity_type']} · ${row['entity_id']}'),
                  subtitle: Text('$time · $status'),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
