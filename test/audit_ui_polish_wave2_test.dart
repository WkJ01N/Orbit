import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/features/session/course_history_list.dart';
import 'package:orbit/features/settings/reminder_course_picker.dart';
import 'package:orbit/features/settings/typography_settings_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/typography_settings.dart';
import 'package:orbit/providers/typography_providers.dart';
import 'package:orbit/services/component_service.dart';
import 'package:orbit/services/font_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MissingComponents extends ComponentService {
  @override
  Future<void> initialize() async {}

  @override
  Future<Directory> installed(String id) async => throw ComponentMissing(id);
}

CourseSession _session(DateTime today, int day, int index) {
  final date = DateTime(today.year, today.month, today.day + day);
  final id = '$day-$index';
  return CourseSession(
    id: id,
    courseName: 'Course $id ${'Long course name ' * (index % 4 + 1)}',
    courseCode: day < 0 ? 'Ended-$index' : 'Active-$index',
    classType: 'Class',
    room: 'Building A, ${'very long classroom name ' * (index % 3 + 1)}',
    date: date,
    weekday: date.weekday,
    startAt: date.add(Duration(hours: index + 8)),
    endAt: date.add(Duration(hours: index + 9)),
    section: '1',
    teachers: const [],
    faculty: '',
    semester: '2026',
  );
}

