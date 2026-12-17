enum MoodleHistoryStage { catalogue, calendar, completion, submission, saving }

typedef MoodleHistoryProgress = ({
  MoodleHistoryStage stage,
  int finished,
  int total,
});

enum MoodleHistorySource { assignments, calendar, webCalendar }

enum MoodleHistoryOutcome { complete, partial, failed }

/// The only data allowed into the stored and shareable history report.
enum MoodleCount {
  courses,
  assignments,
  noDate,
  future,
  cutoff,
  past,
  embeddedCompletions,
  completionRequests,
  completionResponses,
  completionMatches,
  completed,
  manualMatches,
  manuallyCompleted,
  submissionRequests,
  submissionResponses,
  submissionStatuses,
  submitted,
  drafts,
  added,
  updated,
  markedComplete,
}

class MoodleHistoryDiagnostics {
  MoodleHistoryDiagnostics({
    required this.at,
    required this.source,
    required this.outcome,
    required Map<MoodleCount, int> counts,
  }) : _counts = Map.unmodifiable(counts);

  final DateTime at;
  final MoodleHistorySource source;
  final MoodleHistoryOutcome outcome;
  final Map<MoodleCount, int> _counts;
  int operator [](MoodleCount counter) => _counts[counter] ?? 0;

  Map<String, dynamic> toJson() => {
    'at': at.toIso8601String(),
    'source': source.name,
    'outcome': outcome.name,
    for (final key in MoodleCount.values) key.name: this[key],
  };

  factory MoodleHistoryDiagnostics.fromJson(Map<String, dynamic> json) {
    final at = json['at'] is String ? DateTime.tryParse(json['at']) : null;
    final source = MoodleHistorySource.values
        .where((v) => v.name == json['source'])
        .firstOrNull;
    final outcome = MoodleHistoryOutcome.values
        .where((v) => v.name == json['outcome'])
        .firstOrNull;
    if (at == null || source == null || outcome == null) {
      throw const FormatException('Invalid Moodle history report.');
    }
    return MoodleHistoryDiagnostics(
      at: at,
      source: source,
      outcome: outcome,
      counts: {
        for (final key in MoodleCount.values)
          if (json[key.name] case final int n when n >= 0) key: n,
      },
    );
  }
}

/// One manual history sync. Reset the counts if authentication is retried.
class MoodleHistoryRun {
  MoodleHistoryRun({this.onProgress});
  final void Function(MoodleHistoryProgress)? onProgress;
  final _counts = <MoodleCount, int>{};
  var _source = MoodleHistorySource.assignments;

  void start(MoodleHistorySource source) {
    _source = source;
    _counts.clear();
    progress(MoodleHistoryStage.catalogue);
  }

  void count(MoodleCount key, [int n = 1]) =>
      _counts[key] = (_counts[key] ?? 0) + n;

  void progress(MoodleHistoryStage stage, [int finished = 0, int total = 0]) =>
      onProgress?.call((stage: stage, finished: finished, total: total));

  MoodleHistoryDiagnostics snapshot(
    DateTime at,
    MoodleHistoryOutcome outcome,
  ) => MoodleHistoryDiagnostics(
    at: at,
    source: _source,
    outcome: outcome,
    counts: _counts,
  );
}
