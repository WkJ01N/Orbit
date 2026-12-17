part of 'moodle_deadline_client.dart';

DateTime? _moodleDate(Object? value) {
  final seconds = _unixSeconds(value);
  return seconds == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
}

DateTime? _confirmedCompletion(Object? data, DateTime now) {
  if (data is! Map || !const {1, 2, 3}.contains(_positiveInt(data['state']))) {
    return null;
  }
  final date = _moodleDate(data['timecompleted']);
  return date == null || date.isAfter(now) ? now : date;
}

DateTime? _submittedAt(Object? submission, DateTime now) {
  if (submission is! Map || submission['status'] != 'submitted') return null;
  final date = _moodleDate(submission['timemodified']);
  return date == null || date.isAfter(now) ? now : date;
}

/// The action calendar omits submitted work. The assignment catalogue and
/// activity completion service are independent of dashboard visibility.
class _MoodleAssignments {
  _MoodleAssignments(this.call, this.now, this.report);

  final _MoodleFunction call;
  final DateTime now;
  final MoodleHistoryRun? report;
  final _completed = <String, DateTime>{};
  final _unavailable = <String>{};
  bool _partial = false;

  // Status is optional. A disabled service must not discard valid deadlines,
  // and a bad token must still reach the shared sign-in retry.
  Future<Map<String, dynamic>?> _optional(
    String name,
    Map<String, int> args, {
    MoodleCount? requestCount,
  }) async {
    if (_unavailable.contains(name)) return null;
    if (requestCount != null) report?.count(requestCount);
    try {
      final result = await call(name, args);
      if (result['warnings'] case final List warnings
          when warnings.isNotEmpty) {
        _partial = true;
      }
      return result;
    } on WemustClientException catch (error) {
      if (error.code == WemustAuthErrorCode.tokenExpired) rethrow;
      if (_unavailableFunctionCodes.contains(error.serverCode?.toLowerCase()) ||
          error.code == WemustAuthErrorCode.networkError) {
        _unavailable.add(name);
      }
      _partial = true;
      return null;
    }
  }

  // The legacy calendar returns the assignment instance id. The action
  // exporter calls its course module id "instance". Never use the latter
  // directly as assignid for submission lookups.
  Future<List<Map>> _calendar(String field, Set<int> ids) async {
    final rows = <Map>[];
    final values = ids.toList();
    for (var start = 0; start < values.length; start += 50) {
      final result = await _optional('core_calendar_get_calendar_events', {
        for (var i = start; i < min(start + 50, values.length); i++)
          'events[$field][${i - start}]': values[i],
        'options[siteevents]': 0,
        'options[userevents]': 0,
        'options[ignorehidden]': 1,
        if (field == 'courseids')
          'options[timeend]': now.millisecondsSinceEpoch ~/ 1000,
      });
      final events = result?['events'];
      if (events is! List) {
        _partial = true;
        continue;
      }
      rows.addAll(
        events.whereType<Map>().where(
          (e) =>
              e['modulename'] == 'assign' &&
              _assignmentDeadlineTypes.contains(e['eventtype']) &&
              _positiveInt(e['instance']) != null &&
              _positiveInt(e['id']) != null,
        ),
      );
    }
    return rows;
  }

  // The action calendar cannot expose assignments with only a hard close.
  // Never substitute the grading target or the opening date for a deadline.
  Map<int, MoodleDeadlineEvent> _catalogue(
    Map<String, dynamic> data, {
    MoodleDeadlineFetchResult? window,
    Map<(int, int), List<Map>> calendar = const {},
  }) {
    final courses = data['courses'];
    if (courses is! List) {
      if (window == null) throw _unexpectedResponse;
      _partial = true;
      return {};
    }
    report?.count(MoodleCount.courses, courses.length);
    final warnings = data['warnings'];
    if (warnings is List && warnings.isNotEmpty) _partial = true;
    final assignments = <int, MoodleDeadlineEvent>{};
    for (final course in courses) {
      if (course is! Map ||
          course['assignments'] is! List ||
          _positiveInt(course['id']) == null) {
        _partial = true;
        continue;
      }
      final courseId = _positiveInt(course['id'])!;
      for (final job in course['assignments'] as List) {
        report?.count(MoodleCount.assignments);
        if (job is! Map) {
          _partial = true;
          continue;
        }
        final id = _positiveInt(job['id']);
        final name = _text(job['name']);
        if (id == null ||
            name == null ||
            (job['course'] != null &&
                _positiveInt(job['course']) != courseId)) {
          _partial = true;
          continue;
        }
        final explicit = _moodleDate(job['duedate']);
        final cutoff = _moodleDate(job['cutoffdate']);
        final rows = calendar[(courseId, id)] ?? const <Map>[];
        // Reuse the calendar id (including local deletion markers). If the
        // catalogue lacks dates, only a matching assignment event can fill in.
        final row =
            rows
                .where(
                  (e) => _moodleDate(e['timestart']) == (explicit ?? cutoff),
                )
                .firstOrNull ??
            rows.where((e) => e['eventtype'] == 'due').firstOrNull ??
            rows.firstOrNull;
        final due = explicit ?? cutoff ?? _moodleDate(row?['timestart']);
        if (due == null) {
          report?.count(MoodleCount.noDate);
          continue;
        }
        if (window != null) {
          if (explicit != null ||
              due.isBefore(window.windowStart) ||
              due.isAfter(window.windowEnd)) {
            continue;
          }
        } else if (due.isAfter(now)) {
          report?.count(MoodleCount.future);
          continue;
        }
        if (explicit == null &&
            (cutoff != null || row?['eventtype'] != 'due')) {
          report?.count(MoodleCount.cutoff);
        }
        assignments[id] = MoodleDeadlineEvent(
          eventId: row == null
              ? 'assign:$id'
              : _positiveInt(row['id']).toString(),
          assignmentId: id,
          courseModuleId: _positiveInt(job['cmid']),
          title: _text(row?['name']) ?? name,
          courseName: _text(course['fullname']) ?? '',
          courseShortName: _text(course['shortname']) ?? '',
          courseId: courseId,
          dueAt: due,
          moduleName: 'assign',
          eventType: 'due',
          actionable: window != null && due.isAfter(now),
          hasActionStatus: false,
          completedAt:
              _confirmedCompletion(job['completiondata'], now) ??
              _submittedAt(job['submission'], now),
        );
      }
    }
    return assignments;
  }

