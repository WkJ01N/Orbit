import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/widgets/app_snack_bar.dart';
import 'package:orbit/core/widgets/orbit_page_body.dart';
import 'package:orbit/core/widgets/orbit_scroll_behavior.dart';
import 'package:orbit/core/widgets/settings_app_bar.dart';
import 'package:orbit/features/import/import_page.dart';
import 'package:orbit/features/notices/notice_app_bar.dart';
import 'package:orbit/features/notices/notice_settings_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/campus_notice.dart';
import 'package:orbit/providers/campus_notice_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:url_launcher/url_launcher.dart';

class NoticeIcon extends ConsumerWidget {
  const NoticeIcon({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unread = ref.watch(
      campusNoticesProvider.select((v) => v.newIds.isNotEmpty),
    );
    return Badge(
      isLabelVisible: unread,
      backgroundColor: Theme.of(context).colorScheme.primary,
      child: Icon(
        Icons.campaign_outlined,
        semanticLabel: unread
            ? AppLocalizations.of(context)!.noticeUnread
            : null,
      ),
    );
  }
}

// Keep the normal Material transition builder so Orbit still captures the
// wallpaper and page theme. The pull has already animated the forward entry.
class _RevealedNoticesRoute extends MaterialPageRoute<void> {
  _RevealedNoticesRoute() : super(builder: (_) => const CampusNoticesPage());

  @override
  Duration get transitionDuration => Duration.zero;
}

class CampusNoticesPage extends ConsumerStatefulWidget {
  const CampusNoticesPage({super.key, this.preview = false});
  final bool preview;

  static Future<void> show(BuildContext context, {bool revealed = false}) =>
      Navigator.of(context).push(
        revealed
            ? _RevealedNoticesRoute()
            : MaterialPageRoute<void>(
                builder: (_) => const CampusNoticesPage(),
              ),
      );

  @override
  ConsumerState<CampusNoticesPage> createState() => _CampusNoticesPageState();
}

class _CampusNoticesPageState extends ConsumerState<CampusNoticesPage> {
  NoticeChannel? _selected;
  bool _searching = false;
  String _query = '';
  CampusNotices? _opened;
  CampusNotices? _viewing;

  @override
  void dispose() {
    _viewing?.leaveInbox();
    super.dispose();
  }

