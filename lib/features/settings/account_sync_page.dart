import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/theme/layout_breakpoints.dart';
import 'package:orbit/core/widgets/adaptive_action_pair.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/core/widgets/settings_subpanel.dart';
import 'package:orbit/features/settings/privacy_policy_page.dart';
import 'package:orbit/features/settings/sync_content_page.dart';
import 'package:orbit/features/settings/webdav_conflicts.dart';
import 'package:orbit/features/settings/webdav_connection_form.dart';
import 'package:orbit/features/settings/webdav_initial_merge.dart';
import 'package:orbit/features/settings/webdav_scroll_view.dart';
import 'package:orbit/features/settings/webdav_snapshots_sheet.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/auto_sync_settings.dart';
import 'package:orbit/models/sync_update_text.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';

enum _PageAction { sync, createSnapshot, restoreSnapshot, disconnect, merge }

class AccountSyncPage extends ConsumerStatefulWidget {
  const AccountSyncPage({super.key});

  @override
  ConsumerState<AccountSyncPage> createState() => _AccountSyncPageState();
}

class _AccountSyncPageState extends ConsumerState<AccountSyncPage> {
  final _scrollController = ScrollController(keepScrollOffset: false);
  ({String uid, InitialSyncPreview data})? _preview;
  _PageAction? _action;
  bool _connecting = false;

