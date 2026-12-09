import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/settings/privacy_policy_page.dart';
import 'package:orbit/features/settings/sync_content_page.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/auto_sync_settings.dart';
import 'package:orbit/models/statistics_text.dart';
import 'package:orbit/models/sync_update_text.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/services/webdav_client.dart';

class AccountSyncPage extends ConsumerWidget {
  const AccountSyncPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = _SyncText.of(context);
    final state = ref.watch(accountSyncProvider);
    return BackgroundScaffold(
      appBar: AppBar(title: PageModule(child: Text(text.title))),
      body: state.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => _ErrorView(
          message: _friendlyError(text, error),
          onRetry: () => ref.invalidate(accountSyncProvider),
        ),
        data: (status) => status.signedIn
            ? _SignedInBody(status: status)
            : ListView(
                padding: const EdgeInsets.symmetric(vertical: 24),
                children: [
                  PageModule(
                    child: FilledButton.icon(
                      onPressed: () => _connect(context, ref),
                      icon: const Icon(Icons.cloud_sync_outlined),
                      label: Text(text.connect),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const _PrivacyLink(),
                ],
              ),
      ),
    );
  }

  Future<void> _connect(BuildContext context, WidgetRef ref) async {
    try {
      final preview = await showDialog<InitialSyncPreview>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const _WebDavConnectionDialog(),
      );
      if (preview != null && context.mounted) {
        await _showMergePreview(context, ref, preview);
      }
    } catch (error) {
      if (context.mounted) _showSyncError(context, error);
    }
  }
}

class _PrivacyLink extends StatelessWidget {
  const _PrivacyLink();

  @override
  Widget build(BuildContext context) => PageModule(
    child: ListTile(
      leading: const Icon(Icons.privacy_tip_outlined),
      title: Text(_SyncText.of(context).privacy),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const PrivacyPolicyPage()),
      ),
    ),
  );
}

class _SignedInBody extends ConsumerWidget {
  const _SignedInBody({required this.status});

  final SyncStatus status;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = _SyncText.of(context);
    final account = status.account!;
    final syncing = status.phase == SyncPhase.syncing;
    final needsMerge = status.phase == SyncPhase.needsInitialMerge;
    return ListView(
      children: [
        PageModule(
          child: ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: Text(account.username ?? 'WebDAV'),
            subtitle: Text(account.email),
          ),
        ),
        const Divider(),
        PageModule(
          child: ListTile(
            leading: syncing
                ? const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(_statusIcon(status.phase)),
            title: Text(_statusLabel(text, status)),
            subtitle: Text(
              status.lastSyncedAt == null
                  ? text.neverSynced
                  : text.lastSync(status.lastSyncedAt!),
            ),
            trailing: IconButton(
              tooltip: text.syncNow,
              onPressed: syncing || needsMerge
                  ? null
                  : () => _synchronize(context, ref),
              icon: const Icon(Icons.refresh),
            ),
          ),
        ),
        if (status.pendingCount > 0)
          PageModule(
            child: ListTile(
              leading: const Icon(Icons.upload_outlined),
              title: Text(text.pending(status.pendingCount)),
            ),
          ),
        if (status.conflictCount > 0)
          PageModule(
            child: ListTile(
              leading: Icon(
                Icons.warning_amber_rounded,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(text.conflicts(status.conflictCount)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const SyncConflictsPage(),
                ),
              ),
            ),
          ),
        if (needsMerge)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: PageModule(
              child: FilledButton.icon(
                onPressed: () => _resumeInitialMerge(context, ref),
                icon: const Icon(Icons.merge_outlined),
                label: Text(text.reviewMerge),
              ),
            ),
          ),
        const Divider(),
        PageModule(
          child: ListTile(
            leading: const Icon(Icons.tune),
            title: Text(SyncUpdateText.of(context).content),
            trailing: const Icon(Icons.chevron_right),
            enabled: !needsMerge && !syncing,
            onTap: needsMerge || syncing
                ? null
                : () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const SyncContentPage(),
                    ),
                  ),
          ),
        ),
        FutureBuilder<Map<String, dynamic>>(
          future: ref
              .read(settingsServiceProvider)
              .loadLocalJson('sync_sound_reselect'),
          builder: (context, snapshot) => snapshot.data?['required'] == true
              ? PageModule(
                  child: ListTile(
                    leading: const Icon(Icons.volume_up_outlined),
                    title: Text(SyncUpdateText.of(context).soundHint),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        const _AutoSyncSection(),
        const Divider(),
        PageModule(
          child: ListTile(
            leading: const Icon(Icons.link_off),
            title: Text(text.disconnect),
            enabled: !syncing,
            onTap: syncing ? null : () => _confirmDisconnect(context, ref),
          ),
        ),
        const _PrivacyLink(),
      ],
    );
  }

  Future<void> _synchronize(BuildContext context, WidgetRef ref) async {
    try {
      await ref.read(accountSyncProvider.notifier).synchronizeNow();
    } catch (error) {
      if (context.mounted) _showSyncError(context, error);
    }
  }
}

