import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/course_icon_catalog.dart';
import 'package:orbit/models/portable_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/schedule_backup_service.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:orbit/services/settings_sync_codec.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'course appearance writes and resets preserve unrelated choices',
    () async {
      const teal = Color(0xFF009688);
      const green = Color(0xFF4CAF50);
      const blue = Color(0xFF2196F3);
      final settings = SettingsService();
      await settings.saveCourseAppearanceOverrides(
        colors: {'MATH': teal},
        icons: {'MATH': CourseIconPreset.calculate.id},
      );
      final container = ProviderContainer(
        overrides: [settingsServiceProvider.overrideWithValue(settings)],
      );
      addTearDown(container.dispose);

      final appearance = container.read(courseIconOverridesProvider.notifier);
      await appearance.ensureLoaded();
      expect(container.read(courseIconOverridesProvider), {
        'MATH': 'calculate',
      });
      expect(container.read(courseColorOverridesProvider), {'MATH': teal});

      await Future.wait([
        appearance.setAppearance(
          'BIO',
          color: green,
          iconId: CourseIconPreset.science.id,
        ),
        appearance.setIcon('ART', CourseIconPreset.palette.id),
        container
            .read(courseColorOverridesProvider.notifier)
            .setColor('MATH', blue),
      ]);
      await appearance.clearIcon('BIO');

      final reloaded = ProviderContainer();
      addTearDown(reloaded.dispose);
      await reloaded.read(courseIconOverridesProvider.notifier).ensureLoaded();
      expect(reloaded.read(courseIconOverridesProvider), {
        'MATH': 'calculate',
        'ART': 'palette',
      });
      expect(reloaded.read(courseColorOverridesProvider), {
        'MATH': blue,
        'BIO': green,
      });
      expect(courseIconDataForId('palette'), Icons.palette);
    },
  );

  test(
    'backup merge keeps newer icon IDs and unrelated local courses',
    () async {
      final settings = SettingsService();
      await settings.saveCourseIconOverrides({
        'ART': 'palette',
        'BIO': 'science',
      });
      final local = await settings.exportPortableSettings();
      final backup = PortableSettings.fromJson({
        ...local.toJson(),
        'courseIconOverrides': {
          'BIO': 'future_catalog_icon',
          'MATH': 'calculate',
          '': 'palette',
          'invalid': 'not_an_id!',
          'wrong_type': 42,
        },
      });
      final service = ScheduleBackupService();
      final restored = service
          .decodeBackup(service.encodeToJson(const [], settings: backup))
          .settings!;
      await settings.importPortableSettings(restored.mergeWith(local));

      expect(await settings.loadCourseIconOverrides(), {
        'ART': 'palette',
        'BIO': 'future_catalog_icon',
        'MATH': 'calculate',
      });
      expect(isKnownCourseIconId('future_catalog_icon'), isFalse);
      expect(courseIconDataForId('future_catalog_icon'), Icons.school_outlined);

      final legacy = PortableSettings.fromJson(
        local.toJson()..remove('courseIconOverrides'),
      );
      expect(legacy.hasCourseIconOverrides, isFalse);
      await settings.importPortableSettings(legacy);
      expect((await settings.loadCourseIconOverrides())['MATH'], 'calculate');
    },
  );

  test(
    'colors sync distinguishes an absent icon map from an empty map',
    () async {
      final settings = SettingsService();
      await settings.saveCourseIconOverrides({'BIO': 'science'});
      final local = await settings.exportPortableSettings();
      expect(
        SettingsSyncCodec.groups(local)['colors']?['courseIconOverrides'],
        {'BIO': 'science'},
      );

      PortableSettings apply(Map<String, dynamic> payload) =>
          SettingsSyncCodec.merge(
            local,
            SyncEntity(
              type: SyncEntityType.settingGroup,
              id: 'colors',
              payload: payload,
            ),
          );

      expect(
        apply({'courseColorOverrides': <String, int>{}}).courseIconOverrides,
        {'BIO': 'science'},
      );
      expect(apply({'courseIconOverrides': null}).courseIconOverrides, {
        'BIO': 'science',
      });
      final reset = apply({'courseIconOverrides': {}});
      expect(reset.hasCourseIconOverrides, isTrue);
      await settings.importPortableSettings(reset);
      expect(await settings.loadCourseIconOverrides(), isEmpty);
    },
  );
}
