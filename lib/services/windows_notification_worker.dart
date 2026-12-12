import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/models/reminder_alarm_spec.dart';
import 'package:timezone/timezone.dart' as tz;

/// All Windows notification FFI calls belong to this long-lived isolate.
/// Returning a Future from the plugin does not make its native calls nonblocking.
class WindowsNotificationWorker {
  WindowsNotificationWorker({
    this.backendFactory = NativeWindowsNotificationBackend.new,
    this.startupTimeout = const Duration(seconds: 10),
    this.commandTimeout = const Duration(seconds: 10),
  });

  final WindowsNotificationBackend Function() backendFactory;
  final Duration startupTimeout;
  final Duration commandTimeout;
  _WorkerGeneration? _current;
  bool _disposed = false;
  void Function(String?)? onNotificationTap;

  Future<void> initialize() async => _ensureStarted().ready;

  _WorkerGeneration _ensureStarted() {
    if (_disposed) throw StateError('Notification worker disposed');
    if (_current != null) return _current!;
    final worker = _current = _WorkerGeneration();
    final startupTimer = Timer(startupTimeout, () {
      _fail(
        worker,
        TimeoutException('Notification worker startup', startupTimeout),
      );
    });
    // All callers share the handshake, including its cleanup on failure or
    // disposal before Isolate.spawn returns.
    worker.ready = worker.handshake.future.whenComplete(startupTimer.cancel);
    worker.messages.listen((message) {
      if (worker != _current) return;
      if (message is SendPort) {
        worker.handshake.complete(message);
      } else if (message is _NotificationTap) {
        onNotificationTap?.call(message.payload);
      } else if (message is _Reply) {
        final pending = worker.pending.remove(message.id);
        if (pending == null) return;
        pending.timer.cancel();
        if (message.error == null) {
          pending.result.complete(message.value);
        } else {
          pending.result.completeError(
            StateError(message.error!),
            StackTrace.fromString(message.stack ?? ''),
          );
        }
      }
    });
    worker.errors.listen(
      (error) => _fail(
        worker,
        StateError('Windows notification worker failed: $error'),
      ),
    );
    worker.exits.listen(
      (_) => _fail(worker, StateError('Windows notification worker exited')),
    );
    unawaited(_spawn(worker));
    return worker;
  }

  Future<void> _spawn(_WorkerGeneration worker) async {
    try {
      final isolate = await Isolate.spawn(
        _runWindowsNotifications,
        (worker.messages.sendPort, backendFactory),
        onError: worker.errors.sendPort,
        onExit: worker.exits.sendPort,
        debugName: 'Orbit Windows notifications',
      );
      // A timeout or dispose can precede delivery of the isolate handle.
      if (worker != _current) {
        isolate.kill(priority: Isolate.immediate);
        return;
      }
      worker.isolate = isolate;
    } catch (error, stack) {
      _fail(worker, error, stack);
    }
  }

  void _fail(_WorkerGeneration worker, Object error, [StackTrace? stack]) {
    if (worker != _current) return;
    _current = null;
    worker.isolate?.kill(priority: Isolate.immediate);
    worker.messages.close();
    worker.errors.close();
    worker.exits.close();
    if (!worker.handshake.isCompleted) {
      worker.handshake.completeError(error, stack);
    }
    // An interrupted schedule may already have reached Windows. Leave the
    // pending-ID check and replacement to the scheduler, never replay here.
    for (final pending in worker.pending.values) {
      pending.timer.cancel();
      pending.result.completeError(error, stack);
    }
    worker.pending.clear();
  }

  Future<Object?> _request(String operation, [Object? data]) async {
    final worker = _ensureStarted();
    final commands = await worker.ready;
    if (worker != _current) throw StateError('Notification worker stopped');
    final id = ++worker.nextId;
    final result = Completer<Object?>();
    final timer = Timer(commandTimeout, () {
      _fail(
        worker,
        TimeoutException('Notification $operation', commandTimeout),
      );
    });
    worker.pending[id] = (result: result, timer: timer);
    try {
      commands.send((id, operation, data));
    } catch (error, stack) {
      _fail(worker, error, stack);
    }
    return result.future;
  }

  Future<List<int>> pendingIds() async =>
      (await _request('pending'))! as List<int>;

  Future<void> cancel(int id) async {
    await _request('cancel', id);
  }

  Future<void> schedule(ReminderAlarmSpec spec) async {
    await _request('schedule', spec);
  }

  Future<void> show(int id, String title, String body, String payload) async {
    await _request('show', (id, title, body, payload));
  }

  Future<String?> launchPayload() async => await _request('launch') as String?;

  /// Used by tests; the application keeps the COM notification callback alive
  /// until process exit instead of repeatedly creating and destroying it.
  void dispose() {
    _disposed = true;
    final worker = _current;
    if (worker != null) {
      _fail(worker, StateError('Notification worker disposed'));
    }
  }
}

class _WorkerGeneration {
  final messages = ReceivePort();
  final errors = ReceivePort();
  final exits = ReceivePort();
  final handshake = Completer<SendPort>();
  late final Future<SendPort> ready;
  Isolate? isolate;
  int nextId = 0;
  final pending = <int, ({Completer<Object?> result, Timer timer})>{};
}

abstract interface class WindowsNotificationBackend {
  Future<void> initialize(void Function(String?) onTap);
  Future<List<int>> pendingIds();
  Future<void> cancel(int id);
  Future<void> schedule(ReminderAlarmSpec spec);
  Future<void> show(int id, String title, String body, String payload);
  Future<String?> launchPayload();
}

