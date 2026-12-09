import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/schedule_import.dart';

class SemesterInfo {
  const SemesterInfo({
    required this.id,
    required this.name,
    required this.start,
    required this.end,
    this.source = 'inferred',
  });
  final String id, name, source;
  final DateTime start, end;
  bool contains(DateTime at) {
    final day = DateTime(at.year, at.month, at.day);
    return !day.isBefore(start) && !day.isAfter(end);
  }

  factory SemesterInfo.fromPlan(SemesterPlan plan) => SemesterInfo(
    id: plan.id,
    name: plan.name,
    start: plan.rangeStart ?? plan.firstWeekMonday,
    end:
        plan.rangeEnd ??
        plan.firstWeekMonday.add(Duration(days: plan.totalWeeks * 7 - 1)),
    source: plan.source,
  );
}

/// Calendar defaults are only used when no explicit identity/configuration exists.
class SemesterService {
  SemesterService({
    List<SemesterPlan> plans = const [],
    List<Map<String, dynamic>> records = const [],
    List<CourseSession> sessions = const [],
  }) {
    final explicitPlans = {
      for (final plan in plans) plan.id: SemesterInfo.fromPlan(plan),
    };
    for (final info in explicitPlans.values) {
      _merge(info);
    }
    final references = [
      for (final s in sessions)
        (name: s.semester, id: s.semesterId, date: s.startAt),
      for (final r in records)
        if (r['kind'] == 'course' || r['kind'] == 'exam')
          (
            name: r['semester'] as String? ?? '',
            id: r['semesterId'] as String?,
            date: recordDate(r),
          ),
    ];
    // Make named terms and their aliases available before falling back to
    // dates for older records with no semester name.
    for (final named in [true, false]) {
      for (final reference in references) {
        if (reference.name.trim().isNotEmpty == named) {
          resolve(name: reference.name, id: reference.id, at: reference.date);
        }
      }
    }
  }

  final _items = <String, SemesterInfo>{};
  final _aliases = <String, String>{};
  final _names = <String, String>{};

  List<SemesterInfo> get semesters => _items.values.toList()
    ..sort((a, b) {
      final date = b.start.compareTo(a.start);
      return date != 0 ? date : a.id.compareTo(b.id);
    });
  static String normalize(String name) =>
      name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  static String namedId(String name, [DateTime? at]) =>
      'named|${sha256.convert(utf8.encode("${normalize(name)}${at != null && !RegExp(r'20\d{2}').hasMatch(name) ? '|${calendar(at).id}' : ''}")).toString().substring(0, 24)}';
  static SemesterInfo calendar(DateTime at) {
    final spring = at.month >= 2 && at.month < 8;
    final year = at.month == 1 ? at.year - 1 : at.year;
    return SemesterInfo(
      id: 'calendar|$year|${spring ? 'spring' : 'autumn'}',
      name: spring ? '${year - 1}—$year 学年春季学期' : '$year—${year + 1} 学年秋季学期',
      start: DateTime(year, spring ? 2 : 8),
      end: spring ? DateTime(year, 8, 0) : DateTime(year + 1, 2, 0),
    );
  }

  /// Resolves saved selections even after their term was merged into a plan.
  String canonicalId(String id) {
    var canonical = _aliases[id];
    while (canonical != null) {
      id = canonical;
      canonical = _aliases[id];
    }
    return id;
  }

  static int _priority(SemesterInfo info) => switch (info.source) {
    'manual' => 2,
    'inferred' => 0,
    _ => 1,
  };

  SemesterInfo _merge(SemesterInfo incoming) {
    final key = normalize(incoming.name);
    final existing = _items[_names[key]];
    if (existing == null) {
      if (key.isNotEmpty) _names[key] = incoming.id;
      return _items.putIfAbsent(incoming.id, () => incoming);
    }
    final priority = _priority(incoming).compareTo(_priority(existing));
    final incomingWins =
        priority > 0 ||
        (priority == 0 && incoming.id.compareTo(existing.id) < 0);
    final primary = incomingWins ? incoming : existing;
    final alias = incomingWins ? existing : incoming;
    if (alias.id != primary.id) {
      _items.remove(alias.id);
      _aliases[alias.id] = primary.id;
    }
    final start = alias.start.isBefore(primary.start)
        ? alias.start
        : primary.start;
    final end = alias.end.isAfter(primary.end) ? alias.end : primary.end;
    final merged = SemesterInfo(
      id: primary.id,
      name: primary.name,
      source: primary.source,
      start: start,
      end: end,
    );
    _names[key] = merged.id;
    return _items[merged.id] = merged;
  }

  SemesterInfo? resolve({String name = '', String? id, DateTime? at}) {
    final known = id == null ? null : _items[canonicalId(id)];
    if (known != null &&
        (id != known.id ||
            at == null ||
            known.source != 'inferred' ||
            !known.id.startsWith('calendar|'))) {
      return known;
    }
    final normalizedName = normalize(name);
    if (normalizedName.isNotEmpty) {
      // A calendar ID inferred without a name can be shared by unrelated
      // courses. Keep an explicit name from replacing that calendar ID.
      final candidateId = known == null && id != null ? id : namedId(name, at);
      final named = _items[_names[normalizedName]];
      if (named != null && (at == null || named.contains(at))) {
        if (named.id != candidateId) _aliases[candidateId] = named.id;
        return named;
      }
      final base = calendar(at ?? _yearFromName(name) ?? DateTime(1970, 2));
      return _merge(
        SemesterInfo(
          id: canonicalId(candidateId),
          name: name.trim(),
          start: base.start,
          end: base.end,
        ),
      );
    }
    if (at == null) return null;
    final explicit =
        _items.values
            .where(
              (s) =>
                  (s.source != 'inferred' || !s.id.startsWith('calendar|')) &&
                  s.contains(at),
            )
            .toList()
          ..sort((a, b) {
            final priority = _priority(b).compareTo(_priority(a));
            if (priority != 0) return priority;
            final date = b.start.compareTo(a.start);
            return date != 0 ? date : a.id.compareTo(b.id);
          });
    if (explicit.isNotEmpty) return explicit.first;
    final base = calendar(at);
    return _items[canonicalId(base.id)] ?? _merge(base);
  }

  static DateTime? _yearFromName(String name) {
    final match = RegExp(r'(20\d{2})').firstMatch(name);
    return match == null ? null : DateTime(int.parse(match[1]!), 8);
  }

  static DateTime? recordDate(Map<String, dynamic> record) {
    if (record['kind'] == 'ddl') {
      return DateTime.tryParse('${record['completedAt']}')?.toLocal();
    }
    final start = DateTime.tryParse('${record['startAt']}')?.toLocal();
    if (start != null) return start;
    final end = DateTime.tryParse('${record['endAt']}')?.toLocal();
    return end?.subtract(Duration(minutes: record['minutes'] as int? ?? 0));
  }

  SemesterInfo current(DateTime now) => resolve(at: now)!;
  String? recordSemester(Map<String, dynamic> r) => resolve(
    name: r['semester'] as String? ?? '',
    id: r['semesterId'] as String?,
    at: recordDate(r),
  )?.id;
}
