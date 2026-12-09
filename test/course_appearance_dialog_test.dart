import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/color_picker_dialog.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/course_color_utils.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _hex = Key('course-appearance-hex');
const _colorPane = Key('course-appearance-color-pane');
const _iconPane = Key('course-appearance-icon-pane');
const _code = Key('course-appearance-icon-code');
const _apply = Key('course-appearance-apply');
const _reset = Key('course-appearance-reset');

final _session = CourseSession(
  id: 'course-appearance',
  classType: 'Class',
  room: 'Room 1',
  date: DateTime(2026, 10, 1),
  weekday: DateTime.thursday,
  courseName: 'Programming',
  courseCode: 'CS101',
  section: 'A',
  startAt: DateTime(2026, 10, 1, 9),
  endAt: DateTime(2026, 10, 1, 10),
  teachers: const [],
  faculty: '',
  semester: '2026',
);

class _DelayedAppearanceSettings extends SettingsService {
  final finishWrite = Completer<void>();
  bool writing = false;

  @override
  Future<void> saveCourseAppearanceOverrides({
    Map<String, Color>? colors,
    Map<String, String>? icons,
  }) async {
    writing = true;
    await finishWrite.future;
    await super.saveCourseAppearanceOverrides(colors: colors, icons: icons);
  }
}

Future<ProviderContainer> _pumpHost(
  WidgetTester tester, {
  double width = 320,
  double scale = 1.8,
  bool reduceMotion = false,
  ValueChanged<Color?>? onThemeColor,
  SettingsService? settings,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 740);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final container = ProviderContainer(
    overrides: [
      if (settings != null) settingsServiceProvider.overrideWithValue(settings),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(() => tester.pumpWidget(const SizedBox()));
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: width == 320 ? AppTheme.light() : AppTheme.dark(),
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduceMotion,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: onThemeColor == null
                  ? () => showCourseAppearanceDialog(
                      context: context,
                      session: _session,
                    )
                  : () async => onThemeColor(
                      await showColorPickerDialog(
                        context,
                        initialColor: Colors.teal,
                      ),
                    ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  return container;
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('320dp appearance animates tabs and saves both staged edits', (
    tester,
  ) async {
    final container = await _pumpHost(tester);
    final key = courseColorKey(_session);
    const color = Color(0xFF368080);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(
      tester.widget<AnimatedSize>(find.byType(AnimatedSize)).duration,
      const Duration(milliseconds: 200),
    );
    await tester.enterText(find.byKey(_hex), '123');
    await tester.pumpAndSettle();
    expect(find.textContaining('valid 6-digit hex'), findsOneWidget);
    await tester.enterText(find.byKey(_hex), '368080');
    await tester.pumpAndSettle();

    await _tapVisible(tester, find.text('Icon'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 65));
    expect(find.byKey(_colorPane), findsOneWidget);
    expect(find.byKey(_iconPane), findsOneWidget);
    final incoming = tester
        .widgetList<FadeTransition>(
          find.ancestor(
            of: find.byKey(_iconPane),
            matching: find.byType(FadeTransition),
          ),
        )
        .map((animation) => animation.opacity.value);
    expect(incoming, contains(inExclusiveRange(0, 1)));

    // Reverse the tab switch while the outgoing pane is still fading.
    await tester.tap(find.text('Color'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byKey(_hex)).controller!.text,
      '368080',
    );
    await _tapVisible(tester, find.text('Icon'));
    await tester.pumpAndSettle();
    await _tapVisible(tester, find.byKey(_code));
    await tester.pumpAndSettle();
    expect(container.read(courseIconOverridesProvider)[key], isNull);

    await _tapVisible(tester, find.byKey(_apply));
    await tester.pumpAndSettle();
    expect(find.text('Color & icon'), findsNothing);
    expect(container.read(courseColorOverridesProvider)[key], color);
    expect(container.read(courseIconOverridesProvider)[key], 'code');
    final settings = container.read(settingsServiceProvider);
    expect((await settings.loadCourseColorOverrides())[key], color);
    expect((await settings.loadCourseIconOverrides())[key], 'code');

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await _tapVisible(tester, find.text('Icon'));
    await tester.pumpAndSettle();
    await _tapVisible(tester, find.byKey(_reset));
    await tester.pumpAndSettle();
    await _tapVisible(tester, find.byKey(_apply));
    await tester.pumpAndSettle();
    expect(container.read(courseIconOverridesProvider)[key], isNull);
    expect(container.read(courseColorOverridesProvider)[key], color);
    expect(tester.takeException(), isNull);
  });

  testWidgets('wide appearance snaps tabs with reduced motion and can cancel', (
    tester,
  ) async {
    final container = await _pumpHost(tester, width: 900, reduceMotion: true);
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(AnimatedSwitcher), findsNothing);
    expect(find.byType(AnimatedSize), findsNothing);
    await tester.tap(find.text('Icon'));
    await tester.pump();
    expect(find.byKey(_colorPane), findsNothing);
    expect(find.byKey(_iconPane), findsOneWidget);

    await _tapVisible(tester, find.byKey(_code));
    await _tapVisible(tester, find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(container.read(courseIconOverridesProvider), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('legacy theme color picker returns HEX with its prior API', (
    tester,
  ) async {
    Color? selected;
    await _pumpHost(
      tester,
      width: 600,
      scale: 1,
      onThemeColor: (color) => selected = color,
    );
    expect(find.text('Custom color'), findsOneWidget);
    expect(
      find.byWidgetPredicate((widget) => widget is SegmentedButton),
      findsNothing,
    );
    await tester.enterText(find.byType(TextField), 'ABCDEF');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(selected, const Color(0xFFABCDEF));
  });

  testWidgets('finishing a save during dismissal leaves the opener in place', (
    tester,
  ) async {
    final settings = _DelayedAppearanceSettings();
    final container = await _pumpHost(tester, settings: settings);
    await tester.enterText(find.byKey(_hex), '368080');
    await _tapVisible(tester, find.byKey(_apply));
    await tester.pump();
    expect(settings.writing, isTrue);
    final context = tester.element(find.text('Color & icon'));
    Navigator.of(context).pop();
    await tester.pump();
    settings.finishWrite.complete();
    await tester.pumpAndSettle();

    expect(find.text('Open'), findsOneWidget);
    expect(find.text('Color & icon'), findsNothing);
    expect(
      container.read(courseColorOverridesProvider)[courseColorKey(_session)],
      const Color(0xFF368080),
    );
    expect(tester.takeException(), isNull);
  });
}
