import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/sync_content.dart';
import 'package:orbit/services/account_sync_service.dart';
import 'package:orbit/services/schedule_sync_coordinator.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/settings_sync_codec.dart';
import 'package:orbit/services/sync_scope_service.dart';

class _PolicyStore {
  SyncScopePolicy policy = const SyncScopePolicy();
  bool fail = false;

  Future<SyncScopePolicy> load() async {
    if (fail) throw const SocketException('offline');
    return policy;
  }

  Future<SyncScopePolicy> save(SyncScopePolicy requested) async {
    if (fail) throw const SocketException('offline');
    return policy = SyncScopePolicy(
      mode: requested.mode,
      selection: requested.selection,
      revision: policy.revision + 1,
    );
  }

  SyncScopeService scope(SettingsService settings, {String device = 'u'}) =>
      SyncScopeService(settings, loadPolicy: load, savePolicy: save)
        ..accountUid = device;
}

class _Backend implements SyncBackend {
  List<SyncEntity> remote = [];
  List<SyncEntity>? snapshotEntities;
  int snapshots = 0;
  final sent = <SyncMutation>[];
  @override
  bool get configured => true;
  @override
  Future<void> deleteAccountData() async {}
  @override
  Future<List<SyncEntity>> snapshot() async {
    snapshots++;
    return snapshotEntities ?? remote;
  }

  @override
  Future<SyncPushResult> push(List<SyncMutation> mutations, int cursor) async {
    sent.addAll(mutations);
    return SyncPushResult(
      accepted: {for (final m in mutations) m.mutationId: 1},
      cursor: 1,
    );
  }

