import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/motion/page_module.dart';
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
    return SettingsGroup(
      horizontalMargin: 0,
      title: l10n.webdavMergeTitle,
      children: [
        if (preview != null)
          _content(context, l10n, preview)
        else
          FutureBuilder<InitialSyncPreview>(
            future: _loaded,
            builder: (context, snapshot) {
              if (snapshot.hasData) {
                return _content(context, l10n, snapshot.requireData);
              }
              if (snapshot.hasError) {
                return ListTile(
                  title: Text(webDavErrorMessage(l10n, snapshot.error!)),
                  trailing: IconButton(
                    tooltip: l10n.actionRetry,
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: () => setState(() {
                      _loaded = null;
                      _loadIfNeeded();
                    }),
                  ),
                );
              }
              return const Padding(
                padding: EdgeInsets.all(20),
                child: Center(child: CircularProgressIndicator()),
              );
            },
          ),
      ],
    );
  }

  Widget _content(
    BuildContext context,
    AppLocalizations l10n,
    InitialSyncPreview preview,
  ) {
    final colors = Theme.of(context).colorScheme;
    final complete = preview.conflicts.every(
      (conflict) => _choices.containsKey(conflict.id),
    );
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
                  l10n.webdavConflictCount(preview.conflicts.length),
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
          for (final conflict in preview.conflicts)
            PageModule(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 1),
                  const SizedBox(height: 12),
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
        ],
      ),
    );
  }
}
