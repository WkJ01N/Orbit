import 'dart:convert';
import 'dart:ui' show Locale;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/wemust_attendance.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/services/exam_quiet_guard.dart';
import 'package:orbit/services/strong_session_service.dart';
import 'package:orbit/services/wemust_checkin_alert_policy.dart';
import 'package:orbit/services/wemust_checkin_alerts.dart';
import 'package:orbit/services/wemust_signature.dart';

import 'support/memory_attendance_cache.dart';

const server = 1800000000000;
const local = server + 120000;
WemustSignRecord record({
  String id = 'a',
  int? remaining = 300000,
  String status = 'NOT',
  bool open = true,
}) => WemustSignRecord(
  id: id,
  lessonId: 7,
  status: status,
  open: open,
  currTimestamp: server,
  signStartTimestamp: server,
  signEndTimestamp: remaining == null ? 0 : server + remaining,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const done = WemustSignHistoryEntry(status: 'SIGNED');
  const missed = WemustSignHistoryEntry(status: 'NOT');
  const prior = WemustLessonAttendanceSummary(lessonId: 7, entries: [done]);

  test(
    'both roll call levels use the local exam clock and include the ring tail',
    () {
      const options = WemustSyncSettings(
        strongAlertFirstCheckIn: true,
        strongAlertSubsequentCheckIn: true,
      );
      for (final summary in [null, prior]) {
        CheckInAlertLevel level(int start) => evaluateCheckInAlert(
          record: record(),
          nowMillis: local,
          summary: summary,
          settings: options,
          examWindows: [ExamQuietWindow(start, start + 600000)],
        ).level;
        expect(level(local - 600000), CheckInAlertLevel.notification);
        expect(level(local), CheckInAlertLevel.notification);
        expect(level(local + 120000), CheckInAlertLevel.notification);
        expect(level(local + 120001), CheckInAlertLevel.strong);
      }
    },
  );

  test('defaults, JSON and independent strong levels for all combinations', () {
    final defaults = WemustSyncSettings.fromJson({});
    expect(defaults.checkInAlertsEnabled, isTrue);
    expect(defaults.strongAlertFirstCheckIn, isFalse);
    expect(defaults.strongAlertSubsequentCheckIn, isFalse);
    for (final a in [false, true]) {
      for (final b in [false, true]) {
        final options = WemustSyncSettings.fromJson(
          defaults
              .copyWith(
                strongAlertFirstCheckIn: a,
                strongAlertSubsequentCheckIn: b,
              )
              .toJson(),
        );
        final first = evaluateCheckInAlert(
          record: record(),
          nowMillis: local,
          settings: options,
        );
        final second = evaluateCheckInAlert(
          record: record(remaining: 600000),
          nowMillis: local,
          settings: options,
          summary: prior,
        );
        expect(
          first.level,
          a ? CheckInAlertLevel.strong : CheckInAlertLevel.notification,
        );
        expect(
          second.level,
          b ? CheckInAlertLevel.strong : CheckInAlertLevel.notification,
        );
      }
    }
    for (final off in [
      defaults.copyWith(attendanceMonitoringEnabled: false),
      defaults.copyWith(backgroundCheckInAlertEnabled: false),
    ]) {
      expect(
        evaluateCheckInAlert(
          record: record(),
          nowMillis: local,
          settings: off,
          summary: prior,
        ).shouldAlert,
        isFalse,
      );
    }
  });

  test(
    'same COES signature and inclusive server-time thresholds as Android',
    () {
      expect(
        createWemustSignature({'nonce': 'orbit-test', 'lang': 'zh_MO'}),
        '044aa53367972ab6aae6aa5c88e836be',
      );
      for (final ms in [360000, 300001, 300000, 299000, 180000, 0, -1, null]) {
        final decision = evaluateCheckInAlert(
          record: record(remaining: ms),
          nowMillis: local,
        );
        expect(
          decision.shouldAlert,
          ms == null || ms > 0 && ms <= 300000,
          reason: '$ms',
        );
      }
      expect(
        evaluateCheckInAlert(
          record: record(remaining: 301000),
          nowMillis: local + 1000,
          recordReceivedAtMillis: local,
        ).shouldAlert,
        isTrue,
      );
      for (final sample in [
        record(open: false),
        record(status: 'SIGNED'),
        record(status: 'RESIGN'),
        record(id: '0'),
        record(remaining: 0),
      ]) {
        expect(
          evaluateCheckInAlert(
            record: sample,
            nowMillis: local,
            summary: prior,
          ).shouldAlert,
          isFalse,
        );
      }
      expect(
        evaluateCheckInAlert(
          record: record(),
          nowMillis: local,
          alertedIds: {'a'},
        ).shouldAlert,
        isFalse,
      );
    },
  );

  test(
    'prior IDs, completions, two unsigned entries, Zoom and teacher overrides count',
    () {
      final next = record(id: 'c', remaining: 600000);
      for (final summary in [
        prior,
        const WemustLessonAttendanceSummary(
          lessonId: 7,
          entries: [missed, missed],
        ),
        const WemustLessonAttendanceSummary(lessonId: 7, teacherResign: true),
        WemustLessonAttendanceSummary(
          lessonId: 7,
          zoomLoginTime: DateTime(2026),
        ),
      ]) {
        final decision = evaluateCheckInAlert(
          record: next,
          nowMillis: local,
          summary: summary,
        );
        expect(decision.shouldAlert, isTrue);
        expect(decision.isSubsequentRollCall, isTrue);
        expect(decision.rollNumber, 2);
      }
      expect(
        evaluateCheckInAlert(
          record: next,
          nowMillis: local,
          seenIds: ['a', 'b', 'c'],
        ).rollNumber,
        3,
      );
      expect(
        evaluateCheckInAlert(
          record: next,
          nowMillis: local,
          summary: const WemustLessonAttendanceSummary(
            lessonId: 7,
            entries: [done, done],
          ),
        ).rollNumber,
        3,
      );
    },
  );

  test(
    'merge overlapping and adjacent classes with half-open boundaries and no exams',
    () {
      final start = DateTime(2026, 12, 12, 10);
      DateTime at(int minute) => start.add(Duration(minutes: minute));
      CourseSession course(int from, int to) => CourseSession(
        id: '$from',
        classType: '',
        room: '',
        date: DateTime(2026, 12, 12),
        weekday: 6,
        courseName: 'class',
        courseCode: 'T',
        section: '',
        startAt: at(from),
        endAt: at(to),
        teachers: const [],
        faculty: '',
        semester: '2609',
      );
      final windows = attendanceWindows([
        course(60, 100),
        course(0, 60),
        course(35, 75),
        course(120, 140),
        course(100, 120).copyWith(kind: SessionKind.exam),
        course(-80, 0),
        course(100, 120).copyWith(deletedAt: start),
      ], now: start);
      expect(windows, hasLength(2));
      expect(windows.first.start, at(0));
      expect(windows.first.end, at(100));
      expect(windows.first.contains(at(0)), isTrue);
      expect(windows.first.contains(at(100)), isFalse);
      expect(windows.last.start, at(120));
    },
  );

  test(
    'Windows ledger survives recreation, cancels on completion and clears at logout',
    () async {
      final store = MemoryCheckInStorage();
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(StrongSessionService.windows, (
        call,
      ) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          StrongSessionService.windows,
          null,
        ),
      );
      final now = DateTime.fromMillisecondsSinceEpoch(local);
      final labels = lookupAppLocalizations(const Locale('en'));
      const settings = WemustSyncSettings(strongAlertSubsequentCheckIn: true);
      final window = AttendanceWindow(now, now.add(const Duration(hours: 1)));
      Future<void> sample(WemustSignRecord value, {bool quiet = false}) async {
        final bridge = WemustCheckInAlerts(
          storage: store,
          platform: TargetPlatform.windows,
        );
        await bridge.configure(
          owner: 'anonymous',
          token: null,
          settings: settings,
          windows: [window],
          labels: labels,
        );
        await bridge.observe(
          attendance: resolveWemustAttendance(nowMillis: local, record: value),
          now: now,
          window: window,
          examWindows: [
            if (quiet) const ExamQuietWindow(local, local + 300000),
          ],
          settings: settings,
          labels: labels,
        );
      }

      await sample(record(remaining: 360000));
      expect(calls, isEmpty);
      await sample(record(id: 'b', remaining: 600000));
      await sample(record(id: 'b', remaining: 400000));
      expect(calls.single.method, 'strongAttendanceShow');
      final data = jsonDecode(calls.single.arguments as String);
      expect(data['strong']['enabled'], isTrue);
      expect(data['acknowledgementMode'], 'openApp');
      expect(data['xml'], contains('Roll call #2'));
      await sample(record(id: 'b', status: 'RESIGN'));
      expect(calls.last.method, 'strongAttendanceCancel');
      await sample(record(id: 'c', remaining: 600000), quiet: true);
      expect(calls.last.arguments, contains('Roll call #3'));
      final quiet = jsonDecode(calls.last.arguments as String);
      expect(quiet['strong']['enabled'], isFalse);
      expect(quiet['acknowledgementMode'], isNull);
      await WemustCheckInAlerts(
        storage: store,
        platform: TargetPlatform.windows,
      ).clear(logout: true);
      expect(store.values, isEmpty);
      expect(calls.last.method, 'strongAttendanceCancel');
    },
  );
}
