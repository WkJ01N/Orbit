import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/providers/account_sync_providers.dart';
import 'package:orbit/providers/database_providers.dart';
import 'package:orbit/providers/reminder_providers.dart';
import 'package:orbit/services/cloud_sync_queue.dart';
import 'package:orbit/services/schedule_import_service.dart';
import 'package:orbit/services/schedule_sync_coordinator.dart';

final scheduleImportServiceProvider = Provider(
  (ref) => ScheduleImportService(),
);
final importConfigurationProvider =
    AsyncNotifierProvider<ImportConfigurationNotifier, ImportConfiguration>(
      ImportConfigurationNotifier.new,
    );

class ImportConfigurationNotifier extends AsyncNotifier<ImportConfiguration> {
  bool _disposed = false;
  @override
  Future<ImportConfiguration> build() {
    _disposed = false;
    ref.watch(importConfigurationRefreshProvider);
    ref.onDispose(() => _disposed = true);
    return ref.read(settingsServiceProvider).loadImportConfiguration();
  }

  Future<void> saveChange(
    ImportConfiguration Function(ImportConfiguration) change,
  ) {
    final service = ref.read(settingsServiceProvider);
    final database = ref.read(appDatabaseProvider);
    // A pull must see the outbox entry before it can replace this preference.
    return serializeSyncChanges(() async {
      final edit = await service.updateImportConfiguration(change);
      // Keep import edits in the local outbox when the linked server is offline.
      if (await database.boundSyncAccountUid() != null) {
        await ScheduleSyncCoordinator.enqueueConfigurationChange(
          database,
          edit.before,
          edit.after,
        );
        if (!_disposed) ref.read(accountSyncProvider.notifier).scheduleSync();
      }
      if (!_disposed) state = AsyncData(edit.after);
    });
  }
}
