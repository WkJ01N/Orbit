import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';

class StrongSessionService {
  static const android = MethodChannel('com.must.orbit.orbit/reminders');
  static const windows = MethodChannel(
    'com.must.orbit.orbit/windows_reminders',
  );
  static MethodChannel get channel => Platform.isWindows ? windows : android;
  static Future<Map<String, dynamic>?> call(
    String action, [
    Map<String, dynamic>? args,
  ]) async {
    if (!Platform.isAndroid && !Platform.isWindows) return null;
    try {
      final pending = channel.invokeMethod<String>(action, args);
      final raw = await (action.startsWith('deadlineStrong')
          ? pending.timeout(const Duration(seconds: 10))
          : pending);
      return raw == null
          ? null
          : Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } on MissingPluginException {
      return null;
    }
  }

  static bool active(Map<String, dynamic>? state, {int? now}) =>
      state != null &&
      const {'ringing', 'ready', 'task', 'timeout'}.contains(state['phase']) &&
      state['expiresAt'] is num &&
      state['expiresAt'] > (now ?? DateTime.now().millisecondsSinceEpoch);

  /// Only preparation and answering have a countdown. A retry never borrows
  /// the previous attempt's deadline, even with an older persisted session.
  static int? deadline(Map<String, dynamic> state) {
    final value = switch (state['phase']) {
      'ready' => state['prepareDeadline'],
      'task' => state['answerDeadline'],
      _ => null,
    };
    final expiry = state['expiresAt'];
    if (value is! num || expiry is! num || expiry <= 0) return null;
    return value.toInt().clamp(0, expiry.toInt());
  }
}
