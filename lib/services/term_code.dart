final _termPattern = RegExp(r'^\d{4}$');

const kWemustSourcePrefix = 'wemust:';

String wemustSourceForTerm(String termCode) => '$kWemustSourcePrefix$termCode';

bool isWemustSource(String? sourceFile) =>
    sourceFile?.startsWith(kWemustSourcePrefix) ?? false;

String? wemustSourceTerm(String? sourceFile) {
  if (sourceFile == null || !isWemustSource(sourceFile)) return null;
  final code = sourceFile
      .substring(kWemustSourcePrefix.length)
      .split(':')
      .first
      .trim();
  return code.isEmpty ? null : code;
}

/// A WeMUST YYMM code denotes its starting month, even if a few meetings
/// precede it. These are semester boundaries, not network query buffers.
({DateTime start, DateTime end})? termCodeRange(String name) {
  final code = name.trim();
  if (!_termPattern.hasMatch(code)) return null;
  final year = 2000 + int.parse(code.substring(0, 2));
  final month = int.parse(code.substring(2));
  if (month < 1 || month > 12) return null;
  return (
    start: DateTime(year, month),
    end: switch (month) {
      <= 5 => DateTime(year, 7, 0),
      <= 7 => DateTime(year, 9, 0),
      _ => DateTime(year + 1, 2, 0),
    },
  );
}

List<String> preferredTermCodes(DateTime now) {
  String code(int year, String month) =>
      '${(year % 100).toString().padLeft(2, '0')}$month';
  return switch (now.month) {
    1 => [code(now.year - 1, '09')],
    <= 6 => [code(now.year, '02')],
    <= 8 => [code(now.year, '06'), code(now.year, '09')],
    _ => [code(now.year, '09')],
  };
}

String? pickCurrentTermCode(List<String> terms, DateTime now) {
  final codes = terms.map((term) => term.trim()).toSet();
  for (final code in preferredTermCodes(now)) {
    if (codes.contains(code)) return code;
  }
  // A stale list containing only past years is not a current term.
  final day = DateTime(now.year, now.month, now.day);
  final active = codes.where((code) {
    final range = termCodeRange(code);
    return range != null &&
        !day.isBefore(range.start) &&
        !day.isAfter(range.end);
  }).toList()..sort();
  return active.lastOrNull;
}
