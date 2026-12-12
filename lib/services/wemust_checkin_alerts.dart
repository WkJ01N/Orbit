import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../models/wemust_attendance.dart';
import '../models/wemust_sync.dart';
import 'cloud_sync_queue.dart';
import 'exam_quiet_guard.dart';
import 'secure_key_value_store.dart';
import 'strong_session_service.dart';
import 'wemust_checkin_alert_policy.dart';

/// Android arbitrates foreground samples and service reads in one native ledger.
/// On Windows the tray and foreground share the same Dart isolate and queue.
class WemustCheckInAlerts {
  WemustCheckInAlerts({required this._storage, TargetPlatform? platform})
    : _platform = platform ?? defaultTargetPlatform;

  static const android = MethodChannel(
    'com.must.orbit.orbit/wemust_attendance',
  );
  static const _key = 'orbit.wemust.roll_calls_v1';
  final SecureKeyValueStore _storage;
  final TargetPlatform _platform;
  final _queue = SyncOperationQueue();
  bool get windows => _platform == TargetPlatform.windows;
  bool get native => _platform == TargetPlatform.android;
  String? _lastPlan;
  String? _owner;
  Map<String, dynamic>? _ledger;

  Future<void> _invoke(String method, [Object? args]) async {
    try {
      if (windows) {
        await StrongSessionService.windows.invokeMethod<void>(method, args);
      } else if (native) {
        await android.invokeMethod<void>(method, args);
      }
    } on MissingPluginException {
      // The method channel is absent in previews and platform-independent tests.
    }
  }

  Future<void> clear({bool logout = false}) => _queue.run(() async {
    _lastPlan = null;
    _owner = null;
    _ledger = null;
    if (native) {
      await _invoke(logout ? 'clear' : 'disable');
    } else if (windows) {
      try {
        await _invoke('strongAttendanceCancel');
      } finally {
        if (logout) await _storage.delete(_key);
      }
    }
  });

  Future<void> configure({
    required String owner,
    required String? token,
    required WemustSyncSettings settings,
    required List<AttendanceWindow> windows,
    required AppLocalizations labels,
  }) {
    if (!settings.checkInAlertsEnabled ||
        windows.isEmpty ||
        (native && (token == null || token.isEmpty))) {
      return clear();
    }
    return _queue.run(() async {
      if (_owner != owner) _ledger = null;
      if (native) {
        final args = {
          'owner': owner,
          'token': token,
          'attendanceMonitoringEnabled': settings.attendanceMonitoringEnabled,
          'backgroundCheckInAlertEnabled':
              settings.backgroundCheckInAlertEnabled,
          'strongAlertFirstCheckIn': settings.strongAlertFirstCheckIn,
          'strongAlertSubsequentCheckIn': settings.strongAlertSubsequentCheckIn,
          'windows': [for (final window in windows) window.toJson()],
          'labels': {
            'channel': labels.attendanceBackground,
            'monitor': labels.attendanceMonitoringNow,
            'action': labels.attendanceGoSign,
            'expired': labels.attendanceExpired,
            'first': labels.attendanceFirstOpen,
            'minutes': [
              for (var i = 1; i <= 5; i++) labels.attendanceFirstDue(i),
            ],
            'nth': labels.attendanceNth('{n}'),
          },
        };
        final plan = jsonEncode(args);
        if (_lastPlan != plan) {
          await _invoke('configure', args);
          _lastPlan = plan;
        }
      }
      _owner = owner;
    });
  }

  Future<void> dismiss() => _queue.run(() async {
    if (!windows) return;
    await _invoke('strongAttendanceCancel');
    if (_ledger?.remove('visible') != null) {
      await _storage.write(_key, jsonEncode(_ledger));
    }
  });

  Future<Map<String, dynamic>> _read(String owner) async {
    final raw = await _storage.read(_key);
    if (raw != null) {
      final state = jsonDecode(raw) as Map<String, dynamic>;
      if (state['owner'] == owner) return state;
    }
    return {'owner': owner, 'lessons': <String, dynamic>{}};
  }