  Future<MoodleDeadlineFetchResult> history() async {
    final data = await call('mod_assign_get_assignments', const {});
    final courses = data['courses'];
    if (courses is! List) throw _unexpectedResponse;
    report?.progress(MoodleHistoryStage.calendar);
    final courseIds = {
      for (final course in courses.whereType<Map>())
        if (course['assignments'] case final List jobs when jobs.isNotEmpty)
          ?_positiveInt(course['id']),
    };
    final calendar = <(int, int), List<Map>>{};
    for (final row in await _calendar('courseids', courseIds)) {
      final course = _positiveInt(row['courseid']);
      if (course == null || _moodleDate(row['timestart']) == null) continue;
      final key = (course, _positiveInt(row['instance'])!);
      (calendar[key] ??= []).add(row);
    }
    final assignments = _catalogue(data, calendar: calendar);
    final checked = await _check(assignments.values);
    final past = checked.values.where((e) => !e.dueAt.isAfter(now)).toList();
    report?.count(MoodleCount.future, checked.length - past.length);
    return MoodleDeadlineFetchResult(
      events: past,
      usedActionEventsApi: false,
      windowStart: DateTime.fromMillisecondsSinceEpoch(0),
      windowEnd: now,
      completions: _completed,
      partial: _partial,
    );
  }

  Future<MoodleDeadlineFetchResult> checkCalendar(
    MoodleDeadlineFetchResult calendar,
    Set<String> pending, {
    bool includeCutoffs = false,
  }) async {
    final present = {for (final e in calendar.events) e.eventId};
    final jobs = {
      for (final e in calendar.events)
        if (e.isAssignmentDeadline) e.eventId: e,
    };
    final toResolve = <int>{
      for (final id in {...jobs.keys, ...pending.difference(present)})
        ?_positiveInt(id),
    };
    for (final row in await _calendar('eventids', toResolve)) {
      final number = _positiveInt(row['id'])!;
      if (!toResolve.contains(number)) continue;
      final key = number.toString();
      final id = _positiveInt(row['instance']);
      final current = jobs[key];
      if (current != null) {
        if (current.courseId != null &&
            current.courseId != _positiveInt(row['courseid'])) {
          continue;
        }
        jobs[key] = current.withAssignment(id, current.dueAt);
      } else {
        // Only collect evidence for a pending local item. Never reimport
        // a disappeared event or rewrite its title from this lookup.
        final event = _parseEvent({
          ...Map<String, dynamic>.from(row),
          'instance': null,
          'assignmentid': id,
        }, now: now);
        if (event != null) jobs[key] = event;
      }
    }
    // A regular sync only checks statuses for cutoff-only work in its normal
    // time window. Don't let a disabled catalogue discard the calendar.
    final extra = <String>{};
    if (includeCutoffs) {
      final data = await _optional('mod_assign_get_assignments', const {});
      if (data != null) {
        final knownAssignments = {for (final e in jobs.values) ?e.assignmentId};
        final knownModules = {for (final e in jobs.values) ?e.courseModuleId};
        for (final e in _catalogue(data, window: calendar).values) {
          if (knownAssignments.contains(e.assignmentId) ||
              knownModules.contains(e.courseModuleId)) {
            continue;
          }
          jobs[e.eventId] = e;
          extra.add(e.eventId);
        }
      }
    }
    final checked = await _check(jobs.values);
    return MoodleDeadlineFetchResult(
      events: [
        for (final e in calendar.events) checked[e.eventId] ?? e,
        for (final id in extra) checked[id]!,
      ],
      windowStart: calendar.windowStart,
      windowEnd: calendar.windowEnd,
      usedActionEventsApi: calendar.usedActionEventsApi,
      hasCompleteActionEvents: calendar.hasCompleteActionEvents,
      completions: _completed,
      partial: calendar.partial || _partial,
    );
  }

