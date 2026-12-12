import 'dart:convert';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/services/background_asset_service.dart';
import 'package:orbit/providers/reminder_providers.dart';

final backgroundAssetServiceProvider = Provider(
  (ref) => BackgroundAssetService(),
);
final backgroundSettingsProvider =
    AsyncNotifierProvider<BackgroundSettingsNotifier, BackgroundSettings>(
      BackgroundSettingsNotifier.new,
    );

class BackgroundSettingsNotifier extends AsyncNotifier<BackgroundSettings> {
  @override
  Future<BackgroundSettings> build() =>
      ref.watch(settingsServiceProvider).loadBackgroundSettings();
  Future<void> save(BackgroundSettings value) {
    final preferences = ref.read(settingsServiceProvider);
    final assets = ref.read(backgroundAssetServiceProvider);
    return assets.serialized(() async {
      final previous = await preferences.loadBackgroundSettings();
      final next = BackgroundAssetService.referencedOnly(value);
      await preferences.saveBackgroundSettings(next);
      final restored = await preferences.loadBackgroundSettings();
      if (jsonEncode(restored.toJson()) !=
          jsonEncode(BackgroundSettings.fromJson(next.toJson()).toJson())) {
        throw StateError('Background settings could not be verified');
      }
      state = AsyncData(restored);
      try {
        await assets.removeUnreferenced([
          ...previous.assets.values,
          ...value.assets.values,
        ], restored);
      } on FileSystemException {
        // The verified save stands. The asset service retries locked files.
      }
    }, pendingSave: value);
  }
}
