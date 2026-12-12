import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/core/theme/app_theme.dart';
import 'package:orbit/features/statistics/semester_management_page.dart';
import 'package:orbit/models/v162_text.dart';
import 'package:orbit/providers/statistics_providers.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/data/database/app_database.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbit/models/course_icon_catalog.dart';
import 'package:orbit/models/statistics.dart';
import 'package:orbit/models/statistics_text.dart';
import 'package:orbit/providers/app_providers.dart';

class StatisticsLifecycleHost extends ConsumerStatefulWidget {
  const StatisticsLifecycleHost({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<StatisticsLifecycleHost> createState() =>
      _StatisticsLifecycleHostState();
}

class _StatisticsLifecycleHostState
    extends ConsumerState<StatisticsLifecycleHost>
    with WidgetsBindingObserver {
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _recordActivity();
      }
    });
    _recordActivity();
  }

  void _recordActivity() => unawaited(
    ref.read(statisticsSnapshotProvider.notifier).refresh(recordActivity: true),
  );

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _recordActivity();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class StatisticsPage extends ConsumerStatefulWidget {
  const StatisticsPage({super.key});
  @override
  ConsumerState<StatisticsPage> createState() => _StatisticsPageState();
}

class _StatisticsPageState extends ConsumerState<StatisticsPage> {
  @override
  void initState() {
    super.initState();
    if (!ref.read(statisticsSnapshotProvider).isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_refresh());
      });
    }
  }

  Future<void> _refresh({bool reconcile = false}) => ref
      .read(statisticsSnapshotProvider.notifier)
      .refresh(reconcile: reconcile);

  @override
  Widget build(BuildContext context) {
    final t = StatisticsText.of(context);
    final v = V162Text.of(context);
    final locale = Localizations.localeOf(context);
    final snapshot = ref.watch(statisticsSnapshotProvider);
    return BackgroundScaffold(
      appBar: AppBar(
        title: PageModule(child: Text(t.title)),
        actions: [
          PageModule(
            child: IconButton(
              tooltip: v.manageSemesters,
              icon: const Icon(Icons.edit_calendar_outlined),
              onPressed: () async {
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const SemesterManagementPage(),
                  ),
                );
                if (mounted) await _refresh();
              },
            ),
          ),
        ],
      ),
      body: Builder(
        builder: (context) {
          final data = snapshot.valueOrNull;
          if (data == null && snapshot.hasError) {
            return Center(
              child: PageModule(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(t.loadFailed, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      style: AppTheme.tonalButtonStyle(context),
                      onPressed: () => _refresh(reconcile: true),
                      child: Text(t.retry),
                    ),
                  ],
                ),
              ),
            );
          }
          if (data == null) {
            return const Center(child: CircularProgressIndicator());
          }
          final s = data.totals;
          final learned = s.learnedCourses;
          Widget metric(String label, String value) => PageModule(
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label),
                    const SizedBox(height: 8),
                    Text(
                      value,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                  ],
                ),
              ),
            ),
          );
          return ListView(
            padding: const EdgeInsets.symmetric(vertical: 16),
            children: [
              PageModule(
                child: DropdownButtonFormField<String>(
                  key: ValueKey(data.selection),
                  initialValue: data.selection,
                  isExpanded: true,
                  isDense: false,
                  itemHeight: null,
                  decoration: InputDecoration(
                    labelText: v.semester,
                    prefixIcon: const Icon(Icons.calendar_month_outlined),
                    border: const OutlineInputBorder(),
                  ),
                  items: [
                    DropdownMenuItem(value: 'all', child: Text(v.allSemesters)),
                    DropdownMenuItem(
                      value: 'current',
                      child: Text(
                        localeParenthetical(
                          locale,
                          v.currentSemester,
                          data.currentSemester.name,
                        ),
                      ),
                    ),
                    for (final item in data.options)
                      DropdownMenuItem(value: item.id, child: Text(item.name)),
                    DropdownMenuItem(
                      value: 'unknown',
                      child: Text(v.unknownSemester),
                    ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    ref
                        .read(statisticsSnapshotProvider.notifier)
                        .selectSemester(value);
                  },
                ),
              ),
              const SizedBox(height: 12),
              metric(t.activeDays, '${s.activeDays}'),
              PageModule(
                child: Card(
                  child: ListTile(
                    title: Text(
                      localeParenthetical(locale, t.firstUsed, v.lifetime),
                    ),
                    subtitle: Text(data.firstUsedDate ?? '—'),
                    trailing: const Icon(Icons.edit_calendar_outlined),
                    onTap: () async {
                      final today = DateTime.now();
                      final initial =
                          DateTime.tryParse(data.firstUsedDate ?? '') ?? today;
                      final date = await showDatePicker(
                        context: context,
                        initialDate: initial.isAfter(today) ? today : initial,
                        firstDate: DateTime(1970),
                        lastDate: today,
                      );
                      if (date != null && mounted) {
                        await ref
                            .read(appDatabaseProvider)
                            .setFirstUsedDate(date);
                        if (mounted) await _refresh();
                      }
                    },
                  ),
                ),
              ),
              metric(t.sessions, '${s.attendedSessions}'),
              metric(t.duration, t.minutes(s.classMinutes)),
              metric(t.deadlines, '${s.completedDeadlines}'),
              metric(v.exams, '${s.completedExams}'),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: PageModule(
                  child: Text(
                    localeParenthetical(locale, t.learned, '${learned.length}'),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ),
              if (learned.isEmpty) PageModule(child: Text(t.noLearnedCourses)),
              for (final course in learned.take(5)) _LearnedCourseCard(course),
              if (learned.isNotEmpty)
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: PageModule(
                    child: TextButton.icon(
                      onPressed: () => Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => FinishedCoursesPage(
                            courses: learned,
                            scope: data.selection == 'all'
                                ? v.allSemesters
                                : data.selectedSemester?.name ??
                                      v.unknownSemester,
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.chevron_right),
                      label: Text(v.viewAll),
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              PageModule(child: Text(t.statisticsHint)),
            ],
          );
        },
      ),
    );
  }
}

class _LearnedCourseCard extends ConsumerWidget {
  const _LearnedCourseCard(this.course);

  final LearnedCourse course;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final iconId = ref.watch(
      courseIconOverridesProvider.select((icons) => icons[course.iconKey]),
    );
    return PageModule(
      child: Card(
        child: ListTile(
          leading: Icon(courseIconDataForId(iconId)),
          title: Text(course.name),
          subtitle: Text(course.semester),
        ),
      ),
    );
  }
}

class FinishedCoursesPage extends StatelessWidget {
  const FinishedCoursesPage({
    super.key,
    required this.courses,
    required this.scope,
  });
  final List<LearnedCourse> courses;
  final String scope;
  @override
  Widget build(BuildContext context) => BackgroundScaffold(
    appBar: AppBar(
      title: PageModule(child: Text(V162Text.of(context).allCourses)),
    ),
    body: ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 16),
      itemCount: courses.length + 1,
      itemBuilder: (_, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: PageModule(
              child: Text(
                localeParenthetical(
                  Localizations.localeOf(context),
                  scope,
                  '${courses.length}',
                ),
              ),
            ),
          );
        }
        return _LearnedCourseCard(courses[index - 1]);
      },
    ),
  );
}
