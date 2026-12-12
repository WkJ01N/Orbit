import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/grid_models.dart';
import 'package:orbit/providers/app_providers.dart';
import 'package:orbit/providers/course_color_providers.dart';
import 'package:orbit/services/grid_builder.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CountingGridBuilder extends GridBuilder {
  final candidates = <int>[];

  @override
  WeekGrid buildWeekGrid({
    required DateTime weekStart,
    required List<CourseSession> sessions,
  }) {
    candidates.add(sessions.length);
    return super.buildWeekGrid(weekStart: weekStart, sessions: sessions);
  }
}

final _start = DateTime(2026, 12, 28);
CourseSession _session(int day, {String code = 'A', bool hidden = false}) {
  final date = DateTime(_start.year, _start.month, _start.day + day);
  return CourseSession(
    id: '$day-$code',
    classType: '',
    room: '',
    date: date,
    weekday: date.weekday,
    courseName: code,
    courseCode: code,
    section: '',
    startAt: date.add(const Duration(hours: 9)),
    endAt: date.add(const Duration(hours: 10)),
    teachers: const [],
    faculty: '',
    semester: '',
    archivedAt: hidden ? date : null,
    archiveHidden: hidden,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'a week miss reads seven days and a reversal reuses the grid until refresh',
    () async {
      final builder = _CountingGridBuilder();
      var samples = [
        _session(0, code: 'B'),
        _session(0, code: 'C', hidden: true),
        for (var i = 0; i < 1000; i++) _session(i),
      ];
      final container = ProviderContainer(
        overrides: [
          gridBuilderProvider.overrideWithValue(builder),
          sessionsProvider.overrideWith((ref) async => samples),
          deadlinesProvider.overrideWith((ref) async => []),
        ],
      );
      addTearDown(container.dispose);
      await container.read(sessionsProvider.future);
      await container.read(deadlinesProvider.future);
      WeekGrid select(int week) {
        container.read(selectedWeekStartProvider.notifier).state = _start.add(
          Duration(days: week * 7),
        );
        return container.read(weekGridProvider)!;
      }

      final first = select(0);
      expect(first.sessionsFor(1, '09:00').map((s) => s.courseCode), [
        'B',
        'A',
      ]);
      expect(first.sessionsFor(7, '09:00').single.id, '6-A');
      expect(select(1).sessionsFor(1, '09:00').single.id, '7-A');
      final back = select(0);
      expect(builder.candidates, [8, 7]);
      expect(back, same(first));
      select(2);
      select(3);
      expect(select(1).weekStart, DateTime(2027, 1, 4));
      expect(builder.candidates, [8, 7, 7, 7, 7]);
      await container
          .read(weekStartDayProvider.notifier)
          .setWeekStartDay(DateTime.sunday);
      final sunday = select(1);
      expect(sunday.weekStart, DateTime(2027, 1, 3));
      expect(sunday.sessionsFor(7, '09:00').single.id, '6-A');
      samples = [_session(7, code: 'changed')];
      await container.refresh(sessionsProvider.future);
      expect(
        container
            .read(weekGridProvider)!
            .sessionsFor(1, '09:00')
            .single
            .courseCode,
        'changed',
      );
    },
  );

  test(
    'unrelated theme and equivalent schedule changes keep resolved course ids stable',
    () async {
      var samples = List.generate(1000, _session);
      final container = ProviderContainer(
        overrides: [sessionsProvider.overrideWith((ref) async => samples)],
      );
      addTearDown(container.dispose);
      await container.read(sessionsProvider.future);
      await container
          .read(automaticCourseColorIdsProvider.notifier)
          .ensureSaved(samples);
      final before = container.read(resolvedAutomaticCourseColorIdsProvider);
      var notifications = 0;
      container.listen(
        resolvedAutomaticCourseColorIdsProvider,
        (_, _) => notifications++,
      );
      final multi = container.read(multicolorSettingsProvider);
      await container
          .read(multicolorSettingsProvider.notifier)
          .setValue(multi.copyWith(primary: Colors.pink));
      samples = samples.toList();
      await container.refresh(sessionsProvider.future);
      expect(
        container.read(resolvedAutomaticCourseColorIdsProvider),
        same(before),
      );
      expect(notifications, 0);
      samples = [...samples, _session(0, code: 'B')];
      await container.refresh(sessionsProvider.future);
      expect(
        container.read(resolvedAutomaticCourseColorIdsProvider).length,
        before.length + 1,
      );
      // A retired color is a real input change even without a course refresh.
      final old = before.values.single;
      await container
          .read(multicolorSettingsProvider.notifier)
          .setValue(
            multi.copyWith(
              enabled: true,
              palette: multi.palette.where((color) => color.id != old).toList(),
              retiredIds: {old},
            ),
          );
      final repaired = container.read(resolvedAutomaticCourseColorIdsProvider);
      expect(repaired.values, isNot(contains(old)));
      expect(repaired.values.toSet(), hasLength(2));
      expect(container.read(automaticCourseColorIdsProvider), same(repaired));
    },
  );
}
