import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/services/secure_key_value_store.dart';
import 'package:orbit/services/wemust_attendance_cache.dart';

class _Storage implements SecureKeyValueStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  final now = DateTime(2026, 12, 1, 10);
  final millis = now.millisecondsSinceEpoch;
  final signed = WemustSignHistoryEntry(
    status: 'RESIGN',
    signTime: now.subtract(const Duration(minutes: 8)),
    resignTime: now,
    remark: 'sensitive comment',
  );
  const missed = WemustSignHistoryEntry(status: 'NOT');

  test('only historical evidence survives an expired live sign', () {
    final active = resolveWemustAttendance(
      nowMillis: millis,
      record: WemustSignRecord(
        lessonId: 7,
        id: 'private-live-id',
        room: 'private-room',
        status: 'NOT',
        signEndTimestamp: millis + 1000,
      ),
      summary: WemustLessonAttendanceSummary(
        lessonId: 7,
        entries: [signed, missed],
        zoomLoginTime: now.subtract(const Duration(hours: 1)),
        zoomLogoutTime: now,
        teacherResign: true,
      ),
    );
    expect(active.kind, WemustAttendanceKind.active);
    final encoded = jsonEncode(active);
    expect(encoded, isNot(contains('private')));
    expect(encoded, isNot(contains('sensitive')));
    final restored = WemustSessionAttendance.fromJson(jsonDecode(encoded));
    expect(restored.record, isNull);
    expect(restored.kind, WemustAttendanceKind.completed);
    expect(restored.completedSubType, WemustCompletedSubType.resigned);
    expect(restored.completedCount, 1);
    expect(restored.totalCount, 2);
    expect(restored.latestSignedTime, now);
    expect(restored.updatedAt, now);
    expect(restored.summary!.teacherResign, isTrue);
    expect(restored.summary!.zoomLogoutTime, now);
    expect(restored.summary!.entries.first.remark, isNull);
    expect(restored.summary!.entries.first.signTime, signed.signTime);

    final liveOnly = resolveWemustAttendance(
      nowMillis: millis,
      record: WemustSignRecord(status: 'SIGNED', lessonId: 8, signTime: now),
    );
    final completed = WemustSessionAttendance.fromJson(liveOnly.toJson());
    expect(completed.kind, WemustAttendanceKind.completed);
    expect(completed.latestSignedTime, now);
    expect(completed.lessonId, 8);
  });

  late Directory directory;
  late _Storage storage;
  WemustAttendanceCache open() => WemustAttendanceCache(
    supportDirectory: () async => directory,
    storage: storage,
  );

  group('device-local attendance file', () {
    setUp(() async {
      directory = await Directory.systemTemp.createTemp('orbit-attendance-');
      storage = _Storage();
    });
    tearDown(() => directory.delete(recursive: true));

    test(
      'v1 history and legacy completed counts normalize on every read',
      () async {
        final cache = open();
        await cache.save('owner', {
          'row': resolveWemustAttendance(
            nowMillis: millis,
            summary: WemustLessonAttendanceSummary(
              lessonId: 9,
              entries: [signed, missed],
            ),
          ),
        });
        final file = directory.listSync().single as File;
        final data =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        final rows = data['sessions'] as Map<String, dynamic>;
        rows['row']['kind'] = 'completed';
        for (final teacher in [false, true]) {
          rows['counts-$teacher'] = {
            'updatedAt': millis,
            'kind': 'completed',
            'lessonId': 7,
            'completedCount': 1,
            'totalCount': 3,
            'teacherResign': teacher,
          };
        }
        await file.writeAsString(jsonEncode(data));
        for (var i = 0; i < 2; i++) {
          final restored = await open().load('owner');
          expect(restored['row']!.kind, WemustAttendanceKind.partial);
          expect(restored['counts-false']!.kind, WemustAttendanceKind.partial);
          expect(restored['counts-true']!.kind, WemustAttendanceKind.completed);
          await cache.save('owner', restored);
        }
      },
    );

    test(
      'anonymous owner, atomic replacement and latest 600 entries',
      () async {
        final cache = open();
        const owner = 'student-identifying-123';
        await cache.save(owner, {'old': resolveWemustAttendance(nowMillis: 1)});
        await cache.save(owner, {
          for (var i = 0; i < 602; i++)
            'course-$i': resolveWemustAttendance(
              nowMillis: millis + i,
              summary: WemustLessonAttendanceSummary(
                lessonId: i,
                entries: i.isEven ? [signed] : [missed],
              ),
            ),
        });
        final file = directory.listSync().single as File;
        final data = await file.readAsString();
        expect(data, isNot(contains(owner)));
        expect(data, isNot(contains('sensitive')));
        expect(data, isNot(contains(storage.values.values.single)));
        expect(storage.values.toString(), isNot(contains(owner)));
        final reopened = open();
        final restored = await reopened.load(owner);
        expect(restored, hasLength(600));
        expect(restored.keys, isNot(contains('old')));
        expect(restored.keys, isNot(contains('course-1')));
        expect(restored['course-2']!.kind, WemustAttendanceKind.completed);
        expect(restored['course-601']!.kind, WemustAttendanceKind.missed);
        expect(await reopened.load('different account'), isEmpty);
        expect(directory.listSync(), isEmpty);
      },
    );

    test(
      'corrupt or abandoned writes are discarded and clear wins a race',
      () async {
        final cache = open();
        final data = {'a': resolveWemustAttendance(nowMillis: millis)};
        await cache.save('first', data);
        final file = directory.listSync().single as File;
        await File('${file.path}.tmp').writeAsString('abandoned');
        await file.writeAsString('{');
        expect(await cache.load('first'), isEmpty);
        expect(directory.listSync(), isEmpty);
        await Future.wait([cache.save('first', data), cache.clear()]);
        expect(directory.listSync(), isEmpty);
      },
    );
  });
}