  void _open(CampusNotices notifier) {
    if (widget.preview ||
        _opened == notifier ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    _opened = notifier;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await notifier.ready;
      if (!mounted ||
          _opened != notifier ||
          !ref.read(campusNoticesProvider).signedIn) {
        return;
      }
      _viewing?.leaveInbox();
      _viewing = notifier;
      notifier.enterInbox();
      if (ref.read(campusNoticesProvider).preferences.asked) return;
      final l = AppLocalizations.of(context)!;
      final enable = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(l.noticeAsk),
          content: Text(l.noticeTiming),
          actions: [
            TextButton(
              key: const Key('notice-decline'),
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.noticeDecline),
            ),
            FilledButton(
              key: const Key('notice-allow'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.noticeAllow),
            ),
          ],
        ),
      );
      if (mounted && _opened == notifier) {
        await setNoticeAlerts(context, ref, enable ?? false);
      }
    });
  }

  Future<void> _login() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => const ImportPage(showBackButton: true),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final inbox = ref.watch(campusNoticesProvider);
    final notifier = ref.watch(campusNoticesProvider.notifier);
    final loading = ref.watch(wemustSyncProvider.select((s) => s.isLoading));
    if (inbox.ready && inbox.signedIn) _open(notifier);
    final items = inbox.visible(_selected, _query);
    final more = _selected == null
        ? inbox.more.isNotEmpty
        : inbox.more.contains(_selected);
    if (widget.preview) {
      return OrbitPageBody(
        child: _body(l, inbox, notifier, loading, items, more),
      );
    }
    return BackgroundScaffold(
      appBar: noticeAppBar(
        leading: const BackButton(),
        title: NoticeBarTitle(l.campusNotices),
        search: inbox.signedIn
            ? IconButton(
                key: const Key('notice-search'),
                icon: Icon(_searching ? Icons.close : Icons.search),
                tooltip: _searching
                    ? MaterialLocalizations.of(context).closeButtonTooltip
                    : l.noticeSearch,
                onPressed: () => setState(() {
                  _searching = !_searching;
                  _query = '';
                }),
              )
            : const SizedBox.shrink(),
        preferences: inbox.signedIn
            ? IconButton(
                key: const Key('notice-preferences'),
                tooltip: l.noticeAlerts,
                icon: const Icon(Icons.tune),
                onPressed: () => NoticeSettingsPage.show(context),
              )
            : null,
      ),
      body: _body(l, inbox, notifier, loading, items, more),
    );
  }

  Widget _body(
    AppLocalizations l,
    NoticeInbox inbox,
    CampusNotices notifier,
    bool loading,
    List<CampusNotice> items,
    bool more,
  ) {
    return !inbox.ready || loading
        ? const Center(child: CircularProgressIndicator())
        : !inbox.signedIn
        ? Center(
            child: TextButton.icon(
              icon: const Icon(Icons.login),
              onPressed: _login,
              label: Text(l.noticeSignIn),
            ),
          )
        : Column(
            children: [
              if (_searching)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: TextField(
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: l.noticeSearch,
                      prefixIcon: const Icon(Icons.search),
                    ),
                    onChanged: (value) => setState(() => _query = value),
                  ),
                ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: Row(
                  spacing: 8,
                  children: [
                    for (final c in [null, ...NoticeChannel.values])
                      ChoiceChip(
                        key: Key('notice-filter-${c?.name ?? 'all'}'),
                        showCheckmark: false,
                        label: Text(noticeChannelLabel(l, c)),
                        selected: c == _selected,
                        onSelected: (_) => setState(() => _selected = c),
                      ),
                  ],
                ),
              ),
              if (inbox.busy) const LinearProgressIndicator(minHeight: 2),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: notifier.refresh,
                  child: ListView.builder(
                    key: ValueKey((_selected, _query)),
                    physics: OrbitScrollBehavior.refreshPhysics(context),
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    itemCount: items.length + 2,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        if (inbox.failed) {
                          return ListTile(
                            title: Text(
                              inbox.needsLogin
                                  ? l.noticeSignIn
                                  : l.noticeFailed,
                            ),
                            trailing: TextButton(
                              onPressed: inbox.needsLogin
                                  ? _login
                                  : notifier.refresh,
                              child: Text(
                                inbox.needsLogin
                                    ? l.wemustSignIn
                                    : l.actionRetry,
                              ),
                            ),
                          );
                        }
                        if (items.isEmpty && !inbox.busy) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 48),
                            child: Center(
                              child: Text(
                                _query.isEmpty
                                    ? l.noticeEmpty
                                    : l.noticeNoMatches,
                              ),
                            ),
                          );
                        }
                        return const SizedBox.shrink();
                      }
                      if (index == items.length + 1) {
                        return Center(
                          child: Wrap(
                            spacing: 8,
                            children: [
                              if (more)
                                TextButton(
                                  onPressed: inbox.busy
                                      ? null
                                      : () => notifier.refresh(
                                          more: true,
                                          channel: _selected,
                                        ),
                                  child: Text(l.noticeMore),
                                ),
                              if (items.any(inbox.unread))
                                TextButton(
                                  onPressed: () => notifier.markRead(items),
                                  child: Text(l.noticeMarkRead),
                                ),
                            ],
                          ),
                        );
                      }
                      final item = items[index - 1];
                      final unread = inbox.unread(item);
                      final pinned = item.channel == NoticeChannel.important;
                      final colors = Theme.of(context).colorScheme;
                      return Card(
                        key: ValueKey('notice-${item.id}'),
                        margin: const EdgeInsets.only(bottom: 8),
                        color: pinned ? colors.primaryContainer : null,
                        clipBehavior: Clip.antiAlias,
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 6,
                          ),
                          title: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              if (pinned) ...[
                                Icon(
                                  Icons.push_pin_outlined,
                                  color: colors.onPrimaryContainer,
                                  size: 18,
                                ),
                                const SizedBox(width: 6),
                              ],
                              Expanded(
                                child: Text(
                                  item.title,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: unread
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                    color: pinned
                                        ? colors.onPrimaryContainer
                                        : null,
                                  ),
                                ),
                              ),
                              if (unread)
                                Padding(
                                  padding: const EdgeInsets.only(left: 8),
                                  child: Icon(
                                    Icons.circle,
                                    size: 8,
                                    color: colors.primary,
                                    semanticLabel: l.noticeUnread,
                                  ),
                                ),
                            ],
                          ),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              children: [
                                if (_selected == null)
                                  Text(noticeChannelLabel(l, item.channel)),
                                if (item.department.isNotEmpty)
                                  Text(item.department),
                                if (item.date.isNotEmpty) Text(item.date),
                              ],
                            ),
                          ),
                          onTap: () {
                            notifier.markRead([item]);
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    _NoticeDetail(item: item, owner: notifier),
                              ),
                            );
                          },
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          );
  }
}

class _NoticeDetail extends ConsumerWidget {
  const _NoticeDetail({required this.item, required this.owner});
  final CampusNotice item;
  final CampusNotices owner;

  Future<void> _openOriginal(BuildContext context) async {
    final english = Localizations.localeOf(context).languageCode == 'en';
    try {
      if (await launchUrl(
        item.original(english: english),
        mode: LaunchMode.externalApplication,
      )) {
        return;
      }
    } catch (_) {
      // There may be no browser registered.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showAppSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.noticeOpenFailed)),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return BackgroundScaffold(
      appBar: settingsAppBar(
        context,
        title: noticeChannelLabel(l, item.channel),
      ),
      body: ref.watch(campusNoticesProvider.notifier) != owner
          ? Center(child: Text(l.noticeSignIn))
          : SelectionArea(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                children: [
                  Text(item.title, style: theme.textTheme.headlineSmall),
                  const SizedBox(height: 12),
                  DefaultTextStyle(
                    style: theme.textTheme.bodySmall!.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 6,
                      children: [
                        if (item.department.isNotEmpty) Text(item.department),
                        if (item.date.isNotEmpty)
                          Text('${item.date} ${item.time}'.trim()),
                        if (item.expires.isNotEmpty)
                          Text(l.noticeExpires(item.expires)),
                      ],
                    ),
                  ),
                  if (item.content.isNotEmpty) ...[
                    const Divider(height: 32),
                    Text(
                      item.content,
                      style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
                    ),
                  ],
                  for (final file in item.attachments)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.attach_file),
                      title: Text(file),
                      onTap: () => _openOriginal(context),
                    ),
                  const SizedBox(height: 24),
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.open_in_new),
                    label: Text(l.noticeOriginal),
                    onPressed: () => _openOriginal(context),
                  ),
                ],
              ),
            ),
    );
  }
}