  bool get _busy => _action != null || _connecting;
  AccountSyncNotifier get _notifier => ref.read(accountSyncProvider.notifier);

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final state = ref.watch(accountSyncProvider);
    return BackgroundScaffold(
      constrainBody: false,
      appBar: AppBar(title: PageModule(child: Text(l10n.webdavTitle))),
      body: state.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => _pageList('webdav-error', [
          const SizedBox(height: 12),
          Text(webDavErrorMessage(l10n, error), textAlign: TextAlign.center),
          const SizedBox(height: 12),
          Center(
            child: OutlinedButton(
              onPressed: () => ref.invalidate(accountSyncProvider),
              child: Text(l10n.actionRetry),
            ),
          ),
        ]),
        data: (status) {
          final account = status.account;
          if (account == null) return _setup(l10n);
          final credentials = ref.watch(webDavCredentialsProvider).valueOrNull;
          if (status.phase == SyncPhase.needsInitialMerge ||
              _action == _PageAction.merge) {
            return _pageScroll('webdav-merge', [
              WebDavInitialMerge(
                key: ValueKey(account.uid),
                preview: _preview?.uid == account.uid ? _preview?.data : null,
                connecting: _connecting,
                confirming: _action == _PageAction.merge,
                onConfirm: _confirmMerge,
              ),
              SliverList.list(
                children: [
                  _connectionActions(l10n, credentials, disabled: _busy),
                  const _PrivacyLink(),
                ],
              ),
            ]);
          }
          return _connected(l10n, status, account, credentials);
        },
      ),
    );
  }

  Widget _pageList(String key, List<Widget> children) =>
      _pageScroll(key, [SliverList.list(children: children)]);

  Widget _pageScroll(String key, List<Widget> slivers) => WebDavScrollView(
    key: ValueKey(key),
    controller: _scrollController,
    slivers: slivers,
  );

  Widget _setup(AppLocalizations l10n) {
    final theme = Theme.of(context);
    return _pageList('webdav-setup', [
      PageModule(
        child: Card(
          key: const Key('webdav-intro-card'),
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.cloud_sync_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    l10n.webdavIntro,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      const SizedBox(height: 16),
      WebDavConnectionForm(
        onTest: (credentials) => _notifier.testWebDavConnection(credentials),
        onConnect: (credentials) =>
            _connect(credentials, synchronizeLinked: true),
      ),
      const _PrivacyLink(),
    ]);
  }

  Widget _connected(
    AppLocalizations l10n,
    SyncStatus status,
    SyncAccount account,
    WebDavCredentials? credentials,
  ) {
    final disabled = _busy || status.phase == SyncPhase.syncing;
    return _pageScroll('webdav-connected', [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: _ServerSummary(
            status: status,
            account: account,
            config: credentials?.config,
            syncing:
                status.phase == SyncPhase.syncing ||
                _action == _PageAction.sync,
            onSync: disabled
                ? null
                : () => _run(_PageAction.sync, _notifier.synchronizeNow),
          ),
        ),
      ),
      if (status.conflictCount > 0)
        WebDavConflictsSection(
          key: ValueKey(account.uid),
          status: status,
          disabled: disabled,
        ),
      SliverList.list(
        children: [
          SettingsGroup(
            title: l10n.webdavSyncPreferences,
            horizontalMargin: 0,
            children: [
              PageModule(
                child: ListTile(
                  leading: const Icon(Icons.tune_rounded),
                  title: Text(l10n.webdavSyncContent),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: disabled
                      ? null
                      : () => Navigator.of(context).push(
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
                builder: (context, snapshot) =>
                    snapshot.data?['required'] == true
                    ? Column(
                        children: [
                          const Divider(height: 1, indent: 16, endIndent: 16),
                          PageModule(
                            child: ListTile(
                              leading: const Icon(Icons.volume_up_outlined),
                              title: Text(SyncUpdateText.of(context).soundHint),
                            ),
                          ),
                        ],
                      )
                    : const SizedBox.shrink(),
              ),
              const Divider(height: 1),
              const _AutoSyncSection(),
            ],
          ),
          SettingsGroup(
            horizontalMargin: 0,
            title: l10n.webdavSnapshots,
            children: [
              PageModule(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: OutlinedButton.icon(
                    key: const Key('webdav-create-snapshot'),
                    onPressed: disabled
                        ? null
                        : () => _run(
                            _PageAction.createSnapshot,
                            () async {
                              await _notifier.createSnapshotBackup();
                            },
                            success: (l10n) => l10n.webdavSnapshotCreated,
                          ),
                    icon: _action == _PageAction.createSnapshot
                        ? const _SmallProgress()
                        : const Icon(Icons.add_rounded),
                    label: Text(
                      l10n.webdavCreateSnapshot,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
              const Divider(height: 1),
              PageModule(
                child: ListTile(
                  key: const Key('webdav-manage-snapshots'),
                  leading: _action == _PageAction.restoreSnapshot
                      ? const _SmallProgress()
                      : const Icon(Icons.history_rounded),
                  title: Text(l10n.webdavManageSnapshots),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: disabled ? null : _manageSnapshots,
                ),
              ),
            ],
          ),
          _connectionActions(l10n, credentials, disabled: disabled),
          const _PrivacyLink(),
        ],
      ),
    ]);
  }

  Widget _connectionActions(
    AppLocalizations l10n,
    WebDavCredentials? credentials, {
    required bool disabled,
  }) => SettingsGroup(
    horizontalMargin: 0,
    title: l10n.webdavConnection,
    children: [
      PageModule(
        child: ListTile(
          key: const Key('webdav-edit'),
          leading: const Icon(Icons.edit_outlined),
          title: Text(l10n.webdavEdit),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: disabled || credentials == null
              ? null
              : () => _edit(credentials),
        ),
      ),
      const Divider(height: 1),
      PageModule(
        child: ListTile(
          key: const Key('webdav-disconnect'),
          leading: _action == _PageAction.disconnect
              ? const _SmallProgress()
              : const Icon(Icons.link_off_rounded),
          textColor: Theme.of(context).colorScheme.error,
          iconColor: Theme.of(context).colorScheme.error,
          title: Text(l10n.webdavDisconnect),
          onTap: disabled ? null : _disconnect,
        ),
      ),
    ],
  );

  Future<void> _connect(
    WebDavCredentials credentials, {
    required bool synchronizeLinked,
  }) async {
    if (_busy) return;
    setState(() {
      _connecting = true;
      _preview = null;
    });
    try {
      final preview = await _notifier.connectWebDav(credentials);
      if (!mounted) return;
      if (preview != null) {
        _preview = (uid: credentials.config.accountUid, data: preview);
      } else if (synchronizeLinked) {
        await _notifier.synchronizeNow();
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _confirmMerge(
    InitialSyncPreview preview,
    Map<String, bool> choices,
  ) => _run(
    _PageAction.merge,
    () => _notifier.confirmInitialMerge(preview, choices),
  );

  Future<void> _edit(WebDavCredentials credentials) =>
      showAdaptiveBottomSheet<void>(
        context: context,
        maxDialogWidth: 560,
        builder: (sheetContext) {
          final wide =
              MediaQuery.sizeOf(sheetContext).width >= kNarrowDialogBreakpoint;
          return SingleChildScrollView(
            key: const Key('webdav-edit-sheet'),
            padding: EdgeInsets.fromLTRB(16, wide ? 16 : 0, 16, 0),
            child: WebDavConnectionForm(
              initialCredentials: credentials,
              editing: true,
              onTest: (value) => _notifier.testWebDavConnection(value),
              onConnect: (value) async {
                await _connect(value, synchronizeLinked: false);
                if (sheetContext.mounted) Navigator.pop(sheetContext);
              },
            ),
          );
        },
      );

  Future<void> _manageSnapshots() async {
    final accountUid = ref.read(accountSyncProvider).valueOrNull?.account?.uid;
    final snapshot = await showWebDavSnapshots(
      context,
      _notifier.listSnapshotBackups,
    );
    if (snapshot == null ||
        !mounted ||
        ref.read(accountSyncProvider).valueOrNull?.account?.uid != accountUid) {
      return;
    }
    await _run(
      _PageAction.restoreSnapshot,
      () => _notifier.restoreSnapshotBackup(snapshot.fileName),
      success: (l10n) => l10n.webdavSnapshotRestored,
    );
  }

  Future<void> _disconnect() async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          scrollable: true,
          title: Text(l10n.webdavDisconnect),
          content: Text(l10n.webdavDisconnectConfirm),
          actions: [
            AdaptiveActionPair.dialog(
              first: TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(
                  MaterialLocalizations.of(dialogContext).cancelButtonLabel,
                ),
              ),
              second: FilledButton(
                key: const Key('webdav-disconnect-confirm'),
                style: FilledButton.styleFrom(
                  backgroundColor: colors.error,
                  foregroundColor: colors.onError,
                ),
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(l10n.webdavDisconnect, textAlign: TextAlign.center),
              ),
            ),
          ],
        );
      },
    );
    if (confirmed == true && mounted) {
      await _run(_PageAction.disconnect, _notifier.disconnectWebDav);
      if (mounted &&
          ref.read(accountSyncProvider).valueOrNull?.account == null) {
        _preview = null;
      }
    }
  }

  Future<void> _run(
    _PageAction action,
    Future<void> Function() operation, {
    String Function(AppLocalizations)? success,
  }) async {
    if (_busy) return;
    setState(() => _action = action);
    try {
      await operation();
      if (mounted && success != null) {
        _showMessage(context, success(AppLocalizations.of(context)!));
      }
    } catch (error) {
      if (mounted) _showError(context, error);
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }
}

class _ServerSummary extends StatelessWidget {
  const _ServerSummary({
    required this.status,
    required this.account,
    required this.config,
    required this.syncing,
    required this.onSync,
  });

  final SyncStatus status;
  final SyncAccount account;
  final WebDavConfig? config;
  final bool syncing;
  final VoidCallback? onSync;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (label, icon, fill, ink) = switch (status.phase) {
      SyncPhase.syncing => (
        l10n.webdavSyncing,
        Icons.sync_rounded,
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      SyncPhase.offline => (
        l10n.webdavOffline,
        Icons.cloud_off_outlined,
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
      ),
      SyncPhase.error => (
        l10n.webdavSyncFailed,
        Icons.error_outline_rounded,
        colors.errorContainer,
        colors.onErrorContainer,
      ),
      _ when status.conflictCount > 0 => (
        l10n.webdavHasConflicts,
        Icons.warning_amber_rounded,
        colors.tertiaryContainer,
        colors.onTertiaryContainer,
      ),
      _ when status.lastSyncedAt == null => (
        l10n.webdavNeverSynced,
        Icons.schedule_rounded,
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
      ),
      _ => (
        l10n.webdavSynced,
        Icons.check_rounded,
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
    };
    final lastSync = status.lastSyncedAt;
    return PageModule(
      child: Card(
        key: const Key('webdav-summary-card'),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  Semantics(
                    label: l10n.webdavHost,
                    child: Text(
                      config?.serverUri.host ??
                          account.username ??
                          l10n.webdavConnection,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: BackgroundPageScope.surface(context, fill),
                      shape: const StadiumBorder(),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 6,
                        children: [
                          Icon(icon, color: ink, size: 16),
                          Flexible(
                            child: Text(
                              label,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  _SummaryDetail(
                    label: l10n.webdavRemotePath,
                    value:
                        config?.normalizedRemotePath ??
                        WebDavPreset.custom.defaultRemotePath,
                    icon: Icons.folder_outlined,
                  ),
                  _SummaryDetail(
                    label: l10n.webdavUsername,
                    value: config?.username ?? account.email,
                    icon: Icons.person_outline_rounded,
                  ),
                ],
              ),
              const Divider(height: 1),
              Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  if (lastSync != null)
                    Text(
                      l10n.webdavLastSync(formatWebDavTime(context, lastSync)),
                    ),
                  Text(l10n.webdavPending(status.pendingCount)),
                ],
              ),
              if (status.message case final String message
                  when status.phase == SyncPhase.error)
                Text(
                  webDavErrorMessage(l10n, message),
                  style: TextStyle(color: colors.error),
                ),
              FilledButton.icon(
                key: const Key('webdav-sync-now'),
                onPressed: onSync,
                icon: syncing
                    ? const _SmallProgress()
                    : const Icon(Icons.refresh_rounded),
                label: Text(
                  syncing ? l10n.webdavSyncing : l10n.webdavSyncNow,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SummaryDetail extends StatelessWidget {
  const _SummaryDetail({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Semantics(
      label: label,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: [
          Icon(icon, size: 18, color: color),
          Flexible(
            child: Text(
              value,
              style: theme.textTheme.bodyMedium?.copyWith(color: color),
            ),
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
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(autoSyncSettingsProvider);
    return settings.when(
      loading: () => const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: _SmallProgress()),
      ),
      error: (_, _) => PageModule(
        child: ListTile(
          leading: const Icon(Icons.sync_problem_outlined),
          title: Text(l10n.webdavAutoSyncSettingsFailed),
          trailing: IconButton(
            tooltip: l10n.actionRetry,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => ref.invalidate(autoSyncSettingsProvider),
          ),
        ),
      ),
      data: (value) => Column(
        children: [
          PageModule(
            child: SwitchListTile(
              key: const Key('webdav-auto-sync'),
              title: Text(l10n.webdavAutoSync),
              value: value.enabled,
              onChanged: (enabled) =>
                  _save(context, ref, value.copyWith(enabled: enabled)),
            ),
          ),
          SettingsSubpanel(
            expanded: value.enabled,
            child: Column(
              children: [
                SwitchListTile(
                  key: const Key('webdav-auto-startup'),
                  title: Text(l10n.webdavSyncOnStartup),
                  value: value.onStartup,
                  onChanged: (enabled) =>
                      _save(context, ref, value.copyWith(onStartup: enabled)),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                SwitchListTile(
                  key: const Key('webdav-auto-resume'),
                  title: Text(l10n.webdavSyncOnResume),
                  value: value.onAppResume,
                  onChanged: (enabled) =>
                      _save(context, ref, value.copyWith(onAppResume: enabled)),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                SwitchListTile(
                  key: const Key('webdav-auto-local-change'),
                  title: Text(l10n.webdavSyncOnLocalChange),
                  value: value.onLocalChange,
                  onChanged: (enabled) => _save(
                    context,
                    ref,
                    value.copyWith(onLocalChange: enabled),
                  ),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                SwitchListTile(
                  key: const Key('webdav-auto-network'),
                  title: Text(l10n.webdavSyncOnNetworkRestored),
                  value: value.onNetworkRestored,
                  onChanged: (enabled) => _save(
                    context,
                    ref,
                    value.copyWith(onNetworkRestored: enabled),
                  ),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                SwitchListTile(
                  key: const Key('webdav-wifi-only'),
                  title: Text(l10n.webdavWifiOnly),
                  subtitle: Text(l10n.webdavWifiOnlyHint),
                  value: value.networkPolicy == SyncNetworkPolicy.unmetered,
                  onChanged: (enabled) => _save(
                    context,
                    ref,
                    value.copyWith(
                      networkPolicy: enabled
                          ? SyncNetworkPolicy.unmetered
                          : SyncNetworkPolicy.any,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _save(
    BuildContext context,
    WidgetRef ref,
    AutoSyncSettings value,
  ) async {
    try {
      await ref.read(autoSyncSettingsProvider.notifier).save(value);
    } catch (error) {
      if (context.mounted) _showError(context, error);
    }
  }
}

class _PrivacyLink extends StatelessWidget {
  const _PrivacyLink();

  @override
  Widget build(BuildContext context) => PageModule(
    child: ListTile(
      leading: const Icon(Icons.privacy_tip_outlined),
      title: Text(AppLocalizations.of(context)!.webdavPrivacy),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const PrivacyPolicyPage()),
      ),
    ),
  );
}

class _SmallProgress extends StatelessWidget {
  const _SmallProgress();

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 16,
    child: CircularProgressIndicator(strokeWidth: 2),
  );
}

void _showMessage(
  BuildContext context,
  String message, {
  bool isError = false,
}) {
  ScaffoldMessenger.of(
    context,
  ).showAppSnackBar(SnackBar(content: Text(message)), isError: isError);
}

void _showError(BuildContext context, Object error) => _showMessage(
  context,
  webDavErrorMessage(AppLocalizations.of(context)!, error),
  isError: true,
);
