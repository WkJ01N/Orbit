import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/features/import/import_page.dart';
import 'package:orbit/features/settings/export_backup_actions.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/reminder_alarm_spec.dart';
import 'package:orbit/models/reminder_settings.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/background_providers.dart';
import 'package:orbit/providers/import_providers.dart';
import 'package:orbit/services/background_asset_service.dart';
import 'package:orbit/services/background_package_service.dart';
import 'package:orbit/services/backup_file_export.dart';
import 'package:orbit/services/custom_reminder_planner.dart';
import 'package:orbit/services/schedule_backup_service.dart';
import 'package:orbit/services/schedule_import_service.dart';
import 'package:orbit/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

late Directory root;

class _PathPicker extends FilePicker {
  _PathPicker(this.path);
  final String path;
  int picks = 0;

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
    picks++;
    expect(withData, isFalse);
    return FilePickerResult([
      PlatformFile(name: File(path).uri.pathSegments.last, path: path, size: 0),
    ]);
  }
}

class _RetryReminders extends ReminderSettingsNotifier {
  int attempts = 0;
  @override
  Future<ReminderSettings> build() async => const ReminderSettings();
  @override
  Future<int> resyncReminders() async {
    if (++attempts == 1) throw StateError('platform unavailable');
    return 0;
  }
}

CourseSession _session(String id, DateTime start, {bool exam = false}) =>
    CourseSession(
      id: id,
      kind: exam ? SessionKind.exam : SessionKind.course,
      classType: '',
      room: 'A',
      date: DateTime(start.year, start.month, start.day),
      weekday: start.weekday,
      courseName: 'Algebra',
      courseCode: 'M',
      section: '1',
      startAt: start,
      endAt: start.add(const Duration(hours: 1)),
      teachers: const [],
      faculty: '',
      semester: 'Fall',
    );

final _importLimit = throwsA(
  isA<FormatException>().having((e) => e.message, 'code', 'importLimit'),
);
final _backupLimit = throwsA(
  isA<ScheduleBackupException>().having(
    (e) => e.message,
    'code',
    'backup_size',
  ),
);

