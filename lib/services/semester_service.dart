import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/services/term_code.dart';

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
      // Rebuild legacy inferred ranges that were saved from a calendar
      // bucket. Configured plans retain the user's exact boundaries.
      if (info.source == 'inferred' && termCodeRange(info.name) != null) {
        _codedTerm(info.id, info.name.trim(), null);
      } else {
        _merge(info);
      }
    }
    final references = [
      for (final s in sessions)
        if (s.deletedAt == null)
          (
            name: s.semester.trim().isEmpty
                ? wemustSourceTerm(s.sourceFile) ?? ''
                : s.semester,
            id: s.semesterId,
            date: s.startAt,
          ),
      for (final r in records)
        if ((r['kind'] == 'course' || r['kind'] == 'exam') &&
            r['withdrawn'] != true &&
            r['excluded'] != true)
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
          final term = resolve(
            name: reference.name,
            id: reference.id,
            at: reference.date,
          );
          final date = reference.date;
          if (term != null && date != null && (named || reference.id != null)) {
            _observe(term.id, date);
          }
        }
      }
    }
  }

  final _items = <String, SemesterInfo>{};
  final _aliases = <String, String>{};
  final _names = <String, String>{};
  final _spans = <String, ({DateTime first, DateTime last})>{};

  void _observe(String id, DateTime at) {
    final date = DateTime(at.year, at.month, at.day);
    final span = _spans[id];
    _spans[id] = (
      first: span == null || date.isBefore(span.first) ? date : span.first,
      last: span == null || date.isAfter(span.last) ? date : span.last,
    );
  }

  List<SemesterInfo> get semesters => _items.values.toList()
    ..sort((a, b) {
      final date = b.start.compareTo(a.start);
      return date != 0 ? date : a.id.compareTo(b.id);
    });
  static String normalize(String name) =>
      name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  static String namedId(String name, [DateTime? at]) {
    // A code already fixes the year. Use the same identity for preparatory
    // meetings and normal teaching, regardless of the import order.
    final anchor = termCodeRange(name)?.start ?? at;
    final suffix = anchor != null && !RegExp(r'20\d{2}').hasMatch(name)
        ? '|${calendar(anchor).id}'
        : '';
    final key = utf8.encode('${normalize(name)}$suffix');
    return 'named|${sha256.convert(key).toString().substring(0, 24)}';
  }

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
      final span = _spans.remove(alias.id);
      if (span != null) {
        _observe(primary.id, span.first);
        _observe(primary.id, span.last);
      }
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
        known.source == 'inferred' &&
        at != null &&
        !known.contains(at) &&
        termCodeRange(known.name) != null) {
      return _codedTerm(known.id, known.name, at);
    }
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
      final candidateId =
          known == null && id != null && !id.startsWith('calendar|')
          ? id
          : namedId(name, at);
      final named = _items[_names[normalizedName]];
      final coded = termCodeRange(normalizedName) != null;
      // Older IDs can be hashed using January's calendar. Alias them without
      // moving a configured plan's boundaries.
      if (named != null &&
          (at == null ||
              named.contains(at) ||
              (coded && named.source != 'inferred'))) {
        if (named.id != candidateId) _aliases[candidateId] = named.id;
        return named;
      }
      if (coded) return _codedTerm(canonicalId(candidateId), name.trim(), at);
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
    final day = DateTime(at.year, at.month, at.day);
    final preferred = preferredTermCodes(day);

    int rank(SemesterInfo term) {
      final index = preferred.indexOf(term.name);
      return index < 0 ? preferred.length : index;
    }

    final explicit =
        _items.values
            .where(
              (s) =>
                  (s.source != 'inferred' || !s.id.startsWith('calendar|')) &&
                  s.contains(at),
            )
            .toList()
          ..sort((a, b) {
            if (a.source == 'manual' && b.source != 'manual') return -1;
            if (b.source == 'manual' && a.source != 'manual') return 1;
            final inA = _observed(a, day);
            if (inA != _observed(b, day)) return inA ? -1 : 1;
            final natural = rank(a).compareTo(rank(b));
            if (natural != 0) return natural;
            final priority = _priority(b).compareTo(_priority(a));
            if (priority != 0) return priority;
            final date = b.start.compareTo(a.start);
            return date != 0 ? date : a.id.compareTo(b.id);
          });
    if (explicit.isNotEmpty) return explicit.first;
    final base = calendar(at);
    return _items[canonicalId(base.id)] ?? _merge(base);
  }

  bool _observed(SemesterInfo term, DateTime day) {
    final span = _spans[term.id];
    return span != null && !day.isBefore(span.first) && !day.isAfter(span.last);
  }

  SemesterInfo _codedTerm(String id, String name, DateTime? at) {
    final range = termCodeRange(name)!;
    final day = at == null ? null : DateTime(at.year, at.month, at.day);
    final start = range.start;
    final end = range.end;
    // Only actual early meetings can extend the start, by at most two
    // weeks. A delayed exam can extend the end without adding a full term.
    return _merge(
      SemesterInfo(
        id: id,
        name: name,
        start:
            day != null &&
                day.isBefore(start) &&
                !day.isBefore(DateTime(start.year, start.month, start.day - 14))
            ? day
            : start,
        end:
            day != null &&
                day.isAfter(end) &&
                !day.isAfter(DateTime(end.year, end.month, end.day + 28))
            ? day
            : end,
      ),
    );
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

  /// Use local meeting spans to decide overlaps (e.g. spring and summer in
  /// June), but only request a code the server offers to this account.
  String? currentCode(List<String> availableTerms, DateTime now) {
    final term = current(now);
    if (availableTerms.contains(term.name) &&
        termCodeRange(term.name) != null &&
        _observed(term, DateTime(now.year, now.month, now.day))) {
      return term.name;
    }
    return pickCurrentTermCode(availableTerms, now);
  }

  String? recordSemester(Map<String, dynamic> r) => resolve(
    name: r['semester'] as String? ?? '',
    id: r['semesterId'] as String?,
    at: recordDate(r),
  )?.id;
}
