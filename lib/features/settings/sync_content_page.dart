import 'package:orbit/features/settings/webdav_connection_form.dart'
    show webDavErrorMessage;
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/sync_content.dart';
import 'package:orbit/models/sync_update_text.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/services/account_errors.dart';
import 'package:orbit/services/sync_scope_service.dart';

class SyncContentPage extends ConsumerStatefulWidget {
  const SyncContentPage({super.key});
  @override
  ConsumerState<SyncContentPage> createState() => _SyncContentPageState();
}

class _SyncContentPageState extends ConsumerState<SyncContentPage> {
  SyncContentState? _content;
  bool _busy = false;
  Object? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final content = await ref
          .read(accountSyncProvider.notifier)
          .loadSyncContent();
      if (mounted) setState(() => _content = content);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _change(SyncCategory category, bool enabled) async {
    final notifier = ref.read(accountSyncProvider.notifier);
    final reviewed = _content!;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      InitialSyncPreview? preview;
      Map<String, bool> choices = {};
      if (enabled) {
        preview = await notifier.previewSyncCategory(reviewed, category);
        if (!mounted) return;
        final chosen = await _review(preview);
        if (chosen == null) return;
        choices = chosen;
      }
      final content = await notifier.changeSyncCategory(
        reviewed,
        category,
        enabled: enabled,
        preview: preview,
        choices: choices,
      );
      if (mounted) setState(() => _content = content);
    } catch (e) {
      if (mounted) await _load();
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<Map<String, bool>?> _review(InitialSyncPreview preview) {
    final t = SyncUpdateText.of(context);
    final choices = <String, bool>{};
    return showDialog<Map<String, bool>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: PageModule(child: Text(t.preview)),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PageModule(
                    child: Text(
                      t.mergeCounts(
                        preview.localOnly.length,
                        preview.remoteOnly.length,
                      ),
                    ),
                  ),
                  for (final c in preview.conflicts)
                    PageModule(
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${c.remote.payload['title'] ?? c.remote.payload['courseName'] ?? c.remote.id}${c.remote.deleted ? ' 🗑' : ''}',
                        ),
                        subtitle: Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            for (final local in [true, false])
                              ChoiceChip(
                                label: Text(local ? t.local : t.cloud),
                                selected: choices[c.id] == local,
                                onSelected: (_) =>
                                    setDialog(() => choices[c.id] = local),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            PageModule(
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(t.cancel),
              ),
            ),
            PageModule(
              child: FilledButton(
                onPressed: choices.length == preview.conflicts.length
                    ? () => Navigator.pop(context, choices)
                    : null,
                child: Text(t.confirm),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _switchMode(SyncScopeMode value) async {
    final notifier = ref.read(accountSyncProvider.notifier);
    final reviewed = _content!;
    final t = SyncUpdateText.of(context);
    if (value == SyncScopeMode.shared &&
        await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: Text(t.shared),
                content: PageModule(
                  child: Text(
                    '${t.sharedConfirm}\n\n${reviewed.selection.enabled.map(t.category).join(localeListSeparator(t.locale))}',
                  ),
                ),
                actions: [
                  PageModule(
                    child: TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: Text(t.cancel),
                    ),
                  ),
                  PageModule(
                    child: FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: Text(t.confirm),
                    ),
                  ),
                ],
              ),
            ) !=
            true) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final content = await notifier.changeSyncMode(reviewed, value);
      if (mounted) setState(() => _content = content);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = _content;
    final t = SyncUpdateText.of(context);
    final error = switch (_error) {
      null => null,
      AccountSyncException(code: 'webdav_restore_uncertain') => t.pick(
        'Return to WebDAV and sync again to verify the restore.',
        '恢复状态待核对。请先返回 WebDAV 页面重新同步。',
        '還原狀態待核對。請先返回 WebDAV 頁面重新同步。',
      ),
      AccountSyncException(code: 'stale_sync_preview') => t.pick(
        'The data changed. Review the category again.',
        '数据已变更，请重新核对该分类。',
        '資料已變更，請重新核對該分類。',
      ),
      final error => webDavErrorMessage(AppLocalizations.of(context)!, error),
    };
    return BackgroundScaffold(
      appBar: AppBar(title: PageModule(child: Text(t.content))),
      body: content == null
          ? Center(
              child: error == null
                  ? const CircularProgressIndicator()
                  : PageModule(child: Text(error)),
            )
          : ListView(
              padding: settingsListPadding(context),
              children: [
                SettingsDescription(t.scopeHint),
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 16),
                    child: LinearProgressIndicator(),
                  ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
                    child: PageModule(child: Text(error)),
                  ),
                RadioGroup<SyncScopeMode>(
                  groupValue: content.policy.mode,
                  onChanged: (v) {
                    if (!_busy && v != null) _switchMode(v);
                  },
                  child: SettingsGroup(
                    horizontalMargin: 0,
                    divided: true,
                    children: [
                      PageModule(
                        child: RadioListTile(
                          value: SyncScopeMode.perDevice,
                          title: Text(t.device),
                        ),
                      ),
                      PageModule(
                        child: RadioListTile(
                          value: SyncScopeMode.shared,
                          title: Text(t.shared),
                        ),
                      ),
                    ],
                  ),
                ),
                if (content.pending.isNotEmpty)
                  SettingsGroup(
                    horizontalMargin: 0,
                    divided: true,
                    children: [
                      for (final c in content.pending)
                        PageModule(
                          child: ListTile(
                            leading: const Icon(Icons.merge),
                            title: Text('${t.preview}: ${t.category(c)}'),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: _busy ? null : () => _change(c, true),
                          ),
                        ),
                    ],
                  ),
                SettingsGroup(
                  horizontalMargin: 0,
                  divided: true,
                  children: [
                    for (final c in SyncCategory.values)
                      PageModule(
                        child: SwitchListTile(
                          title: Text(t.category(c)),
                          value: content.selection.enabled.contains(c),
                          onChanged: _busy ? null : (v) => _change(c, v),
                        ),
                      ),
                  ],
                ),
              ],
            ),
    );
  }
}
