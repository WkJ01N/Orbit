import 'package:orbit/models/moodle_history.dart';

enum WemustAutoUpdateInterval {
  manualOnly(null),
  every6Hours(Duration(hours: 6)),
  every12Hours(Duration(hours: 12)),
  every24Hours(Duration(hours: 24));

  const WemustAutoUpdateInterval(this.duration);

  final Duration? duration;
}

/// Local diagnostics only. Never persist response bodies, IDs or messages.
class WemustExamDiagnostics {
  const WemustExamDiagnostics({
    required this.start,
    required this.end,
    required this.windows,
    required this.raw,
    required this.courseRows,
    required this.mapped,
    required this.filtered,
    required this.invalid,
    required this.detailFailures,
  });

  final DateTime start, end;
  final int windows, raw, mapped, filtered, invalid, detailFailures;
  final int? courseRows;

  String get startDate => start.toIso8601String().split('T').first;
  String get endDate => end.toIso8601String().split('T').first;

  Map<String, dynamic> toJson() => {
    'start': startDate,
    'end': endDate,
    'windows': windows,
    'raw': raw,
    'courseRows': courseRows,
    'mapped': mapped,
    'filtered': filtered,
    'invalid': invalid,
    'detailFailures': detailFailures,
  };

  factory WemustExamDiagnostics.fromJson(Map<String, dynamic> json) {
    final start = _dateTime(json['start']);
    final end = _dateTime(json['end']);
    if (start == null || end == null || end.isBefore(start)) {
      throw const FormatException('Invalid WeMUST exam date range.');
    }
    return WemustExamDiagnostics(
      start: start,
      end: end,
      windows: _nonNegativeInt(json['windows']),
      raw: _nonNegativeInt(json['raw']),
      courseRows: json['courseRows'] == null
          ? null
          : _nonNegativeInt(json['courseRows']),
      mapped: _nonNegativeInt(json['mapped']),
      filtered: _nonNegativeInt(json['filtered']),
      invalid: _nonNegativeInt(json['invalid']),
      detailFailures: _nonNegativeInt(json['detailFailures']),
    );
  }
}

class WemustSyncSummary {
  const WemustSyncSummary({
    required this.termCode,
    required this.added,
    required this.updated,
    required this.removed,
    required this.total,
    required this.syncedAt,
    this.examDiagnostics,
  });

  final String termCode;
  final WemustExamDiagnostics? examDiagnostics;
  final int added;
  final int updated;
  final int removed;
  final int total;
  final DateTime syncedAt;

  bool get hasChanges => added > 0 || updated > 0 || removed > 0;

  Map<String, dynamic> toJson() => {
    'termCode': termCode,
    if (examDiagnostics != null) 'examDiagnostics': examDiagnostics!.toJson(),
    'added': added,
    'updated': updated,
    'removed': removed,
    'total': total,
    'syncedAt': syncedAt.toIso8601String(),
  };

  factory WemustSyncSummary.fromJson(Map<String, dynamic> json) {
    final termCode = _nonEmptyString(json['termCode']);
    final syncedAt = _dateTime(json['syncedAt']);
    if (termCode == null || syncedAt == null) {
      throw const FormatException('Invalid WeMUST sync summary.');
    }
    return WemustSyncSummary(
      termCode: termCode,
      examDiagnostics: _summary(
        json['examDiagnostics'],
        WemustExamDiagnostics.fromJson,
      ),
      added: _nonNegativeInt(json['added']),
      updated: _nonNegativeInt(json['updated']),
      removed: _nonNegativeInt(json['removed']),
      total: _nonNegativeInt(json['total']),
      syncedAt: syncedAt,
    );
  }
}

class MoodleSyncSummary {
  const MoodleSyncSummary({
    this.isHistory = false,
    this.partial = false,
    required this.added,
    required this.updated,
    required this.completed,
    required this.total,
    required this.syncedAt,
  });

  final int added;
  final int updated;
  final int completed;
  final bool isHistory;
  final bool partial;
  final int total;
  final DateTime syncedAt;

  bool get hasChanges => added > 0 || updated > 0 || completed > 0;

  Map<String, dynamic> toJson() => {
    'added': added,
    'updated': updated,
    'completed': completed,
    if (isHistory) 'isHistory': true,
    if (partial) 'partial': true,
    'total': total,
    'syncedAt': syncedAt.toIso8601String(),
  };

