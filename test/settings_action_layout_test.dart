import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/adaptive_action_pair.dart';
import 'package:orbit/core/widgets/settings_choice_tile.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/core/widgets/step_confirm_dialog.dart';
import 'package:orbit/features/settings/check_in_template_sheet.dart';
import 'package:orbit/features/settings/class_lead_template_sheet.dart';
import 'package:orbit/features/settings/next_day_summary_template_sheet.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/reminder_settings.dart';

Future<void> _pumpHost(
  WidgetTester tester, {
  required Size size,
  required double scale,
  required WidgetBuilder builder,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(body: Builder(builder: builder)),
      ),
    ),
  );
}

void _expectAlignedActions(WidgetTester tester, {required bool stacked}) {
  final pair = find.byType(AdaptiveActionPair);
  final first = find.descendant(of: pair, matching: find.byType(TextButton));
  final second = find.descendant(of: pair, matching: find.byType(FilledButton));
  expect(first, findsOneWidget);
  expect(second, findsOneWidget);
  final a = tester.getRect(first);
  final b = tester.getRect(second);
  expect(a.width, closeTo(b.width, .01));
  if (stacked) {
    expect(a.left, closeTo(b.left, .01));
    expect(a.bottom, lessThan(b.top));
  } else {
    expect(a.center.dy, closeTo(b.center.dy, .01));
    expect(a.right, lessThan(b.left));
  }
  expect(tester.takeException(), isNull);
}

void main() {
  for (final (width, scale, stacked) in [
    (320.0, 1.0, true),
    (360.0, 1.0, false),
    (400.0, 1.0, false),
    (440.0, 1.0, false),
    (440.0, 1.6, true),
  ]) {
    testWidgets('settings choice at ${width.toInt()}dp and $scale text scale', (
      tester,
    ) async {
      const subtitle = 'Choose a color for each course automatically.';
      const option = 'Use the automatic course color palette';
      await _pumpHost(
        tester,
        size: Size(width, 800),
        scale: scale,
        builder: (_) => SettingsGroup(
          title: 'Display',
          children: [
            SettingsChoiceTile(
              title: const Text('Course colors'),
              subtitle: const Text(subtitle),
              trailing: SettingsDropdown<int>(
                value: 0,
                items: const [DropdownMenuItem(value: 0, child: Text(option))],
                onChanged: (_) {},
              ),
            ),
          ],
        ),
      );

      final description = tester.getRect(find.text(subtitle));
      final dropdown = find.byType(DropdownButton<int>);
      final control = tester.getRect(dropdown);
      final rowWidth = tester.getSize(find.byType(SettingsChoiceTile)).width;
      if (stacked) {
        expect(control.left, closeTo(description.left, .01));
        expect(control.top, greaterThan(description.bottom));
      } else {
        expect(control.left, greaterThan(description.right));
        expect(control.top, lessThan(description.bottom));
        expect(control.width, lessThanOrEqualTo(rowWidth * .44 + .01));
      }
      final label = tester.renderObject<RenderParagraph>(find.text(option));
      expect(label.overflow, TextOverflow.ellipsis);
      expect(label.maxLines, 1);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  for (final (width, scale) in [(320.0, 2.0), (900.0, 1.0)]) {
    testWidgets('reminder template actions align at ${width.toInt()}dp', (
      tester,
    ) async {
      await _pumpHost(
        tester,
        size: Size(width, 800),
        scale: scale,
        builder: (context) {
          const settings = ReminderSettings();
          return Column(
            children: [
              TextButton(
                onPressed: () =>
                    ClassLeadTemplateSheet.show(context, settings: settings),
                child: const Text('Class lead'),
              ),
              TextButton(
                onPressed: () => NextDaySummaryTemplateSheet.show(
                  context,
                  settings: settings,
                ),
                child: const Text('Next day'),
              ),
              TextButton(
                onPressed: () =>
                    CheckInTemplateSheet.show(context, settings: settings),
                child: const Text('Check in'),
              ),
            ],
          );
        },
      );

      for (final entry in ['Class lead', 'Next day', 'Check in']) {
        await tester.tap(find.text(entry));
        await tester.pumpAndSettle();
        _expectAlignedActions(tester, stacked: width == 320);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(AdaptiveActionPair), findsNothing);
      }
    });
  }

  testWidgets('narrow delete confirmation keeps cancel and continue aligned', (
    tester,
  ) async {
    bool? result;
    await _pumpHost(
      tester,
      size: const Size(320, 600),
      scale: 2,
      builder: (context) => TextButton(
        onPressed: () async {
          result = await confirmWithSteps(
            context,
            steps: const [
              ('Review deletion', 'Check the selected classes.'),
              ('Confirm deletion', 'The selected classes move to Trash.'),
            ],
          );
        },
        child: const Text('Start'),
      ),
    );
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    _expectAlignedActions(tester, stacked: true);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Confirm deletion'), findsOneWidget);
    _expectAlignedActions(tester, stacked: true);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });
}
