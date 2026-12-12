import 'package:flutter/widgets.dart';
import 'package:orbit/core/l10n/error_messages.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/schedule_import.dart';

String importFieldLabel(AppLocalizations l, ImportField field) =>
    switch (field) {
      ImportField.courseName => l.importFieldCourseName,
      ImportField.courseCode => l.importFieldCourseCode,
      ImportField.section => l.importFieldSection,
      ImportField.room => l.importFieldRoom,
      ImportField.teachers => l.importFieldTeachers,
      ImportField.faculty => l.importFieldFaculty,
      ImportField.classType => l.importFieldClassType,
      ImportField.semester => l.importFieldSemester,
      ImportField.date => l.importFieldDate,
      ImportField.weekday => l.importFieldWeekday,
      ImportField.weeks => l.importFieldWeeks,
      ImportField.periods => l.importFieldPeriods,
      ImportField.startTime => l.importFieldStartTime,
      ImportField.endTime => l.importFieldEndTime,
    };
String importErrorMessage(AppLocalizations l, Object error) {
  final code = error is FormatException ? error.message : '$error';
  return switch (code) {
    'ambiguous' => l.importErrorAmbiguous,
    'templateInvalid' => l.importErrorTemplateInvalid,
    'templateVersion' => l.importErrorTemplateVersion,
    'captureGroup' => l.importErrorCaptureGroup,
    'missingName' => l.importErrorMissingName,
    'semesterInvalid' => l.importErrorSemesterInvalid,
    'periodInvalid' => l.importErrorPeriodInvalid,
    'invalidTime' => l.importErrorInvalidTime,
    'invalidDate' => l.importErrorInvalidDate,
    'invalidWeekday' => l.importErrorInvalidWeekday,
    'weekdayMismatch' => l.importErrorWeekdayMismatch,
    'invalidWeeks' => l.importErrorInvalidWeeks,
    'weeksRequired' => l.importErrorWeeksRequired,
    'contextRequired' => l.importErrorContextRequired,
    'unknownPeriod' => l.importErrorUnknownPeriod,
    'horizontalMerge' => l.importErrorHorizontalMerge,
    'zeroLength' => l.importErrorZeroLength,
    'noMatch' => l.importErrorNoMatch,
    'unmatchedText' => l.importErrorUnmatchedText,
    'idConflict' => l.importErrorIdConflict,
    'noSessions' => l.importErrorNoSessions,
    'noSheet' => l.importErrorNoSheet,
    'unsupportedFile' => l.importErrorUnsupportedFile,
    'encodingFailed' => l.importErrorEncodingFailed,
    'timeout' => l.importErrorTimeout,
    'cancelled' => l.importErrorCancelled,
    'workerFailed' => l.importErrorWorkerFailed,
    'emptySheet' => l.xlsxErrorEmptySheet,
    _ => l.importParseFailed(
      error is String ? l.errorInvalidData : l.errorDetail(error),
    ),
  };
}

String templateLabel(AppLocalizations l, ScheduleImportTemplate t) => t.builtIn
    ? switch (t.layout) {
        ImportLayout.legacy => l.importLegacyLayout,
        ImportLayout.list => l.importListLayout,
        ImportLayout.grid => l.importGridLayout,
      }
    : t.name;

String recognitionEvidenceLabel(
  AppLocalizations l,
  RecognitionEvidence evidence,
) {
  final label = switch (evidence.code) {
    'headers' => l.importEvidenceHeaders,
    'values' => l.importEvidenceValues,
    'grid' => l.importEvidenceGrid,
    'custom' => l.importEvidenceCustom,
    'parse' => l.importEvidenceParse,
    _ => evidence.code,
  };
  return evidence.detail.isEmpty ? label : '$label ${evidence.detail}';
}

String importDiagnosticText(AppLocalizations l, ImportDiagnostic diagnostic) {
  final location = diagnostic.location;
  return [
    if (location.isNotEmpty) location,
    importErrorMessage(l, diagnostic.code),
    if (diagnostic.detail.isNotEmpty) diagnostic.detail,
  ].join('\n');
}

AppLocalizations importL10n(BuildContext context) =>
    AppLocalizations.of(context)!;
