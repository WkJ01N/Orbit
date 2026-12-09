import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/statistics.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/import_providers.dart';
import 'package:orbit/services/semester_service.dart';

final statisticsSnapshotProvider =
    NotifierProvider<
      StatisticsSnapshotNotifier,
      AsyncValue<StatisticsSnapshot>
    >(StatisticsSnapshotNotifier.new);

class StatisticsSnapshot {
  StatisticsSnapshot({
    required this.statistics,
    required this.semesters,
    required this.currentSemester,
    required String selection,
  }) {
    options = semesters.semesters;
    final canonical = semesters.canonicalId(selection);
    final mapped = options.where((term) => term.id == canonical).firstOrNull;
    this.selection =
        mapped?.id ??
        (canonical == 'all' || canonical == 'unknown' ? canonical : 'current');
    selectedSemester = this.selection == 'current' ? currentSemester : mapped;
    final chosen = this.selection == 'unknown' ? null : selectedSemester?.id;
    final scoped = this.selection == 'all'
        ? statistics
        : OrbitStatistics(
            records: [
              for (final record in statistics.records)
                if (_inScope(record, chosen, selectedSemester)) record,
            ],
          );
    firstUsedDate = statistics.firstUsedDate;
    totals = (
      activeDays: scoped.activeDays,
      attendedSessions: scoped.attendedSessions,
      classMinutes: scoped.classMinutes,
      completedDeadlines: scoped.completedDeadlines,
      completedExams: scoped.completedExams,
      learnedCourses: scoped.learnedCourses,
    );
  }

  final OrbitStatistics statistics;
  final SemesterService semesters;
  final SemesterInfo currentSemester;
  late final List<SemesterInfo> options;
  late final String selection;
  late final SemesterInfo? selectedSemester;
  late final String? firstUsedDate;
  late final ({
    int activeDays,
    int attendedSessions,
    int classMinutes,
    int completedDeadlines,
    int completedExams,
    List<({String name, String semester})> learnedCourses,
  })
  totals;

  static bool _inScope(
    Map<String, dynamic> record,
    String? semesterId,
    SemesterInfo? semester,
  ) {
    final kind = record['kind'];
    if (kind == 'profile') return true;
    if (kind == 'course' || kind == 'exam') {
      return record['semesterId'] == semesterId;
    }
    if (semester == null) return false;
    final timeKey = kind == 'day' ? 'date' : 'completedAt';
    final at = DateTime.tryParse('${record[timeKey]}')?.toLocal();
    return at != null && semester.contains(at);
  }
}

class StatisticsSnapshotNotifier
    extends Notifier<AsyncValue<StatisticsSnapshot>> {
  static const _selectionKey = 'statistics_semester_v1';

  Future<void>? _refreshing;
  Future<void> _selectionWrites = Future.value();
  String? _selection;
  bool _pending = false;
  bool _reconcile = false;
  bool _recordActivity = false;
  int _generation = 0;

  @override
  AsyncValue<StatisticsSnapshot> build() {
    final db = ref.watch(appDatabaseProvider);
    _refreshing = null;
    _pending = _reconcile = _recordActivity = false;
    final changes = db.syncChanges.listen((_) {
      unawaited(refresh(reconcile: true));
    });
    ref.onDispose(() {
      _generation++;
      unawaited(changes.cancel());
    });
    ref.listen(importConfigurationProvider, (previous, next) {
      if (next.hasValue &&
          !identical(
            previous?.valueOrNull?.semesters,
            next.valueOrNull?.semesters,
          )) {
        unawaited(refresh());
      }
    });
    unawaited(refresh(reconcile: true));
    return const AsyncLoading();
  }

  Future<void> refresh({bool reconcile = false, bool recordActivity = false}) {
    _pending = true;
    _reconcile |= reconcile || recordActivity;
    _recordActivity |= recordActivity;
    final generation = _generation;
    // Coalesce requests made during startup or the same database update.
    return _refreshing ??= Future.microtask(() => _drain(generation));
  }

  Future<void> _drain(int generation) async {
    try {
      while (_pending && generation == _generation) {
        final reconcile = _reconcile;
        final recordActivity = _recordActivity;
        _pending = _reconcile = _recordActivity = false;
        try {
          final db = ref.read(appDatabaseProvider);
          final now = ref.read(currentTimeClockProvider)();
          if (reconcile) {
            await db.refreshStatistics(
              now: now,
              recordActivity: recordActivity,
            );
          }
          if (generation != _generation) return;
          final config = await ref.read(importConfigurationProvider.future);
          if (generation != _generation) return;
          final records = await db.statisticsRecords();
          final sessions = await db.getAllSessions();
          final selection = _selection ?? await _loadSelection();
          if (generation != _generation) return;
          _selection ??= selection;
          final semesters = SemesterService(
            plans: config.semesters,
            records: records,
            sessions: sessions,
          );
          final currentSemester = semesters.current(now);
          final normalized = records
              .map((record) {
                if (record['kind'] != 'course' && record['kind'] != 'exam') {
                  return record;
                }
                final name = record['semester'] as String? ?? '';
                final semester = semesters.resolve(
                  name: name,
                  id: record['semesterId'] as String?,
                  at: SemesterService.recordDate(record),
                );
                final courseKey = record['courseKey'] as String?;
                final prefix = '$name|';
                return <String, dynamic>{
                  ...record,
                  'semesterId': semester?.id,
                  if (semester != null) 'semester': semester.name,
                  if (semester != null &&
                      courseKey != null &&
                      courseKey.startsWith(prefix))
                    'courseKey':
                        '${semester.id}|${courseKey.substring(prefix.length)}',
                };
              })
              .toList(growable: false);
          state = AsyncData(
            StatisticsSnapshot(
              statistics: OrbitStatistics(records: normalized),
              semesters: semesters,
              currentSemester: currentSemester,
              selection: _selection!,
            ),
          );
        } catch (error, stack) {
          if (generation != _generation) return;
          if (!state.hasValue) state = AsyncError(error, stack);
          debugPrint('Statistics refresh failed: $error');
        }
      }
    } finally {
      if (generation == _generation) _refreshing = null;
    }
  }

  Future<String> _loadSelection() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return preferences.getString(_selectionKey) ?? 'current';
    } catch (error) {
      debugPrint('Statistics preference could not be loaded: $error');
      return 'current';
    }
  }

  void selectSemester(String selection) {
    final snapshot = state.valueOrNull;
    if (snapshot == null || selection == snapshot.selection) return;
    _selection = selection;
    state = AsyncData(
      StatisticsSnapshot(
        statistics: snapshot.statistics,
        semesters: snapshot.semesters,
        currentSemester: snapshot.currentSemester,
        selection: selection,
      ),
    );
    _selectionWrites = _selectionWrites
        .then((_) async {
          final preferences = await SharedPreferences.getInstance();
          await preferences.setString(_selectionKey, selection);
        })
        .catchError((Object error) {
          debugPrint('Statistics preference could not be saved: $error');
        });
  }
}
