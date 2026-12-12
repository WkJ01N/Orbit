import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/services/wemust_attendance_cache.dart';
import 'package:orbit/services/secure_key_value_store.dart';

class MemoryCheckInStorage implements SecureKeyValueStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class MemoryAttendanceCache extends Fake implements WemustAttendanceCache {
  final rows = <String, WemustSessionAttendance>{};
  final loads = <String>[];
  Completer<void>? loadGate;
  int writes = 0;

  @override
  Future<String> ownerTag(String account) async => 'test-owner';

  @override
  Future<Map<String, WemustSessionAttendance>> load(String account) async {
    loads.add(account);
    final snapshot = Map.of(rows);
    await loadGate?.future;
    return snapshot;
  }

  @override
  Future<void> save(
    String account,
    Map<String, WemustSessionAttendance> sessions,
  ) async {
    writes++;
    rows
      ..clear()
      ..addAll(
        sessions.map(
          (id, value) =>
              MapEntry(id, WemustSessionAttendance.fromJson(value.toJson())),
        ),
      );
  }

  @override
  Future<void> clear() async => rows.clear();
}
