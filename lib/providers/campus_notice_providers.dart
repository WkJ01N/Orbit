import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/campus_notice.dart';
import 'package:orbit/providers/permission_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/providers/wemust_sync_providers.dart';
import 'package:orbit/services/campus_notice_client.dart';
import 'package:orbit/services/must_cas_client.dart';
import 'package:orbit/services/notification_permission_service.dart';

final campusNoticeClientProvider = Provider<CampusNoticeClient Function()>(
  (ref) => CampusNoticeClient.new,
);

final campusNoticesProvider = StateNotifierProvider<CampusNotices, NoticeInbox>(
  (ref) {
    final owner = ref.watch(
      wemustSyncProvider.select((value) {
        final sync = value.valueOrNull;
        return sync != null && sync.isSignedIn
            ? sync.settings.studentNo?.trim()
            : null;
      }),
    );
    return CampusNotices(ref, owner, ref.watch(campusNoticeClientProvider)());
  },
);

class NoticeInbox {
  const NoticeInbox({
    this.ready = false,
    this.signedIn = false,
    this.busy = false,
    this.failed = false,
    this.needsLogin = false,
    this.preferences = const NoticePreferences(),
    this.feeds = const {},
    this.more = const {},
    this.read = const {},
    this.newIds = const {},
  });

  final bool ready, signedIn, busy, failed, needsLogin;
  final NoticePreferences preferences;
  final Map<NoticeChannel, List<CampusNotice>> feeds;
  final Set<NoticeChannel> more;
  final Set<String> read;

  /// Newly received since the inbox was last opened. Independent of article reads.
  final Set<String> newIds;

  bool unread(CampusNotice item) => !item.read && !read.contains(item.id);
  bool get hasUnread => feeds.values.expand((v) => v).any(unread);

  List<CampusNotice> visible(NoticeChannel? channel, String query) {
    final key = noticeSearchKey(query);
    final ids = <String>{};
    final items = [
      for (final c in NoticeChannel.values)
        if (channel == null || c == channel)
          for (final item in feeds[c] ?? const <CampusNotice>[])
            if (item.matches(key) && ids.add(item.id)) item,
    ];
    if (channel == null) {
      items.sort((a, b) {
        if (a.channel != b.channel) {
          if (a.channel == NoticeChannel.important) return -1;
          if (b.channel == NoticeChannel.important) return 1;
        }
        final date = b.date.compareTo(a.date);
        return date == 0 ? b.time.compareTo(a.time) : date;
      });
    }
    return items;
  }

  NoticeInbox copyWith({
    bool? busy,
    bool? failed,
    bool? needsLogin,
    NoticePreferences? preferences,
    Map<NoticeChannel, List<CampusNotice>>? feeds,
    Set<NoticeChannel>? more,
    Set<String>? read,
    Set<String>? newIds,
  }) => NoticeInbox(
    ready: ready,
    signedIn: signedIn,
    busy: busy ?? this.busy,
    failed: failed ?? this.failed,
    needsLogin: needsLogin ?? this.needsLogin,
    preferences: preferences ?? this.preferences,
    feeds: feeds ?? this.feeds,
    more: more ?? this.more,
    read: read ?? this.read,
    newIds: newIds ?? this.newIds,
  );
}

class CampusNotices extends StateNotifier<NoticeInbox> {
  CampusNotices(this._ref, String? owner, this._client)
    : _key = owner == null || owner.isEmpty
          ? null
          : 'campusNotices.v1.${sha256.convert(utf8.encode(owner))}',
      super(const NoticeInbox()) {
    ready = _load();
  }

  final Ref _ref;
  final CampusNoticeClient _client;
  final String? _key;
  late final Future<void> ready;
  final _pages = <NoticeChannel, int>{};
  final _known = <String>{};
  Future<void> _writes = Future.value();
  Future<void>? _loading;
  DateTime? _lastCheck;
  bool _suspended = false;
  int _viewers = 0;

