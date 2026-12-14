import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/core/widgets/accent_card.dart';
import 'package:orbit/core/widgets/adaptive_bottom_sheet.dart';
import 'package:orbit/core/widgets/orbit_detail_card.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/deadline/deadline_ui.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/deadline_text.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/services/deadline_reminder_planner.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await initializeDateFormatting('en');
  });

  Deadline sample({DateTime? dueAt}) => Deadline(
    id: 'ddl-1',
    subject: 'Algorithms',
    title: 'Project',
    dueAt: dueAt ?? DateTime(2026, 10, 1, 12),
    leadMinutes: const [1440, 60],
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'DDL capsule and default stripe track exact limits in $brightness',
      (tester) async {
        final now = DateTime(2026, 12, 14, 15, 30);
        final dark = brightness == Brightness.dark;
        final theme = dark ? AppTheme.dark() : AppTheme.light();
        final colors = theme.colorScheme;
        final overdue = (
          colors.errorContainer,
          colors.onErrorContainer,
          colors.error,
        );
        final amber = dark
            ? const (Color(0xFF423308), Color(0xFFF5CF6B), Color(0xFFF5C34F))
            : const (Color(0xFFFFF3CC), Color(0xFF7A5300), Color(0xFFB77900));
        final blue = (
          colors.tertiaryContainer,
          colors.onTertiaryContainer,
          colors.tertiary,
        );
        final neutral = (
          colors.surfaceContainerHighest,
          colors.onSurfaceVariant,
          colors.primary,
        );
        final done = (
          colors.secondaryContainer,
          colors.onSecondaryContainer,
          colors.outline,
        );

        for (final (remaining, completed, expected) in [
          (const Duration(minutes: -1), false, overdue),
          (Duration.zero, false, overdue),
          (const Duration(seconds: 1), false, amber),
          (const Duration(hours: 12), false, amber),
          (const Duration(hours: 24), false, amber),
          (const Duration(hours: 24, minutes: 1), false, blue),
          (const Duration(hours: 72), false, blue),
          (const Duration(hours: 72, minutes: 1), false, neutral),
          (const Duration(hours: -1), true, done),
          (const Duration(hours: 12), true, done),
        ]) {
          final deadline = sample(
            dueAt: now.add(remaining),
          ).copyWith(completedAt: completed ? now : null);
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: theme,
                locale: const Locale('en'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(
                  body: DeadlineCard(deadline: deadline, now: now),
                ),
              ),
            ),
          );
          final pill = find.byKey(const Key('deadline-status-ddl-1'));
          final decoration =
              tester.widget<DecoratedBox>(pill).decoration as ShapeDecoration;
          final label = tester.widget<Text>(
            find.descendant(of: pill, matching: find.byType(Text)),
          );
          final card = tester.widget<AccentCard>(
            find.byKey(const Key('deadline-ddl-1')),
          );
          expect(
            (decoration.color, label.style!.color, card.accent),
            expected,
            reason: 'remaining=$remaining, completed=$completed',
          );
          if (completed) {
            expect(label.data, 'Completed');
          } else if (remaining <= Duration.zero) {
            expect(label.data, 'Overdue');
          }
        }
      },
    );
  }

  testWidgets('the day list marks the exact due instant as overdue', (
    tester,
  ) async {
    final deadline = sample(dueAt: DateTime(2040, 1, 1));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentTimeClockProvider.overrideWithValue(() => deadline.dueAt),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: DeadlineListTile(deadline: deadline)),
        ),
      ),
    );
    expect(find.text('Overdue'), findsOneWidget);
  });

  for (final width in [320.0, 1100.0]) {
    testWidgets('DDL details use aligned actions at ${width.toInt()}dp', (
      tester,
    ) async {
      final narrow = width == 320;
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = Size(width, 820);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final deadline = sample().copyWith(strongReminderEnabled: true);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentTimeClockProvider.overrideWithValue(
              () => DateTime(2026, 10, 1, 11),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.8)),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => narrow
                      ? showDeadlinesForDay(context, [deadline])
                      : showDeadlineDetails(context, deadline),
                  child: const Text('Open DDL'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open DDL'));
      await tester.pumpAndSettle();

      final handle = find.byType(OrbitBottomSheetHandle);
      if (narrow) {
        expect(handle, findsOneWidget);
        expect(find.text(deadline.subject), findsOneWidget);
        expect(
          find.text(DateFormat.yMd('en').add_Hm().format(deadline.dueAt)),
          findsOneWidget,
        );
        expect(find.byIcon(Icons.school_outlined), findsOneWidget);
        expect(find.byIcon(Icons.schedule_outlined), findsOneWidget);
        await tester.tap(find.byKey(Key('deadline-${deadline.id}')));
        await tester.pumpAndSettle();
      }
      expect(find.byType(BottomSheet), narrow ? findsOneWidget : findsNothing);
      expect(find.byType(Dialog), narrow ? findsNothing : findsOneWidget);
      expect(handle, narrow ? findsOneWidget : findsNothing);
      if (narrow) {
        expect(
          tester.getTopLeft(find.text(deadline.title)).dy -
              tester.getTopLeft(handle).dy,
          26,
        );
      }
      expect(find.byType(OrbitDetailCard), findsOneWidget);
      expect(find.byType(OrbitDetailRow), findsNWidgets(4));
      final timeLeft = find.text('1 hour left');
      expect(
        tester.widget<Text>(timeLeft).style!.color,
        const Color(0xFF7A5300),
      );
      expect(find.text('1d, 1h'), findsOneWidget);
      expect(
        find.text('Open Orbit to stop this strong reminder.'),
        findsOneWidget,
      );
      expect(find.text('Cancel'), findsNothing);

      final delete = tester.getRect(
        find.byKey(const Key('deadline-details-delete')),
      );
      final edit = tester.getRect(
        find.byKey(const Key('deadline-details-edit')),
      );
      final complete = tester.getRect(
        find.byKey(const Key('deadline-details-completion')),
      );
      expect(delete.size, edit.size);
      expect(delete.top, edit.top);
      expect(delete.height, 48);
      expect(complete.height, 48);
      expect(complete.left, delete.left);
      expect(complete.right, edit.right);
      expect(complete.top, greaterThan(delete.bottom));
      expect(tester.takeException(), isNull);
    });
  }

  test(
    'local DDL survives reopening, retains stable reminder IDs and tombstone',
    () async {
      final directory = await Directory.systemTemp.createTemp('orbit_ddl_');
      addTearDown(() => directory.delete(recursive: true));
      var database = await AppDatabase.open(directory.path);
      await database.saveDeadline(sample());
      final ids = await database.reserveDeadlineNotificationIds([sample()]);
      expect(ids.length, 2);
      expect(ids.values.every((id) => id >= 4000000), isTrue);
      await database.close();

      database = await AppDatabase.open(directory.path);
      addTearDown(database.close);
      expect((await database.getDeadlines()).single.title, 'Project');
      expect(await database.reserveDeadlineNotificationIds([sample()]), ids);
      await database.saveDeadline(
        sample().copyWith(completedAt: DateTime(2026, 9, 30)),
      );
      expect((await database.getDeadlines()).single.completed, isTrue);
      await database.deleteDeadline((await database.getDeadlines()).single);
      expect(await database.getDeadlines(), isEmpty);
      expect(
        (await database.localDeadlineSyncEntities(
          includeDeleted: true,
        )).single.deleted,
        isTrue,
      );
    },
  );

  test('legacy DDL defaults remain identical in sync previews', () {
    final current = sample().toSyncPayload();
    final legacy = {...current}
      ..remove('countsTowardStatistics')
      ..remove('batchId')
      ..remove('deletedAt');
    expect(canonicalSyncPayload(current), canonicalSyncPayload(legacy));
    expect(Deadline.fromSyncPayload(legacy).countsTowardStatistics, isTrue);
    expect(
      canonicalSyncPayload(
        sample().copyWith(countsTowardStatistics: false).toSyncPayload(),
      ),
      isNot(canonicalSyncPayload(legacy)),
    );
  });
  test('remote DDL can be applied and completion syncs', () async {
    final directory = await Directory.systemTemp.createTemp(
      'orbit_ddl_remote_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final database = await AppDatabase.open(directory.path);
    addTearDown(database.close);
    final deadline = sample().copyWith(completedAt: DateTime(2026, 9, 30));
    await database.applyRemoteEntities([
      SyncEntity(
        type: SyncEntityType.deadline,
        id: deadline.id,
        payload: deadline.toSyncPayload(),
        revision: 3,
      ),
    ]);
    expect((await database.getDeadlines()).single.completed, isTrue);
    expect((await database.localDeadlineSyncEntities()).single.revision, 3);
  });

  test(
    'remote delete without a local DDL retains a tombstone and revision',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'orbit_ddl_delete_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final database = await AppDatabase.open(directory.path);
      addTearDown(database.close);
      await database.applyRemoteEntities([
        const SyncEntity(
          type: SyncEntityType.deadline,
          id: 'deleted-remotely',
          payload: {},
          deleted: true,
          revision: 4,
        ),
      ]);
      expect(await database.getDeadlines(), isEmpty);
      final entities = await database.localDeadlineSyncEntities(
        includeDeleted: true,
      );
      expect(entities.single.deleted, isTrue);
      expect(entities.single.revision, 4);
    },
  );

  test('planner schedules only future, unfinished reminders', () {
    final now = DateTime(2026, 10, 1, 10);
    final deadline = sample(dueAt: DateTime(2026, 10, 1, 12));
    final ids = {'ddl-1|1440': 4000001, 'ddl-1|60': 4000002};
    final text = DeadlineText(const Locale('en'));
    final specs = buildDeadlineReminderSpecs(
      deadlines: [deadline],
      notificationIds: ids,
      now: now,
      text: text,
    );
    expect(specs.map((spec) => spec.notificationId), [4000002]);
    expect(specs.single.payload, 'deadline:ddl-1');
    expect(
      buildDeadlineReminderSpecs(
        deadlines: [deadline.copyWith(completedAt: now)],
        notificationIds: ids,
        now: now,
        text: text,
      ),
      isEmpty,
    );
    expect(
      buildDeadlineReminderSpecs(
        deadlines: [deadline],
        notificationIds: ids,
        now: DateTime(2026, 10, 1, 13),
        text: text,
      ),
      isEmpty,
    );
  });
}
