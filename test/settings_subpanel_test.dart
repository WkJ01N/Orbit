import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/widgets/settings_subpanel.dart';
import 'package:orbit/features/settings/settings_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Reminders extends ReminderSettingsNotifier {
  @override
  Future<ReminderSettings> build() async =>
      const ReminderSettings(leadMinutes: 45);

  @override
  Future<int> setEnabled(bool enabled) async {
    state = AsyncData(state.requireValue.copyWith(enabled: enabled));
    return 0;
  }
}

void main() {
  testWidgets('subpanel fades and shrinks without leaving interactive rows', (
    tester,
  ) async {
    const panel = Key('panel');
    final expanded = ValueNotifier(true);
    addTearDown(expanded.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: expanded,
            builder: (context, value, _) => Column(
              children: [
                SettingsSubpanel(
                  key: panel,
                  expanded: value,
                  child: TextButton(
                    onPressed: () {},
                    child: const Text('Dependent option'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final finder = find.byKey(panel);
    final height = tester.getSize(finder).height;
    expect(height, greaterThan(0));
    final surface = find.descendant(
      of: finder,
      matching: find.byType(Material),
    );
    expect(
      tester.getTopLeft(find.byType(TextButton)).dy -
          tester.getTopLeft(surface.first).dy,
      8,
    );
    expanded.value = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.getSize(finder).height, inExclusiveRange(0, height));
    expect(find.text('Dependent option').hitTestable(), findsNothing);
    final fade = tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity));
    expect(fade.opacity, 0);
    await tester.pumpAndSettle();
    expect(tester.getSize(finder).height, 0);
    expanded.value = true;
    await tester.pumpAndSettle();
    expect(tester.getSize(finder).height, height);
    expect(find.text('Dependent option').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('dependent options retain their values at 320dp and large text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});
    await SettingsService().saveScheduleDisplaySettings(
      const ScheduleDisplaySettings(
        showUpcomingCourseDate: true,
        upcomingDateDisplay: UpcomingDateDisplay.dateOnly,
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [reminderSettingsProvider.overrideWith(_Reminders.new)],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.7),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> selectCategory(int index) async {
      await tester.tap(find.byKey(Key('settings-category-$index')));
      await tester.pumpAndSettle();
    }

    await selectCategory(2);
    final reminderToggle = find.widgetWithText(
      SwitchListTile,
      'Enable class reminders',
    );
    expect(find.text('Reminder lead time'), findsOneWidget);
    await tester.tap(reminderToggle);
    await tester.pumpAndSettle();
    expect(find.text('Reminder lead time'), findsNothing);
    await tester.tap(reminderToggle);
    await tester.pumpAndSettle();
    expect(find.text('Reminder lead time'), findsOneWidget);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SettingsPage)),
    );
    expect(
      container.read(reminderSettingsProvider).requireValue.leadMinutes,
      45,
    );

    await selectCategory(1);
    final dateToggle = find.widgetWithText(
      SwitchListTile,
      'Show date beside countdown',
    );
    await tester.scrollUntilVisible(
      dateToggle,
      220,
      scrollable: find.descendant(
        of: find.byKey(const Key('settings-category-content-1')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(dateToggle);
    await tester.pumpAndSettle();
    await tester.tap(dateToggle);
    await tester.pumpAndSettle();
    expect(find.text('Course date format'), findsNothing);
    await tester.tap(dateToggle);
    await tester.pumpAndSettle();
    expect(find.text('Course date format'), findsOneWidget);
    final schedule = await SettingsService().loadScheduleDisplaySettings();
    expect(schedule.showUpcomingCourseDate, isTrue);
    expect(schedule.upcomingDateDisplay, UpcomingDateDisplay.dateOnly);
    expect(tester.takeException(), isNull);
  });
}