class NativeWindowsNotificationBackend implements WindowsNotificationBackend {
  NativeWindowsNotificationBackend({
    this.initializationSettings = const WindowsInitializationSettings(
      appName: 'Orbit',
      appUserModelId: 'com.must.orbit',
      guid: '7f8d9c2a-4b1e-4f6a-9c3d-2e1f0a9b8c7d',
    ),
  });

  final WindowsInitializationSettings initializationSettings;
  final _plugin = FlutterLocalNotificationsWindows();

  @override
  Future<void> initialize(void Function(String?) onTap) async {
    final initialized = await _plugin.initialize(
      initializationSettings,
      onNotificationReceived: (response) => onTap(response.payload),
    );
    if (!initialized) throw StateError('Windows notifications unavailable');
  }

  @override
  Future<List<int>> pendingIds() async =>
      (await _plugin.pendingNotificationRequests()).map((n) => n.id).toList();

  @override
  Future<void> cancel(int id) => _plugin.cancel(id);

  @override
  Future<void> schedule(ReminderAlarmSpec spec) => _plugin.zonedScheduleRawXml(
    spec.notificationId,
    windowsReminderXml(spec),
    tz.TZDateTime.fromMillisecondsSinceEpoch(
      tz.UTC,
      spec.fireAt.millisecondsSinceEpoch,
    ),
    const WindowsNotificationDetails(),
  );

  @override
  Future<void> show(int id, String title, String body, String payload) =>
      _plugin.show(
        id,
        title,
        body,
        payload: payload,
        details: const WindowsNotificationDetails(),
      );

  @override
  Future<String?> launchPayload() async {
    final details = await _plugin.getNotificationAppLaunchDetails();
    return details?.didNotificationLaunchApp == true
        ? details?.notificationResponse?.payload
        : null;
  }
}

/// Strong audio belongs to the native worker; toasts stay silent.
String windowsReminderXml(ReminderAlarmSpec spec) {
  String escape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
  final strong = spec.strong.enabled;
  final open = jsonEncode({
    'action': 'strong',
    'session': spec.sessionId,
    'payload': spec.payload,
  });
  final locale = spec.localeTag == null ? null : localeFromTag(spec.localeTag!);
  final english = locale == null
      ? spec.stopLabel == 'Stop'
      : locale.languageCode == 'en';
  final traditional = locale != null
      ? isTraditionalChinese(locale)
      : spec.stopLabel != 'Stop' &&
            (spec.body.contains('課') || spec.body.contains('彙'));
  final deadline = spec.acknowledgementMode == 'openApp';
  final guide = deadline
      ? (english
            ? 'Strong reminder: open Orbit to stop.'
            : traditional
            ? '強提醒：開啟 Orbit 即可關閉。'
            : '强提醒：打开 Orbit 即可关闭。')
      : english
      ? 'Strong reminder: open Orbit and finish the task to stop.'
      : traditional
      ? '強提醒：點擊開啟 Orbit，完成答題後結束提醒。'
      : '强提醒：点击打开 Orbit，完成答题后结束提醒。';
  final ack = jsonEncode({
    'action': 'ack',
    'rule': spec.ruleId,
    'session': spec.sessionId,
  });
  final body = strong
      ? [if (spec.body.trim().isNotEmpty) spec.body, guide].join('\n')
      : spec.body;
  return '<toast launch="${escape(strong && !deadline ? open : spec.payload)}" ${strong ? 'scenario="alarm" duration="long"' : ''}>'
      '<visual><binding template="ToastGeneric"><text>${escape(spec.title)}</text>'
      '<text>${escape(body)}</text></binding></visual>'
      '${strong ? '<audio silent="true"/>' : ''}'
      '<actions>${!strong && spec.ruleId != null && spec.acknowledgeLabel.isNotEmpty ? '<action content="${escape(spec.acknowledgeLabel)}" '
                'arguments="${escape(ack)}" activationType="foreground"/>' : ''}'
      '${strong ? '<action content="${escape(deadline
                ? spec.acknowledgeLabel
                : english
                ? 'Open and answer'
                : traditional
                ? '開啟並答題'
                : '打开并答题')}" arguments="${escape(deadline ? spec.payload : open)}" activationType="foreground"/>' : ''}'
      '</actions></toast>';
}

class _Reply {
  const _Reply(this.id, {this.value, this.error, this.stack});
  final int id;
  final Object? value;
  final String? error;
  final String? stack;
}

class _NotificationTap {
  const _NotificationTap(this.payload);
  final String? payload;
}

@pragma('vm:entry-point')
Future<void> _runWindowsNotifications(
  (SendPort, WindowsNotificationBackend Function()) configuration,
) async {
  final (host, factory) = configuration;
  final backend = factory();
  final commands = ReceivePort();
  await backend.initialize((payload) => host.send(_NotificationTap(payload)));
  host.send(commands.sendPort);
  // Sequential processing preserves cancellation/scheduling order even if
  // settings changes and foreground requests arrive together.
  await for (final message in commands) {
    final (id, operation, data) = message as (int, String, Object?);
    try {
      Object? value;
      switch (operation) {
        case 'pending':
          value = await backend.pendingIds();
        case 'cancel':
          await backend.cancel(data! as int);
        case 'schedule':
          await backend.schedule(data! as ReminderAlarmSpec);
        case 'show':
          final (notificationId, title, body, payload) =
              data! as (int, String, String, String);
          await backend.show(notificationId, title, body, payload);
        case 'launch':
          value = await backend.launchPayload();
        default:
          throw ArgumentError('Unknown notification operation: $operation');
      }
      host.send(_Reply(id, value: value));
    } catch (error, stack) {
      host.send(_Reply(id, error: '$error', stack: '$stack'));
    }
  }
}
