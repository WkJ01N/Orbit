import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/features/grid/grid_week_picker.dart';
import 'package:orbit/features/grid/grid_week_view.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/grid_density.dart';
import 'package:orbit/models/schedule_display_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/grid_builder.dart';

final _today = DateTime(2026, 8, 26);
final _monday = DateTime(2026, 8, 24);

class _Display extends ScheduleDisplaySettingsNotifier {
  _Display(this.settings);

  final ScheduleDisplaySettings settings;

  @override
  ScheduleDisplaySettings build() => settings;
}

class _Density extends GridDensityNotifier {
  @override
  GridDensity build() => GridDensity.standard;
}

class _Clock extends CurrentTimeNotifier {
  @override
  DateTime build() => _today;
}

const _toolbar = Key('grid-date-toolbar');
const _capsule = Key('grid-date-capsule');
const _previous = Key('grid-previous-period');
const _next = Key('grid-next-period');
const _return = Key('grid-today-period');

Future<ProviderContainer> _pumpSchedule(
  WidgetTester tester, {
  required ThemeData theme,
  required ScheduleDisplaySettings settings,
  required DateTime selectedDate,
  Locale locale = const Locale('en'),
  bool reduceMotion = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(320, 740));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final container = ProviderContainer(
    overrides: [
      currentTimeProvider.overrideWith(_Clock.new),
      gridDensityProvider.overrideWith(_Density.new),
      scheduleDisplaySettingsProvider.overrideWith(() => _Display(settings)),
      selectedScheduleDateProvider.overrideWith((_) => selectedDate),
      deadlinesProvider.overrideWith((_) async => []),
      sessionsProvider.overrideWith((_) async => []),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: theme,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(1.6),
            disableAnimations: reduceMotion,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: WeekGridView(
            grid: GridBuilder().buildWeekGrid(
              weekStart: _monday,
              sessions: const [],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

ShapeDecoration _dateDecoration(WidgetTester tester) =>
    tester.widget<AnimatedContainer>(find.byKey(_capsule)).decoration
        as ShapeDecoration;

void main() {
  testWidgets('compact week highlights today and offers a tonal return', (
    tester,
  ) async {
    final theme = AppTheme.light();
    final container = await _pumpSchedule(
      tester,
      theme: theme,
      settings: const ScheduleDisplaySettings(),
      selectedDate: _monday,
    );
    final colors = theme.colorScheme;
    final current = _dateDecoration(tester);
    expect(tester.getSize(find.byKey(_toolbar)).height, 48);
    expect(current.color, colors.primaryContainer.withValues(alpha: 0.45));
    expect(
      (current.shape as StadiumBorder).side.color,
      colors.primary.withValues(alpha: 0.45),
    );
    expect(find.byKey(_return), findsNothing);
    expect(find.byIcon(Icons.chevron_left_rounded), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
    expect(tester.getSize(find.byKey(_previous)), const Size.square(48));
    expect(tester.getSize(find.byKey(_next)), const Size.square(48));

    final pickerState = tester.state(find.byType(GridWeekPicker));
    await tester.tap(find.byKey(_next));
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(GridWeekPicker)), same(pickerState));
    expect(_dateDecoration(tester).color, isNot(current.color));
    expect(find.byKey(_return).hitTestable(), findsOneWidget);
    expect(find.byTooltip('Back to this week'), findsOneWidget);
    expect(tester.getSize(find.byKey(_return)), const Size.square(48));
    await tester.tap(find.byKey(_return));
    await tester.pumpAndSettle();
    expect(container.read(selectedScheduleDateProvider), _today);
    expect(_dateDecoration(tester).color, current.color);
    expect(find.byKey(_return), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('adaptive day reflects the displayed date with reduced motion', (
    tester,
  ) async {
    final theme = AppTheme.dark();
    await _pumpSchedule(
      tester,
      theme: theme,
      settings: const ScheduleDisplaySettings(
        narrowLayout: NarrowScheduleLayout.adaptive,
      ),
      selectedDate: _today.subtract(const Duration(days: 1)),
      locale: const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      reduceMotion: true,
    );

    final currentColor = theme.colorScheme.primaryContainer.withValues(
      alpha: 0.45,
    );
    expect(_dateDecoration(tester).color, isNot(currentColor));
    expect(find.byKey(_return), findsOneWidget);
    await tester.tap(find.byKey(_next));
    await tester.pump();
    expect(_dateDecoration(tester).color, currentColor);
    expect(find.byKey(_return).hitTestable(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('picker selection survives an arrow transition underneath it', (
    tester,
  ) async {
    final container = await _pumpSchedule(
      tester,
      theme: AppTheme.light(),
      settings: const ScheduleDisplaySettings(),
      selectedDate: _monday,
    );
    final picker = find.byType(GridWeekPicker);
    final initialPicker = tester.state(picker);

    await tester.tap(find.byKey(_next));
    await tester.pump(const Duration(milliseconds: 16));
    expect(container.read(selectedScheduleDateProvider), _monday);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    expect(
      container.read(selectedScheduleDateProvider),
      _monday.add(const Duration(days: 7)),
    );
    expect(tester.state(picker), same(initialPicker));

    await tester.tap(find.byKey(const Key('grid-week-picker-this-week')));
    await tester.pumpAndSettle();
    expect(container.read(selectedScheduleDateProvider), _monday);
    expect(tester.takeException(), isNull);
  });
}