Uint8List _zip(Map<String, List<int>> entries) {
  final archive = Archive();
  for (final e in entries.entries) {
    archive.addFile(ArchiveFile(e.key, e.value.length, e.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('orbit-audit-');
  });
  tearDown(() async => root.delete(recursive: true));

  final exam = _session('exam|a', DateTime(2099, 9, 8, 23, 30), exam: true);
  final course = _session('class', DateTime(2099, 9, 9, 0, 10));
  group('Backup transaction', () {
    late AppDatabase db;
    setUp(() async {
      db = await AppDatabase.open(root.path);
      await db.setActiveSyncAccount(
        const SyncAccount(uid: 'local', email: 'local@example.com'),
      );
    });
    tearDown(() async => db.close());

    for (final (local, incoming) in [(exam, course), (course, exam)]) {
      test(
        'D02 repeated merges preserve overlapping local ${local.kind.name}',
        () async {
          await db.upsertSessions([local]);
          final service = ScheduleBackupService();
          final backup = service.decodeBackup(service.encodeToJson([incoming]));
          for (var i = 0; i < 2; i++) {
            await db.restoreUserBackup(sessions: backup.sessions);
            expect(
              (await db.getAllSessions()).map((s) => s.id),
              unorderedEquals([exam.id, course.id]),
            );
            expect(
              (await db.pendingSyncMutations()).where(
                (m) =>
                    m.entity.type == SyncEntityType.courseSession &&
                    m.operation == SyncOperation.delete,
              ),
              isEmpty,
            );
          }
          await db.restoreUserBackup(sessions: backup.sessions, replace: true);
          expect(
            (await db.getAllSessions(includeDeleted: true)).single.id,
            incoming.id,
          );
        },
      );
    }

    test(
      'D02 same-kind overlap across midnight still replaces the old exam',
      () async {
        await db.upsertSessions([exam]);
        final next = _session('exam|b', course.startAt, exam: true);
        await db.restoreUserBackup(sessions: [next]);
        expect((await db.getAllSessions()).single.id, next.id);
        expect(
          (await db.pendingSyncMutations()).any(
            (m) =>
                m.entity.id == exam.id && m.operation == SyncOperation.delete,
          ),
          isTrue,
        );
      },
    );

    test('D10 repeated merge preserves local and unchanged receipts', () async {
      final prefs = SettingsService();
      final local = CustomReminderRule(
        id: 'local',
        name: 'Local',
        activeFrom: DateTime(2020),
        repeatMode: ReminderRepeatMode.untilAcknowledged,
        sendCount: 4,
      );
      final same = local.copyWith(id: 'same', weekdays: [1, 2]);
      final changed = local.copyWith(id: 'changed');
      final base = await prefs.exportPortableSettings();
      var current = base.withReminders(
        ReminderSettings(customRules: [local, same, changed]),
      );
      final incoming = base.withReminders(
        ReminderSettings(
          customRules: [
            same.copyWith(name: 'Renamed', weekdays: [2, 1]),
            changed.copyWith(offsetSeconds: -60),
          ],
        ),
      );
      final service = ScheduleBackupService();
      final backup = service.decodeBackup(
        service.encodeToJson([], settings: incoming),
      );
      for (final rule in [local, same, changed]) {
        await db.acknowledgeReminder(rule.id, course.id);
      }
      await db.markReminderProcessed('@deadline', 'due', 1);
      await db.materializeReminderSchedules([
        for (final rule in [local, same, changed])
          ReminderAlarmSpec(
            alarmId: 0,
            notificationId: 0,
            title: '',
            body: '',
            payload: '',
            fireAt: course.startAt,
            ruleId: rule.id,
            sessionId: 'other',
          ),
      ]);
      for (var i = 0; i < 2; i++) {
        final restored = await service.restoreAudio(backup);
        final plan = reconcileBackupSettings(
          current,
          restored.settings,
          replace: false,
        );
        expect(plan.resetRuleIds, i == 0 ? {'changed'} : isEmpty);
        await db.restoreUserBackup(
          resetReminderRuleIds: plan.resetRuleIds,
          restoreSettings: () => prefs.save(plan.settings.reminders),
        );
        current = base.withReminders(await prefs.load());
        final rules = current.reminders.customRules;
        expect(
          rules.firstWhere((r) => r.id == same.id).activeFrom,
          same.activeFrom,
        );
        final states = await db.reminderDeliveryStates();
        expect(
          states.map((row) => row['rule_id']),
          unorderedEquals(['local', 'same', '@deadline']),
        );
        expect(
          (await db.reminderSchedules()).map((row) => row['rule_id']),
          unorderedEquals(['local', 'same']),
        );
        final alarms = planCustomReminders(
          sessions: [course],
          rules: rules,
          strong: const StrongReminderSettings(),
          now: DateTime(2099, 9, 8),
          states: states,
        );
        expect(alarms, isNotEmpty);
        expect(alarms.map((s) => s.ruleId), everyElement('changed'));
      }
      final replace = reconcileBackupSettings(current, incoming, replace: true);
      expect(replace.resetRuleIds, {'local'});
      await db.restoreUserBackup(
        resetReminderRuleIds: {...replace.resetRuleIds, '@deadline'},
      );
      expect(
        (await db.reminderDeliveryStates()).map((r) => r['rule_id']),
        unorderedEquals(['same', '@deadline']),
      );
    });

    test(
      'S09 failed preference write rolls back courses and receipts',
      () async {
        await db.upsertSessions([course]);
        await db.acknowledgeReminder('r', course.id);
        await expectLater(
          db.restoreUserBackup(
            sessions: [exam],
            replace: true,
            resetReminderRuleIds: {'r'},
            restoreSettings: () async => throw StateError('preference write'),
          ),
          throwsStateError,
        );
        expect((await db.getAllSessions()).single.id, course.id);
        expect((await db.reminderDeliveryStates()).single['acknowledged'], 1);
      },
    );

    test('S09 retry only reruns incomplete post-commit steps', () async {
      var fonts = 0, startup = 0, reminders = 0;
      final steps = RestoreFollowUp({
        'fonts': () async {
          if (++fonts == 1) throw StateError('fonts');
        },
        'startup': () async {
          startup++;
        },
        'reminders': () async {
          if (++reminders == 1) throw StateError('schedule');
        },
      });
      await db.restoreUserBackup(sessions: [course], replace: true);
      expect(await steps.runPending(), ['fonts', 'reminders']);
      await db.upsertSessions([exam]);
      expect(await steps.runPending(), isEmpty);
      expect((fonts, startup, reminders), (2, 1, 2));
      expect(await db.getAllSessions(), hasLength(2));
    });
  });

  testWidgets('S09 the retry action preserves edits made after restore', (
    tester,
  ) async {
    final db = (await tester.runAsync(() => AppDatabase.open(root.path)))!;
    addTearDown(db.close);
    final path = '${root.path}/backup.json';
    await tester.runAsync(
      () => File(
        path,
      ).writeAsString(ScheduleBackupService().encodeToJson([course])),
    );
    final picker = _PathPicker(path);
    FilePicker.platform = picker;
    final reminders = _RetryReminders();
    late Future<void> restore;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          reminderSettingsProvider.overrideWith(() => reminders),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () {
                  restore = restoreFromBackup(context, ref);
                },
                child: const Text('Restore'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() => tester.tap(find.text('Restore')));
    for (var i = 0; i < 100 && find.text('Continue').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.runAsync(() => restore.timeout(const Duration(seconds: 10)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Backup restored.'), findsOneWidget);
    expect(find.textContaining('reminder scheduling'), findsOneWidget);
    expect(reminders.attempts, 1);
    await tester.runAsync(() async {
      expect((await db.getAllSessions()).single.id, course.id);
      await db.upsertSessions([course.copyWith(room: 'Edited')]);
    });
    await tester.runAsync(() async {
      await tester.tap(find.text('Retry'));
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(reminders.attempts, 2);
    expect(picker.picks, 1);
    await tester.runAsync(() async {
      expect((await db.getAllSessions()).single.room, 'Edited');
    });
  });

  test('D07 failed writes keep the previous export intact', () async {
    final old = utf8.encode(ScheduleBackupService().encodeToJson([course]));
    final next = utf8.encode(ScheduleBackupService().encodeToJson([exam]));
    final target = await File('${root.path}/backup.json').writeAsBytes(old);
    Stream<List<int>> failHalfway() async* {
      yield next.sublist(0, next.length ~/ 2);
      expect(await target.readAsBytes(), old);
      throw const FileSystemException('disk full');
    }

    Future<void> save(Stream<List<int>> data) => writeVerifiedExport(
      target,
      data,
      expectedLength: next.length,
      expectedDigest: sha256.convert(next),
    );
    for (final data in [
      failHalfway(),
      Stream.value(next.sublist(1)),
      Stream.value(Uint8List(next.length)),
    ]) {
      await expectLater(save(data), throwsA(isA<FileSystemException>()));
      expect(await sha256.bind(target.openRead()).first, sha256.convert(old));
      expect(
        (await ScheduleBackupService().readBackup(target)).sessions.single.id,
        course.id,
      );
      expect(await root.list().toList(), hasLength(1));
    }
    await save(Stream.value(next));
    expect(await target.readAsBytes(), next);
    expect(await root.list().toList(), hasLength(1));
  });

  test(
    'I01 preflights paths and counts actual bytes on unknown-length streams',
    () async {
      const reader = ScheduleImportService(
        limits: ScheduleImportLimits(
          maxFiles: 2,
          maxFileBytes: 5,
          maxTotalBytes: 7,
          maxTemplateBytes: 3,
        ),
      );
      PlatformFile part([int n = 4]) => PlatformFile(
        name: 'a.csv',
        size: 0,
        readStream: Stream<List<int>>.value(Uint8List(n)),
      );
      final file = await File('${root.path}/b.csv').writeAsBytes(Uint8List(6));
      final first = PlatformFile(
        name: 'a.csv',
        size: 1,
        readStream: Stream.fromFuture(
          Future.value([1]),
        ).map((_) => fail('stream opened')),
      );
      await expectLater(
        reader.readSelection([
          first,
          PlatformFile(name: 'b.csv', size: 1, path: file.path),
        ]),
        _importLimit,
      );
      await expectLater(reader.readSelection([part(), part()]), _importLimit);
      await expectLater(
        reader.readSelection([part(1), part(1), part(1)]),
        _importLimit,
      );
      await expectLater(
        reader.readSelection([part()], template: true),
        _importLimit,
      );
      await expectLater(
        reader.readFile(
          Uint8List(6),
          'a.csv',
          onWorker: (_) => fail('worker started'),
        ),
        _importLimit,
      );
      expect(await reader.readSelection([part(), part(3)]), hasLength(2));
    },
  );

  testWidgets('I01 rejected selection never reaches schedule writes', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final db = (await tester.runAsync(() => AppDatabase.open(root.path)))!;
    addTearDown(db.close);
    final path = '${root.path}/classes.csv';
    await tester.runAsync(() async {
      await db.upsertSessions([course]);
      await File(
        path,
      ).writeAsString('course,date,start,end\nMath,2099-09-09,00:10,01:10');
    });
    FilePicker.platform = _PathPicker(path);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          scheduleImportServiceProvider.overrideWithValue(
            const ScheduleImportService(
              limits: ScheduleImportLimits(maxFileBytes: 5),
            ),
          ),
        ],
        child: const MaterialApp(
          locale: Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: ImportPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => tester.tap(find.text('Select XLSX / CSV schedule files')),
    );
    final error = find.textContaining('Import limit exceeded');
    for (var i = 0; i < 100 && error.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(error, findsOneWidget);
    await tester.runAsync(() async {
      expect(
        (await db.getAllSessions(includeDeleted: true)).single.toMap(),
        course.toMap(),
      );
    });
  });

  test('I01 CSV counts logical rows, blank rows and quoted fields', () {
    const cap = ScheduleImportLimits(
      maxRows: 2,
      maxColumns: 2,
      maxCellLength: 3,
    );
    for (final bad in ['a\nb\n""', '\n\n\n', 'a,b,c', '"ab\nc"']) {
      expect(
        () => ScheduleImportService.readCsv(bad, 'a.csv', limits: cap),
        _importLimit,
        reason: bad,
      );
    }
    expect(
      ScheduleImportService.readCsv(
        'a,b\r\n"a\nb",c',
        'a.csv',
        limits: cap,
      ).single.rows,
      [
        ['a', 'b'],
        ['a\nb', 'c'],
      ],
    );
  });

  test(
    'I01 XLSX count, aggregate and understated central directory sizes',
    () async {
      final bytes = _zip({'a': Uint8List(6), 'b': Uint8List(6)});
      for (final cap in const [
        ScheduleImportLimits(maxXlsxEntries: 1),
        ScheduleImportLimits(maxExpandedBytes: 11),
      ]) {
        await expectLater(
          ScheduleImportService(
            limits: cap,
          ).readFile(bytes, 'a.xlsx', onWorker: (_) => fail('worker started')),
          _importLimit,
        );
      }
      final reader = ScheduleImportService(
        limits: const ScheduleImportLimits(maxExpandedBytes: 23),
      );
      await expectLater(
        reader.readSelection([
          for (final name in ['a.xlsx', 'b.xlsx'])
            PlatformFile(name: name, size: bytes.length, bytes: bytes),
        ]),
        _importLimit,
      );
      final data = ByteData.sublistView(bytes);
      final directoryOffset = data.getUint32(bytes.length - 6, Endian.little);
      data.setUint32(directoryOffset + 24, 1, Endian.little);
      expect(
        () => ScheduleImportService.readXlsx(bytes, 'a.xlsx'),
        _importLimit,
      );
    },
  );

  test(
    'I02 plain and archived manifests use the same declared and actual UTF-8 budget',
    () async {
      final raw = '{"version":1,"sessions":[],"name":"课"}';
      final bytes = utf8.encode(raw);
      final limits = BackupLimits(maxManifestBytes: bytes.length - 1);
      final service = ScheduleBackupService(limits: limits);
      final path = await File('${root.path}/raw.json').writeAsBytes(bytes);
      await expectLater(service.readBackup(path), _backupLimit);
      expect(() => service.decodeBackup(raw), _backupLimit);
      await expectLater(
        service.readManifest(Stream.value(bytes), bytes.length - 1),
        _backupLimit,
      );
      final assets = BackgroundAssetService(directory: root);
      final file = await File(
        '${root.path}/bad.orbit',
      ).writeAsBytes(_zip({'backup.json': bytes}));
      final stage = await Directory('${root.path}/stage').create();
      await expectLater(
        BackgroundPackageService(assets, limits: limits).inspect(file, stage),
        _backupLimit,
      );
      final compressed = _zip({'backup.json': bytes});
      final view = ByteData.sublistView(compressed);
      final offset = view.getUint32(compressed.length - 6, Endian.little);
      view.setUint32(offset + 24, 1, Endian.little);
      await file.writeAsBytes(compressed);
      await expectLater(
        BackgroundPackageService(
          assets,
          limits: const BackupLimits(maxExpandedBytes: 1),
        ).inspect(file, stage),
        _backupLimit,
      );
      await file.writeAsBytes(
        _zip({
          'backup.json': bytes,
          'backgrounds/${'a' * 64}.mp4': [1, 2, 3],
        }),
      );
      await expectLater(
        BackgroundPackageService(
          assets,
          limits: BackupLimits(maxExpandedBytes: bytes.length + 2),
        ).inspect(file, stage),
        _backupLimit,
      );
      expect(await stage.list().toList(), isEmpty);
    },
  );

  test(
    'I02 only page references are extracted on demand and disk full differs from corruption',
    () async {
      final media = [1, 2, 3];
      BackgroundAsset video(String id) => BackgroundAsset(
        id: id,
        name: '$id.mp4',
        kind: BackgroundMediaKind.video,
        extension: 'mp4',
        width: 4,
        height: 2,
      );
      final a = video(sha256.convert(media).toString());
      final unused = video('f' * 64);
      final prefs = SettingsService();
      final backgrounds = BackgroundSettings(
        assets: {a.id: a, unused.id: unused},
        pages: {BackgroundPage.grid: PageBackgroundSettings(assetId: a.id)},
      );
      await prefs.saveBackgroundSettings(backgrounds);
      final settings = await prefs.exportPortableSettings();
      final raw = ScheduleBackupService().encodeToJson([], settings: settings);
      expect(raw, isNot(contains(unused.name)));
      final payload = jsonDecode(raw);
      payload['settings']['backgrounds'] = backgrounds.toJson();
      final manifest = utf8.encode(jsonEncode(payload));
      final stage = await Directory('${root.path}/stage').create();
      final assets = BackgroundAssetService(
        directory: Directory('${root.path}/assets'),
      );
      final file = File('${root.path}/restore.orbit');
      Future<void> write(List<int> data) async {
        await file.writeAsBytes(
          _zip({
            'backup.json': manifest,
            a.relativePath: data,
            unused.relativePath: [99],
          }),
        );
      }

      await write([3, 2, 1]);
      final service = BackgroundPackageService(assets);
      final corrupt = await service.inspect(file, stage);
      expect(corrupt.media, isEmpty);
      expect(await stage.list().toList(), isEmpty);
      final full = await BackgroundPackageService(
        assets,
        availableBytes: (_) async => 0,
      ).inspect(file, stage);
      await expectLater(
        full.install(assets),
        throwsA(predicate<Object>(isBackupStorageFull)),
      );
      await expectLater(corrupt.install(assets), throwsFormatException);
      expect(await (await assets.file(a)).exists(), isFalse);
      await write(media);
      final prepared = await service.inspect(file, stage);
      await prepared.install(assets);
      expect(prepared.media.keys.single.id, a.id);
      expect(await (await assets.file(a)).readAsBytes(), media);
      expect(await (await assets.file(unused)).exists(), isFalse);
      await prepared.rollback();
    },
  );

  _mediaTests();
}

void _mediaTests() {
  Directory managed() => Directory('${root.path}/managed');
  BackgroundAssetService service([
    BackgroundMediaLimits limits = const BackgroundMediaLimits(),
  ]) => BackgroundAssetService(directory: managed(), limits: limits);
  Future<File> photo(String name, int red) {
    final pixels = image.Image(width: 6, height: 4)
      ..setPixelRgb(0, 0, red, 0, 0);
    return File('${root.path}/$name.png').writeAsBytes(image.encodePng(pixels));
  }

  test(
    'I03 checks byte and pixel limits before generating a small poster',
    () async {
      final source = await photo('source', 10);
      for (final limits in [
        BackgroundMediaLimits(maxImageBytes: await source.length() - 1),
        const BackgroundMediaLimits(maxImagePixels: 23),
      ]) {
        await expectLater(
          service(limits).importFile(source),
          throwsA(isA<BackgroundMediaLimitExceeded>()),
        );
        expect(await managed().list().toList(), isEmpty);
      }
      final assets = service(
        const BackgroundMediaLimits(maxImagePixels: 24, previewMaxSide: 3),
      );
      final asset = await assets.importFile(source);
      expect((asset.width, asset.height), (6, 4));
      expect(
        await (await assets.file(asset)).readAsBytes(),
        await source.readAsBytes(),
      );
      final poster = image.decodePng(
        await (await assets.poster(asset)).readAsBytes(),
      )!;
      expect((poster.width, poster.height), (3, 2));
    },
  );

  test('I03 checks animation frame count and total decoded pixels', () async {
    final animation = image.Image(width: 8, height: 8);
    animation.addFrame().setPixelRgb(0, 0, 255, 0, 0);
    final file = await File(
      '${root.path}/motion.gif',
    ).writeAsBytes(image.encodeGif(animation));
    for (final limits in const [
      BackgroundMediaLimits(maxFrames: 1),
      BackgroundMediaLimits(maxAnimatedPixels: 127),
    ]) {
      await expectLater(
        service(limits).importFile(file),
        throwsA(isA<BackgroundMediaLimitExceeded>()),
      );
      expect(await managed().list().toList(), isEmpty);
    }
    final assets = service(
      const BackgroundMediaLimits(
        maxFrames: 2,
        maxAnimatedPixels: 128,
        previewMaxSide: 4,
      ),
    );
    final asset = await assets.importFile(file);
    expect(asset.kind, BackgroundMediaKind.gif);
    final poster = image.decodePng(
      await (await assets.poster(asset)).readAsBytes(),
    )!;
    expect((poster.width, poster.height), (4, 4));
  });

  test(
    'I04 replacing and clearing pages prunes only unreferenced content',
    () async {
      final assets = service();
      final container = ProviderContainer(
        overrides: [backgroundAssetServiceProvider.overrideWithValue(assets)],
      );
      addTearDown(container.dispose);
      await container.read(backgroundSettingsProvider.future);
      final notifier = container.read(backgroundSettingsProvider.notifier);
      final a = await assets.importFile(await photo('old-private-name', 10));
      final b = await assets.importFile(await photo('next', 200));
      final shared = BackgroundSettings(
        assets: {a.id: a},
        pages: {
          BackgroundPage.grid: PageBackgroundSettings(assetId: a.id),
          BackgroundPage.upcoming: PageBackgroundSettings(assetId: a.id),
        },
      );
      await notifier.save(shared);
      final replacement = shared
          .copyWith(assets: {a.id: a, b.id: b})
          .updatePage(
            BackgroundPage.grid,
            PageBackgroundSettings(assetId: b.id),
          );
      await notifier.save(replacement);
      expect(await (await assets.file(a)).exists(), isTrue);
      expect(await (await assets.poster(a)).exists(), isTrue);
      await notifier.save(
        replacement.updatePage(
          BackgroundPage.upcoming,
          PageBackgroundSettings(assetId: a.id, followGrid: true),
        ),
      );
      final saved = await SettingsService().loadBackgroundSettings();
      expect(saved.assets.keys, [b.id]);
      expect(saved.page(BackgroundPage.upcoming).assetId, isNull);
      expect(saved.resolved(BackgroundPage.upcoming).assetId, b.id);
      expect(await (await assets.file(a)).exists(), isFalse);
      expect(await (await assets.poster(a)).exists(), isFalse);
      expect(await (await assets.file(b)).exists(), isTrue);
      await notifier.save(const BackgroundSettings());
      expect(await managed().list().toList(), isEmpty);
      expect(
        (await SettingsService().loadBackgroundSettings()).assets,
        isEmpty,
      );
    },
  );

  test(
    'I04 other editors protect shared hashes until the last editor closes',
    () async {
      final assets = service();
      final prefs = SettingsService();
      final old = await assets.importFile(await photo('old', 10));
      final saved = BackgroundSettings(
        assets: {old.id: old},
        pages: {BackgroundPage.grid: PageBackgroundSettings(assetId: old.id)},
      );
      await prefs.saveBackgroundSettings(saved);
      final first = assets.beginEditing(saved, prefs.loadBackgroundSettings);
      final second = assets.beginEditing(saved, prefs.loadBackgroundSettings);
      final source = await photo('draft', 200);
      final draft = await first.importFile(source);
      expect((await second.importFile(source)).id, draft.id);
      await prefs.saveBackgroundSettings(const BackgroundSettings());
      await assets.removeUnreferenced(
        saved.assets.values,
        await prefs.loadBackgroundSettings(),
      );
      await first.close();
      for (final asset in [old, draft]) {
        expect(await (await assets.file(asset)).exists(), isTrue);
        expect(await (await assets.poster(asset)).exists(), isTrue);
      }
      await second.close();
      expect(await managed().list().toList(), isEmpty);
    },
  );
}