  Future<void> observe({
    required WemustSessionAttendance attendance,
    required DateTime now,
    required AttendanceWindow window,
    List<ExamQuietWindow> examWindows = const [],
    required WemustSyncSettings settings,
    required AppLocalizations labels,
  }) => _queue.run(() async {
    final owner = _owner;
    if (owner == null ||
        !settings.checkInAlertsEnabled ||
        !window.contains(now)) {
      return;
    }
    final record = attendance.record ?? const WemustSignRecord();
    final summary = attendance.summary;
    final ms = now.millisecondsSinceEpoch;
    final server = ms + attendance.serverOffsetMs;
    final received = record.currTimestamp > 0
        ? record.currTimestamp - attendance.serverOffsetMs
        : attendance.updatedAt.millisecondsSinceEpoch;
    if (native) {
      await _invoke('observe', {
        'owner': owner,
        'received': received,
        'id': record.id ?? '',
        'lessonId': record.lessonId ?? 0,
        'open': record.open,
        'status': record.status,
        'currTimestamp': record.currTimestamp,
        'signEndTimestamp': record.signEndTimestamp,
        'count': summary?.totalCount ?? 0,
        'completed': summary?.completedCount ?? 0,
        'teacher': summary?.teacherResign ?? false,
        'zoom': summary?.zoomLoginTime != null,
      });
      return;
    }
    if (!windows) return;
    final ledger = _ledger ??= await _read(owner);
    final id = record.id?.trim() ?? '';
    final lesson = record.lessonId?.toString() ?? 'unknown-$id';
    final key = '$lesson:$id';
    if (ledger['visible'] != null &&
        (!record.isActiveAt(server) || ledger['visible'] != key)) {
      await _invoke('strongAttendanceCancel');
      ledger.remove('visible');
      await _storage.write(_key, jsonEncode(ledger));
    }
    final closed =
        record.completion != null ||
        (record.status == 'NOT' &&
            record.signEndTimestamp > 0 &&
            record.signEndTimestamp <= server);
    if (!record.isActiveAt(server) && !closed) return;
    if (const {'', '-1', '0', 'null', 'none'}.contains(id.toLowerCase())) {
      return;
    }
    final lessons = ledger['lessons'] as Map<String, dynamic>;
    final rows =
        lessons.putIfAbsent(lesson, () => <String, dynamic>{})
            as Map<String, dynamic>;
    if (rows[id] == 'closed') return;
    if (closed) {
      // Orbit can first see a lesson after its first sign has already closed.
      rows[id] = 'closed';
      await _storage.write(_key, jsonEncode(ledger));
      return;
    }
    final decision = evaluateCheckInAlert(
      record: record,
      summary: summary,
      nowMillis: ms,
      examWindows: examWindows,
      settings: settings,
      recordReceivedAtMillis: received,
      seenIds: rows.keys.toList(),
      alertedIds: rows.keys.where((k) => rows[k] == true).toSet(),
    );
    if (rows.containsKey(id) && !decision.shouldAlert) return;
    rows[id] = decision.shouldAlert;
    if (decision.shouldAlert) ledger['visible'] = key;
    try {
      await _storage.write(_key, jsonEncode(ledger));
    } catch (_) {
      _ledger = null;
      rethrow;
    }
    if (!decision.shouldAlert) return;
    final remaining = decision.remainingMs;
    final title = decision.isSubsequentRollCall
        ? labels.attendanceNth(decision.rollNumber.toString())
        : remaining == null
        ? labels.attendanceFirstOpen
        : labels.attendanceFirstDue((remaining / 60000).ceil());
    final end = window.end.millisecondsSinceEpoch;
    String xml(bool silent) {
      const escape = HtmlEscape();
      return '<toast scenario="reminder" launch="wemust_attendance">'
          '<visual><binding template="ToastGeneric"><text>${escape.convert(title)}</text>'
          '<text>${escape.convert(labels.attendanceGoSign)}</text></binding></visual>'
          '${silent ? '<audio silent="true"/>' : '<audio src="ms-winsoundevent:Notification.Reminder"/>'}</toast>';
    }

    try {
      await _invoke(
        'strongAttendanceShow',
        jsonEncode({
          'key': 'attendance-$ms',
          'fireAtMillis': ms,
          'notificationId': 2091101,
          'until': remaining == null || ms + remaining > end
              ? end
              : ms + remaining,
          if (decision.level == CheckInAlertLevel.strong)
            'acknowledgementMode': 'openApp',
          'strong': {
            'enabled': decision.level == CheckInAlertLevel.strong,
            'durationSeconds': checkInStrongDurationSeconds,
          },
          'xml': xml(false),
          'silentXml': xml(true),
        }),
      );
    } catch (_) {
      rows[id] = false;
      ledger.remove('visible');
      await _storage.write(_key, jsonEncode(ledger));
      rethrow;
    }
  });
}