void main() {
  testWidgets(
    'date jumps reveal the first matching row after reflow and across history',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final today = DateUtils.dateOnly(DateTime.now());
      final sessions = [
        for (var day = -4; day < 5; day++)
          for (var i = 0; i < 10; i++) _session(today, day, i),
      ];
      var scale = 1.8;
      var font = 'Ahem';
      Future<void> showPicker() async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            theme: ThemeData(fontFamily: font),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: ReminderCoursePicker(sessions: sessions, selected: const []),
          ),
        );
        await tester.pumpAndSettle();
      }

      void expectVisible(int day) {
        final viewport = tester.getRect(
          find.byType(CourseHistoryList<CourseSession>),
        );
        final target = find.byKey(Key('reminder-course-$day-0'));
        expect(target, findsOneWidget, reason: 'day $day');
        final row = tester.getRect(target);
        expect(
          row.overlaps(viewport),
          isTrue,
          reason: '$row outside $viewport',
        );
        expect(
          row.top,
          inInclusiveRange(viewport.top - 1, viewport.bottom - 1),
        );
      }

      Future<void> jump(String tooltip, int day) async {
        await tester.tap(find.byTooltip(tooltip));
        await tester.pumpAndSettle();
        expectVisible(day);
      }

      await showPicker();
      expectVisible(0);
      await jump('Next day', 1);
      await jump('Next day', 2);
      await jump('Next day', 3);
      tester.view.physicalSize = const Size(1100, 800);
      scale = 1;
      font = 'Roboto';
      await showPicker();
      expectVisible(3);
      await jump('Previous day', 2);
      await jump('Previous day', 1);
      await jump('Previous day', 0);
      tester.view.physicalSize = const Size(320, 800);
      scale = 1.8;
      await showPicker();
      await jump('Previous day', -1);
      await jump('Previous day', -2);
      await jump('Previous day', -3);
      await jump('Previous day', -4);

      // The history header is directly above the earliest past session.
      // A date request should reopen the section even just after a manual fold.
      final history = find.byKey(const Key('view-ended-courses'));
      await tester.drag(
        find.byType(CourseHistoryList<CourseSession>),
        const Offset(0, 150),
      );
      await tester.pumpAndSettle();
      await tester.tap(history);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reminder-course--4-0')), findsNothing);
      await jump('Next day', -3);
      await jump('Next day', -2);
      await jump('Next day', -1);
      await jump('Next day', 0);
      expect(tester.takeException(), isNull);
    },
  );

  Future<ProviderContainer> pumpMissingFonts(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final components = _MissingComponents();
    final fonts = FontService(
      components: components,
      register: (_, _) async {},
    );
    final unused = ImportedFont(id: 'a' * 64, name: 'Unused', extension: 'otf');
    await fonts.save(
      TypographySettings(
        appFontId: 'rounded',
        launchFontId: 'huninn',
        fallbackFontIds: const ['nunito'],
        imports: {unused.id: unused},
      ),
    );
    final recovered = await tester.runAsync(fonts.initialize);
    expect(recovered!.unavailableFontIds, {'rounded', 'huninn'});
    final container = ProviderContainer(
      overrides: [
        componentServiceProvider.overrideWith((ref) => components),
        fontServiceProvider.overrideWithValue(fonts),
        typographySnapshotProvider.overrideWithValue(recovered),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: TypographySettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  for (final scope in ['app', 'launch']) {
    testWidgets('preview and apply system to just the $scope font', (
      tester,
    ) async {
      final container = await pumpMissingFonts(tester);
      final initial = container.read(typographySettingsProvider);
      await tester.tap(find.byKey(Key('$scope-font-choice')));
      await tester.pumpAndSettle();
      String? sampleFamily() =>
          tester.widget<Text>(find.text('Orbit')).style?.fontFamily;
      if (scope == 'launch') {
        expect(sampleFamily(), FontCatalog.family('nunito'));
      }
      final system = find.byKey(const Key('font-option-system'));
      await tester.ensureVisible(system);
      await tester.tap(system);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: system,
          matching: find.byIcon(Icons.radio_button_checked),
        ),
        findsOneWidget,
      );
      final context = tester.element(system);
      expect(
        sampleFamily(),
        FontCatalog.systemFamily(
          Theme.of(context).platform,
          Localizations.localeOf(context),
        ),
      );
      expect(container.read(typographySettingsProvider), same(initial));
      expect(
        (await container.read(fontServiceProvider).read()).toJson(),
        initial.toJson(),
      );

      final apply = find.byKey(const Key('apply-font'));
      await tester.ensureVisible(apply);
      await tester.tap(apply);
      await tester.pumpAndSettle();
      expect(find.byType(FontPickerPage), findsNothing);
      final result = container.read(typographySettingsProvider);
      expect(result.appFontId, scope == 'app' ? 'system' : 'rounded');
      expect(result.launchFontId, scope == 'launch' ? 'system' : 'huninn');
      expect(result.effectiveAppFontId, 'system');
      expect(
        result.effectiveLaunchFontId,
        scope == 'app' ? 'nunito' : 'system',
      );
      expect(result.unavailableFontIds, {
        scope == 'app' ? 'huninn' : 'rounded',
      });
      expect(result.loadWarning, isTrue);
      expect(
        (await container.read(fontServiceProvider).read()).toJson(),
        result.toJson(),
      );
    });
  }

  testWidgets('restore both defaults keeps the library and fallback order', (
    tester,
  ) async {
    final container = await pumpMissingFonts(tester);
    final initial = container.read(typographySettingsProvider);
    await tester.tap(find.byKey(const Key('restore-default-fonts')));
    await tester.pumpAndSettle();
    final result = container.read(typographySettingsProvider);
    expect(result.appFontId, 'system');
    expect(result.launchFontId, 'nunito');
    expect(result.fallbackFontIds, initial.fallbackFontIds);
    expect(result.imports, initial.imports);
    expect(result.unavailableFontIds, isEmpty);
    expect(result.loadWarning, isFalse);
    expect(
      (await container.read(fontServiceProvider).read()).toJson(),
      result.toJson(),
    );
  });

  test('README version, release notes and package names match pubspec', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version:\s*([^+\s]+)\+(\d+)',
      multiLine: true,
    ).firstMatch(pubspec)!;
    final tag = 'v${version[1]}';
    final notes = 'docs/releases/$tag.md';
    final readme = File('README.md').readAsStringSync();
    expect(readme, contains('$tag (build ${version[2]})'));
    expect(readme, contains('orbit-$tag-android.apk'));
    expect(readme, contains('orbit-$tag-windows-x64.zip'));
    expect(readme, contains('[发布说明]($notes)'));
    expect(readme, contains('[$tag 发布说明]($notes)'));
    expect(File(notes).existsSync(), isTrue);
  });
}