  Future<Map<String, MoodleDeadlineEvent>> _check(
    Iterable<MoodleDeadlineEvent> jobs,
  ) async {
    final result = {for (final job in jobs) job.eventId: job};
    if (result.isEmpty) return result;
    report?.progress(MoodleHistoryStage.completion);
    final userId = _positiveInt(
      (await _optional('core_webservice_get_site_info', const {}))?['userid'],
    );
    final courses = {
      for (final e in jobs)
        if (e.courseId != null) e.courseId!,
    };
    if (userId == null) _partial = true;
    if (userId != null) {
      var finished = 0;
      final matched = <String>{};
      final manual = <String>{};
      report?.progress(MoodleHistoryStage.completion, 0, courses.length);
      for (final courseId in courses) {
        final response = await _optional(
          'core_completion_get_activities_completion_status',
          {'courseid': courseId, 'userid': userId},
          requestCount: MoodleCount.completionRequests,
        );
        report?.progress(
          MoodleHistoryStage.completion,
          ++finished,
          courses.length,
        );
        final statuses = response?['statuses'];
        if (statuses is! List) {
          _partial = true;
          continue;
        }
        report?.count(MoodleCount.completionResponses);
        for (final status in statuses.whereType<Map>()) {
          if (status['modname'] != 'assign') continue;
          final cmid = _positiveInt(status['cmid']);
          final instance = _positiveInt(status['instance']);
          for (final job in jobs) {
            if (job.courseId != courseId) continue;
            if (job.assignmentId != null &&
                instance != null &&
                instance != job.assignmentId) {
              continue;
            }
            if (job.courseModuleId != null &&
                cmid != null &&
                cmid != job.courseModuleId) {
              continue;
            }
            if (!(instance != null && instance == job.assignmentId ||
                cmid != null && cmid == job.courseModuleId)) {
              continue;
            }
            if (instance != null) {
              result[job.eventId] = job.withAssignment(instance, job.dueAt);
            }
            final done = _confirmedCompletion(status, now);
            if (done != null ||
                status['state'] == 0 ||
                status['state'] == '0') {
              matched.add(job.eventId);
              if (_positiveInt(status['tracking']) == 1) {
                manual.add(job.eventId);
              }
            }
            if (done != null) _completed[job.eventId] = done;
          }
        }
      }
      report?.count(MoodleCount.completionMatches, matched.length);
      report?.count(MoodleCount.completed, _completed.length);
      report?.count(MoodleCount.manualMatches, manual.length);
      report?.count(
        MoodleCount.manuallyCompleted,
        manual.where(_completed.containsKey).length,
      );
    }
    Future<void> checkSubmission(MoodleDeadlineEvent job) async {
      final id = job.assignmentId;
      if (id == null) {
        _partial = true;
        return;
      }
      final response = await _optional(
        'mod_assign_get_submission_status',
        {'assignid': id},
        requestCount: MoodleCount.submissionRequests,
      );
      final attempt = response?['lastattempt'];
      if (attempt is! Map) {
        _partial = true;
        return;
      }
      report?.count(MoodleCount.submissionResponses);
      final extension = _moodleDate(attempt['extensionduedate']);
      if (extension != null && extension.isAfter(job.dueAt)) {
        result[job.eventId] = job.withAssignment(id, extension);
      }
      final outstanding = attempt['submissiongroupmemberswhoneedtosubmit'];
      final teamAllowed =
          outstanding == null ||
          (outstanding is List &&
              (outstanding.isEmpty ||
                  userId != null &&
                      !outstanding.map(_positiveInt).contains(userId)));
      final done =
          _submittedAt(attempt['submission'], now) ??
          (teamAllowed ? _submittedAt(attempt['teamsubmission'], now) : null);
      final statuses = {
        for (final submission in [
          attempt['submission'],
          attempt['teamsubmission'],
        ])
          if (submission is Map && _text(submission['status']) != null)
            submission['status'],
      };
      if (statuses.isNotEmpty) report?.count(MoodleCount.submissionStatuses);
      if (done != null) {
        report?.count(MoodleCount.submitted);
        _completed[job.eventId] = done;
      } else if (statuses.contains('draft')) {
        report?.count(MoodleCount.drafts);
      }
    }

    // Keep at most three requests in flight, including on a large backfill.
    final queue = result.values
        .where(
          (job) =>
              !_completed.containsKey(job.eventId) && job.completedAt == null,
        )
        .toList();
    var finished = 0;
    if (queue.isNotEmpty) {
      report?.progress(MoodleHistoryStage.submission, 0, queue.length);
    }
    for (var i = 0; i < queue.length; i += 3) {
      await Future.wait(
        queue.skip(i).take(3).map((job) async {
          await checkSubmission(job);
          report?.progress(
            MoodleHistoryStage.submission,
            ++finished,
            queue.length,
          );
        }),
      );
    }
    return result;
  }
}
