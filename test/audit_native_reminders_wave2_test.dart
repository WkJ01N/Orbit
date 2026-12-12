import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/features/settings/strong_reminder_page.dart';
import 'package:orbit/models/custom_reminder_rule.dart';
import 'package:orbit/models/reminder_alarm_spec.dart';
import 'package:orbit/services/reminder_alarm_registry.dart';
import 'package:orbit/services/strong_session_service.dart';
import 'package:orbit/services/windows_notification_worker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'strong_task_options_test.dart' show app;

ReminderAlarmSpec _spec(int id) => ReminderAlarmSpec(
  alarmId: id,
  notificationId: id,
  title: '李小明',
  body: 'Exam room A101',
  payload: 'course-$id',
  fireAt: DateTime(2026, 12, 21, 10),
);

// Each spawn gets its own copy of the factory. The host can switch to a
// working backend without unblocking the isolate that must be killed.
class _BackendFactory {
  _BackendFactory(this.events);
  final SendPort events;
  bool hangOnStart = false;

  WindowsNotificationBackend create() => _Backend(events, hangOnStart);
}

class _Backend implements WindowsNotificationBackend {
  _Backend(this.events, this.hangOnStart);
  final SendPort events;
  final bool hangOnStart;
  final ids = <int>[];

  @override
  Future<void> initialize(void Function(String?) onTap) async {
    Isolate.current.addOnExitListener(events, response: 'exit');
    events.send('start');
    if (hangOnStart) await Completer<void>().future;
  }

  @override
  Future<List<int>> pendingIds() async => List.of(ids);

  @override
  Future<void> schedule(ReminderAlarmSpec spec) async {
    events.send('schedule-${spec.notificationId}');
    ids.add(spec.notificationId);
    if (spec.notificationId == 1) await Completer<void>().future;
  }

  @override
  Future<void> cancel(int id) async => ids.remove(id);

  @override
  Future<String?> launchPayload() async => null;

  @override
  Future<void> show(int id, String title, String body, String payload) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Windows notification timeout', () {
    late _BackendFactory factory;
    late WindowsNotificationWorker worker;
    late List<String> events;
    late Completer<void> exited;

    setUp(() {
      final port = ReceivePort();
      addTearDown(port.close);
      events = [];
      exited = Completer<void>();
      port.listen((event) {
        events.add(event as String);
        if (event == 'exit' && !exited.isCompleted) exited.complete();
      });
      factory = _BackendFactory(port.sendPort);
      worker = WindowsNotificationWorker(
        backendFactory: factory.create,
        startupTimeout: const Duration(seconds: 1),
        commandTimeout: const Duration(milliseconds: 500),
      );
      addTearDown(worker.dispose);
    });

    final timesOut = throwsA(isA<TimeoutException>());
    test(
      'a hung handshake fails all callers and allows a new generation',
      () async {
        factory.hangOnStart = true;
        await Future.wait([
          expectLater(worker.initialize(), timesOut),
          expectLater(worker.initialize(), timesOut),
          expectLater(worker.pendingIds(), timesOut),
        ]);
        factory.hangOnStart = false;
        await worker.initialize();
        await exited.future.timeout(const Duration(seconds: 2));
        expect(await worker.pendingIds(), isEmpty);
        expect(events.where((event) => event == 'start'), hasLength(2));
      },
    );

    test('a hung schedule aborts queued commands without replay', () async {
      await worker.initialize();
      await Future.wait([
        expectLater(worker.schedule(_spec(1)), timesOut),
        expectLater(worker.schedule(_spec(2)), timesOut),
        expectLater(worker.pendingIds(), timesOut),
      ]);
      await worker.schedule(_spec(3));
      await exited.future.timeout(const Duration(seconds: 2));
      expect(await worker.pendingIds(), [3]);
      expect(events.where((event) => event.startsWith('schedule-')), [
        'schedule-1',
        'schedule-3',
      ]);
    });

    testWidgets(
      'dispose during spawn rejects callers and leaves no handshake timer',
      (tester) async {
        final initializing = expectLater(worker.initialize(), throwsStateError);
        final pending = expectLater(worker.pendingIds(), throwsStateError);
        worker.dispose();
        await Future.wait([initializing, pending]);
        await expectLater(worker.initialize(), throwsStateError);
      },
    );
  });

  testWidgets(
    'a delayed preview reply cannot reset its replacement or outlive disposal',
    (tester) async {
      final plays = <Completer<void>>[];
      var stops = 0;
      final messenger = tester.binding.defaultBinaryMessenger;
      final channel = StrongSessionService.channel;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'previewSound') {
          final play = Completer<void>();
          plays.add(play);
          await play.future;
        } else if (call.method == 'stopPreview') {
          stops++;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        ProviderScope(
          child: app(
            const StrongReminderPage(
              showTargets: false,
              initial: StrongReminderSettings(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final play = find.byIcon(Icons.play_arrow);
      final stop = find.byIcon(Icons.stop);
      await tester.ensureVisible(play);
      await tester.pumpAndSettle();
      await tester.tap(play);
      await tester.pumpAndSettle();
      await tester.tap(stop);
      await tester.pumpAndSettle();
      await tester.tap(play);
      await tester.pumpAndSettle();
      expect(stops, 1);
      expect(plays, hasLength(2));
      plays.first.completeError(PlatformException(code: 'preview'));
      await tester.pumpAndSettle();
      expect(stop, findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      plays.last.complete();
      await tester.pump();
      if (Platform.isWindows) await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(play, findsOneWidget);
      await tester.tap(play);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(stops, 2);
      plays.last.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
    skip: !Platform.isWindows && !Platform.isAndroid,
  );

  test(
    'legacy reminder diagnostics exclude damaged JSON, keys and fields',
    () async {
      final original = debugPrint;
      final logs = <String>[];
      debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
      addTearDown(() => debugPrint = original);
      final marker = 'private-${DateTime.now().microsecondsSinceEpoch}';
      SharedPreferences.setMockInitialValues({
        reminderAlarmRegistryKey: '{"Authorization":"$marker","title":"李小明"',
      });
      expect(await ReminderAlarmRegistry.loadAll(), isEmpty);
      SharedPreferences.setMockInitialValues({
        reminderAlarmRegistryKey: jsonEncode({
          'Authorization $marker': _spec(1).toJson(),
          '2': {..._spec(2).toJson(), 'fireAt': '$marker Exam room A101'},
          '3': _spec(3).toJson(),
        }),
      });
      expect((await ReminderAlarmRegistry.loadAll()).keys, [3]);
      expect(logs, hasLength(3));
      for (final secret in [marker, '李小明', 'Exam room A101', 'Authorization']) {
        expect(logs.join(), isNot(contains(secret)));
      }
    },
  );
}
