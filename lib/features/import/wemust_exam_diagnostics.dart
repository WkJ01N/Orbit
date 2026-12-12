import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/wemust_sync.dart';
import 'package:orbit/services/term_code.dart';

String? wemustExamDiagnosticsText(
  AppLocalizations l,
  WemustSyncSummary? summary,
) {
  final info = summary?.examDiagnostics;
  if (summary == null ||
      info == null ||
      termCodeRange(summary.termCode) == null) {
    return null;
  }
  return [
    l.wemustExamRange(
      summary.termCode.trim(),
      info.windows,
      info.startDate,
      info.endDate,
    ),
    l.wemustExamSources(
      info.raw,
      info.courseRows?.toString() ?? l.wemustExamSourceUnavailable,
    ),
    l.wemustExamResults(
      info.mapped,
      info.filtered,
      info.invalid,
      info.detailFailures,
    ),
  ].join('\n\n');
}
