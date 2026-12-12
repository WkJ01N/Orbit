import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:orbit/core/theme/layout_breakpoints.dart';
import 'package:orbit/core/widgets/adaptive_action_pair.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/features/settings/webdav_connection_form.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/webdav_sync.dart';

Future<WebDavSnapshotInfo?> showWebDavSnapshots(
  BuildContext context,
  Future<List<WebDavSnapshotInfo>> Function() load,
) => showAdaptiveBottomSheet<WebDavSnapshotInfo>(
  context: context,
  builder: (_) => _WebDavSnapshotsSheet(load: load),
);

String formatWebDavTime(BuildContext context, DateTime value) {
  final time = value.toLocal();
  final material = MaterialLocalizations.of(context);
  final date = material.formatCompactDate(time);
  final clock = material.formatTimeOfDay(
    TimeOfDay.fromDateTime(time),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return '$date $clock';
}

class _WebDavSnapshotsSheet extends StatefulWidget {
  const _WebDavSnapshotsSheet({required this.load});

  final Future<List<WebDavSnapshotInfo>> Function() load;

  @override
  State<_WebDavSnapshotsSheet> createState() => _WebDavSnapshotsSheetState();
}

class _WebDavSnapshotsSheetState extends State<_WebDavSnapshotsSheet> {
  late Future<List<WebDavSnapshotInfo>> _snapshots;
  bool _confirming = false;

  @override
  void initState() {
    super.initState();
    _snapshots = widget.load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final wide = MediaQuery.sizeOf(context).width >= kNarrowDialogBreakpoint;
    final theme = Theme.of(context);
    return SingleChildScrollView(
      key: const Key('webdav-snapshots-sheet'),
      padding: EdgeInsets.fromLTRB(20, wide ? 20 : 0, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            header: true,
            child: Text(
              l10n.webdavManageSnapshots,
              style: theme.textTheme.titleLarge,
            ),
          ),
          const SizedBox(height: 12),
          FutureBuilder<List<WebDavSnapshotInfo>>(
            future: _snapshots,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 22),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (snapshot.hasError) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(webDavErrorMessage(l10n, snapshot.error!)),
                    TextButton(
                      onPressed: () =>
                          setState(() => _snapshots = widget.load()),
                      child: Text(l10n.actionRetry),
                    ),
                  ],
                );
              }
              final entries = snapshot.requireData;
              if (entries.isEmpty) return Text(l10n.webdavSnapshotEmpty);
              return Column(
                children: [
                  for (final (index, item) in entries.take(5).indexed) ...[
                    if (index > 0) const Divider(height: 1),
                    ListTile(
                      key: ValueKey('webdav-snapshot-${item.fileName}'),
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.history_rounded),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      title: Text(formatWebDavTime(context, item.createdAt)),
                      subtitle: Text(_size(context, item.sizeBytes)),
                      onTap: () => _select(item),
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  String _size(BuildContext context, int bytes) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final (value, unit) = switch (bytes) {
      >= 1048576 => (bytes / 1048576, 'MiB'),
      >= 1024 => (bytes / 1024, 'KiB'),
      _ => (bytes, 'B'),
    };
    return '${NumberFormat('0.#', locale).format(value)} $unit';
  }

  Future<void> _select(WebDavSnapshotInfo item) async {
    if (_confirming) return;
    _confirming = true;
    final l10n = AppLocalizations.of(context)!;
    final time = formatWebDavTime(context, item.createdAt);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(l10n.webdavRestoreSnapshot),
        content: Text(l10n.webdavRestoreConfirm(time)),
        actions: [
          AdaptiveActionPair.dialog(
            first: TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(
                MaterialLocalizations.of(dialogContext).cancelButtonLabel,
              ),
            ),
            second: FilledButton(
              key: const Key('webdav-restore-confirm'),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(
                l10n.webdavRestoreSnapshot,
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
      ),
    );
    _confirming = false;
    if (confirmed == true && mounted) Navigator.pop(context, item);
  }
}