  factory MoodleSyncSummary.fromJson(Map<String, dynamic> json) {
    final syncedAt = _dateTime(json['syncedAt']);
    if (syncedAt == null) {
      throw const FormatException('Invalid Moodle sync summary.');
    }
    return MoodleSyncSummary(
      isHistory: json['isHistory'] == true,
      partial: json['partial'] == true,
      added: _nonNegativeInt(json['added']),
      updated: _nonNegativeInt(json['updated']),
      completed: _nonNegativeInt(json['completed']),
      total: _nonNegativeInt(json['total']),
      syncedAt: syncedAt,
    );
  }
}

class WemustSyncSettings {
  const WemustSyncSettings({
    this.selectedTerm,
    this.availableTerms = const [],
    this.autoUpdateInterval = WemustAutoUpdateInterval.every12Hours,
    WemustAutoUpdateInterval lastAutoUpdateInterval =
        WemustAutoUpdateInterval.every12Hours,
    this.wifiOnly = false,
    this.autoUpdatePausedReason,
    this.lastCheckedAt,
    this.lastUpdatedAt,
    this.lastSummary,
    this.studentName,
    this.studentNo,
    this.hideStudentIdentity = false,
    this.moodleSyncEnabled = true,
    this.attendanceMonitoringEnabled = true,
    this.backgroundCheckInAlertEnabled = true,
    this.strongAlertFirstCheckIn = false,
    this.strongAlertSubsequentCheckIn = false,
    this.shiftMidnightDeadlines = true,
    this.moodleLastCheckedAt,
    this.moodleLastUpdatedAt,
    this.moodleLastSummary,
    this.moodleHistoryDiagnostics,
    this.moodleKnownActionableIds = const [],
    this.moodleKnownCompletedIds = const [],
    this.recentNewMoodleDeadlineIds = const [],
  }) : lastAutoUpdateInterval =
           autoUpdateInterval != WemustAutoUpdateInterval.manualOnly
           ? autoUpdateInterval
           : lastAutoUpdateInterval == WemustAutoUpdateInterval.manualOnly
           ? WemustAutoUpdateInterval.every12Hours
           : lastAutoUpdateInterval;

  static const storageKey = 'wemust_sync_settings_v1';
  static const _unchanged = Object();

  final String? selectedTerm;
  final List<String> availableTerms;
  final WemustAutoUpdateInterval autoUpdateInterval;

  /// The active period, or the period to restore when automatic updates resume.
  final WemustAutoUpdateInterval lastAutoUpdateInterval;
  final bool wifiOnly;
  final String? autoUpdatePausedReason;
  final DateTime? lastCheckedAt;
  final DateTime? lastUpdatedAt;
  final WemustSyncSummary? lastSummary;
  final String? studentName;
  final String? studentNo;
  final bool hideStudentIdentity;
  final bool moodleSyncEnabled;
  final bool attendanceMonitoringEnabled;
  final bool backgroundCheckInAlertEnabled;
  final bool strongAlertFirstCheckIn;
  final bool strongAlertSubsequentCheckIn;

  bool get checkInAlertsEnabled =>
      attendanceMonitoringEnabled && backgroundCheckInAlertEnabled;
  final bool shiftMidnightDeadlines;
  final DateTime? moodleLastCheckedAt;
  final DateTime? moodleLastUpdatedAt;
  final MoodleSyncSummary? moodleLastSummary;
  final MoodleHistoryDiagnostics? moodleHistoryDiagnostics;
  final List<String> moodleKnownActionableIds;
  final List<String> moodleKnownCompletedIds;
  final List<String> recentNewMoodleDeadlineIds;