  @override
  Future<SyncPullResult> pull(int cursor, {int limit = 200}) async =>
      SyncPullResult(entities: remote, cursor: 10);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });
  for (final initiallyDisabled in [false, true]) {
    test(
      initiallyDisabled
          ? 're-enabled legacy colors still backfill cloud icons before upload'
          : 'upgrade backfills cloud icons before sending queued legacy colors',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'orbit_icon_sync_',
        );
        final db = await AppDatabase.open(directory.path);
        addTearDown(() async {
          await db.close();
          await directory.delete(recursive: true);
        });
        const account = SyncAccount(uid: 'u', email: 'u@test');
        await db.setActiveSyncAccount(account);
        await db.setSyncCursor(account.uid, 10);

        final settings = SettingsService();
        await settings.saveCourseIconOverrides({'LOCAL': 'palette'});
        final legacy = SettingsSyncCodec.groups(
          await settings.exportPortableSettings(),
        )['colors']!..remove('courseIconOverrides');
        await settings.saveLocalJson('sync_settings_u', {
          'colors': canonicalSyncPayload(legacy),
        });
        await db.enqueueSyncEntity(
          SyncEntity(
            type: SyncEntityType.settingGroup,
            id: 'colors',
            payload: legacy,
          ),
        );

        final backend = _Backend()
          ..snapshotEntities = [
            const SyncEntity(
              type: SyncEntityType.settingGroup,
              id: 'colors',
              revision: 3,
              payload: {
                'courseIconOverrides': {'CLOUD': 'science'},
              },
            ),
          ];
        final scope = initiallyDisabled ? _PolicyStore().scope(settings) : null;
        final coordinator = ScheduleSyncCoordinator(
          database: db,
          backend: backend,
          settings: settings,
          scope: scope,
          loadConfiguration: () async => const ImportConfiguration(),
          saveConfiguration: (_) async {},
          onCoursesChanged: () async {},
        );

        if (scope != null) {
          expect((await coordinator.synchronize()).pendingCount, 0);
          expect(await db.pendingSyncMutations(), isEmpty);
          expect(backend.snapshots, 0);
          expect(await settings.loadCourseIconOverrides(), {
            'LOCAL': 'palette',
          });
          await scope.saveSelection(
            SyncSelection.defaults.toggle(SyncCategory.colors, true),
          );
        }
        expect((await coordinator.synchronize()).phase, SyncPhase.idle);
        expect(await settings.loadCourseIconOverrides(), {
          'LOCAL': 'palette',
          'CLOUD': 'science',
        });
        final sentColors = backend.sent.singleWhere(
          (m) => m.entity.id == 'colors',
        );
        expect(sentColors.entity.payload['courseIconOverrides'], {
          'LOCAL': 'palette',
          'CLOUD': 'science',
        });
        await coordinator.synchronize();
        expect(backend.snapshots, 1);
      },
    );
  }

  test(
    'default categories keep strong reminders local and mode changes require an online save',
    () async {
      final policies = _PolicyStore();
      final settings = SettingsService();
      final scope = policies.scope(settings);
      expect((await scope.selection()).enabled, SyncSelection.defaults.enabled);
      final original = SyncSelection.defaults.toggle(
        SyncCategory.appearance,
        true,
      );
      await scope.saveSelection(original);
      await scope.setMode(SyncScopeMode.shared);
      await scope.saveSelection(original.toggle(SyncCategory.strong, true));
      await scope.setMode(SyncScopeMode.perDevice);
      expect((await scope.selection()).enabled, original.enabled);
      policies.fail = true;
      await expectLater(
        scope.setMode(SyncScopeMode.shared),
        throwsA(isA<SocketException>()),
      );
      expect((await scope.cachedPolicy()).mode, SyncScopeMode.perDevice);
    },
  );
  test(
    'shared selection propagates and each device keeps its own choice',
    () async {
      final policies = _PolicyStore();
      final settings = SettingsService();
      final first = policies.scope(settings, device: 'first');
      final second = policies.scope(settings, device: 'second');
      final firstChoice = SyncSelection.defaults.toggle(
        SyncCategory.colors,
        true,
      );
      final secondChoice = SyncSelection.defaults.toggle(
        SyncCategory.reminders,
        true,
      );
      await first.saveSelection(firstChoice);
      await second.saveSelection(secondChoice);

      await first.setMode(SyncScopeMode.shared);
      await second.refresh();
      expect((await second.selection()).enabled, firstChoice.enabled);

      await first.setMode(SyncScopeMode.perDevice);
      await second.refresh();
      expect((await first.selection()).enabled, firstChoice.enabled);
      expect((await second.selection()).enabled, secondChoice.enabled);
    },
  );

  test('a pending refresh saves to its original account', () async {
    final settings = SettingsService();
    final pending = Completer<SyncScopePolicy>();
    final scope = SyncScopeService(
      settings,
      loadPolicy: () => pending.future,
      savePolicy: (policy) async => policy,
    )..accountUid = 'first';

    final refresh = scope.refresh();
    scope.accountUid = 'second';
    pending.complete(
      const SyncScopePolicy(mode: SyncScopeMode.shared, revision: 1),
    );
    await refresh;

    expect((await scope.cachedPolicy()).mode, SyncScopeMode.perDevice);
    expect(await settings.loadLocalJson('sync_scope_second'), isEmpty);
    scope.accountUid = 'first';
    expect((await scope.cachedPolicy()).mode, SyncScopeMode.shared);
  });
  test(
    'normal rules cannot overwrite local strong flags, overrides, timings or audio paths',
    () async {
      final settings = SettingsService();
      final base = await settings.exportPortableSettings();
      final local = base.withReminders(
        base.reminders.copyWith(
          strong: const StrongReminderSettings(
            enabled: true,
            prepareSeconds: 17,
            answerSeconds: 40,
            sound: ReminderSound(kind: 'file', value: 'C:/secret.mp3'),
          ),
          customRules: [
            CustomReminderRule(
              id: 'r',
              name: 'local',
              activeFrom: DateTime(2026),
              strength: ReminderStrength.strong,
              strongOverride: const StrongReminderSettings(enabled: true),
            ),
          ],
        ),
      );
      final cloud = base.withReminders(
        base.reminders.copyWith(
          customRules: [
            CustomReminderRule(
              id: 'r',
              name: 'remote',
              activeFrom: DateTime(2026),
              strength: ReminderStrength.normal,
            ),
          ],
        ),
      );
      final groups = SettingsSyncCodec.groups(local);
      expect(jsonEncode(groups), isNot(contains('C:/secret.mp3')));
      final merged = SettingsSyncCodec.merge(
        local,
        SyncEntity(
          type: SyncEntityType.settingGroup,
          id: 'reminders',
          payload: SettingsSyncCodec.groups(cloud)['reminders']!,
        ),
      );
      expect(merged.reminders.customRules.single.name, 'remote');
      expect(
        merged.reminders.customRules.single.strength,
        ReminderStrength.strong,
      );
      expect(merged.reminders.strong.toJson(), local.reminders.strong.toJson());
      expect(merged.reminders.customRules.single.strongOverride, isNotNull);
      expect(jsonEncode(groups), isNot(contains('autoSyncSettings')));
    },
  );
  test(
    'default scope clears legacy setting mutations and captures settings when enabled',
    () async {
      final dir = await Directory.systemTemp.createTemp('orbit_scope_outbox_');
      final db = await AppDatabase.open(dir.path);
      addTearDown(() async {
        await db.close();
        await dir.delete(recursive: true);
      });
      const account = SyncAccount(uid: 'u', email: 'u@test');
      await db.setActiveSyncAccount(account);
      final settings = SettingsService();
      final scope = _PolicyStore().scope(settings);
      final backend = _Backend();
      final coordinator = ScheduleSyncCoordinator(
        database: db,
        backend: backend,
        settings: settings,
        scope: scope,
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {},
      );
      final hashKey = 'sync_settings_${account.uid}';

      final initial = await coordinator.synchronize();
      expect(initial.phase, SyncPhase.idle);
      expect(initial.pendingCount, 0);
      expect(await db.pendingSyncMutations(), isEmpty);
      expect(await settings.loadLocalJson(hashKey), isEmpty);
      expect(backend.sent, isEmpty);

      // The earlier capture path recorded a hash even when the scope blocked
      // the mutation from ever reaching the server.
      final legacyGroups = SettingsSyncCodec.groups(
        await settings.exportPortableSettings(),
      );
      expect(legacyGroups, hasLength(6));
      for (final group in legacyGroups.entries) {
        await db.enqueueSyncEntity(
          SyncEntity(
            type: SyncEntityType.settingGroup,
            id: group.key,
            payload: group.value,
          ),
        );
      }
      await settings.saveLocalJson(hashKey, {
        for (final group in legacyGroups.entries)
          group.key: canonicalSyncPayload(group.value),
      });
      expect(await db.pendingSyncMutationCount(), 6);
      expect((await coordinator.status()).pendingCount, 0);

      final repaired = await coordinator.synchronize();
      expect(repaired.phase, SyncPhase.idle);
      expect(repaired.pendingCount, 0);
      expect(await db.pendingSyncMutations(), isEmpty);
      expect(backend.sent, isEmpty);

      await scope.saveSelection(
        SyncSelection.defaults.toggle(SyncCategory.appearance, true),
      );
      final enabled = await coordinator.synchronize();
      expect(enabled.phase, SyncPhase.idle);
      expect(enabled.pendingCount, 0);
      expect(await db.pendingSyncMutations(), isEmpty);
      final uploaded = backend.sent.single.entity;
      expect(uploaded.type, SyncEntityType.settingGroup);
      expect(uploaded.id, 'appearance');
      expect(uploaded.payload, legacyGroups['appearance']);
      expect(await settings.loadLocalJson(hashKey), {
        'appearance': canonicalSyncPayload(uploaded.payload),
      });
    },
  );
  test(
    'disabled queued changes do not block others and cloud merge choice discards stale pending values',
    () async {
      final dir = await Directory.systemTemp.createTemp('orbit_scope_');
      final db = await AppDatabase.open(dir.path);
      addTearDown(() async {
        await db.close();
        await dir.delete(recursive: true);
      });
      const account = SyncAccount(uid: 'u', email: 'u@test');
      await db.setActiveSyncAccount(account);
      final settings = SettingsService();
      final scope = _PolicyStore().scope(settings);
      final backend = _Backend();
      final coordinator = ScheduleSyncCoordinator(
        database: db,
        backend: backend,
        settings: settings,
        scope: scope,
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {},
      );
      for (var i = 0; i < 110; i++) {
        await db.enqueueSyncEntity(
          SyncEntity(
            type: SyncEntityType.settingGroup,
            id: 'held$i',
            payload: {},
          ),
        );
      }
      await db.enqueueSyncEntity(
        const SyncEntity(
          type: SyncEntityType.importTemplate,
          id: 't',
          payload: {},
        ),
      );
      await coordinator.synchronize();
      expect(backend.sent.any((m) => m.entity.id == 't'), isTrue);
      expect(
        (await db.pendingSyncMutations(
          limit: 1000,
        )).any((m) => m.entity.id == 'held0'),
        isTrue,
      );
      backend.remote = [
        const SyncEntity(
          type: SyncEntityType.settingGroup,
          id: 'appearance',
          revision: 9,
          payload: {'locale': 'en'},
        ),
      ];
      final preview = await coordinator.previewCategories(
        const SyncSelection({SyncCategory.appearance}),
      );
      expect(preview.conflicts, hasLength(1));
      await coordinator.confirmInitialMerge(
        account: account,
        preview: preview,
        useLocalForConflict: {preview.conflicts.single.id: false},
        resetState: false,
        synchronizeAfter: false,
      );
      expect(
        (await db.pendingSyncMutations(
          limit: 1000,
        )).where((m) => m.entity.id == 'appearance'),
        isEmpty,
      );
      expect((await settings.exportPortableSettings()).locale, 'en');
    },
  );
  test(
    'a category switched on later starts syncing without a new merge confirmation',
    () async {
      final dir = await Directory.systemTemp.createTemp('orbit_scope_late_');
      final db = await AppDatabase.open(dir.path);
      addTearDown(() async {
        await db.close();
        await dir.delete(recursive: true);
      });
      const account = SyncAccount(uid: 'u', email: 'u@test');
      await db.setActiveSyncAccount(account);
      final settings = SettingsService();
      final scope = _PolicyStore().scope(settings);
      final backend = _Backend();
      final coordinator = ScheduleSyncCoordinator(
        database: db,
        backend: backend,
        settings: settings,
        scope: scope,
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {},
      );

      expect(
        (await scope.appliedSelection()).enabled,
        SyncSelection.defaults.enabled,
      );
      await scope.saveSelection(
        SyncSelection.defaults.toggle(SyncCategory.appearance, true),
      );
      await db.enqueueSyncEntity(
        const SyncEntity(
          type: SyncEntityType.settingGroup,
          id: 'appearance',
          payload: {'locale': 'en'},
        ),
      );

      await coordinator.synchronize();

      expect(
        backend.sent.any((mutation) => mutation.entity.id == 'appearance'),
        isTrue,
        reason:
            'a freshly enabled category must not stay stranded behind the '
            'applied set',
      );
      expect(
        (await scope.appliedSelection()).enabled,
        contains(SyncCategory.appearance),
      );
    },
  );
}