class _WebDavConnectionDialog extends ConsumerStatefulWidget {
  const _WebDavConnectionDialog();

  @override
  ConsumerState<_WebDavConnectionDialog> createState() =>
      _WebDavConnectionDialogState();
}

class _WebDavConnectionDialogState
    extends ConsumerState<_WebDavConnectionDialog> {
  final _server = TextEditingController();
  final _remotePath = TextEditingController(text: '/Orbit');
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _allowInsecureHttp = false;
  bool _busy = false;
  bool _connected = false;
  String? _error;

  @override
  void dispose() {
    _server.dispose();
    _remotePath.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _clearResult() {
    if (_connected || _error != null) {
      setState(() {
        _connected = false;
        _error = null;
      });
    }
  }

  Future<void> _submit({required bool connect}) async {
    if (_busy) return;
    final creds = WebDavCredentials(
      config: WebDavConfig(
        serverUrl: _server.text,
        remotePath: _remotePath.text,
        username: _username.text.trim(),
        allowInsecureHttp: _allowInsecureHttp,
      ),
      password: _password.text,
    );
    setState(() {
      _busy = true;
      _connected = false;
      _error = null;
    });
    try {
      creds.config.validate();
      final notifier = ref.read(accountSyncProvider.notifier);
      if (connect) {
        final preview = await notifier.connectWebDav(creds);
        if (mounted) Navigator.of(context).pop(preview);
      } else {
        await notifier.testWebDavConnection(creds);
        if (mounted) setState(() => _connected = true);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = _friendlyError(_SyncText.of(context), error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = _SyncText.of(context);
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(text.connect),
        scrollable: true,
        constraints: const BoxConstraints(maxWidth: 468),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              TextField(
                controller: _server,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: text.serverUrl,
                  hintText: 'https://cloud.example/dav/',
                ),
                onChanged: (_) => _clearResult(),
              ),
              TextField(
                controller: _remotePath,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                enabled: !_busy,
                decoration: InputDecoration(labelText: text.remotePath),
                onChanged: (_) => _clearResult(),
              ),
              TextField(
                controller: _username,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                enabled: !_busy,
                decoration: InputDecoration(labelText: text.username),
                onChanged: (_) => _clearResult(),
              ),
              TextField(
                controller: _password,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enabled: !_busy,
                decoration: InputDecoration(labelText: text.password),
                onChanged: (_) => _clearResult(),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(text.allowInsecureHttp),
                value: _allowInsecureHttp,
                onChanged: _busy
                    ? null
                    : (checked) => setState(() {
                        _allowInsecureHttp = checked ?? false;
                        _connected = false;
                        _error = null;
                      }),
              ),
              if (_busy) const LinearProgressIndicator(),
              if (_error case final error?)
                Semantics(
                  liveRegion: true,
                  child: Text(error, style: TextStyle(color: colors.error)),
                ),
              if (_connected)
                Semantics(
                  liveRegion: true,
                  child: Text(text.connectionSucceeded),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(text.cancel),
          ),
          TextButton(
            onPressed: _busy ? null : () => _submit(connect: false),
            child: Text(text.testConnection),
          ),
          FilledButton(
            onPressed: _busy ? null : () => _submit(connect: true),
            child: Text(text.connectAction),
          ),
        ],
      ),
    );
  }
}