  WemustSyncSettings copyWith({
    Object? selectedTerm = _unchanged,
    List<String>? availableTerms,
    WemustAutoUpdateInterval? autoUpdateInterval,
    bool? wifiOnly,
    Object? autoUpdatePausedReason = _unchanged,
    Object? lastCheckedAt = _unchanged,
    Object? lastUpdatedAt = _unchanged,
    Object? lastSummary = _unchanged,
    Object? studentName = _unchanged,
    Object? studentNo = _unchanged,
    bool? hideStudentIdentity,
    bool? moodleSyncEnabled,
    bool? attendanceMonitoringEnabled,
    bool? backgroundCheckInAlertEnabled,
    bool? strongAlertFirstCheckIn,
    bool? strongAlertSubsequentCheckIn,
    bool? shiftMidnightDeadlines,
    Object? moodleLastCheckedAt = _unchanged,
    Object? moodleLastUpdatedAt = _unchanged,
    Object? moodleLastSummary = _unchanged,
    Object? moodleHistoryDiagnostics = _unchanged,
    List<String>? moodleKnownActionableIds,
    List<String>? moodleKnownCompletedIds,
    List<String>? recentNewMoodleDeadlineIds,
  }) => WemustSyncSettings(
    selectedTerm: _replaceNullable(selectedTerm, this.selectedTerm),
    availableTerms: availableTerms == null
        ? this.availableTerms
        : List.unmodifiable(availableTerms),
    autoUpdateInterval: autoUpdateInterval ?? this.autoUpdateInterval,
    lastAutoUpdateInterval: lastAutoUpdateInterval,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    autoUpdatePausedReason: _replaceNullable(
      autoUpdatePausedReason,
      this.autoUpdatePausedReason,
    ),
    lastCheckedAt: _replaceNullable(lastCheckedAt, this.lastCheckedAt),
    lastUpdatedAt: _replaceNullable(lastUpdatedAt, this.lastUpdatedAt),
    lastSummary: _replaceNullable(lastSummary, this.lastSummary),
    studentName: _replaceNullable(studentName, this.studentName),
    studentNo: _replaceNullable(studentNo, this.studentNo),
    hideStudentIdentity: hideStudentIdentity ?? this.hideStudentIdentity,
    moodleSyncEnabled: moodleSyncEnabled ?? this.moodleSyncEnabled,
    attendanceMonitoringEnabled:
        attendanceMonitoringEnabled ?? this.attendanceMonitoringEnabled,
    backgroundCheckInAlertEnabled:
        backgroundCheckInAlertEnabled ?? this.backgroundCheckInAlertEnabled,
    strongAlertFirstCheckIn:
        strongAlertFirstCheckIn ?? this.strongAlertFirstCheckIn,
    strongAlertSubsequentCheckIn:
        strongAlertSubsequentCheckIn ?? this.strongAlertSubsequentCheckIn,
    shiftMidnightDeadlines:
        shiftMidnightDeadlines ?? this.shiftMidnightDeadlines,
    moodleLastCheckedAt: _replaceNullable(
      moodleLastCheckedAt,
      this.moodleLastCheckedAt,
    ),
    moodleLastUpdatedAt: _replaceNullable(
      moodleLastUpdatedAt,
      this.moodleLastUpdatedAt,
    ),
    moodleLastSummary: _replaceNullable(
      moodleLastSummary,
      this.moodleLastSummary,
    ),
    moodleHistoryDiagnostics: _replaceNullable(
      moodleHistoryDiagnostics,
      this.moodleHistoryDiagnostics,
    ),
    moodleKnownActionableIds: moodleKnownActionableIds == null
        ? this.moodleKnownActionableIds
        : List.unmodifiable(moodleKnownActionableIds),
    moodleKnownCompletedIds: moodleKnownCompletedIds == null
        ? this.moodleKnownCompletedIds
        : List.unmodifiable(moodleKnownCompletedIds),
    recentNewMoodleDeadlineIds: recentNewMoodleDeadlineIds == null
        ? this.recentNewMoodleDeadlineIds
        : List.unmodifiable(recentNewMoodleDeadlineIds),
  );

  static T? _replaceNullable<T>(Object? value, T? current) =>
      identical(value, _unchanged) ? current : value as T?;