  Future<void> _load() async {
    if (_key == null) {
      state = const NoticeInbox(ready: true);
      return;
    }
    try {
      final data = await _ref.read(settingsServiceProvider).loadLocalJson(_key);
      if (!mounted) return;
      final feeds = <NoticeChannel, List<CampusNotice>>{};
      for (final c in NoticeChannel.values) {
        final raw = data[c.name];
        if (raw is List) {
          feeds[c] = raw
              .whereType<Map>()
              .map((m) => CampusNotice.parse(c, m, cached: true))
              .whereType<CampusNotice>()
              .toList();
          _pages[c] = 1;
        }
      }
      _known.addAll((data['known'] as List?)?.whereType<String>() ?? const []);
      state = NoticeInbox(
        ready: true,
        signedIn: true,
        feeds: feeds,
        read: (data['read'] as List?)?.whereType<String>().toSet() ?? {},
        newIds: (data['newIds'] as List?)?.whereType<String>().toSet() ?? {},
        preferences: NoticePreferences.fromJson(data),
      );
    } catch (_) {
      if (mounted) {
        state = const NoticeInbox(ready: true, signedIn: true, failed: true);
      }
    }
  }

  Future<bool> _save() async {
    if (_key == null || !mounted) return false;
    final service = _ref.read(settingsServiceProvider);
    final data = {
      ...state.preferences.toJson(),
      'known': _known.toList(),
      'read': state.read.toList(),
      'newIds': state.newIds.toList(),
      for (final entry in state.feeds.entries)
        entry.key.name: entry.value
            .take(CampusNoticeClient.pageSize)
            .map((n) => n.toJson())
            .toList(),
    };
    try {
      await (_writes = _writes
          .catchError((_) {})
          .then((_) => service.saveLocalJson(_key, data)));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> configure(NoticePreferences value) async {
    final previous = state.preferences;
    state = state.copyWith(preferences: value);
    final saved = await _save();
    if (!saved && mounted && identical(state.preferences, value)) {
      state = state.copyWith(preferences: previous);
    }
    if (mounted && !state.preferences.enabled) unawaited(dismiss());
    return saved;
  }

  void enterInbox() {
    _viewers++;
    if (state.newIds.isNotEmpty) {
      state = state.copyWith(newIds: const {});
      unawaited(_save());
    }
    unawaited(dismiss());
    unawaited(refresh());
  }

  void leaveInbox() {
    if (_viewers > 0) _viewers--;
  }

  Future<void> dismiss() async {
    try {
      await _ref.read(reminderSchedulerProvider).dismissCampusNotices();
    } catch (_) {
      // Notification support is optional.
    }
  }

  void markRead(Iterable<CampusNotice> items) {
    final read = {...state.read, ...items.map((n) => n.id)};
    while (read.length > 1000) {
      read.remove(read.first);
    }
    state = state.copyWith(read: read);
    unawaited(_save());
  }

  Future<void> checkAutomatically() async {
    await ready;
    if (!mounted || _suspended || !state.preferences.asked || state.busy) {
      return;
    }
    final sync = _ref.read(wemustSyncProvider).valueOrNull;
    if (sync == null ||
        !sync.isSignedIn ||
        sync.settings.autoUpdatePausedReason != null ||
        (!state.preferences.enabled &&
            sync.settings.autoUpdateInterval.duration == null) ||
        sync.isSyncing ||
        sync.isMoodleSyncing) {
      return;
    }
    final now = _ref.read(wemustClockProvider)();
    if (_lastCheck != null &&
        now.difference(_lastCheck!) < const Duration(minutes: 5)) {
      return;
    }
    if (sync.settings.wifiOnly) {
      try {
        final links = await _ref.read(wemustConnectivityCheckProvider)();
        if (!links.contains(ConnectivityResult.wifi) &&
            !links.contains(ConnectivityResult.ethernet)) {
          return;
        }
      } catch (_) {
        return;
      }
    }
    if (mounted && state.preferences.asked) await refresh();
  }

  Future<void> refresh({bool more = false, NoticeChannel? channel}) =>
      _loading ??= _refresh(more, channel).whenComplete(() => _loading = null);

  Future<void> _refresh(bool more, NoticeChannel? channel) async {
    await ready;
    if (!mounted || !state.signedIn) return;
    _lastCheck = _ref.read(wemustClockProvider)();
    state = state.copyWith(busy: true, failed: false, needsLogin: false);
    final english = _ref.read(localeProvider).languageCode == 'en';
    final feeds = {...state.feeds};
    final remaining = {...state.more};
    final fresh = <CampusNotice>[];
    final received = <String>{};
    var failed = false;
    var needsLogin = false;
    try {
      final store = _ref.read(wemustCredentialStoreProvider);
      final credentials = await store.readCredentials();
      if (!mounted) return;
      final owner = _ref
          .read(wemustSyncProvider)
          .valueOrNull
          ?.settings
          .studentNo
          ?.trim();
      // During account replacement the secure store may already hold the new
      // credentials while the timetable transaction still belongs to the old user.
      if (credentials == null ||
          owner == null ||
          (credentials.username.trim() != owner &&
              (await store.readStudentIdentity())?.studentNo?.trim() !=
                  owner)) {
        throw const WemustClientException(
          WemustAuthErrorCode.missingCredentials,
          'Sign in required',
        );
      }
      if (!mounted) return;
      Future<void> connect() => _client.connect(
        username: credentials.username,
        password: credentials.password,
      );
      await connect();
      _suspended = false;
      var renewed = false;
      for (final c in NoticeChannel.values) {
        if (!mounted) return;
        if (more &&
            (!remaining.contains(c) || channel != null && c != channel)) {
          continue;
        }
        final page = more ? (_pages[c] ?? 1) + 1 : 1;
        Future<NoticePage> fetch() =>
            _client.fetch(c, page: page, english: english);
        try {
          NoticePage result;
          try {
            result = await fetch();
          } on WemustClientException catch (e) {
            if (renewed || e.code != WemustAuthErrorCode.tokenExpired) rethrow;
            renewed = true;
            await connect();
            result = await fetch();
          }
          // A new or previously unavailable channel needs its own baseline.
          final baseline = !feeds.containsKey(c);
          final ids = <String>{};
          final items = [
            if (more) ...?feeds[c],
            ...result.items,
          ].where((n) => ids.add(n.id)).toList();
          for (final item in result.items) {
            if (!more && !baseline && !_known.contains(item.id)) {
              fresh.add(item);
            }
            received.add(item.id);
          }
          feeds[c] = items;
          _pages[c] = page;
          if (result.hasMore) {
            remaining.add(c);
          } else {
            remaining.remove(c);
          }
        } on WemustClientException catch (error) {
          if (error.code != WemustAuthErrorCode.apiError &&
              error.code != WemustAuthErrorCode.unexpectedResponse) {
            rethrow;
          }
          failed = true;
        }
      }
    } on WemustClientException catch (error) {
      failed = true;
      needsLogin = const {
        WemustAuthErrorCode.invalidCredentials,
        WemustAuthErrorCode.accountLocked,
        WemustAuthErrorCode.captchaRequired,
        WemustAuthErrorCode.missingCredentials,
        WemustAuthErrorCode.tokenExpired,
      }.contains(error.code);
      if (needsLogin) _suspended = true;
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    _known
      ..removeAll(received)
      ..addAll(received);
    while (_known.length > 1000) {
      _known.remove(_known.first);
    }
    final newIds = <String>{
      ...state.newIds,
      if (_viewers == 0) ...fresh.where(state.unread).map((n) => n.id),
    }..retainAll(feeds.values.expand((items) => items.map((n) => n.id)));
    state = state.copyWith(
      feeds: feeds,
      newIds: newIds,
      more: remaining,
      busy: false,
      failed: failed,
      needsLogin: needsLogin,
    );
    if (!await _save() ||
        !mounted ||
        _viewers > 0 ||
        fresh.isEmpty ||
        !state.preferences.enabled) {
      return;
    }
    try {
      final auth = await _ref
          .read(notificationPermissionServiceProvider)
          .query();
      if (!mounted ||
          _viewers > 0 ||
          auth != NotificationPermissionState.allowed) {
        return;
      }
      final ids = fresh
          .where((n) => state.newIds.contains(n.id))
          .where(state.unread)
          .where(state.preferences.accepts)
          .map((n) => n.id)
          .toSet();
      if (ids.isEmpty) return;
      final l = lookupAppLocalizations(_ref.read(localeProvider));
      await _ref
          .read(reminderSchedulerProvider)
          .showCampusNotices(
            title: l.campusNotices,
            body: l.noticeNew(ids.length),
          );
    } catch (_) {
      // A delivery failure must never invalidate the inbox or cause duplicate alerts.
    }
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }
}
