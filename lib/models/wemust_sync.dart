enum WemustAutoUpdateInterval {
  manualOnly(null),
  every6Hours(Duration(hours: 6)),
  every12Hours(Duration(hours: 12)),
  every24Hours(Duration(hours: 24));

  const WemustAutoUpdateInterval(this.duration);

  final Duration? duration;
}

class WemustSyncSummary {
  const WemustSyncSummary({
    required this.termCode,
    required this.added,
    required this.updated,
    required this.removed,
    required this.total,
    required this.syncedAt,
  });

  final String termCode;
  final int added;
  final int updated;
  final int removed;
  final int total;
  final DateTime syncedAt;

  bool get hasChanges => added > 0 || updated > 0 || removed > 0;

  Map<String, dynamic> toJson() => {
    'termCode': termCode,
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
      added: _nonNegativeInt(json['added']),
      updated: _nonNegativeInt(json['updated']),
      removed: _nonNegativeInt(json['removed']),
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
    this.wifiOnly = false,
    this.autoUpdatePausedReason,
    this.lastCheckedAt,
    this.lastUpdatedAt,
    this.lastSummary,
    this.studentName,
    this.studentNo,
  });

  static const storageKey = 'wemust_sync_settings_v1';
  static const _unchanged = Object();

  final String? selectedTerm;
  final List<String> availableTerms;
  final WemustAutoUpdateInterval autoUpdateInterval;
  final bool wifiOnly;
  final String? autoUpdatePausedReason;
  final DateTime? lastCheckedAt;
  final DateTime? lastUpdatedAt;
  final WemustSyncSummary? lastSummary;
  final String? studentName;
  final String? studentNo;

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
  }) => WemustSyncSettings(
    selectedTerm: _replaceNullable(selectedTerm, this.selectedTerm),
    availableTerms: availableTerms == null
        ? this.availableTerms
        : List.unmodifiable(availableTerms),
    autoUpdateInterval: autoUpdateInterval ?? this.autoUpdateInterval,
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
  );

  static T? _replaceNullable<T>(Object? value, T? current) =>
      identical(value, _unchanged) ? current : value as T?;

  /// Display identity is hydrated separately from the local secure store.
  Map<String, dynamic> toJson() => {
    'selectedTerm': selectedTerm,
    'availableTerms': availableTerms,
    'autoUpdateInterval': autoUpdateInterval.name,
    'wifiOnly': wifiOnly,
    'autoUpdatePausedReason': autoUpdatePausedReason,
    'lastCheckedAt': lastCheckedAt?.toIso8601String(),
    'lastUpdatedAt': lastUpdatedAt?.toIso8601String(),
    'lastSummary': lastSummary?.toJson(),
  };

  factory WemustSyncSettings.fromJson(Map<String, dynamic> json) {
    final terms = json['availableTerms'];
    final reason = _nonEmptyString(json['autoUpdatePausedReason']);
    return WemustSyncSettings(
      selectedTerm: _nonEmptyString(json['selectedTerm']),
      availableTerms: terms is List
          ? List.unmodifiable(
              terms.map(_nonEmptyString).whereType<String>().toSet(),
            )
          : const [],
      autoUpdateInterval: WemustAutoUpdateInterval.values.firstWhere(
        (interval) => interval.name == json['autoUpdateInterval'],
        orElse: () => WemustAutoUpdateInterval.every12Hours,
      ),
      wifiOnly: json['wifiOnly'] == true,
      autoUpdatePausedReason: switch (reason) {
        'invalid_credentials' ||
        'account_locked' ||
        'captcha_required' => reason,
        _ => null,
      },
      lastCheckedAt: _dateTime(json['lastCheckedAt']),
      lastUpdatedAt: _dateTime(json['lastUpdatedAt']),
      lastSummary: _summary(json['lastSummary']),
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

WemustSyncSummary? _summary(Object? value) {
  if (value is! Map<String, dynamic>) return null;
  try {
    return WemustSyncSummary.fromJson(value);
  } on FormatException {
    return null;
  }
}