  /// Display identity is hydrated separately from the local secure store.
  Map<String, dynamic> toJson() => {
    'selectedTerm': selectedTerm,
    'availableTerms': availableTerms,
    'autoUpdateInterval': autoUpdateInterval.name,
    if (autoUpdateInterval == WemustAutoUpdateInterval.manualOnly)
      'lastAutoUpdateInterval': lastAutoUpdateInterval.name,
    'wifiOnly': wifiOnly,
    'autoUpdatePausedReason': autoUpdatePausedReason,
    'lastCheckedAt': lastCheckedAt?.toIso8601String(),
    'lastUpdatedAt': lastUpdatedAt?.toIso8601String(),
    'lastSummary': lastSummary?.toJson(),
    'hideStudentIdentity': hideStudentIdentity,
    'moodleSyncEnabled': moodleSyncEnabled,
    'attendanceMonitoringEnabled': attendanceMonitoringEnabled,
    'backgroundCheckInAlertEnabled': backgroundCheckInAlertEnabled,
    'strongAlertFirstCheckIn': strongAlertFirstCheckIn,
    'strongAlertSubsequentCheckIn': strongAlertSubsequentCheckIn,
    'shiftMidnightDeadlines': shiftMidnightDeadlines,
    'moodleLastCheckedAt': moodleLastCheckedAt?.toIso8601String(),
    'moodleLastUpdatedAt': moodleLastUpdatedAt?.toIso8601String(),
    'moodleLastSummary': moodleLastSummary?.toJson(),
    if (moodleHistoryDiagnostics != null)
      'moodleHistoryDiagnostics': moodleHistoryDiagnostics!.toJson(),
    'moodleKnownActionableIds': moodleKnownActionableIds,
    'moodleKnownCompletedIds': moodleKnownCompletedIds,
    'recentNewMoodleDeadlineIds': recentNewMoodleDeadlineIds,
  };

  factory WemustSyncSettings.fromJson(Map<String, dynamic> json) {
    final terms = json['availableTerms'];
    final reason = _nonEmptyString(json['autoUpdatePausedReason']);
    WemustAutoUpdateInterval interval(Object? name) =>
        WemustAutoUpdateInterval.values.firstWhere(
          (value) => value.name == name,
          orElse: () => WemustAutoUpdateInterval.every12Hours,
        );
    List<String> ids(Object? values) => values is List
        ? List.unmodifiable(
            values.map(_nonEmptyString).whereType<String>().toSet(),
          )
        : const [];
    return WemustSyncSettings(
      selectedTerm: _nonEmptyString(json['selectedTerm']),
      availableTerms: terms is List
          ? List.unmodifiable(
              terms.map(_nonEmptyString).whereType<String>().toSet(),
            )
          : const [],
      autoUpdateInterval: interval(json['autoUpdateInterval']),
      lastAutoUpdateInterval: interval(json['lastAutoUpdateInterval']),
      wifiOnly: json['wifiOnly'] == true,
      autoUpdatePausedReason: switch (reason) {
        'invalid_credentials' ||
        'account_locked' ||
        'captcha_required' => reason,
        _ => null,
      },
      lastCheckedAt: _dateTime(json['lastCheckedAt']),
      lastUpdatedAt: _dateTime(json['lastUpdatedAt']),
      lastSummary: _summary(json['lastSummary'], WemustSyncSummary.fromJson),
      hideStudentIdentity: json['hideStudentIdentity'] == true,
      moodleSyncEnabled: json['moodleSyncEnabled'] != false,
      attendanceMonitoringEnabled: json['attendanceMonitoringEnabled'] != false,
      backgroundCheckInAlertEnabled:
          json['backgroundCheckInAlertEnabled'] != false,
      strongAlertFirstCheckIn: json['strongAlertFirstCheckIn'] == true,
      strongAlertSubsequentCheckIn:
          json['strongAlertSubsequentCheckIn'] == true,
      shiftMidnightDeadlines: json['shiftMidnightDeadlines'] != false,
      moodleLastCheckedAt: _dateTime(json['moodleLastCheckedAt']),
      moodleLastUpdatedAt: _dateTime(json['moodleLastUpdatedAt']),
      moodleLastSummary: _summary(
        json['moodleLastSummary'],
        MoodleSyncSummary.fromJson,
      ),
      moodleHistoryDiagnostics: _summary(
        json['moodleHistoryDiagnostics'],
        MoodleHistoryDiagnostics.fromJson,
      ),
      moodleKnownActionableIds: ids(json['moodleKnownActionableIds']),
      moodleKnownCompletedIds: ids(json['moodleKnownCompletedIds']),
      recentNewMoodleDeadlineIds: ids(json['recentNewMoodleDeadlineIds']),
    );
  }
}

String? _nonEmptyString(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty ? null : text;
}

DateTime? _dateTime(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;

int _nonNegativeInt(Object? value) => value is int && value > 0 ? value : 0;

T? _summary<T>(Object? value, T Function(Map<String, dynamic>) parse) {
  if (value is! Map<String, dynamic>) return null;
  try {
    return parse(value);
  } on FormatException {
    return null;
  }
}
