import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/import/import_page.dart';
import 'package:orbit/features/import/import_plan_editor.dart';
import 'package:orbit/features/import/import_template_editor.dart';
import 'package:orbit/features/import/import_templates_page.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const parsingOptions = Key('import-parsing-options');
const csvEncoding = Key('import-csv-encoding');
const csvDelimiter = Key('import-csv-delimiter');
const localActionKeys = [
  Key('import-manage-templates'),
  Key('import-manage-plans'),
  Key('import-confirm-context'),
];

class MemoryPicker extends FilePicker {
  MemoryPicker(this.text);
  final String text;
  bool fail = false;
  List<String>? extensions;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    extensions = allowedExtensions;
    if (fail) throw StateError('Raw picker failure');
    final bytes = Uint8List.fromList(utf8.encode(text));
    return FilePickerResult([
      PlatformFile(name: 'courses.csv', size: bytes.length, bytes: bytes),
    ]);
  }
}

class QuietImportReminders extends ReminderSettingsNotifier {
  int resyncs = 0;
  @override
  Future<ReminderSettings> build() async =>
      const ReminderSettings(enabled: false);
  @override
  Future<int> resyncReminders() async {
    resyncs++;
    return 0;
  }
}

Widget app(
  Widget page, {
  Locale locale = const Locale('en'),
  List<Override> overrides = const [],
}) => ProviderScope(
  overrides: overrides,
  child: MaterialApp(
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: page,
  ),
);
Future<void> tapWorker(WidgetTester tester, Finder finder) async {
  await tester.runAsync(() => tester.tap(finder));
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    150,
    scrollable: find
        .descendant(
          of: find.byType(ImportPage),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('file picker failures use the selected language', (tester) async {
    final picker = MemoryPicker('')..fail = true;
    FilePicker.platform = picker;
    for (final locale in AppLocalizations.supportedLocales) {
      final strings = lookupAppLocalizations(locale);
      await tester.pumpWidget(app(const ImportPage(), locale: locale));
      await tester.pumpAndSettle();
      final action = find.text(strings.importPickTitle);
      await reveal(tester, action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      await reveal(tester, find.text(strings.importPickFailed));
      expect(find.text(strings.importPickFailed), findsOneWidget);
      expect(find.textContaining('Raw picker failure'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
  testWidgets(
    'import previews without database writes, errors require explicit skip, edits invalidate preview',
    (tester) async {
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('orbit_import_workflow_'),
      ))!;
      final database = (await tester.runAsync(
        () => AppDatabase.open(directory.path),
      ))!;
      addTearDown(() async {
        await database.close();
        await directory.delete(recursive: true);
      });
      final picker = MemoryPicker(
        'course,date,start,end\nMath,2026-09-14,08:00,09:00\nPhysics,2026-02-30,10:00,11:00',
      );
      FilePicker.platform = picker;
      final reminders = QuietImportReminders();
      await tester.pumpWidget(
        app(
          const ImportPage(),
          overrides: [
            appDatabaseProvider.overrideWithValue(database),
            reminderSettingsProvider.overrideWith(() => reminders),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Select XLSX / CSV schedule files'));
      await tapWorker(tester, find.text('Select XLSX / CSV schedule files'));
      expect(picker.extensions, ['xlsx', 'csv']);
      expect(find.byKey(csvEncoding), findsNothing);
      await reveal(tester, find.byKey(parsingOptions));
      await tester.tap(find.byKey(parsingOptions));
      await tester.pumpAndSettle();
      await reveal(tester, find.byKey(csvEncoding));
      await tester.tap(find.byKey(csvEncoding));
      await tester.pumpAndSettle();
      await tapWorker(tester, find.text('GBK').last);
      expect(
        tester
            .widget<DropdownButtonFormField<String>>(find.byKey(csvEncoding))
            .initialValue,
        'gbk',
      );
      await reveal(tester, find.byKey(parsingOptions));
      await tester.tap(find.byKey(parsingOptions));
      await tester.pumpAndSettle();
      expect(find.byKey(csvEncoding), findsNothing);
      final selectedFile = find.textContaining('courses.csv');
      await reveal(tester, selectedFile);
      expect(
        selectedFile,
        findsWidgets,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join('\n'),
      );
      final preview = find.text('Parse & preview');
      await reveal(tester, preview);
      expect(
        find.ancestor(of: preview, matching: find.byType(Card)),
        findsOneWidget,
      );
      await tapWorker(tester, preview);
      expect(await tester.runAsync(database.getAllSessions), isEmpty);
      final confirm = find.widgetWithText(FilledButton, 'Confirm import');
      await reveal(tester, confirm);
      expect(
        find.ancestor(of: confirm, matching: find.byType(Card)),
        findsOneWidget,
      );
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      await tester.ensureVisible(find.text('Explicitly skip failed courses'));
      await tester.tap(find.text('Explicitly skip failed courses'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
      final selection = tester.widget<CheckboxListTile>(
        find.byType(CheckboxListTile).first,
      );
      expect(selection.value, isTrue);
      selection.onChanged!(false);
      await tester.pumpAndSettle();
      expect(confirm, findsNothing);
      expect(await tester.runAsync(database.getAllSessions), isEmpty);
      selection.onChanged!(true);
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Parse & preview'));
      await tapWorker(tester, find.text('Parse & preview'));
      await reveal(tester, find.text('Explicitly skip failed courses'));
      await tester.tap(find.text('Explicitly skip failed courses'));
      await tester.pumpAndSettle();
      await reveal(tester, confirm);
      await tapWorker(tester, confirm);
      final imported = await tester.runAsync(database.getAllSessions);
      expect(imported, hasLength(1));
      expect(imported!.single.courseName, 'Math');
      expect(reminders.resyncs, 1);
    },
  );
  testWidgets(
    'local import has equal desktop actions and shows confirmed context',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(app(const ImportPage()));
      await tester.pumpAndSettle();

      final actions = [for (final key in localActionKeys) find.byKey(key)];
      await reveal(tester, actions.first);
      final bounds = [for (final action in actions) tester.getRect(action)];
      for (final rect in bounds.skip(1)) {
        expect(rect.width, closeTo(bounds.first.width, .001));
        expect(rect.top, bounds.first.top);
        expect(rect.bottom, bounds.first.bottom);
      }
      final card = find.byKey(const Key('import-local-card'));
      final pick = find.widgetWithText(
        FilledButton,
        'Select XLSX / CSV schedule files',
      );
      expect(find.descendant(of: card, matching: pick), findsOneWidget);
      expect(tester.getSize(pick).width, tester.getSize(card).width - 32);

      await tester.tap(actions.last);
      await tester.pumpAndSettle();
      expect(find.byType(ImportContextDialog), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Semester name'),
        'Fall term',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'First week Monday (YYYY-MM-DD)'),
        '2026-09-07',
      );
      final defaultWeeks = find.widgetWithText(
        TextField,
        'Weeks when absent from file (e.g. 1-18)',
      );
      await tester.ensureVisible(defaultWeeks);
      await tester.enterText(defaultWeeks, '1,3');
      final confirmed = find.widgetWithText(
        CheckboxListTile,
        'Confirm semester, weeks and period times for this import',
      );
      await tester.ensureVisible(confirmed);
      await tester.tap(confirmed);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('import-context-summary')),
          matching: find.text('Fall term\nWeeks: 1, 3'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final locale in [
    const Locale('en'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
  ]) {
    testWidgets(
      'import and editors fit 320dp ${locale.toLanguageTag()} with large text',
      (tester) async {
        tester.view.physicalSize = const Size(320, 820);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        for (final page in [
          const ImportPage(),
          const ImportTemplatesPage(),
          const ImportPlansPage(),
          const ImportTemplateEditor(),
        ]) {
          await tester.pumpWidget(
            app(
              MediaQuery(
                data: MediaQueryData(
                  size: const Size(320, 820),
                  textScaler: TextScaler.linear(page is ImportPage ? 1.8 : 1.3),
                  disableAnimations: true,
                ),
                child: page,
              ),
              locale: locale,
            ),
          );
          await tester.pumpAndSettle();
          if (page is ImportPage) {
            final actions = [
              for (final key in localActionKeys) find.byKey(key),
            ];
            await reveal(tester, actions.last);
            final first = tester.getRect(actions.first);
            for (final action in actions.skip(1)) {
              final rect = tester.getRect(action);
              expect(rect.width, first.width);
              expect(rect.left, first.left);
              expect(rect.top, greaterThan(first.top));
            }
            final toggle = find.byKey(parsingOptions);
            await reveal(tester, toggle);
            expect(find.byKey(csvEncoding), findsNothing);
            await tester.tap(toggle);
            await tester.pump();
            await reveal(tester, find.byKey(csvDelimiter));
            expect(find.byKey(csvEncoding), findsOneWidget);
            expect(
              tester.getTopLeft(find.byKey(csvEncoding)).dy -
                  tester.getBottomLeft(toggle).dy,
              greaterThanOrEqualTo(12),
            );
            await reveal(tester, toggle);
            await tester.tap(toggle);
            await tester.pump();
            expect(find.byKey(csvEncoding), findsNothing);
          }
          expect(tester.takeException(), isNull);
        }
      },
    );
  }
  testWidgets(
    'template editing keeps input focus and persists numeric/named rules',
    (tester) async {
      const template = ScheduleImportTemplate(
        id: 'custom',
        name: 'School',
        layout: ImportLayout.list,
        fields: {
          ImportField.courseName: FieldMapping(
            column: 0,
            regex: RegexRule(pattern: '(Math)', group: '1'),
          ),
          ImportField.date: FieldMapping(column: 1),
          ImportField.startTime: FieldMapping(column: 2),
          ImportField.endTime: FieldMapping(column: 3),
        },
      );
      await tester.pumpWidget(
        app(const ImportTemplateEditor(template: template)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      final courseField = find.widgetWithText(ListTile, 'Course name');
      await tester.ensureVisible(courseField);
      await tester.pumpAndSettle();
      await tester.tap(courseField);
      await tester.pumpAndSettle();
      final pattern = find.widgetWithText(
        TextField,
        'Regular expression (blank = original)',
      );
      await tester.enterText(pattern, r'(?<name>Math)');
      await tester.pump();
      expect(
        tester.widget<TextField>(pattern).controller!.text,
        r'(?<name>Math)',
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('visual editor maps a tapped cell and offers simple extraction', (
    tester,
  ) async {
    const template = ScheduleImportTemplate(
      id: 'visual',
      name: 'Visual',
      layout: ImportLayout.list,
      fields: {
        ImportField.courseName: FieldMapping(column: 1),
        ImportField.date: FieldMapping(column: 2),
        ImportField.startTime: FieldMapping(column: 3),
        ImportField.endTime: FieldMapping(column: 4),
      },
    );
    const sheet = ImportSheet(
      file: 'visual.csv',
      name: 'CSV',
      rows: [
        ['course', 'date', 'start', 'end'],
        ['Math', '2026-09-14', '08:00', '09:00'],
      ],
    );
    await tester.pumpWidget(
      app(const ImportTemplateEditor(template: template, sheet: sheet)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    final mathCell = find.text('A: Math');
    await tester.ensureVisible(mathCell);
    await tester.pumpAndSettle();
    await tester.tap(
      find.ancestor(of: mathCell, matching: find.byType(InkWell)).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Column A'), findsWidgets);
    final courseTile = find.widgetWithText(ListTile, 'Course name');
    await tester.ensureVisible(courseTile);
    await tester.pumpAndSettle();
    await tester.tap(courseTile);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use the original value'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('First non-empty line').last);
    await tester.pumpAndSettle();
    expect(find.text('First non-empty line'), findsOneWidget);
  });
  testWidgets('context rejects unconfirmed or non-Monday dates', (
    tester,
  ) async {
    await tester.pumpWidget(app(const Scaffold(body: ImportContextDialog())));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Semester name'),
      'Fall',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'First week Monday (YYYY-MM-DD)'),
      '2026-09-15',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      find.text('Check semester name, Monday date and total weeks.'),
      findsOneWidget,
    );
  });
}