class _AutoSyncSection extends ConsumerWidget {
  const _AutoSyncSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = _SyncText.of(context);
    final settings = ref.watch(autoSyncSettingsProvider);
    return settings.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (_, _) => PageModule(
        child: ListTile(
          leading: const Icon(Icons.sync_problem_outlined),
          title: Text(text.autoSyncSettingsFailed),
          trailing: IconButton(
            tooltip: text.retry,
            onPressed: () => ref.invalidate(autoSyncSettingsProvider),
            icon: const Icon(Icons.refresh),
          ),
        ),
      ),
      data: (value) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageModule(
            child: SwitchListTile(
              title: Text(text.autoSync),
              value: value.enabled,
              onChanged: (enabled) =>
                  _save(ref, value.copyWith(enabled: enabled)),
            ),
          ),
          PageModule(
            child: SwitchListTile(
              title: Text(text.syncOnStartup),
              value: value.onStartup,
              onChanged: value.enabled
                  ? (enabled) => _save(ref, value.copyWith(onStartup: enabled))
                  : null,
            ),
          ),
          PageModule(
            child: SwitchListTile(
              title: Text(text.syncOnResume),
              value: value.onAppResume,
              onChanged: value.enabled
                  ? (enabled) =>
                        _save(ref, value.copyWith(onAppResume: enabled))
                  : null,
            ),
          ),
          PageModule(
            child: SwitchListTile(
              title: Text(text.syncOnLocalChange),
              value: value.onLocalChange,
              onChanged: value.enabled
                  ? (enabled) =>
                        _save(ref, value.copyWith(onLocalChange: enabled))
                  : null,
            ),
          ),
          PageModule(
            child: SwitchListTile(
              title: Text(text.syncOnNetworkRestored),
              value: value.onNetworkRestored,
              onChanged: value.enabled
                  ? (enabled) =>
                        _save(ref, value.copyWith(onNetworkRestored: enabled))
                  : null,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 16),
            child: PageModule(
              child: DropdownButtonFormField<SyncNetworkPolicy>(
                initialValue: value.networkPolicy,
                isExpanded: true,
                decoration: InputDecoration(labelText: text.syncNetwork),
                items: [
                  DropdownMenuItem(
                    value: SyncNetworkPolicy.any,
                    child: Text(
                      text.syncNetworkAny,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  DropdownMenuItem(
                    value: SyncNetworkPolicy.unmetered,
                    child: Text(
                      text.syncNetworkUnmetered,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                onChanged: value.enabled
                    ? (policy) {
                        if (policy != null) {
                          _save(ref, value.copyWith(networkPolicy: policy));
                        }
                      }
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _save(WidgetRef ref, AutoSyncSettings value) {
    unawaited(ref.read(autoSyncSettingsProvider.notifier).save(value));
  }
}

class SyncConflictsPage extends ConsumerStatefulWidget {
  const SyncConflictsPage({super.key});

  @override
  ConsumerState<SyncConflictsPage> createState() => _SyncConflictsPageState();
}

class _SyncConflictsPageState extends ConsumerState<SyncConflictsPage> {
  late Future<List<SyncConflict>> _conflicts;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    _conflicts = ref.read(accountSyncProvider.notifier).conflicts();
  }

  @override
  Widget build(BuildContext context) {
    final text = _SyncText.of(context);
    return BackgroundScaffold(
      appBar: AppBar(
        title: PageModule(child: Text(text.conflictTitle)),
        actions: [
          IconButton(
            tooltip: text.conflictHistoryTitle,
            icon: const Icon(Icons.history),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const SyncConflictHistoryPage(),
              ),
            ),
          ),
        ],
      ),
      body: FutureBuilder<List<SyncConflict>>(
        future: _conflicts,
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final conflicts = snapshot.data!;
          if (conflicts.isEmpty) {
            return Center(child: PageModule(child: Text(text.noConflicts)));
          }
          return ListView.builder(
            itemCount: conflicts.length,
            itemBuilder: (context, index) {
              final conflict = conflicts[index];
              return PageModule(
                child: Card(
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _entityTitle(conflict.local.entity),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(text.conflictHint),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          children: [
                            OutlinedButton(
                              onPressed: () => _resolve(conflict, true),
                              child: Text(text.useLocal),
                            ),
                            FilledButton(
                              onPressed: () => _resolve(conflict, false),
                              child: Text(text.useCloud),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _resolve(SyncConflict conflict, bool useLocal) async {
    try {
      await ref
          .read(accountSyncProvider.notifier)
          .resolveConflict(conflict, useLocal);
      if (mounted) setState(_reload);
    } catch (error) {
      if (mounted) _showSyncError(context, error);
    }
  }
}

class SyncConflictHistoryPage extends ConsumerStatefulWidget {
  const SyncConflictHistoryPage({super.key});

  @override
  ConsumerState<SyncConflictHistoryPage> createState() =>
      _SyncConflictHistoryPageState();
}

class _SyncConflictHistoryPageState
    extends ConsumerState<SyncConflictHistoryPage> {
  List<Map<String, Object?>>? _rows;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await ref.read(appDatabaseProvider).syncConflictHistory();
    if (mounted) setState(() => _rows = rows);
  }

  static String _stamp(String value) {
    final at = DateTime.parse(value).toLocal();
    String two(int part) => part.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final text = _SyncText.of(context);
    final rows = _rows;
    return BackgroundScaffold(
      appBar: AppBar(title: PageModule(child: Text(text.conflictHistoryTitle))),
      body: rows == null
          ? const Center(child: CircularProgressIndicator())
          : rows.isEmpty
          ? Center(child: PageModule(child: Text(text.conflictHistoryEmpty)))
          : ListView.builder(
              itemCount: rows.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return PageModule(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 16, bottom: 8),
                      child: Text(text.conflictHistoryHint),
                    ),
                  );
                }
                final row = rows[index - 1];
                final resolved = row['resolved_at'] != null;
                return PageModule(
                  child: ListTile(
                    leading: Icon(
                      resolved ? Icons.check_circle_outline : Icons.schedule,
                    ),
                    title: Text('${row['entity_type']} · ${row['entity_id']}'),
                    subtitle: Text(
                      '${_stamp(row['created_at'] as String)} · '
                      '${resolved ? text.conflictHistoryResolved : text.conflictHistoryPending}',
                    ),
                  ),
                );
              },
            ),
    );
  }
}

Future<void> _showMergePreview(
  BuildContext context,
  WidgetRef ref,
  InitialSyncPreview preview,
) async {
  final text = _SyncText.of(context);
  final choices = <String, bool>{};
  var mergeGuestStatistics = false;
  final hasGuestStatistics = await ref
      .read(appDatabaseProvider)
      .hasGuestStatistics();
  if (!context.mounted) return;
  final confirmed = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final complete = preview.conflicts.every(
          (conflict) => choices.containsKey(conflict.id),
        );
        return AlertDialog(
          title: PageModule(child: Text(text.mergeTitle)),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  PageModule(
                    child: Text(
                      text.mergeCounts(
                        preview.localOnly.length,
                        preview.remoteOnly.length,
                        preview.identical.length,
                        preview.conflicts.length,
                      ),
                    ),
                  ),
                  if (hasGuestStatistics)
                    PageModule(
                      child: CheckboxListTile(
                        value: mergeGuestStatistics,
                        title: Text(StatisticsText.of(context).mergeGuest),
                        onChanged: (v) =>
                            setState(() => mergeGuestStatistics = v ?? false),
                      ),
                    ),
                  for (final conflict in preview.conflicts) ...[
                    const Divider(),
                    PageModule(
                      child: Text(_entityTitle(conflict.local.entity)),
                    ),
                    RadioGroup<bool>(
                      groupValue: choices[conflict.id],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => choices[conflict.id] = value);
                        }
                      },
                      child: Column(
                        children: [
                          RadioListTile<bool>(
                            value: true,
                            title: PageModule(child: Text(text.useLocal)),
                          ),
                          RadioListTile<bool>(
                            value: false,
                            title: PageModule(child: Text(text.useCloud)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            PageModule(
              child: TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: _buttonText(text.cancel),
              ),
            ),
            PageModule(
              child: FilledButton(
                onPressed: complete ? () => Navigator.pop(context, true) : null,
                child: _buttonText(text.startSync),
              ),
            ),
          ],
        );
      },
    ),
  );
  if (confirmed == true && context.mounted) {
    await ref
        .read(accountSyncProvider.notifier)
        .confirmInitialMerge(
          preview,
          choices,
          mergeGuestStatistics: mergeGuestStatistics,
        );
  }
}

Future<void> _resumeInitialMerge(BuildContext context, WidgetRef ref) async {
  try {
    final preview = await ref
        .read(accountSyncProvider.notifier)
        .previewInitialMerge();
    if (context.mounted) await _showMergePreview(context, ref, preview);
  } catch (error) {
    if (context.mounted) _showSyncError(context, error);
  }
}

Future<void> _confirmDisconnect(BuildContext context, WidgetRef ref) async {
  final text = _SyncText.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(text.disconnect),
      content: Text(text.disconnectKeepsData),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(text.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(text.disconnect),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;
  try {
    await ref.read(accountSyncProvider.notifier).disconnectWebDav();
  } catch (error) {
    if (context.mounted) _showSyncError(context, error);
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          PageModule(child: Text(message, textAlign: TextAlign.center)),
          const SizedBox(height: 12),
          PageModule(
            child: FilledButton(
              onPressed: onRetry,
              child: Text(_SyncText.of(context).retry),
            ),
          ),
        ],
      ),
    ),
  );
}

IconData _statusIcon(SyncPhase phase) => switch (phase) {
  SyncPhase.error || SyncPhase.offline => Icons.cloud_off_outlined,
  SyncPhase.needsInitialMerge => Icons.merge_outlined,
  _ => Icons.cloud_done_outlined,
};

String _statusLabel(_SyncText text, SyncStatus status) =>
    switch (status.phase) {
      SyncPhase.syncing => text.syncing,
      SyncPhase.error => text.syncFailed,
      SyncPhase.offline => text.waitingNetwork,
      SyncPhase.needsInitialMerge => text.waitingMerge,
      _ => text.synced,
    };

String _entityTitle(SyncEntity entity) =>
    entity.payload['courseName'] as String? ??
    entity.payload['name'] as String? ??
    entity.id;

String _friendlyError(_SyncText text, Object error) => switch (error) {
  FormatException() ||
  WebDavException(code: WebDavErrorCode.invalidConfig) => text.invalidConfig,
  WebDavException(code: WebDavErrorCode.unauthorized) => text.authFailed,
  WebDavException(code: WebDavErrorCode.forbidden) => text.forbidden,
  WebDavException(code: WebDavErrorCode.rateLimited) => text.rateLimited,
  WebDavException(code: WebDavErrorCode.networkError) => text.networkFailed,
  _ => text.operationFailed,
};

void _showSyncError(BuildContext context, Object error) {
  ScaffoldMessenger.of(context).showAppSnackBar(
    SnackBar(content: Text(_friendlyError(_SyncText.of(context), error))),
  );
}

Widget _buttonText(String value) => PageModule(
  child: Text(value, maxLines: 2, softWrap: true, textAlign: TextAlign.center),
);

class _SyncText {
  const _SyncText(this.zh, this.hant);

  final bool zh;
  final bool hant;

  factory _SyncText.of(BuildContext context) {
    final locale = Localizations.localeOf(context);
    final zh = locale.languageCode == 'zh';
    final script = locale.scriptCode?.toLowerCase();
    return _SyncText(zh, script == 'hant' || locale.countryCode == 'TW');
  }

  String pick(String en, String hans, String traditional) =>
      zh ? (hant ? traditional : hans) : en;
  String get privacy => pick('Privacy policy', '隐私政策', '隱私政策');

  String get conflictHistoryTitle => pick('Conflict history', '冲突历史', '衝突歷史');
  String get conflictHistoryHint => pick(
    'Every edit that lost a race, newest first. Resolving a conflict keeps its record here.',
    '这里按时间倒序列出每一次被覆盖的修改；解决冲突后记录仍保留。',
    '這裡按時間倒序列出每一次被覆蓋的修改；解決衝突後記錄仍保留。',
  );
  String get conflictHistoryEmpty =>
      pick('No conflicts yet.', '还没有冲突记录。', '還沒有衝突記錄。');
  String get conflictHistoryResolved => pick('Resolved', '已处理', '已處理');
  String get conflictHistoryPending => pick('Pending', '待处理', '待處理');
  String get title => pick('Account & sync', '账号与同步', '帳號與同步');
  String get connect => pick('Connect WebDAV', '连接 WebDAV', '連線 WebDAV');
  String get connectAction => pick('Connect', '连接', '連線');
  String get serverUrl => pick('Server URL', '服务器地址', '伺服器網址');
  String get remotePath => pick('Remote folder', '远程目录', '遠端資料夾');
  String get username => pick('Username', '用户名', '使用者名稱');
  String get password => pick('Password', '密码', '密碼');
  String get allowInsecureHttp =>
      pick('Allow insecure HTTP', '允许不安全的 HTTP', '允許不安全的 HTTP');
  String get testConnection => pick('Test connection', '测试连接', '測試連線');
  String get connectionSucceeded =>
      pick('Connection successful', '连接成功', '連線成功');
  String get invalidConfig => pick(
    'Check the server URL, folder, and username.',
    '请检查服务器地址、目录和用户名。',
    '請檢查伺服器網址、資料夾與使用者名稱。',
  );
  String get forbidden => pick(
    'The server denied access to this location.',
    '服务器拒绝访问此目录。',
    '伺服器拒絕存取此資料夾。',
  );
  String get rateLimited => pick(
    'Too many requests. Try again later.',
    '请求过于频繁，请稍后重试。',
    '要求過於頻繁，請稍後重試。',
  );
  String get disconnect =>
      pick('Disconnect WebDAV', '断开 WebDAV', '中斷 WebDAV 連線');
  String get disconnectKeepsData => pick(
    'Sync will stop. Courses, DDLs, and statistics stay on this device.',
    '同步将停止。本机的课程、DDL 和统计数据会保留。',
    '同步將停止。本機的課程、DDL 與統計資料會保留。',
  );

  String get cancel => pick('Cancel', '取消', '取消');
  String get retry => pick('Retry', '重试', '重試');
  String get syncNow => pick('Sync now', '立即同步', '立即同步');
  String get autoSync => pick('Automatic sync', '自动同步', '自動同步');
  String get syncOnStartup =>
      pick('When Orbit starts', 'Orbit 启动时', 'Orbit 啟動時');
  String get syncOnResume => pick(
    'When Orbit returns to the foreground',
    'Orbit 回到前台时',
    'Orbit 回到前景時',
  );
  String get syncOnLocalChange =>
      pick('After local schedule changes', '本机课表变更后', '本機課表變更後');
  String get syncOnNetworkRestored =>
      pick('When an allowed network returns', '允许的网络恢复时', '允許的網路恢復時');
  String get syncNetwork => pick('Network', '网络条件', '網路條件');
  String get syncNetworkAny => pick('Any network', '任意网络', '任意網路');
  String get syncNetworkUnmetered =>
      pick('Wi-Fi or Ethernet only', '仅 Wi-Fi 或有线网络', '僅 Wi-Fi 或有線網路');
  String get autoSyncSettingsFailed => pick(
    'Could not load automatic sync settings.',
    '无法加载自动同步设置。',
    '無法載入自動同步設定。',
  );
  String get syncing => pick('Syncing…', '正在同步…', '正在同步…');
  String get synced => pick('Up to date', '已是最新', '已是最新');
  String get syncFailed => pick('Sync failed', '同步失败', '同步失敗');
  String get waitingNetwork =>
      pick('Waiting for network', '等待网络后重试', '等待網路後重試');
  String get waitingMerge =>
      pick('Initial merge required', '需要确认首次合并', '需要確認首次合併');
  String get neverSynced => pick('Not synced yet', '尚未完成同步', '尚未完成同步');
  String lastSync(DateTime value) =>
      pick('Last sync: $value', '上次同步：$value', '上次同步：$value');
  String pending(int count) => pick(
    '$count changes waiting to upload',
    '$count 项修改等待上传',
    '$count 項修改等待上傳',
  );
  String conflicts(int count) => pick(
    '$count conflicts need attention',
    '$count 项冲突需要处理',
    '$count 項衝突需要處理',
  );
  String get conflictTitle => pick('Sync conflicts', '同步冲突', '同步衝突');
  String get noConflicts =>
      pick('No unresolved conflicts', '没有未解决的冲突', '沒有未解決的衝突');
  String get conflictHint => pick(
    'This item changed on two devices. Choose the version to keep.',
    '此内容在两台设备上都被修改，请选择保留的版本。',
    '此內容在兩台裝置上都被修改，請選擇保留的版本。',
  );
  String get useLocal => pick('Use this device', '使用本机版本', '使用本機版本');
  String get useCloud => pick('Use cloud version', '使用云端版本', '使用雲端版本');
  String get reviewMerge => pick('Review initial merge', '查看首次合并', '查看首次合併');
  String get mergeTitle => pick('Review schedule merge', '确认课表合并', '確認課表合併');
  String mergeCounts(int local, int cloud, int same, int conflicts) => pick(
    '$local local only, $cloud cloud only, $same identical, $conflicts conflicts.',
    '本机独有 $local 项，云端独有 $cloud 项，相同 $same 项，冲突 $conflicts 项。',
    '本機獨有 $local 項，雲端獨有 $cloud 項，相同 $same 項，衝突 $conflicts 項。',
  );
  String get startSync => pick('Confirm and sync', '确认并同步', '確認並同步');
  String get authFailed => pick(
    'Authentication failed. Check your WebDAV username and password.',
    '验证失败，请检查 WebDAV 用户名和密码。',
    '驗證失敗，請檢查 WebDAV 使用者名稱與密碼。',
  );

  String get networkFailed => pick(
    'Network unavailable. Try again later.',
    '网络不可用，请稍后重试。',
    '網路無法使用，請稍後重試。',
  );
  String get operationFailed => pick('Operation failed', '操作失败', '操作失敗');
}
