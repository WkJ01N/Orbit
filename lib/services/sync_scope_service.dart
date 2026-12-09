import 'package:orbit/models/sync_content.dart';
import 'package:orbit/services/settings_service.dart';

class SyncScopeService {
  SyncScopeService(
    this.settings, {
    required this._loadPolicy,
    required this._savePolicy,
  });

  final SettingsService settings;
  final Future<SyncScopePolicy> Function() _loadPolicy;
  final Future<SyncScopePolicy> Function(SyncScopePolicy) _savePolicy;
  Future<void> _pending = Future<void>.value();
  String? accountUid;

  String get key => 'sync_scope_${accountUid ?? "local"}';

  Future<SyncSelection> localSelection() => _localSelection(key);

  Future<SyncSelection> _localSelection(
    String accountKey, {
    SyncScopePolicy? cached,
  }) async {
    final saved = await settings.loadLocalJson('${accountKey}_device');
    if (saved.isNotEmpty) return SyncSelection.fromJson(saved);
    final policy = cached ?? await _cachedPolicy(accountKey);
    return policy.revision > 0 ? policy.selection : SyncSelection.defaults;
  }

  Future<SyncScopePolicy> cachedPolicy() => _cachedPolicy(key);

  Future<SyncScopePolicy> _cachedPolicy(String accountKey) async =>
      SyncScopePolicy.fromJson(await settings.loadLocalJson(accountKey));

  Future<SyncSelection> selection() => _selection(key);

  Future<SyncSelection> _selection(String accountKey) async {
    final policy = await _cachedPolicy(accountKey);
    return policy.mode == SyncScopeMode.shared
        ? policy.selection
        : _localSelection(accountKey, cached: policy);
  }

  Future<SyncScopePolicy> refresh() {
    final accountKey = key;
    return _serialize(() async {
      final cached = await settings.loadLocalJson(accountKey);
      final previous = SyncScopePolicy.fromJson(cached);
      final remote = await _loadPolicy();
      final modeChanged = previous.mode != remote.mode;
      if (modeChanged &&
          cached.isNotEmpty &&
          (await settings.loadLocalJson('${accountKey}_device')).isEmpty) {
        final deviceSelection = previous.mode == SyncScopeMode.shared
            ? previous.selection
            : await _localSelection(accountKey, cached: previous);
        await settings.saveLocalJson(
          '${accountKey}_device',
          deviceSelection.toJson(),
        );
      }
      await settings.saveLocalJson(accountKey, remote.toJson());
      return remote;
    });
  }

  Future<SyncSelection> appliedSelection() => _appliedSelection(key);

  Future<SyncSelection> _appliedSelection(String accountKey) async {
    final saved = await settings.loadLocalJson('${accountKey}_applied');
    return saved.isEmpty
        ? SyncSelection.defaults
        : SyncSelection.fromJson(saved);
  }

  Future<Set<SyncCategory>> pendingCategories() async {
    final accountKey = key;
    return (await _selection(
      accountKey,
    )).enabled.difference((await _appliedSelection(accountKey)).enabled);
  }

  /// Newly enabled categories can sync before a merge is confirmed.
  Future<SyncSelection> safeSelection() => selection();

  Future<void> markApplied(SyncSelection value) =>
      settings.saveLocalJson('${key}_applied', value.toJson());

  Future<void> saveSelection(SyncSelection value) {
    final accountKey = key;
    return _serialize(() async {
      final policy = await _cachedPolicy(accountKey);
      if (policy.mode == SyncScopeMode.shared) {
        final saved = await _savePolicy(
          SyncScopePolicy(
            mode: policy.mode,
            selection: value,
            revision: policy.revision,
          ),
        );
        await settings.saveLocalJson(accountKey, saved.toJson());
      } else {
        await settings.saveLocalJson('${accountKey}_device', value.toJson());
      }
    });
  }

  Future<void> setMode(SyncScopeMode mode) {
    final accountKey = key;
    return _serialize(() async {
      final old = await _cachedPolicy(accountKey);
      final current = await _selection(accountKey);
      final saved = await _savePolicy(
        SyncScopePolicy(mode: mode, selection: current, revision: old.revision),
      );
      final deviceKey = '${accountKey}_device';
      if ((mode == SyncScopeMode.shared && old.mode != mode) ||
          (mode == SyncScopeMode.perDevice &&
              (await settings.loadLocalJson(deviceKey)).isEmpty)) {
        await settings.saveLocalJson(deviceKey, current.toJson());
      }
      await settings.saveLocalJson(accountKey, saved.toJson());
    });
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _pending.then((_) => operation());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}
