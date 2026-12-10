import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/widgets/adaptive_action_pair.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/settings/webdav_conflicts.dart';
import 'package:orbit/features/settings/webdav_connection_form.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/statistics_text.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/database_providers.dart';

class WebDavInitialMerge extends ConsumerStatefulWidget {
  const WebDavInitialMerge({
    super.key,
    required this.preview,
    required this.connecting,
    required this.confirming,
    required this.onConfirm,
  });

  final InitialSyncPreview? preview;
  final bool connecting;
  final bool confirming;
  final void Function(InitialSyncPreview, Map<String, bool>, bool) onConfirm;

  @override
  ConsumerState<WebDavInitialMerge> createState() => _WebDavInitialMergeState();
}

class _WebDavInitialMergeState extends ConsumerState<WebDavInitialMerge> {
  final _choices = <String, bool>{};
  Future<InitialSyncPreview>? _loaded;
  late Future<bool> _guestStatistics;
  bool _includeGuestStatistics = false;
  bool? _detailsExpanded;

  @override
  void initState() {
    super.initState();
    _loadIfNeeded();
    _guestStatistics = _hasGuestStatistics();
  }

  @override
  void didUpdateWidget(covariant WebDavInitialMerge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.preview, widget.preview)) {
      _choices.clear();
      _loaded = null;
      _detailsExpanded = null;
    }
    _loadIfNeeded();
  }

  void _loadIfNeeded() {
    if (widget.preview == null && !widget.connecting) {
      _loaded ??= ref.read(accountSyncProvider.notifier).previewInitialMerge();
    }
  }

  Future<bool> _hasGuestStatistics() async {
    try {
      return await ref.read(appDatabaseProvider).hasGuestStatistics();
    } catch (_) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final preview = widget.preview;
    if (preview != null) return _content(l10n, preview);
    return FutureBuilder<InitialSyncPreview>(
      future: _loaded,
      builder: (context, snapshot) {
        if (snapshot.hasData) return _content(l10n, snapshot.requireData);
        final error = snapshot.error;
        return _header(
          l10n,
          error == null
              ? const Padding(
                  padding: EdgeInsets.all(20),
                  child: Center(child: CircularProgressIndicator()),
                )
              : ListTile(
                  title: Text(webDavErrorMessage(l10n, error)),
                  trailing: IconButton(
                    tooltip: l10n.actionRetry,
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: () => setState(() {
                      _loaded = null;
                      _loadIfNeeded();
                    }),
                  ),
                ),
        );
      },
    );
  }

  Widget _header(AppLocalizations l10n, Widget child) => SliverToBoxAdapter(
    child: SettingsGroup(
      horizontalMargin: 0,
      title: l10n.webdavMergeTitle,
      children: [child],
    ),
  );

  Widget _content(AppLocalizations l10n, InitialSyncPreview preview) {
    final conflicts = preview.conflicts;
    final complete = _choices.length == conflicts.length;
    final expanded = _detailsExpanded ?? conflicts.length <= 5;
    return SliverMainAxisGroup(
      slivers: [
        _header(l10n, _summary(l10n, preview, complete, expanded)),
        if (conflicts.isNotEmpty && expanded)
          SliverList.builder(
            itemCount: conflicts.length,
            itemBuilder: (context, index) =>
                _conflictCard(l10n, conflicts[index]),
          ),
      ],
    );
  }

  Widget _summary(
    AppLocalizations l10n,
    InitialSyncPreview preview,
    bool complete,
    bool expanded,
  ) {
    final colors = Theme.of(context).colorScheme;
    final conflicts = preview.conflicts;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          PageModule(
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final label in [
                  l10n.webdavMergeLocal(preview.localOnly.length),
                  l10n.webdavMergeRemote(preview.remoteOnly.length),
                  l10n.webdavMergeIdentical(preview.identical.length),
                  l10n.webdavConflictCount(conflicts.length),
                ])
                  Chip(
                    label: Text(label),
                    backgroundColor: BackgroundPageScope.surface(
                      context,
                      colors.surfaceContainerHighest,
                    ),
                    side: BorderSide.none,
                  ),
              ],
            ),
          ),
          if (conflicts.isNotEmpty) ...[
            PageModule(
              child: Semantics(
                liveRegion: true,
                child: Row(
                  children: [
                    if (complete) ...[
                      Icon(
                        Icons.check_circle_outline,
                        size: 18,
                        color: colors.primary,
                      ),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(
                        l10n.webdavMergeProgress(
                          _choices.length,
                          conflicts.length,
                        ),
                        style: complete
                            ? TextStyle(
                                color: colors.primary,
                                fontWeight: FontWeight.w600,
                              )
                            : null,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            PageModule(
              child: AdaptiveActionPair(
                first: OutlinedButton.icon(
                  key: const Key('webdav-merge-all-local'),
                  onPressed: widget.confirming
                      ? null
                      : () => _chooseAll(conflicts, true),
                  icon: const Icon(Icons.devices_outlined),
                  label: Text(l10n.webdavMergeAllLocal),
                ),
                second: FilledButton.tonalIcon(
                  key: const Key('webdav-merge-all-remote'),
                  onPressed: widget.confirming
                      ? null
                      : () => _chooseAll(conflicts, false),
                  icon: const Icon(Icons.cloud_outlined),
                  label: Text(l10n.webdavMergeAllRemote),
                ),
              ),
            ),
          ],
          FutureBuilder<bool>(
            future: _guestStatistics,
            builder: (context, snapshot) => snapshot.data == true
                ? PageModule(
                    child: CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _includeGuestStatistics,
                      title: Text(StatisticsText.of(context).mergeGuest),
                      onChanged: widget.confirming
                          ? null
                          : (value) => setState(() {
                              _includeGuestStatistics = value ?? false;
                            }),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          PageModule(
            child: FilledButton.icon(
              key: const Key('webdav-confirm-merge'),
              onPressed: complete && !widget.confirming
                  ? () => widget.onConfirm(
                      preview,
                      Map.of(_choices),
                      _includeGuestStatistics,
                    )
                  : null,
              icon: widget.confirming
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.merge_rounded),
              label: Text(
                widget.confirming
                    ? l10n.webdavConfirmingMerge
                    : l10n.webdavConfirmMerge,
                textAlign: TextAlign.center,
              ),
            ),
          ),
          if (conflicts.isNotEmpty)
            PageModule(
              child: Semantics(
                expanded: expanded,
                child: TextButton.icon(
                  key: const Key('webdav-merge-toggle-details'),
                  onPressed: () => setState(() => _detailsExpanded = !expanded),
                  icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
                  label: Text(
                    expanded
                        ? l10n.webdavConflictCollapse
                        : l10n.webdavConflictExpand(conflicts.length),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _chooseAll(List<SyncConflict> conflicts, bool useLocal) => setState(() {
    for (final conflict in conflicts) {
      _choices[conflict.id] = useLocal;
    }
  });

  Widget _conflictCard(AppLocalizations l10n, SyncConflict conflict) =>
      PageModule(
        child: Card(
          key: ValueKey('webdav-merge-conflict-${conflict.id}'),
          margin: const EdgeInsets.only(bottom: 8),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                WebDavConflictDetails(conflict: conflict),
                RadioGroup<bool>(
                  groupValue: _choices[conflict.id],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() => _choices[conflict.id] = value);
                    }
                  },
                  child: Column(
                    children: [
                      RadioListTile<bool>(
                        contentPadding: EdgeInsets.zero,
                        enabled: !widget.confirming,
                        value: true,
                        title: Text(l10n.webdavKeepLocal),
                      ),
                      RadioListTile<bool>(
                        contentPadding: EdgeInsets.zero,
                        enabled: !widget.confirming,
                        value: false,
                        title: Text(l10n.webdavUseRemote),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}
