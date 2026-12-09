import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/features/grid/grid_week_picker.dart';
import 'package:orbit/features/grid/grid_week_view.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/background_settings.dart';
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
const _previous = Key('grid-previous-period');
const _next = Key('grid-next-period');
const _return = Key('grid-today-period');
const _switcher = Key('grid-date-label-switcher');

Future<ProviderContainer> _pumpSchedule(
  WidgetTester tester, {
  required ThemeData theme,
  required ScheduleDisplaySettings settings,
  required DateTime selectedDate,
  Locale locale = const Locale('en'),
  bool reduceMotion = false,
  BackgroundSettings? background,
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
  final schedule = Scaffold(
    body: WeekGridView(
      grid: GridBuilder().buildWeekGrid(weekStart: _monday, sessions: const []),
    ),
  );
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
        home: background == null
            ? schedule
            : BackgroundPageTheme(
                settings: background,
                owner: BackgroundPage.grid,
                child: schedule,
              ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Finder get _picker => find.byType(GridWeekPicker);

Text _dateLabel(WidgetTester tester) => tester.widget<Text>(
  find.descendant(of: _picker, matching: find.byType(Text)),
);

IconButton _todayButton(WidgetTester tester) =>
    tester.widget<IconButton>(find.byKey(_return));

Color? _todayColor(WidgetTester tester) =>
    (_todayButton(tester).icon as Icon).color;

void main() {
  testWidgets('date is left aligned with three compact actions on the right', (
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
    final toolbar = find.byKey(_toolbar);
    final bar = tester.getRect(toolbar);
    expect(bar.height, 48);
    final toolbarWidget = tester.widget<Container>(toolbar);
    expect(toolbarWidget.color, colors.surface);
    final divider =
        (toolbarWidget.foregroundDecoration as BoxDecoration).border! as Border;
    expect(divider.bottom.width, 1);
    expect(divider.bottom.color, colors.outlineVariant.withValues(alpha: .5));
    expect(
      find.descendant(
        of: toolbar,
        matching: find.byIcon(Icons.arrow_drop_down),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: _picker,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Semantics && widget.properties.hint == 'Select a week',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: toolbar, matching: find.byType(ClipRect)),
      findsWidgets,
    );
    final label = _dateLabel(tester);
    expect(label.style?.color, colors.primary);
    expect(label.style?.fontWeight, FontWeight.w600);
    expect(
      tester
          .widget<Material>(
            find.descendant(of: _picker, matching: find.byType(Material)).first,
          )
          .type,
      MaterialType.transparency,
    );
    final date = tester.getRect(
      find.descendant(of: _picker, matching: find.byType(Text)),
    );
    final previous = tester.getRect(find.byKey(_previous));
    final today = tester.getRect(find.byKey(_return));
    final next = tester.getRect(find.byKey(_next));
    expect(date.left - bar.left, closeTo(16, .001));
    expect(tester.getRect(_picker).right, lessThanOrEqualTo(previous.left));
    expect(previous.right, today.left);
    expect(today.right, next.left);
    expect(bar.right - next.right, 8);
    expect(_todayButton(tester).icon, isA<Icon>());
    expect((_todayButton(tester).icon as Icon).icon, Icons.today_outlined);
    for (final key in [_previous, _next, _return]) {
      final button = tester.getRect(find.byKey(key));
      expect(button.size, const Size.square(38));
      expect(button.top - bar.top, 5);
      expect(bar.bottom - button.bottom, 5);
      expect(tester.widget<IconButton>(find.byKey(key)).splashRadius, 17);
    }
    final returnBounds = tester.getRect(find.byKey(_return));
    final dim = colors.onSurfaceVariant.withValues(alpha: .35);
    expect(_todayButton(tester).onPressed, isNull);
    expect(_todayColor(tester), dim);

    final pickerState = tester.state(_picker);
    await tester.tap(find.byKey(_next));
    await tester.pumpAndSettle();
    expect(tester.state(_picker), same(pickerState));
    expect(_dateLabel(tester).style?.color, colors.onSurface);
    expect(_todayButton(tester).onPressed, isNotNull);
    expect(_todayColor(tester), colors.primary);
    expect(tester.getRect(find.byKey(_return)), returnBounds);
    expect(find.byTooltip('Back to this week'), findsOneWidget);
    await tester.tap(find.byKey(_return));
    await tester.pumpAndSettle();
    expect(container.read(selectedScheduleDateProvider), _today);
    expect(_dateLabel(tester).style?.color, colors.primary);
    expect(_todayButton(tester).onPressed, isNull);
    expect(_todayColor(tester), dim);
    expect(tester.getRect(find.byKey(_return)), returnBounds);
    expect(tester.takeException(), isNull);
  });

  testWidgets('date fades and slides in the direction of the selected week', (
    tester,
  ) async {
    final theme = AppTheme.light();
    final container = await _pumpSchedule(
      tester,
      theme: theme,
      settings: const ScheduleDisplaySettings(),
      selectedDate: _monday,
    );
    final change = container.read(selectedScheduleDateProvider.notifier);
    final switcher = tester.widget<AnimatedSwitcher>(find.byKey(_switcher));
    expect(switcher.duration, const Duration(milliseconds: 160));

    Future<void> check(String label, DateTime date, Matcher delta) async {
      change.state = date;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      final newDate = find.text(label);
      final slide = tester.widget<SlideTransition>(
        find
            .ancestor(of: newDate, matching: find.byType(SlideTransition))
            .first,
      );
      final fade = tester.widget<FadeTransition>(
        find.ancestor(of: newDate, matching: find.byType(FadeTransition)).first,
      );
      expect(slide.position.value.dx, delta);
      expect(fade.opacity.value, inExclusiveRange(0, 1));
    }

    await check(
      'Aug 31 - Sep 6',
      _monday.add(const Duration(days: 7)),
      inExclusiveRange(0, .08),
    );
    expect(_todayColor(tester), isNot(equals(theme.colorScheme.primary)));
    await tester.pumpAndSettle();
    expect(_todayColor(tester), theme.colorScheme.primary);
    await check('Aug 24 - Aug 30', _monday, inExclusiveRange(-.08, 0));
    await tester.pumpAndSettle();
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

    expect(_dateLabel(tester).style?.color, theme.colorScheme.onSurface);
    expect(_todayButton(tester).onPressed, isNotNull);
    expect(find.byKey(_switcher), findsNothing);
    await tester.tap(find.byKey(_next));
    await tester.pump();
    expect(_dateLabel(tester).style?.color, theme.colorScheme.primary);
    expect(_todayButton(tester).onPressed, isNull);
    expect(find.byKey(_switcher), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('toolbar surface remains transparent for the wallpaper region', (
    tester,
  ) async {
    await _pumpSchedule(
      tester,
      theme: AppTheme.light(),
      settings: const ScheduleDisplaySettings(),
      selectedDate: _monday,
      background: const BackgroundSettings(
        enabled: true,
        assets: {
          'fixture': BackgroundAsset(
            id: 'fixture',
            name: 'Fixture',
            kind: BackgroundMediaKind.image,
            width: 1,
            height: 1,
          ),
        },
        pages: {
          BackgroundPage.grid: PageBackgroundSettings(
            assetId: 'fixture',
            regions: {BackgroundRegionId.week},
          ),
        },
      ),
    );
    expect(
      tester.widget<Container>(find.byKey(_toolbar)).color,
      Colors.transparent,
    );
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
    final dateArea = tester.getRect(picker);
    await tester.tapAt(Offset(dateArea.right - 4, dateArea.center.dy));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('grid-week-picker-panel')), findsOneWidget);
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
