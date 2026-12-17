import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
  ];

  /// No description provided for @moodleFetchingAssignments.
  ///
  /// In en, this message translates to:
  /// **'Loading assignments…'**
  String get moodleFetchingAssignments;

  /// No description provided for @moodleReadingCalendar.
  ///
  /// In en, this message translates to:
  /// **'Reading calendar…'**
  String get moodleReadingCalendar;

  /// No description provided for @moodleCheckingCompletion.
  ///
  /// In en, this message translates to:
  /// **'Checking course completion records'**
  String get moodleCheckingCompletion;

  /// No description provided for @moodleCheckingSubmissions.
  ///
  /// In en, this message translates to:
  /// **'Checking submissions'**
  String get moodleCheckingSubmissions;

  /// No description provided for @moodleSavingAssignments.
  ///
  /// In en, this message translates to:
  /// **'Saving assignments…'**
  String get moodleSavingAssignments;

  /// No description provided for @archiveDeadlineSearch.
  ///
  /// In en, this message translates to:
  /// **'Search by title, course or code'**
  String get archiveDeadlineSearch;

  /// No description provided for @archiveCompletedDdls.
  ///
  /// In en, this message translates to:
  /// **'Archive all completed deadlines'**
  String get archiveCompletedDdls;

  /// No description provided for @archivedDdls.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 deadline archived} other{{count} deadlines archived}}'**
  String archivedDdls(int count);

  /// No description provided for @moodleHistory.
  ///
  /// In en, this message translates to:
  /// **'Sync past assignments'**
  String get moodleHistory;

  /// No description provided for @moodleHistorySummary.
  ///
  /// In en, this message translates to:
  /// **'Past assignments — {added} added, {updated} updated, {completed} marked complete.'**
  String moodleHistorySummary(int added, int updated, int completed);

  /// No description provided for @moodleHistoryPartial.
  ///
  /// In en, this message translates to:
  /// **'Moodle returned incomplete assignment or completion data. Unconfirmed statuses were left unchanged.'**
  String get moodleHistoryPartial;

  /// No description provided for @noticePullDistance.
  ///
  /// In en, this message translates to:
  /// **'Pull distance for notices'**
  String get noticePullDistance;

  /// No description provided for @noticeNewHint.
  ///
  /// In en, this message translates to:
  /// **'New notices'**
  String get noticeNewHint;

  /// No description provided for @campusNotices.
  ///
  /// In en, this message translates to:
  /// **'Campus notices'**
  String get campusNotices;

  /// No description provided for @noticeAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get noticeAll;

  /// No description provided for @noticeImportant.
  ///
  /// In en, this message translates to:
  /// **'Important'**
  String get noticeImportant;

  /// No description provided for @noticeLatest.
  ///
  /// In en, this message translates to:
  /// **'Latest notices'**
  String get noticeLatest;

  /// No description provided for @noticeDefenses.
  ///
  /// In en, this message translates to:
  /// **'Defenses'**
  String get noticeDefenses;

  /// No description provided for @noticeNews.
  ///
  /// In en, this message translates to:
  /// **'University news'**
  String get noticeNews;

  /// No description provided for @noticeActivities.
  ///
  /// In en, this message translates to:
  /// **'Events'**
  String get noticeActivities;

  /// No description provided for @noticeOffCampus.
  ///
  /// In en, this message translates to:
  /// **'Off campus'**
  String get noticeOffCampus;

  /// No description provided for @noticePull.
  ///
  /// In en, this message translates to:
  /// **'Pull further for campus notices'**
  String get noticePull;

  /// No description provided for @noticeRelease.
  ///
  /// In en, this message translates to:
  /// **'Release for campus notices'**
  String get noticeRelease;

  /// No description provided for @noticeSearch.
  ///
  /// In en, this message translates to:
  /// **'Search loaded notices'**
  String get noticeSearch;

  /// No description provided for @noticeEmpty.
  ///
  /// In en, this message translates to:
  /// **'No notices yet'**
  String get noticeEmpty;

  /// No description provided for @noticeNoMatches.
  ///
  /// In en, this message translates to:
  /// **'No matching notices'**
  String get noticeNoMatches;

  /// No description provided for @noticeMore.
  ///
  /// In en, this message translates to:
  /// **'Load more'**
  String get noticeMore;

  /// No description provided for @noticeFailed.
  ///
  /// In en, this message translates to:
  /// **'Some notices couldn’t be updated'**
  String get noticeFailed;

  /// No description provided for @noticeSignIn.
  ///
  /// In en, this message translates to:
  /// **'Sign in to WeMUST in Import timetable first'**
  String get noticeSignIn;

  /// No description provided for @noticeOriginal.
  ///
  /// In en, this message translates to:
  /// **'View original and attachments'**
  String get noticeOriginal;

  /// No description provided for @noticeOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t open the original notice'**
  String get noticeOpenFailed;

  /// No description provided for @noticeExpires.
  ///
  /// In en, this message translates to:
  /// **'Valid until {date}'**
  String noticeExpires(String date);

  /// No description provided for @noticeAlerts.
  ///
  /// In en, this message translates to:
  /// **'Campus notice alerts'**
  String get noticeAlerts;

  /// No description provided for @noticeAsk.
  ///
  /// In en, this message translates to:
  /// **'Get system notifications for new campus notices?'**
  String get noticeAsk;

  /// No description provided for @noticeTiming.
  ///
  /// In en, this message translates to:
  /// **'Orbit checks when you open or return to the app and every 30 minutes while in use.'**
  String get noticeTiming;

  /// No description provided for @noticeAllow.
  ///
  /// In en, this message translates to:
  /// **'Enable'**
  String get noticeAllow;

  /// No description provided for @noticeDecline.
  ///
  /// In en, this message translates to:
  /// **'Not now'**
  String get noticeDecline;

  /// No description provided for @noticeSystem.
  ///
  /// In en, this message translates to:
  /// **'System notifications'**
  String get noticeSystem;

  /// No description provided for @noticePermission.
  ///
  /// In en, this message translates to:
  /// **'Allow notifications in system settings'**
  String get noticePermission;

  /// No description provided for @noticeChannels.
  ///
  /// In en, this message translates to:
  /// **'Notify me about'**
  String get noticeChannels;

  /// No description provided for @noticeDepartments.
  ///
  /// In en, this message translates to:
  /// **'Publishing departments'**
  String get noticeDepartments;

  /// No description provided for @noticeKeywords.
  ///
  /// In en, this message translates to:
  /// **'Keywords'**
  String get noticeKeywords;

  /// No description provided for @noticeFilterHint.
  ///
  /// In en, this message translates to:
  /// **'Separate entries with commas. Leave blank for all. Both Chinese scripts match.'**
  String get noticeFilterHint;

  /// No description provided for @noticeNew.
  ///
  /// In en, this message translates to:
  /// **'New campus notices ({count})'**
  String noticeNew(int count);

  /// No description provided for @noticeUnread.
  ///
  /// In en, this message translates to:
  /// **'Unread'**
  String get noticeUnread;

  /// No description provided for @noticeSaveError.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t save notice preferences'**
  String get noticeSaveError;

  /// No description provided for @noticeMarkRead.
  ///
  /// In en, this message translates to:
  /// **'Mark all as read'**
  String get noticeMarkRead;

  /// No description provided for @importAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto detect'**
  String get importAuto;

  /// No description provided for @importTemplates.
  ///
  /// In en, this message translates to:
  /// **'Recognition templates'**
  String get importTemplates;

  /// No description provided for @importPlans.
  ///
  /// In en, this message translates to:
  /// **'Semester & period times'**
  String get importPlans;

  /// No description provided for @importListLayout.
  ///
  /// In en, this message translates to:
  /// **'Course list'**
  String get importListLayout;

  /// No description provided for @importGridLayout.
  ///
  /// In en, this message translates to:
  /// **'Weekly grid'**
  String get importGridLayout;

  /// No description provided for @importLegacyLayout.
  ///
  /// In en, this message translates to:
  /// **'Orbit 13-column format'**
  String get importLegacyLayout;

  /// No description provided for @importTemplateName.
  ///
  /// In en, this message translates to:
  /// **'Template name'**
  String get importTemplateName;

  /// No description provided for @importBuiltIn.
  ///
  /// In en, this message translates to:
  /// **'Built-in (copy to edit)'**
  String get importBuiltIn;

  /// No description provided for @importCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get importCopy;

  /// No description provided for @importShareTemplate.
  ///
  /// In en, this message translates to:
  /// **'Export template JSON'**
  String get importShareTemplate;

  /// No description provided for @importLoadTemplate.
  ///
  /// In en, this message translates to:
  /// **'Import template JSON'**
  String get importLoadTemplate;

  /// No description provided for @importLayoutStep.
  ///
  /// In en, this message translates to:
  /// **'Layout & region'**
  String get importLayoutStep;

  /// No description provided for @importFieldsStep.
  ///
  /// In en, this message translates to:
  /// **'Field mapping'**
  String get importFieldsStep;

  /// No description provided for @importTestStep.
  ///
  /// In en, this message translates to:
  /// **'Test & preview'**
  String get importTestStep;

  /// No description provided for @importAdvanced.
  ///
  /// In en, this message translates to:
  /// **'Advanced settings'**
  String get importAdvanced;

  /// No description provided for @importTapCellHint.
  ///
  /// In en, this message translates to:
  /// **'Choose a marker, then tap the corresponding cell in the table.'**
  String get importTapCellHint;

  /// No description provided for @importTapColumnHint.
  ///
  /// In en, this message translates to:
  /// **'Choose a field, then tap a sample cell to map its column or course text.'**
  String get importTapColumnHint;

  /// No description provided for @importVisualExtraction.
  ///
  /// In en, this message translates to:
  /// **'Visual extraction'**
  String get importVisualExtraction;

  /// No description provided for @importExtractIdentity.
  ///
  /// In en, this message translates to:
  /// **'Use the original value'**
  String get importExtractIdentity;

  /// No description provided for @importExtractFirstLine.
  ///
  /// In en, this message translates to:
  /// **'First non-empty line'**
  String get importExtractFirstLine;

  /// No description provided for @importExtractLine.
  ///
  /// In en, this message translates to:
  /// **'Specified line number'**
  String get importExtractLine;

  /// No description provided for @importExtractAfterLabel.
  ///
  /// In en, this message translates to:
  /// **'Value after a label'**
  String get importExtractAfterLabel;

  /// No description provided for @importExtractBeforeDelimiter.
  ///
  /// In en, this message translates to:
  /// **'Text before a delimiter'**
  String get importExtractBeforeDelimiter;

  /// No description provided for @importExtractAfterDelimiter.
  ///
  /// In en, this message translates to:
  /// **'Text after a delimiter'**
  String get importExtractAfterDelimiter;

  /// No description provided for @importExtractLabel.
  ///
  /// In en, this message translates to:
  /// **'Labels'**
  String get importExtractLabel;

  /// No description provided for @importExtractLabelHelp.
  ///
  /// In en, this message translates to:
  /// **'Separate alternatives with |, for example Teacher|Instructor'**
  String get importExtractLabelHelp;

  /// No description provided for @importExtractDelimiter.
  ///
  /// In en, this message translates to:
  /// **'Delimiter'**
  String get importExtractDelimiter;

  /// No description provided for @importBlockModeSingle.
  ///
  /// In en, this message translates to:
  /// **'One course per cell'**
  String get importBlockModeSingle;

  /// No description provided for @importBlockModeBlankLines.
  ///
  /// In en, this message translates to:
  /// **'Separate courses with blank lines'**
  String get importBlockModeBlankLines;

  /// No description provided for @importBlockModeRegex.
  ///
  /// In en, this message translates to:
  /// **'Advanced regular expression'**
  String get importBlockModeRegex;

  /// No description provided for @importEvidenceHeaders.
  ///
  /// In en, this message translates to:
  /// **'Header fields'**
  String get importEvidenceHeaders;

  /// No description provided for @importEvidenceValues.
  ///
  /// In en, this message translates to:
  /// **'Row values'**
  String get importEvidenceValues;

  /// No description provided for @importEvidenceGrid.
  ///
  /// In en, this message translates to:
  /// **'Grid structure'**
  String get importEvidenceGrid;

  /// No description provided for @importEvidenceCustom.
  ///
  /// In en, this message translates to:
  /// **'Saved template'**
  String get importEvidenceCustom;

  /// No description provided for @importEvidenceParse.
  ///
  /// In en, this message translates to:
  /// **'Preview result'**
  String get importEvidenceParse;

  /// No description provided for @importHeaderRow.
  ///
  /// In en, this message translates to:
  /// **'Header row (1-based)'**
  String get importHeaderRow;

  /// No description provided for @importFirstRow.
  ///
  /// In en, this message translates to:
  /// **'First course row'**
  String get importFirstRow;

  /// No description provided for @importLastRow.
  ///
  /// In en, this message translates to:
  /// **'Last course row (blank = end)'**
  String get importLastRow;

  /// No description provided for @importFirstColumn.
  ///
  /// In en, this message translates to:
  /// **'First course column (1-based)'**
  String get importFirstColumn;

  /// No description provided for @importLastColumn.
  ///
  /// In en, this message translates to:
  /// **'Last course column'**
  String get importLastColumn;

  /// No description provided for @importWeekdayColumns.
  ///
  /// In en, this message translates to:
  /// **'Column:weekday, e.g. 2:1,3:2'**
  String get importWeekdayColumns;

  /// No description provided for @importPeriodRows.
  ///
  /// In en, this message translates to:
  /// **'Row:periods, e.g. 2:1-2;3:3-4'**
  String get importPeriodRows;

  /// No description provided for @importColumnSource.
  ///
  /// In en, this message translates to:
  /// **'Column'**
  String get importColumnSource;

  /// No description provided for @importTextSource.
  ///
  /// In en, this message translates to:
  /// **'Course text'**
  String get importTextSource;

  /// No description provided for @importFixedSource.
  ///
  /// In en, this message translates to:
  /// **'Fixed value'**
  String get importFixedSource;

  /// No description provided for @importWeekdaySource.
  ///
  /// In en, this message translates to:
  /// **'Grid weekday'**
  String get importWeekdaySource;

  /// No description provided for @importPeriodsSource.
  ///
  /// In en, this message translates to:
  /// **'Grid periods'**
  String get importPeriodsSource;

  /// No description provided for @importColumnNumber.
  ///
  /// In en, this message translates to:
  /// **'Column number (1-based)'**
  String get importColumnNumber;

  /// No description provided for @importFixedValue.
  ///
  /// In en, this message translates to:
  /// **'Fixed value'**
  String get importFixedValue;

  /// No description provided for @importPattern.
  ///
  /// In en, this message translates to:
  /// **'Regular expression (blank = original)'**
  String get importPattern;

  /// No description provided for @importCaptureGroup.
  ///
  /// In en, this message translates to:
  /// **'Capture group number or name'**
  String get importCaptureGroup;

  /// No description provided for @importCaseSensitive.
  ///
  /// In en, this message translates to:
  /// **'Case sensitive'**
  String get importCaseSensitive;

  /// No description provided for @importMultiLine.
  ///
  /// In en, this message translates to:
  /// **'Multiline anchors'**
  String get importMultiLine;

  /// No description provided for @importDotAll.
  ///
  /// In en, this message translates to:
  /// **'Dot matches newline'**
  String get importDotAll;

  /// No description provided for @importUnicode.
  ///
  /// In en, this message translates to:
  /// **'Unicode mode'**
  String get importUnicode;

  /// No description provided for @importBlockPattern.
  ///
  /// In en, this message translates to:
  /// **'Course block separator / match regex'**
  String get importBlockPattern;

  /// No description provided for @importRepeatBlocks.
  ///
  /// In en, this message translates to:
  /// **'Repeated course block matching'**
  String get importRepeatBlocks;

  /// No description provided for @importTestText.
  ///
  /// In en, this message translates to:
  /// **'Sample course text'**
  String get importTestText;

  /// No description provided for @importRunTest.
  ///
  /// In en, this message translates to:
  /// **'Run test'**
  String get importRunTest;

  /// No description provided for @importOriginal.
  ///
  /// In en, this message translates to:
  /// **'Original text'**
  String get importOriginal;

  /// No description provided for @importMatches.
  ///
  /// In en, this message translates to:
  /// **'Matches & capture groups'**
  String get importMatches;

  /// No description provided for @importExtracted.
  ///
  /// In en, this message translates to:
  /// **'Extracted fields'**
  String get importExtracted;

  /// No description provided for @importSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get importSave;

  /// No description provided for @importNext.
  ///
  /// In en, this message translates to:
  /// **'Next'**
  String get importNext;

  /// No description provided for @importBack.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get importBack;

  /// No description provided for @importSemesterName.
  ///
  /// In en, this message translates to:
  /// **'Semester name'**
  String get importSemesterName;

  /// No description provided for @importFirstMonday.
  ///
  /// In en, this message translates to:
  /// **'First week Monday (YYYY-MM-DD)'**
  String get importFirstMonday;

  /// No description provided for @importTotalWeeks.
  ///
  /// In en, this message translates to:
  /// **'Total weeks (1–30)'**
  String get importTotalWeeks;

  /// No description provided for @importSemesterWeekCount.
  ///
  /// In en, this message translates to:
  /// **'{weeks, plural, =1{1 week} other{{weeks} weeks}}'**
  String importSemesterWeekCount(int weeks);

  /// No description provided for @importPeriodPlanName.
  ///
  /// In en, this message translates to:
  /// **'Period time plan name'**
  String get importPeriodPlanName;

  /// No description provided for @importPeriodTimeInput.
  ///
  /// In en, this message translates to:
  /// **'Period,start,end — one per line; e.g. 1,08:00,08:45'**
  String get importPeriodTimeInput;

  /// No description provided for @importDefaultWeeks.
  ///
  /// In en, this message translates to:
  /// **'Weeks when absent from file (e.g. 1-18)'**
  String get importDefaultWeeks;

  /// No description provided for @importConfirmContext.
  ///
  /// In en, this message translates to:
  /// **'Confirm semester, weeks and period times for this import'**
  String get importConfirmContext;

  /// No description provided for @importTemporaryContext.
  ///
  /// In en, this message translates to:
  /// **'Temporary changes apply only to this import. Save plans separately.'**
  String get importTemporaryContext;

  /// No description provided for @importEncoding.
  ///
  /// In en, this message translates to:
  /// **'CSV encoding'**
  String get importEncoding;

  /// No description provided for @importDelimiter.
  ///
  /// In en, this message translates to:
  /// **'CSV delimiter'**
  String get importDelimiter;

  /// No description provided for @importComma.
  ///
  /// In en, this message translates to:
  /// **'Comma'**
  String get importComma;

  /// No description provided for @importSemicolon.
  ///
  /// In en, this message translates to:
  /// **'Semicolon'**
  String get importSemicolon;

  /// No description provided for @importTab.
  ///
  /// In en, this message translates to:
  /// **'Tab'**
  String get importTab;

  /// No description provided for @importPreview.
  ///
  /// In en, this message translates to:
  /// **'Parse & preview'**
  String get importPreview;

  /// No description provided for @importSkipErrors.
  ///
  /// In en, this message translates to:
  /// **'Explicitly skip failed courses'**
  String get importSkipErrors;

  /// No description provided for @importSkipDescription.
  ///
  /// In en, this message translates to:
  /// **'Failed courses will not be imported. Review each error first.'**
  String get importSkipDescription;

  /// No description provided for @importCancelTask.
  ///
  /// In en, this message translates to:
  /// **'Cancel parsing'**
  String get importCancelTask;

  /// No description provided for @importSelectSheet.
  ///
  /// In en, this message translates to:
  /// **'Select worksheets to import'**
  String get importSelectSheet;

  /// No description provided for @importRawTable.
  ///
  /// In en, this message translates to:
  /// **'Original table — tap a cell to select coordinates'**
  String get importRawTable;

  /// No description provided for @importNoSelection.
  ///
  /// In en, this message translates to:
  /// **'No worksheet selected'**
  String get importNoSelection;

  /// No description provided for @importNone.
  ///
  /// In en, this message translates to:
  /// **'None'**
  String get importNone;

  /// No description provided for @importValid.
  ///
  /// In en, this message translates to:
  /// **'Valid'**
  String get importValid;

  /// No description provided for @importDuplicates.
  ///
  /// In en, this message translates to:
  /// **'Duplicates'**
  String get importDuplicates;

  /// No description provided for @importErrors.
  ///
  /// In en, this message translates to:
  /// **'Errors'**
  String get importErrors;

  /// No description provided for @importDeleteConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete this saved template or plan?'**
  String get importDeleteConfirm;

  /// No description provided for @importHelp.
  ///
  /// In en, this message translates to:
  /// **'Lists need course name, date (or weekday and weeks), and start/end times (or periods). Grids use weekday columns and period rows. Separate multiple courses by a blank line, or configure block rules. Weekly schedules need a confirmed semester and period time plan.'**
  String get importHelp;

  /// No description provided for @importFieldCourseName.
  ///
  /// In en, this message translates to:
  /// **'Course name'**
  String get importFieldCourseName;

  /// No description provided for @importFieldCourseCode.
  ///
  /// In en, this message translates to:
  /// **'Course code'**
  String get importFieldCourseCode;

  /// No description provided for @importFieldSection.
  ///
  /// In en, this message translates to:
  /// **'Section'**
  String get importFieldSection;

  /// No description provided for @importFieldRoom.
  ///
  /// In en, this message translates to:
  /// **'Room'**
  String get importFieldRoom;

  /// No description provided for @importFieldTeachers.
  ///
  /// In en, this message translates to:
  /// **'Teachers'**
  String get importFieldTeachers;

  /// No description provided for @importFieldFaculty.
  ///
  /// In en, this message translates to:
  /// **'Faculty'**
  String get importFieldFaculty;

  /// No description provided for @importFieldClassType.
  ///
  /// In en, this message translates to:
  /// **'Class type'**
  String get importFieldClassType;

  /// No description provided for @importFieldSemester.
  ///
  /// In en, this message translates to:
  /// **'Semester'**
  String get importFieldSemester;

  /// No description provided for @importFieldDate.
  ///
  /// In en, this message translates to:
  /// **'Date'**
  String get importFieldDate;

  /// No description provided for @importFieldWeekday.
  ///
  /// In en, this message translates to:
  /// **'Weekday'**
  String get importFieldWeekday;

  /// No description provided for @importFieldWeeks.
  ///
  /// In en, this message translates to:
  /// **'Weeks'**
  String get importFieldWeeks;

  /// No description provided for @importFieldPeriods.
  ///
  /// In en, this message translates to:
  /// **'Periods'**
  String get importFieldPeriods;

  /// No description provided for @importFieldStartTime.
  ///
  /// In en, this message translates to:
  /// **'Start time'**
  String get importFieldStartTime;

  /// No description provided for @importFieldEndTime.
  ///
  /// In en, this message translates to:
  /// **'End time'**
  String get importFieldEndTime;

  /// No description provided for @importErrorAmbiguous.
  ///
  /// In en, this message translates to:
  /// **'Multiple templates match; select one explicitly.'**
  String get importErrorAmbiguous;

  /// No description provided for @importErrorTemplateInvalid.
  ///
  /// In en, this message translates to:
  /// **'Invalid template or region configuration.'**
  String get importErrorTemplateInvalid;

  /// No description provided for @importErrorTemplateVersion.
  ///
  /// In en, this message translates to:
  /// **'Unsupported template version.'**
  String get importErrorTemplateVersion;

  /// No description provided for @importErrorCaptureGroup.
  ///
  /// In en, this message translates to:
  /// **'Capture group number or name is invalid.'**
  String get importErrorCaptureGroup;

  /// No description provided for @importErrorMissingName.
  ///
  /// In en, this message translates to:
  /// **'Course name is required.'**
  String get importErrorMissingName;

  /// No description provided for @importErrorSemesterInvalid.
  ///
  /// In en, this message translates to:
  /// **'Check semester name, Monday date and total weeks.'**
  String get importErrorSemesterInvalid;

  /// No description provided for @importErrorPeriodInvalid.
  ///
  /// In en, this message translates to:
  /// **'Invalid period numbers or period time plan.'**
  String get importErrorPeriodInvalid;

  /// No description provided for @importErrorInvalidTime.
  ///
  /// In en, this message translates to:
  /// **'Invalid time; end must be later than start.'**
  String get importErrorInvalidTime;

  /// No description provided for @importErrorInvalidDate.
  ///
  /// In en, this message translates to:
  /// **'Invalid calendar date.'**
  String get importErrorInvalidDate;

  /// No description provided for @importErrorInvalidWeekday.
  ///
  /// In en, this message translates to:
  /// **'Weekday must be Monday through Sunday.'**
  String get importErrorInvalidWeekday;

  /// No description provided for @importErrorWeekdayMismatch.
  ///
  /// In en, this message translates to:
  /// **'Weekday does not match the calendar date.'**
  String get importErrorWeekdayMismatch;

  /// No description provided for @importErrorInvalidWeeks.
  ///
  /// In en, this message translates to:
  /// **'Invalid weeks or weeks outside the semester.'**
  String get importErrorInvalidWeeks;

  /// No description provided for @importErrorWeeksRequired.
  ///
  /// In en, this message translates to:
  /// **'Confirm applicable weeks when missing from the file.'**
  String get importErrorWeeksRequired;

  /// No description provided for @importErrorContextRequired.
  ///
  /// In en, this message translates to:
  /// **'Confirm the semester and required period time plan.'**
  String get importErrorContextRequired;

  /// No description provided for @importErrorUnknownPeriod.
  ///
  /// In en, this message translates to:
  /// **'No time mapping for one or more periods.'**
  String get importErrorUnknownPeriod;

  /// No description provided for @importErrorHorizontalMerge.
  ///
  /// In en, this message translates to:
  /// **'Course merged across weekday columns is unsupported.'**
  String get importErrorHorizontalMerge;

  /// No description provided for @importErrorZeroLength.
  ///
  /// In en, this message translates to:
  /// **'Course block rules must not match empty text.'**
  String get importErrorZeroLength;

  /// No description provided for @importErrorNoMatch.
  ///
  /// In en, this message translates to:
  /// **'No matching course block found.'**
  String get importErrorNoMatch;

  /// No description provided for @importErrorUnmatchedText.
  ///
  /// In en, this message translates to:
  /// **'Course block rule leaves unmatched text; refine the rule.'**
  String get importErrorUnmatchedText;

  /// No description provided for @importErrorIdConflict.
  ///
  /// In en, this message translates to:
  /// **'Same class ID has different content; resolve or explicitly skip.'**
  String get importErrorIdConflict;

  /// No description provided for @importErrorNoSessions.
  ///
  /// In en, this message translates to:
  /// **'No valid courses found.'**
  String get importErrorNoSessions;

  /// No description provided for @importErrorNoSheet.
  ///
  /// In en, this message translates to:
  /// **'No worksheet found.'**
  String get importErrorNoSheet;

  /// No description provided for @importErrorUnsupportedFile.
  ///
  /// In en, this message translates to:
  /// **'Only XLSX and CSV files are supported.'**
  String get importErrorUnsupportedFile;

  /// No description provided for @importErrorEncodingFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not decode CSV; choose an encoding or convert the file.'**
  String get importErrorEncodingFailed;

  /// No description provided for @importErrorTimeout.
  ///
  /// In en, this message translates to:
  /// **'Parsing timed out. Your configuration is retained.'**
  String get importErrorTimeout;

  /// No description provided for @importErrorCancelled.
  ///
  /// In en, this message translates to:
  /// **'Parsing cancelled.'**
  String get importErrorCancelled;

  /// No description provided for @importErrorWorkerFailed.
  ///
  /// In en, this message translates to:
  /// **'Parsing worker failed. Please retry.'**
  String get importErrorWorkerFailed;

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'Orbit Schedule'**
  String get appTitle;

  /// No description provided for @navGrid.
  ///
  /// In en, this message translates to:
  /// **'Schedule'**
  String get navGrid;

  /// No description provided for @navUpcoming.
  ///
  /// In en, this message translates to:
  /// **'Upcoming'**
  String get navUpcoming;

  /// No description provided for @navImport.
  ///
  /// In en, this message translates to:
  /// **'Import'**
  String get navImport;

  /// No description provided for @navSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get navSettings;

  /// No description provided for @gridTitle.
  ///
  /// In en, this message translates to:
  /// **'Schedule'**
  String get gridTitle;

  /// No description provided for @gridPrevWeek.
  ///
  /// In en, this message translates to:
  /// **'Previous week'**
  String get gridPrevWeek;

  /// No description provided for @gridNextWeek.
  ///
  /// In en, this message translates to:
  /// **'Next week'**
  String get gridNextWeek;

  /// No description provided for @gridSelectWeek.
  ///
  /// In en, this message translates to:
  /// **'Select a week'**
  String get gridSelectWeek;

  /// No description provided for @gridThisWeek.
  ///
  /// In en, this message translates to:
  /// **'This week'**
  String get gridThisWeek;

  /// No description provided for @gridBackToThisWeek.
  ///
  /// In en, this message translates to:
  /// **'Back to this week'**
  String get gridBackToThisWeek;

  /// No description provided for @errorRetry.
  ///
  /// In en, this message translates to:
  /// **'please try again'**
  String get errorRetry;

  /// No description provided for @errorInvalidData.
  ///
  /// In en, this message translates to:
  /// **'the data is invalid or incomplete'**
  String get errorInvalidData;

  /// No description provided for @errorFileAccess.
  ///
  /// In en, this message translates to:
  /// **'check file permissions and available space'**
  String get errorFileAccess;

  /// No description provided for @errorConnection.
  ///
  /// In en, this message translates to:
  /// **'check your connection and try again'**
  String get errorConnection;

  /// No description provided for @errorTimeout.
  ///
  /// In en, this message translates to:
  /// **'the operation timed out'**
  String get errorTimeout;

  /// No description provided for @errorPermission.
  ///
  /// In en, this message translates to:
  /// **'check access permissions'**
  String get errorPermission;

  /// No description provided for @gridLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed to load: {error}'**
  String gridLoadFailed(String error);

  /// No description provided for @gridImportHint.
  ///
  /// In en, this message translates to:
  /// **'Please import your schedule on the Import tab first'**
  String get gridImportHint;

  /// No description provided for @gridBatchDelete.
  ///
  /// In en, this message translates to:
  /// **'Batch delete'**
  String get gridBatchDelete;

  /// No description provided for @gridBatchDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Batch delete classes'**
  String get gridBatchDeleteTitle;

  /// No description provided for @gridBatchDeleteStart.
  ///
  /// In en, this message translates to:
  /// **'Start'**
  String get gridBatchDeleteStart;

  /// No description provided for @gridBatchDeleteEnd.
  ///
  /// In en, this message translates to:
  /// **'End'**
  String get gridBatchDeleteEnd;

  /// No description provided for @gridBatchDeleteDone.
  ///
  /// In en, this message translates to:
  /// **'Deleted {count, plural, =1{1 class session} other{{count} class sessions}}'**
  String gridBatchDeleteDone(int count);

  /// No description provided for @gridBatchDeleteInvalidRange.
  ///
  /// In en, this message translates to:
  /// **'End time must be after start time'**
  String get gridBatchDeleteInvalidRange;

  /// No description provided for @gridWeekPickerPreviousYear.
  ///
  /// In en, this message translates to:
  /// **'Previous year'**
  String get gridWeekPickerPreviousYear;

  /// No description provided for @gridWeekPickerNextYear.
  ///
  /// In en, this message translates to:
  /// **'Next year'**
  String get gridWeekPickerNextYear;

  /// No description provided for @gridNoSessionsThisWeek.
  ///
  /// In en, this message translates to:
  /// **'No classes this week'**
  String get gridNoSessionsThisWeek;

  /// No description provided for @weekdayMon.
  ///
  /// In en, this message translates to:
  /// **'Mon'**
  String get weekdayMon;

  /// No description provided for @weekdayTue.
  ///
  /// In en, this message translates to:
  /// **'Tue'**
  String get weekdayTue;

  /// No description provided for @weekdayWed.
  ///
  /// In en, this message translates to:
  /// **'Wed'**
  String get weekdayWed;

  /// No description provided for @weekdayThu.
  ///
  /// In en, this message translates to:
  /// **'Thu'**
  String get weekdayThu;

  /// No description provided for @weekdayFri.
  ///
  /// In en, this message translates to:
  /// **'Fri'**
  String get weekdayFri;

  /// No description provided for @weekdaySat.
  ///
  /// In en, this message translates to:
  /// **'Sat'**
  String get weekdaySat;

  /// No description provided for @weekdaySun.
  ///
  /// In en, this message translates to:
  /// **'Sun'**
  String get weekdaySun;

  /// No description provided for @gridNoSessionsThisWeekSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Switch to another week to view classes'**
  String get gridNoSessionsThisWeekSubtitle;

  /// No description provided for @actionRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get actionRetry;

  /// No description provided for @importViewGrid.
  ///
  /// In en, this message translates to:
  /// **'View schedule'**
  String get importViewGrid;

  /// No description provided for @wemustOnlineSection.
  ///
  /// In en, this message translates to:
  /// **'WeMUST online sync'**
  String get wemustOnlineSection;

  /// No description provided for @wemustLocalSection.
  ///
  /// In en, this message translates to:
  /// **'Import from local files (Excel / CSV)'**
  String get wemustLocalSection;

  /// No description provided for @importParsingOptions.
  ///
  /// In en, this message translates to:
  /// **'Parsing options and file format'**
  String get importParsingOptions;

  /// No description provided for @importContextButton.
  ///
  /// In en, this message translates to:
  /// **'Confirm import settings'**
  String get importContextButton;

  /// No description provided for @wemustImportTitle.
  ///
  /// In en, this message translates to:
  /// **'WeMUST timetable import'**
  String get wemustImportTitle;

  /// No description provided for @wemustImportDescription.
  ///
  /// In en, this message translates to:
  /// **'Sign in to WeMUST to sync classes and exams in one tap or automatically. Your credentials are encrypted on this device.'**
  String get wemustImportDescription;

  /// No description provided for @wemustSignInImport.
  ///
  /// In en, this message translates to:
  /// **'Sign in to WeMUST and import'**
  String get wemustSignInImport;

  /// No description provided for @wemustSignInTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign in to WeMUST'**
  String get wemustSignInTitle;

  /// No description provided for @wemustStudentNumber.
  ///
  /// In en, this message translates to:
  /// **'Student number'**
  String get wemustStudentNumber;

  /// No description provided for @wemustPassword.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get wemustPassword;

  /// No description provided for @wemustShowPassword.
  ///
  /// In en, this message translates to:
  /// **'Show password'**
  String get wemustShowPassword;

  /// No description provided for @wemustHidePassword.
  ///
  /// In en, this message translates to:
  /// **'Hide password'**
  String get wemustHidePassword;

  /// No description provided for @wemustCredentialSafety.
  ///
  /// In en, this message translates to:
  /// **'Your student number and password are encrypted, stored on this device only, and excluded from cloud sync. Check your password to avoid a lockout after repeated failed attempts.'**
  String get wemustCredentialSafety;

  /// No description provided for @wemustSignIn.
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get wemustSignIn;

  /// No description provided for @wemustMissingCredentials.
  ///
  /// In en, this message translates to:
  /// **'Enter your student number and password.'**
  String get wemustMissingCredentials;

  /// No description provided for @wemustInvalidCredentials.
  ///
  /// In en, this message translates to:
  /// **'The student number or password is incorrect.'**
  String get wemustInvalidCredentials;

  /// No description provided for @wemustAccountLocked.
  ///
  /// In en, this message translates to:
  /// **'WeMUST has locked this account. Try again after it unlocks.'**
  String get wemustAccountLocked;

  /// No description provided for @wemustCaptchaRequired.
  ///
  /// In en, this message translates to:
  /// **'WeMUST requires a verification code. Complete verification in WeMUST, then try again here.'**
  String get wemustCaptchaRequired;

  /// No description provided for @wemustNetworkError.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t connect to WeMUST. Check your network and try again.'**
  String get wemustNetworkError;

  /// No description provided for @wemustLoginUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t complete WeMUST sign-in. Try again later.'**
  String get wemustLoginUnavailable;

  /// No description provided for @wemustSessionExpired.
  ///
  /// In en, this message translates to:
  /// **'Your WeMUST session expired. Sign in again.'**
  String get wemustSessionExpired;

  /// No description provided for @wemustSyncFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t update the WeMUST timetable. Try again later.'**
  String get wemustSyncFailed;

  /// No description provided for @wemustSettingsFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t save WeMUST settings. Try again.'**
  String get wemustSettingsFailed;

  /// No description provided for @wemustAccount.
  ///
  /// In en, this message translates to:
  /// **'WeMUST account'**
  String get wemustAccount;

  /// No description provided for @wemustConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get wemustConnected;

  /// No description provided for @wemustUpdating.
  ///
  /// In en, this message translates to:
  /// **'Updating'**
  String get wemustUpdating;

  /// No description provided for @wemustReconnectRequired.
  ///
  /// In en, this message translates to:
  /// **'Sign-in required'**
  String get wemustReconnectRequired;

  /// No description provided for @wemustRelogin.
  ///
  /// In en, this message translates to:
  /// **'Sign in again'**
  String get wemustRelogin;

  /// No description provided for @wemustTerm.
  ///
  /// In en, this message translates to:
  /// **'Term'**
  String get wemustTerm;

  /// No description provided for @wemustAutomaticTerm.
  ///
  /// In en, this message translates to:
  /// **'Auto (current term)'**
  String get wemustAutomaticTerm;

  /// No description provided for @wemustUpdateSchedule.
  ///
  /// In en, this message translates to:
  /// **'Update timetable'**
  String get wemustUpdateSchedule;

  /// No description provided for @wemustUpdateDeadlines.
  ///
  /// In en, this message translates to:
  /// **'Update deadlines'**
  String get wemustUpdateDeadlines;

  /// No description provided for @wemustOnlineSyncSettings.
  ///
  /// In en, this message translates to:
  /// **'Online sync settings'**
  String get wemustOnlineSyncSettings;

  /// No description provided for @wemustSyncAttendanceOn.
  ///
  /// In en, this message translates to:
  /// **'{interval}, attendance monitoring on'**
  String wemustSyncAttendanceOn(String interval);

  /// No description provided for @wemustSyncAttendanceOff.
  ///
  /// In en, this message translates to:
  /// **'{interval}, attendance monitoring off'**
  String wemustSyncAttendanceOff(String interval);

  /// No description provided for @wemustMoodleDisabled.
  ///
  /// In en, this message translates to:
  /// **'Enable Moodle sync in Online sync settings to update deadlines.'**
  String get wemustMoodleDisabled;

  /// No description provided for @wemustTimetableCount.
  ///
  /// In en, this message translates to:
  /// **'Term {term} ({total, plural, one{1 entry} other{{total} entries}})'**
  String wemustTimetableCount(String term, int total);

  /// No description provided for @wemustDeadlineCount.
  ///
  /// In en, this message translates to:
  /// **'{total, plural, one{1 Moodle deadline} other{{total} Moodle deadlines}}'**
  String wemustDeadlineCount(int total);

  /// No description provided for @wemustSwitchAccount.
  ///
  /// In en, this message translates to:
  /// **'Switch account'**
  String get wemustSwitchAccount;

  /// No description provided for @wemustSignOutTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign out of WeMUST?'**
  String get wemustSignOutTitle;

  /// No description provided for @wemustSignOutDescription.
  ///
  /// In en, this message translates to:
  /// **'Signing out clears the WeMUST credentials saved on this device. Your imported timetable stays in Orbit.'**
  String get wemustSignOutDescription;

  /// No description provided for @wemustSignOut.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get wemustSignOut;

  /// No description provided for @wemustLatest.
  ///
  /// In en, this message translates to:
  /// **'Your timetable is up to date'**
  String get wemustLatest;

  /// No description provided for @wemustChanges.
  ///
  /// In en, this message translates to:
  /// **'Updated: {added} added, {updated} changed, {removed} removed'**
  String wemustChanges(int added, int updated, int removed);

  /// No description provided for @wemustSummary.
  ///
  /// In en, this message translates to:
  /// **'Term {term} ({total, plural, one{1 entry} other{{total} entries}})\n{changes}'**
  String wemustSummary(String term, int total, String changes);

  /// No description provided for @wemustLastChecked.
  ///
  /// In en, this message translates to:
  /// **'Last checked {date}'**
  String wemustLastChecked(String date);

  /// No description provided for @wemustLastUpdated.
  ///
  /// In en, this message translates to:
  /// **'Last updated {date}'**
  String wemustLastUpdated(String date);

  /// No description provided for @wemustAutoUpdateTitle.
  ///
  /// In en, this message translates to:
  /// **'Automatic updates'**
  String get wemustAutoUpdateTitle;

  /// No description provided for @wemustAutoUpdateHint.
  ///
  /// In en, this message translates to:
  /// **'Update the timetable on a schedule and include Moodle deadlines when enabled.'**
  String get wemustAutoUpdateHint;

  /// No description provided for @wemustUpdateInterval.
  ///
  /// In en, this message translates to:
  /// **'Update frequency'**
  String get wemustUpdateInterval;

  /// No description provided for @wemustManualOnly.
  ///
  /// In en, this message translates to:
  /// **'Manual'**
  String get wemustManualOnly;

  /// No description provided for @wemustManualOnlyDescription.
  ///
  /// In en, this message translates to:
  /// **'Manual updates only'**
  String get wemustManualOnlyDescription;

  /// No description provided for @wemustEveryHours.
  ///
  /// In en, this message translates to:
  /// **'{hours, plural, =1{Updates hourly} other{Updates every {hours} hours}}'**
  String wemustEveryHours(int hours);

  /// No description provided for @wemustHours.
  ///
  /// In en, this message translates to:
  /// **'{hours, plural, =1{Every hour} other{Every {hours} hours}}'**
  String wemustHours(int hours);

  /// No description provided for @wemustUnmeteredNetwork.
  ///
  /// In en, this message translates to:
  /// **'Wi-Fi & Ethernet'**
  String get wemustUnmeteredNetwork;

  /// No description provided for @wemustAnyNetwork.
  ///
  /// In en, this message translates to:
  /// **'Wi-Fi & mobile data'**
  String get wemustAnyNetwork;

  /// No description provided for @wemustAutoUpdateDescription.
  ///
  /// In en, this message translates to:
  /// **'{interval} ({network})'**
  String wemustAutoUpdateDescription(String interval, String network);

  /// No description provided for @wemustWifiOnly.
  ///
  /// In en, this message translates to:
  /// **'Auto-update on Wi-Fi only'**
  String get wemustWifiOnly;

  /// No description provided for @attendanceMonitoring.
  ///
  /// In en, this message translates to:
  /// **'Class attendance monitoring'**
  String get attendanceMonitoring;

  /// No description provided for @attendanceMonitoringHint.
  ///
  /// In en, this message translates to:
  /// **'Show attendance in Orbit and choose background alerts below. No automatic check-ins or Bluetooth access.'**
  String get attendanceMonitoringHint;

  /// No description provided for @attendanceBackground.
  ///
  /// In en, this message translates to:
  /// **'Background roll call alerts'**
  String get attendanceBackground;

  /// No description provided for @attendanceBackgroundHint.
  ///
  /// In en, this message translates to:
  /// **'Only during class. Get a reminder if you haven’t checked in with 5 minutes left on the first roll call, and immediately for later ones.'**
  String get attendanceBackgroundHint;

  /// No description provided for @attendanceStrongFirst.
  ///
  /// In en, this message translates to:
  /// **'Strong alert for the first roll call'**
  String get attendanceStrongFirst;

  /// No description provided for @attendanceStrongLater.
  ///
  /// In en, this message translates to:
  /// **'Strong alerts from the second roll call'**
  String get attendanceStrongLater;

  /// No description provided for @attendanceStrongLaterHint.
  ///
  /// In en, this message translates to:
  /// **'Includes the third roll call and all later ones. Open the app to silence the alert.'**
  String get attendanceStrongLaterHint;

  /// No description provided for @attendanceMonitoringNow.
  ///
  /// In en, this message translates to:
  /// **'Checking for roll calls until class ends'**
  String get attendanceMonitoringNow;

  /// No description provided for @attendanceFirstDue.
  ///
  /// In en, this message translates to:
  /// **'First roll call closes in {minutes, plural, one{1 minute} other{{minutes} minutes}}'**
  String attendanceFirstDue(int minutes);

  /// No description provided for @attendanceFirstOpen.
  ///
  /// In en, this message translates to:
  /// **'First roll call is open'**
  String get attendanceFirstOpen;

  /// No description provided for @attendanceNth.
  ///
  /// In en, this message translates to:
  /// **'Roll call #{number} is open'**
  String attendanceNth(String number);

  /// No description provided for @attendanceGoSign.
  ///
  /// In en, this message translates to:
  /// **'Check in with WeMUST'**
  String get attendanceGoSign;

  /// No description provided for @attendanceExpired.
  ///
  /// In en, this message translates to:
  /// **'WeMUST sign-in expired. Open Orbit to refresh.'**
  String get attendanceExpired;

  /// No description provided for @attendanceTitle.
  ///
  /// In en, this message translates to:
  /// **'Class attendance'**
  String get attendanceTitle;

  /// No description provided for @attendanceCheck.
  ///
  /// In en, this message translates to:
  /// **'Check attendance'**
  String get attendanceCheck;

  /// No description provided for @attendanceShowOnGrid.
  ///
  /// In en, this message translates to:
  /// **'Show check-ins on the timetable'**
  String get attendanceShowOnGrid;

  /// No description provided for @attendanceCheckHistory.
  ///
  /// In en, this message translates to:
  /// **'Check attendance history'**
  String get attendanceCheckHistory;

  /// No description provided for @attendanceCheckWeek.
  ///
  /// In en, this message translates to:
  /// **'Check finished classes this week'**
  String get attendanceCheckWeek;

  /// No description provided for @attendanceCheckTerm.
  ///
  /// In en, this message translates to:
  /// **'Check finished classes this term'**
  String get attendanceCheckTerm;

  /// No description provided for @attendanceCheckAllTerms.
  ///
  /// In en, this message translates to:
  /// **'Check finished classes across all terms'**
  String get attendanceCheckAllTerms;

  /// No description provided for @attendanceChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking attendance {processed}/{total}'**
  String attendanceChecking(int processed, int total);

  /// No description provided for @attendanceCheckDone.
  ///
  /// In en, this message translates to:
  /// **'Check complete. {completed} checked in, {partial} partial, {missed} missed, {none} with no roll call.'**
  String attendanceCheckDone(int completed, int partial, int missed, int none);

  /// No description provided for @attendanceCheckActive.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 check-in in progress} other{{count} check-ins in progress}}'**
  String attendanceCheckActive(int count);

  /// No description provided for @attendanceCheckFailed.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 check failed} other{{count} checks failed}}'**
  String attendanceCheckFailed(int count);

  /// No description provided for @attendanceCheckCancelled.
  ///
  /// In en, this message translates to:
  /// **'Cancelled. Saved results for {count, plural, one{1 class} other{{count} classes}}.'**
  String attendanceCheckCancelled(int count);

  /// No description provided for @attendanceCheckEmpty.
  ///
  /// In en, this message translates to:
  /// **'No classes have ended in this period.'**
  String get attendanceCheckEmpty;

  /// No description provided for @attendanceCheckTermEmpty.
  ///
  /// In en, this message translates to:
  /// **'No classes have ended this term.'**
  String get attendanceCheckTermEmpty;

  /// No description provided for @wemustExamDiagnostics.
  ///
  /// In en, this message translates to:
  /// **'Exam sync details'**
  String get wemustExamDiagnostics;

  /// No description provided for @wemustExamRange.
  ///
  /// In en, this message translates to:
  /// **'Term {term}, {windows, plural, one{1 window} other{{windows} windows}}\n{start} – {end}'**
  String wemustExamRange(String term, int windows, String start, String end);

  /// No description provided for @wemustExamSources.
  ///
  /// In en, this message translates to:
  /// **'Exam rows before deduplication\nTimetable {raw}\nCourse list {courses}'**
  String wemustExamSources(int raw, String courses);

  /// No description provided for @wemustExamResults.
  ///
  /// In en, this message translates to:
  /// **'Mapped {mapped}\nOther terms {filtered}\nInvalid date or time {invalid}\nDetail failures {failed}'**
  String wemustExamResults(int mapped, int filtered, int invalid, int failed);

  /// No description provided for @wemustExamSourceUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Unavailable'**
  String get wemustExamSourceUnavailable;

  /// No description provided for @attendanceCacheClear.
  ///
  /// In en, this message translates to:
  /// **'Clear attendance cache'**
  String get attendanceCacheClear;

  /// No description provided for @attendanceCacheConfirm.
  ///
  /// In en, this message translates to:
  /// **'Clear attendance records saved on this device?'**
  String get attendanceCacheConfirm;

  /// No description provided for @attendanceCacheCleared.
  ///
  /// In en, this message translates to:
  /// **'Attendance cache cleared.'**
  String get attendanceCacheCleared;

  /// No description provided for @attendanceCacheClearFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t clear the attendance cache. Try again.'**
  String get attendanceCacheClearFailed;

  /// No description provided for @attendanceCacheSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Attendance results are only available until you close the app.'**
  String get attendanceCacheSaveFailed;

  /// No description provided for @attendanceRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh attendance'**
  String get attendanceRefresh;

  /// No description provided for @attendanceRefreshFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t refresh attendance. Try again.'**
  String get attendanceRefreshFailed;

  /// No description provided for @attendanceOpen.
  ///
  /// In en, this message translates to:
  /// **'Check in with WeMust'**
  String get attendanceOpen;

  /// No description provided for @attendancePhone.
  ///
  /// In en, this message translates to:
  /// **'Check in using WeMUST on your phone.'**
  String get attendancePhone;

  /// No description provided for @attendanceActive.
  ///
  /// In en, this message translates to:
  /// **'Check-in open'**
  String get attendanceActive;

  /// No description provided for @attendanceNewActive.
  ///
  /// In en, this message translates to:
  /// **'New check-in open'**
  String get attendanceNewActive;

  /// No description provided for @attendanceRemaining.
  ///
  /// In en, this message translates to:
  /// **'{time} left'**
  String attendanceRemaining(String time);

  /// No description provided for @attendancePrevious.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 check-in} other{{count} check-ins}}'**
  String attendancePrevious(int count);

  /// No description provided for @attendanceActiveShort.
  ///
  /// In en, this message translates to:
  /// **'Check-in open'**
  String get attendanceActiveShort;

  /// No description provided for @attendanceSignedShort.
  ///
  /// In en, this message translates to:
  /// **'Checked in'**
  String get attendanceSignedShort;

  /// No description provided for @attendanceMissedShort.
  ///
  /// In en, this message translates to:
  /// **'Missed'**
  String get attendanceMissedShort;

  /// No description provided for @attendanceSigned.
  ///
  /// In en, this message translates to:
  /// **'Checked in'**
  String get attendanceSigned;

  /// No description provided for @attendanceResigned.
  ///
  /// In en, this message translates to:
  /// **'Late check-in'**
  String get attendanceResigned;

  /// No description provided for @attendanceTeacher.
  ///
  /// In en, this message translates to:
  /// **'Marked present by teacher'**
  String get attendanceTeacher;

  /// No description provided for @attendanceZoom.
  ///
  /// In en, this message translates to:
  /// **'Checked in via Zoom'**
  String get attendanceZoom;

  /// No description provided for @attendancePartialShort.
  ///
  /// In en, this message translates to:
  /// **'Partial'**
  String get attendancePartialShort;

  /// No description provided for @attendancePartial.
  ///
  /// In en, this message translates to:
  /// **'Partial {count}/{total}'**
  String attendancePartial(int count, int total);

  /// No description provided for @attendanceCount.
  ///
  /// In en, this message translates to:
  /// **'{count} of {total} check-ins'**
  String attendanceCount(int count, int total);

  /// No description provided for @attendanceLatest.
  ///
  /// In en, this message translates to:
  /// **'Last check-in at {time}'**
  String attendanceLatest(String time);

  /// No description provided for @attendanceMissed.
  ///
  /// In en, this message translates to:
  /// **'Not checked in'**
  String get attendanceMissed;

  /// No description provided for @attendanceMissedCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 roll call} other{{count} roll calls}}, no check-ins recorded'**
  String attendanceMissedCount(int count);

  /// No description provided for @attendanceNone.
  ///
  /// In en, this message translates to:
  /// **'No roll calls'**
  String get attendanceNone;

  /// No description provided for @attendanceRollCall.
  ///
  /// In en, this message translates to:
  /// **'Roll call {number}'**
  String attendanceRollCall(int number);

  /// No description provided for @attendanceUnknown.
  ///
  /// In en, this message translates to:
  /// **'Status unknown'**
  String get attendanceUnknown;

  /// No description provided for @attendanceZoomLogin.
  ///
  /// In en, this message translates to:
  /// **'Joined Zoom at {time}'**
  String attendanceZoomLogin(String time);

  /// No description provided for @attendanceZoomLogout.
  ///
  /// In en, this message translates to:
  /// **'Left Zoom at {time}'**
  String attendanceZoomLogout(String time);

  /// No description provided for @moodleSyncTitle.
  ///
  /// In en, this message translates to:
  /// **'Sync Moodle deadlines'**
  String get moodleSyncTitle;

  /// No description provided for @moodleNewBadge.
  ///
  /// In en, this message translates to:
  /// **'New'**
  String get moodleNewBadge;

  /// No description provided for @moodleNewCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{1 new Moodle deadline} other{{count} new Moodle deadlines}}'**
  String moodleNewCount(int count);

  /// No description provided for @moodleNewDismiss.
  ///
  /// In en, this message translates to:
  /// **'Got it'**
  String get moodleNewDismiss;

  /// No description provided for @moodleNewView.
  ///
  /// In en, this message translates to:
  /// **'View'**
  String get moodleNewView;

  /// No description provided for @moodleSyncDescription.
  ///
  /// In en, this message translates to:
  /// **'Import assignment and quiz deadlines. Mark submitted work complete automatically.'**
  String get moodleSyncDescription;

  /// No description provided for @moodleSyncInProgress.
  ///
  /// In en, this message translates to:
  /// **'Syncing Moodle deadlines…'**
  String get moodleSyncInProgress;

  /// No description provided for @moodleSyncSummary.
  ///
  /// In en, this message translates to:
  /// **'Moodle: {total, plural, one{1 deadline} other{{total} deadlines}}\n{added} added, {updated} updated, {completed} completed'**
  String moodleSyncSummary(int total, int added, int updated, int completed);

  /// No description provided for @moodleSyncLatest.
  ///
  /// In en, this message translates to:
  /// **'Moodle deadlines are up to date'**
  String get moodleSyncLatest;

  /// No description provided for @moodleLastSynced.
  ///
  /// In en, this message translates to:
  /// **'Last synced {date}'**
  String moodleLastSynced(String date);

  /// No description provided for @moodleSyncFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t sync Moodle deadlines. Try again later.'**
  String get moodleSyncFailed;

  /// No description provided for @moodleSyncNetworkError.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t reach Moodle. Check your connection and try again.'**
  String get moodleSyncNetworkError;

  /// No description provided for @moodleSyncSessionExpired.
  ///
  /// In en, this message translates to:
  /// **'Your Moodle session expired. Sign in again.'**
  String get moodleSyncSessionExpired;

  /// No description provided for @moodleSyncAuthError.
  ///
  /// In en, this message translates to:
  /// **'Moodle sign-in failed. {reason}'**
  String moodleSyncAuthError(String reason);

  /// No description provided for @wemustMoodleCombinedResult.
  ///
  /// In en, this message translates to:
  /// **'{timetable}\n{moodle}'**
  String wemustMoodleCombinedResult(String timetable, String moodle);

  /// No description provided for @resyncPartialFailed.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 reminder} other{{count} reminders}} could not be scheduled'**
  String resyncPartialFailed(int count);

  /// No description provided for @trayInitFailed.
  ///
  /// In en, this message translates to:
  /// **'System tray unavailable'**
  String get trayInitFailed;

  /// No description provided for @importPickMissingPath.
  ///
  /// In en, this message translates to:
  /// **'Could not read file: {name}'**
  String importPickMissingPath(String name);

  /// No description provided for @upcomingGoToGrid.
  ///
  /// In en, this message translates to:
  /// **'View schedule'**
  String get upcomingGoToGrid;

  /// No description provided for @gridEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No schedule imported'**
  String get gridEmptyTitle;

  /// No description provided for @gridImportNow.
  ///
  /// In en, this message translates to:
  /// **'Import now'**
  String get gridImportNow;

  /// No description provided for @upcomingTitle.
  ///
  /// In en, this message translates to:
  /// **'Upcoming classes'**
  String get upcomingTitle;

  /// No description provided for @upcomingLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed to load: {error}'**
  String upcomingLoadFailed(String error);

  /// No description provided for @groupToday.
  ///
  /// In en, this message translates to:
  /// **'Today'**
  String get groupToday;

  /// No description provided for @groupTomorrow.
  ///
  /// In en, this message translates to:
  /// **'Tomorrow'**
  String get groupTomorrow;

  /// No description provided for @groupThisWeek.
  ///
  /// In en, this message translates to:
  /// **'This week'**
  String get groupThisWeek;

  /// No description provided for @groupLater.
  ///
  /// In en, this message translates to:
  /// **'After {date}'**
  String groupLater(String date);

  /// No description provided for @upcomingWeekMonday.
  ///
  /// In en, this message translates to:
  /// **'{date}'**
  String upcomingWeekMonday(String date);

  /// No description provided for @inClass.
  ///
  /// In en, this message translates to:
  /// **'In class'**
  String get inClass;

  /// No description provided for @upcomingSessionEnded.
  ///
  /// In en, this message translates to:
  /// **'Ended'**
  String get upcomingSessionEnded;

  /// No description provided for @upcomingSessionStartsInMinutes.
  ///
  /// In en, this message translates to:
  /// **'In {minutes} min'**
  String upcomingSessionStartsInMinutes(int minutes);

  /// No description provided for @upcomingEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No upcoming classes'**
  String get upcomingEmptyTitle;

  /// No description provided for @upcomingEmptySubtitle.
  ///
  /// In en, this message translates to:
  /// **'All classes have ended, or no schedule imported yet'**
  String get upcomingEmptySubtitle;

  /// No description provided for @importTitle.
  ///
  /// In en, this message translates to:
  /// **'Import schedule'**
  String get importTitle;

  /// No description provided for @importInProgress.
  ///
  /// In en, this message translates to:
  /// **'Importing schedule…'**
  String get importInProgress;

  /// No description provided for @importConfirm.
  ///
  /// In en, this message translates to:
  /// **'Confirm import'**
  String get importConfirm;

  /// No description provided for @importCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get importCancel;

  /// No description provided for @importPickTitle.
  ///
  /// In en, this message translates to:
  /// **'Select XLSX / CSV schedule files'**
  String get importPickTitle;

  /// No description provided for @importPickSubtitle.
  ///
  /// In en, this message translates to:
  /// **'You can select multiple weekly schedules at once'**
  String get importPickSubtitle;

  /// No description provided for @importSuccess.
  ///
  /// In en, this message translates to:
  /// **'Imported {count, plural, =1{1 class session} other{{count} class sessions}}'**
  String importSuccess(int count);

  /// No description provided for @importFailed.
  ///
  /// In en, this message translates to:
  /// **'Import failed: {error}'**
  String importFailed(String error);

  /// No description provided for @importPickFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open the file picker. Please try again.'**
  String get importPickFailed;

  /// No description provided for @importParseFailed.
  ///
  /// In en, this message translates to:
  /// **'Parse failed ({error})'**
  String importParseFailed(String error);

  /// No description provided for @sessionCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 class} other{{count} classes}}'**
  String sessionCount(int count);

  /// No description provided for @settingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsTitle;

  /// No description provided for @settingsCategoryGeneral.
  ///
  /// In en, this message translates to:
  /// **'General'**
  String get settingsCategoryGeneral;

  /// No description provided for @settingsLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed to load settings: {error}'**
  String settingsLoadFailed(String error);

  /// No description provided for @sectionReminders.
  ///
  /// In en, this message translates to:
  /// **'Class reminders'**
  String get sectionReminders;

  /// No description provided for @sectionData.
  ///
  /// In en, this message translates to:
  /// **'Data management'**
  String get sectionData;

  /// No description provided for @sectionLanguage.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get sectionLanguage;

  /// No description provided for @sectionAppearance.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get sectionAppearance;

  /// No description provided for @themeStyleTitle.
  ///
  /// In en, this message translates to:
  /// **'Course colors'**
  String get themeStyleTitle;

  /// No description provided for @themeStyleSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Use one accent or automatic colors for each course'**
  String get themeStyleSubtitle;

  /// No description provided for @themeStyleStandard.
  ///
  /// In en, this message translates to:
  /// **'Uniform color'**
  String get themeStyleStandard;

  /// No description provided for @themeStyleColorful.
  ///
  /// In en, this message translates to:
  /// **'Automatic colors'**
  String get themeStyleColorful;

  /// No description provided for @themeColorTitle.
  ///
  /// In en, this message translates to:
  /// **'Theme color'**
  String get themeColorTitle;

  /// No description provided for @themeColorSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Choose the app\'s accent color'**
  String get themeColorSubtitle;

  /// No description provided for @themeColorCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get themeColorCustom;

  /// No description provided for @themeColorCustomTitle.
  ///
  /// In en, this message translates to:
  /// **'Custom color'**
  String get themeColorCustomTitle;

  /// No description provided for @themeColorInvalidHex.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid 6-digit hex color (e.g. 39C5BB)'**
  String get themeColorInvalidHex;

  /// No description provided for @themeModeTitle.
  ///
  /// In en, this message translates to:
  /// **'Theme mode'**
  String get themeModeTitle;

  /// No description provided for @themeModeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Choose light, dark, or follow system'**
  String get themeModeSubtitle;

  /// No description provided for @themeModeSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get themeModeSystem;

  /// No description provided for @themeModeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get themeModeLight;

  /// No description provided for @themeModeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get themeModeDark;

  /// No description provided for @weekStartDayTitle.
  ///
  /// In en, this message translates to:
  /// **'Week start day'**
  String get weekStartDayTitle;

  /// No description provided for @weekStartDaySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Which day each week begins on the grid'**
  String get weekStartDaySubtitle;

  /// No description provided for @weekStartMonday.
  ///
  /// In en, this message translates to:
  /// **'Monday'**
  String get weekStartMonday;

  /// No description provided for @weekStartSunday.
  ///
  /// In en, this message translates to:
  /// **'Sunday'**
  String get weekStartSunday;

  /// No description provided for @gridDensityTitle.
  ///
  /// In en, this message translates to:
  /// **'Grid density'**
  String get gridDensityTitle;

  /// No description provided for @gridDensitySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Adjust row height and font size'**
  String get gridDensitySubtitle;

  /// No description provided for @gridDensityCompact.
  ///
  /// In en, this message translates to:
  /// **'Compact'**
  String get gridDensityCompact;

  /// No description provided for @gridDensityStandard.
  ///
  /// In en, this message translates to:
  /// **'Standard'**
  String get gridDensityStandard;

  /// No description provided for @gridDensityComfortable.
  ///
  /// In en, this message translates to:
  /// **'Comfortable'**
  String get gridDensityComfortable;

  /// No description provided for @scheduleNarrowLayoutTitle.
  ///
  /// In en, this message translates to:
  /// **'Narrow-screen schedule layout'**
  String get scheduleNarrowLayoutTitle;

  /// No description provided for @scheduleNarrowLayoutSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Choose a full compact week or the classic adaptive day view'**
  String get scheduleNarrowLayoutSubtitle;

  /// No description provided for @scheduleNarrowLayoutCompactWeek.
  ///
  /// In en, this message translates to:
  /// **'Compact full week'**
  String get scheduleNarrowLayoutCompactWeek;

  /// No description provided for @scheduleNarrowLayoutAdaptive.
  ///
  /// In en, this message translates to:
  /// **'Classic adaptive'**
  String get scheduleNarrowLayoutAdaptive;

  /// No description provided for @scheduleMultiDayCountTitle.
  ///
  /// In en, this message translates to:
  /// **'Days in multi-day view'**
  String get scheduleMultiDayCountTitle;

  /// No description provided for @scheduleMultiDayCountSubtitle.
  ///
  /// In en, this message translates to:
  /// **'This window can show up to {maxCount, plural, =1{1 readable day} other{{maxCount} readable days}}'**
  String scheduleMultiDayCountSubtitle(int maxCount);

  /// No description provided for @scheduleDayCountOption.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 day} other{{count} days}}'**
  String scheduleDayCountOption(int count);

  /// No description provided for @scheduleShowEmptyDaysTitle.
  ///
  /// In en, this message translates to:
  /// **'Show days without classes'**
  String get scheduleShowEmptyDaysTitle;

  /// No description provided for @scheduleShowEmptyDaysSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Used by classic adaptive view; turn off to move directly between class days'**
  String get scheduleShowEmptyDaysSubtitle;

  /// No description provided for @upcomingShowCourseDateTitle.
  ///
  /// In en, this message translates to:
  /// **'Show date beside countdown'**
  String get upcomingShowCourseDateTitle;

  /// No description provided for @upcomingShowCourseDateSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Display the course date in the Upcoming list'**
  String get upcomingShowCourseDateSubtitle;

  /// No description provided for @upcomingDateDisplayTitle.
  ///
  /// In en, this message translates to:
  /// **'Course date format'**
  String get upcomingDateDisplayTitle;

  /// No description provided for @upcomingDateDisplaySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Choose which date details to show'**
  String get upcomingDateDisplaySubtitle;

  /// No description provided for @upcomingDateDisplayDateAndWeekday.
  ///
  /// In en, this message translates to:
  /// **'Date + weekday'**
  String get upcomingDateDisplayDateAndWeekday;

  /// No description provided for @upcomingDateDisplayDateOnly.
  ///
  /// In en, this message translates to:
  /// **'Date only'**
  String get upcomingDateDisplayDateOnly;

  /// No description provided for @upcomingDateDisplayWeekdayOnly.
  ///
  /// In en, this message translates to:
  /// **'Weekday only'**
  String get upcomingDateDisplayWeekdayOnly;

  /// No description provided for @scheduleJumpToNearestCourse.
  ///
  /// In en, this message translates to:
  /// **'Nearest class day'**
  String get scheduleJumpToNearestCourse;

  /// No description provided for @scheduleCourseCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 course} other{{count} courses}}'**
  String scheduleCourseCount(int count);

  /// No description provided for @classLeadCustomizeTemplates.
  ///
  /// In en, this message translates to:
  /// **'Customize class reminders'**
  String get classLeadCustomizeTemplates;

  /// No description provided for @classLeadCustomizeTemplatesSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Leave blank for default text'**
  String get classLeadCustomizeTemplatesSubtitle;

  /// No description provided for @classLeadTemplateSheetTitle.
  ///
  /// In en, this message translates to:
  /// **'Class reminder text'**
  String get classLeadTemplateSheetTitle;

  /// No description provided for @classLeadTitleLabel.
  ///
  /// In en, this message translates to:
  /// **'Title'**
  String get classLeadTitleLabel;

  /// No description provided for @classLeadBodyLabel.
  ///
  /// In en, this message translates to:
  /// **'Body'**
  String get classLeadBodyLabel;

  /// No description provided for @classLeadTemplatePlaceholderHint.
  ///
  /// In en, this message translates to:
  /// **'Use {courseToken}, {roomToken}, {timeToken}, {minutesToken}. Leave blank for defaults.'**
  String classLeadTemplatePlaceholderHint(
    String courseToken,
    String roomToken,
    String timeToken,
    String minutesToken,
  );

  /// No description provided for @checkInCustomizeTemplates.
  ///
  /// In en, this message translates to:
  /// **'Customize check-in reminders'**
  String get checkInCustomizeTemplates;

  /// No description provided for @checkInCustomizeTemplatesSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Leave blank for default text'**
  String get checkInCustomizeTemplatesSubtitle;

  /// No description provided for @checkInTemplateSheetTitle.
  ///
  /// In en, this message translates to:
  /// **'Check-in reminder text'**
  String get checkInTemplateSheetTitle;

  /// No description provided for @checkInTitleLabel.
  ///
  /// In en, this message translates to:
  /// **'Title'**
  String get checkInTitleLabel;

  /// No description provided for @checkInBodyLabel.
  ///
  /// In en, this message translates to:
  /// **'Body'**
  String get checkInBodyLabel;

  /// No description provided for @checkInTemplatePlaceholderHint.
  ///
  /// In en, this message translates to:
  /// **'Use {courseToken}, {roomToken}, {timeToken}. Leave blank for defaults.'**
  String checkInTemplatePlaceholderHint(
    String courseToken,
    String roomToken,
    String timeToken,
  );

  /// No description provided for @sessionColorShort.
  ///
  /// In en, this message translates to:
  /// **'Color'**
  String get sessionColorShort;

  /// No description provided for @sessionAppearance.
  ///
  /// In en, this message translates to:
  /// **'Color & icon'**
  String get sessionAppearance;

  /// No description provided for @courseAppearanceIconTab.
  ///
  /// In en, this message translates to:
  /// **'Icon'**
  String get courseAppearanceIconTab;

  /// No description provided for @courseAppearanceReset.
  ///
  /// In en, this message translates to:
  /// **'Restore default'**
  String get courseAppearanceReset;

  /// No description provided for @courseAppearanceSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t save course appearance. Try again.'**
  String get courseAppearanceSaveFailed;

  /// No description provided for @sessionDurationMinutes.
  ///
  /// In en, this message translates to:
  /// **'{minutes} min'**
  String sessionDurationMinutes(int minutes);

  /// No description provided for @actionApply.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get actionApply;

  /// No description provided for @sectionSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get sectionSystem;

  /// No description provided for @launchAtStartup.
  ///
  /// In en, this message translates to:
  /// **'Launch at startup'**
  String get launchAtStartup;

  /// No description provided for @launchAtStartupSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Start minimized to the system tray when Windows boots'**
  String get launchAtStartupSubtitle;

  /// No description provided for @editSession.
  ///
  /// In en, this message translates to:
  /// **'Edit class'**
  String get editSession;

  /// No description provided for @editSessionShort.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get editSessionShort;

  /// No description provided for @addSessionNote.
  ///
  /// In en, this message translates to:
  /// **'Add note'**
  String get addSessionNote;

  /// No description provided for @addSessionNoteShort.
  ///
  /// In en, this message translates to:
  /// **'Note'**
  String get addSessionNoteShort;

  /// No description provided for @sessionNoteTitle.
  ///
  /// In en, this message translates to:
  /// **'Class note'**
  String get sessionNoteTitle;

  /// No description provided for @sessionNoteHint.
  ///
  /// In en, this message translates to:
  /// **'Add a personal note for this class session'**
  String get sessionNoteHint;

  /// No description provided for @editSessionTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit class details'**
  String get editSessionTitle;

  /// No description provided for @fieldCourseName.
  ///
  /// In en, this message translates to:
  /// **'Course name'**
  String get fieldCourseName;

  /// No description provided for @fieldRoom.
  ///
  /// In en, this message translates to:
  /// **'Room'**
  String get fieldRoom;

  /// No description provided for @fieldTeachers.
  ///
  /// In en, this message translates to:
  /// **'Teachers (comma separated)'**
  String get fieldTeachers;

  /// No description provided for @fieldFaculty.
  ///
  /// In en, this message translates to:
  /// **'Faculty'**
  String get fieldFaculty;

  /// No description provided for @fieldStartTime.
  ///
  /// In en, this message translates to:
  /// **'Start time'**
  String get fieldStartTime;

  /// No description provided for @fieldEndTime.
  ///
  /// In en, this message translates to:
  /// **'End time'**
  String get fieldEndTime;

  /// No description provided for @sessionUpdated.
  ///
  /// In en, this message translates to:
  /// **'Class updated'**
  String get sessionUpdated;

  /// No description provided for @sessionNoteSaved.
  ///
  /// In en, this message translates to:
  /// **'Note saved'**
  String get sessionNoteSaved;

  /// No description provided for @editSessionEndBeforeStart.
  ///
  /// In en, this message translates to:
  /// **'End time must be after start time'**
  String get editSessionEndBeforeStart;

  /// No description provided for @countdownStartsIn.
  ///
  /// In en, this message translates to:
  /// **'{days}d {hours}h {minutes}m'**
  String countdownStartsIn(int days, int hours, int minutes);

  /// No description provided for @countdownSoonLabel.
  ///
  /// In en, this message translates to:
  /// **'Soon'**
  String get countdownSoonLabel;

  /// No description provided for @enableReminders.
  ///
  /// In en, this message translates to:
  /// **'Enable class reminders'**
  String get enableReminders;

  /// No description provided for @enableRemindersSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Send system notifications before class'**
  String get enableRemindersSubtitle;

  /// No description provided for @leadTimeTitle.
  ///
  /// In en, this message translates to:
  /// **'Reminder lead time'**
  String get leadTimeTitle;

  /// No description provided for @leadTimeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Notify {minutes, plural, =1{1 minute} other{{minutes} minutes}} before class'**
  String leadTimeSubtitle(int minutes);

  /// No description provided for @leadTimeOption.
  ///
  /// In en, this message translates to:
  /// **'{minutes} min'**
  String leadTimeOption(int minutes);

  /// No description provided for @resyncReminders.
  ///
  /// In en, this message translates to:
  /// **'Resync reminders'**
  String get resyncReminders;

  /// No description provided for @resyncRemindersSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Reschedule all reminders from current schedule'**
  String get resyncRemindersSubtitle;

  /// No description provided for @sectionAndroidBackground.
  ///
  /// In en, this message translates to:
  /// **'Background reminders (Android)'**
  String get sectionAndroidBackground;

  /// No description provided for @androidBackgroundSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Reminders use background scheduled reminders and do not require the app to stay open. Complete the settings below for best reliability.'**
  String get androidBackgroundSubtitle;

  /// No description provided for @androidCheckReminderPermissions.
  ///
  /// In en, this message translates to:
  /// **'Check reminder permissions'**
  String get androidCheckReminderPermissions;

  /// No description provided for @androidBatteryOptimization.
  ///
  /// In en, this message translates to:
  /// **'Battery optimization exemption'**
  String get androidBatteryOptimization;

  /// No description provided for @androidBatteryOptimizationSubtitleOn.
  ///
  /// In en, this message translates to:
  /// **'Exempt from battery optimization for more reliable reminders'**
  String get androidBatteryOptimizationSubtitleOn;

  /// No description provided for @androidBatteryOptimizationSubtitleOff.
  ///
  /// In en, this message translates to:
  /// **'Enable to improve background reminder reliability'**
  String get androidBatteryOptimizationSubtitleOff;

  /// No description provided for @androidBatteryOptimizationDisableConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Turn off battery optimization exemption?'**
  String get androidBatteryOptimizationDisableConfirmTitle;

  /// No description provided for @androidBatteryOptimizationDisableConfirmContent.
  ///
  /// In en, this message translates to:
  /// **'You will be taken to system settings to restore battery optimization. Background reminders may be less reliable.'**
  String get androidBatteryOptimizationDisableConfirmContent;

  /// No description provided for @androidAutostartHint.
  ///
  /// In en, this message translates to:
  /// **'Allow autostart and unrestricted background activity in system settings. If available, lock Orbit in Recents.'**
  String get androidAutostartHint;

  /// No description provided for @debugTitle.
  ///
  /// In en, this message translates to:
  /// **'Debug'**
  String get debugTitle;

  /// No description provided for @debugSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Notification and background reminder diagnostics'**
  String get debugSubtitle;

  /// No description provided for @androidTestImmediateReminder.
  ///
  /// In en, this message translates to:
  /// **'Test notification now'**
  String get androidTestImmediateReminder;

  /// No description provided for @androidTestImmediateReminderSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Immediately verifies notification permission and display.'**
  String get androidTestImmediateReminderSubtitle;

  /// No description provided for @androidTestImmediateReminderShown.
  ///
  /// In en, this message translates to:
  /// **'Test notification sent.'**
  String get androidTestImmediateReminderShown;

  /// No description provided for @androidTestBackgroundReminder.
  ///
  /// In en, this message translates to:
  /// **'Test background reminder (1 min)'**
  String get androidTestBackgroundReminder;

  /// No description provided for @androidTestBackgroundReminderSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Registers the same native alarm as class reminders. After one minute, reopen Orbit to inspect registration, receiver, and notification stages.'**
  String get androidTestBackgroundReminderSubtitle;

  /// No description provided for @androidTestBackgroundReminderScheduledAt.
  ///
  /// In en, this message translates to:
  /// **'Stage 1 passed: Android registered the alarm for {time}. Leave Orbit, wait, then check Reminder diagnostics.'**
  String androidTestBackgroundReminderScheduledAt(String time);

  /// No description provided for @androidTestBackgroundNotificationTitle.
  ///
  /// In en, this message translates to:
  /// **'Orbit background reminder test'**
  String get androidTestBackgroundNotificationTitle;

  /// No description provided for @androidTestBackgroundNotificationBody.
  ///
  /// In en, this message translates to:
  /// **'The background reminder fired successfully. Orbit can notify you while it is not in the foreground.'**
  String get androidTestBackgroundNotificationBody;

  /// No description provided for @androidTestBackgroundReminderFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not schedule the test reminder. Check exact alarm permission.'**
  String get androidTestBackgroundReminderFailed;

  /// No description provided for @androidTestReminderNotificationsDenied.
  ///
  /// In en, this message translates to:
  /// **'Notifications are disabled. Allow notifications and try again.'**
  String get androidTestReminderNotificationsDenied;

  /// No description provided for @androidTestReminderExactAlarmsDenied.
  ///
  /// In en, this message translates to:
  /// **'Exact alarms are disabled. Allow exact alarms and try again.'**
  String get androidTestReminderExactAlarmsDenied;

  /// No description provided for @deleteEndedSessions.
  ///
  /// In en, this message translates to:
  /// **'Delete ended classes'**
  String get deleteEndedSessions;

  /// No description provided for @deleteEndedSessionsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Remove class sessions that have already finished'**
  String get deleteEndedSessionsSubtitle;

  /// No description provided for @deleteEndedConfirm1Title.
  ///
  /// In en, this message translates to:
  /// **'Delete ended classes?'**
  String get deleteEndedConfirm1Title;

  /// No description provided for @deleteEndedConfirm1Content.
  ///
  /// In en, this message translates to:
  /// **'This will delete {count, plural, =1{1 ended class session} other{{count} ended class sessions}} from your schedule.'**
  String deleteEndedConfirm1Content(int count);

  /// No description provided for @deleteEndedConfirm2Title.
  ///
  /// In en, this message translates to:
  /// **'Confirm deletion'**
  String get deleteEndedConfirm2Title;

  /// No description provided for @deleteEndedConfirm2Content.
  ///
  /// In en, this message translates to:
  /// **'Ended sessions will stay in Recently Deleted for 7 days. Continue?'**
  String get deleteEndedConfirm2Content;

  /// No description provided for @deleteEndedNone.
  ///
  /// In en, this message translates to:
  /// **'No ended classes to delete'**
  String get deleteEndedNone;

  /// No description provided for @deleteEndedDone.
  ///
  /// In en, this message translates to:
  /// **'Deleted {count, plural, =1{1 ended class session} other{{count} ended class sessions}}'**
  String deleteEndedDone(int count);

  /// No description provided for @clearAllData.
  ///
  /// In en, this message translates to:
  /// **'Clear all schedules'**
  String get clearAllData;

  /// No description provided for @clearAllDataSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Delete all imported class data'**
  String get clearAllDataSubtitle;

  /// No description provided for @settingsVersion.
  ///
  /// In en, this message translates to:
  /// **'Version {version}'**
  String settingsVersion(String version);

  /// No description provided for @settingsGithub.
  ///
  /// In en, this message translates to:
  /// **'GitHub repository'**
  String get settingsGithub;

  /// No description provided for @settingsGithubOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open link'**
  String get settingsGithubOpenFailed;

  /// No description provided for @appTagline.
  ///
  /// In en, this message translates to:
  /// **'Orbit — class reminder app'**
  String get appTagline;

  /// No description provided for @resyncDone.
  ///
  /// In en, this message translates to:
  /// **'Reminders rescheduled'**
  String get resyncDone;

  /// No description provided for @confirmClearTitle.
  ///
  /// In en, this message translates to:
  /// **'Confirm clear'**
  String get confirmClearTitle;

  /// No description provided for @confirmClearContent.
  ///
  /// In en, this message translates to:
  /// **'All imported schedule data will be moved to Recently Deleted and kept for 7 days.'**
  String get confirmClearContent;

  /// No description provided for @actionCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get actionCancel;

  /// No description provided for @actionClear.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get actionClear;

  /// No description provided for @actionRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get actionRefresh;

  /// No description provided for @dataCleared.
  ///
  /// In en, this message translates to:
  /// **'Schedule data cleared'**
  String get dataCleared;

  /// No description provided for @languageTitle.
  ///
  /// In en, this message translates to:
  /// **'App language'**
  String get languageTitle;

  /// No description provided for @languageSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Choose display language'**
  String get languageSubtitle;

  /// No description provided for @langZhHant.
  ///
  /// In en, this message translates to:
  /// **'Traditional Chinese'**
  String get langZhHant;

  /// No description provided for @langZhHans.
  ///
  /// In en, this message translates to:
  /// **'Simplified Chinese'**
  String get langZhHans;

  /// No description provided for @langEn.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get langEn;

  /// No description provided for @notificationChannelName.
  ///
  /// In en, this message translates to:
  /// **'Class reminders'**
  String get notificationChannelName;

  /// No description provided for @notificationChannelDesc.
  ///
  /// In en, this message translates to:
  /// **'Notifications before class starts'**
  String get notificationChannelDesc;

  /// No description provided for @notificationTitle.
  ///
  /// In en, this message translates to:
  /// **'Class starting in {minutes} min'**
  String notificationTitle(int minutes);

  /// No description provided for @notificationBody.
  ///
  /// In en, this message translates to:
  /// **'{course} @ {room}'**
  String notificationBody(String course, String room);

  /// No description provided for @notificationTime.
  ///
  /// In en, this message translates to:
  /// **'Time: {time}'**
  String notificationTime(String time);

  /// No description provided for @notificationRoom.
  ///
  /// In en, this message translates to:
  /// **'Room: {room}'**
  String notificationRoom(String room);

  /// No description provided for @notificationTeachers.
  ///
  /// In en, this message translates to:
  /// **'Teachers: {teachers}'**
  String notificationTeachers(String teachers);

  /// No description provided for @teachersNotProvided.
  ///
  /// In en, this message translates to:
  /// **'Not provided'**
  String get teachersNotProvided;

  /// No description provided for @enableNextDaySummary.
  ///
  /// In en, this message translates to:
  /// **'Next-day schedule preview'**
  String get enableNextDaySummary;

  /// No description provided for @enableNextDaySummarySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Notify the evening before with tomorrow\'s first class and class count'**
  String get enableNextDaySummarySubtitle;

  /// No description provided for @nextDaySummaryTimeTitle.
  ///
  /// In en, this message translates to:
  /// **'Preview notification time'**
  String get nextDaySummaryTimeTitle;

  /// No description provided for @nextDaySummaryTimeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Send at {time} the day before'**
  String nextDaySummaryTimeSubtitle(String time);

  /// No description provided for @nextDayRemindWhenNoClass.
  ///
  /// In en, this message translates to:
  /// **'Remind when no classes'**
  String get nextDayRemindWhenNoClass;

  /// No description provided for @nextDayRemindWhenNoClassSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Still send a preview notification when tomorrow has no classes'**
  String get nextDayRemindWhenNoClassSubtitle;

  /// No description provided for @nextDayCustomizeTemplates.
  ///
  /// In en, this message translates to:
  /// **'Customize reminder text'**
  String get nextDayCustomizeTemplates;

  /// No description provided for @nextDayCustomizeTemplatesSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Edit title and body; leave blank for defaults'**
  String get nextDayCustomizeTemplatesSubtitle;

  /// No description provided for @nextDayTemplateSheetTitle.
  ///
  /// In en, this message translates to:
  /// **'Next-day reminder text'**
  String get nextDayTemplateSheetTitle;

  /// No description provided for @nextDayWithClassTitleLabel.
  ///
  /// In en, this message translates to:
  /// **'Title (with classes)'**
  String get nextDayWithClassTitleLabel;

  /// No description provided for @nextDayWithClassBodyLabel.
  ///
  /// In en, this message translates to:
  /// **'Body (with classes)'**
  String get nextDayWithClassBodyLabel;

  /// No description provided for @nextDayNoClassTitleLabel.
  ///
  /// In en, this message translates to:
  /// **'Title (no classes)'**
  String get nextDayNoClassTitleLabel;

  /// No description provided for @nextDayNoClassBodyLabel.
  ///
  /// In en, this message translates to:
  /// **'Body (no classes)'**
  String get nextDayNoClassBodyLabel;

  /// No description provided for @nextDayTemplatePlaceholderHint.
  ///
  /// In en, this message translates to:
  /// **'Body with classes: {countToken}, {timeToken}, {dateToken}. No-class body: {dateToken}. Leave blank for defaults.'**
  String nextDayTemplatePlaceholderHint(
    String countToken,
    String timeToken,
    String dateToken,
  );

  /// No description provided for @nextDayTemplateReset.
  ///
  /// In en, this message translates to:
  /// **'Reset to defaults'**
  String get nextDayTemplateReset;

  /// No description provided for @enableCheckInReminder.
  ///
  /// In en, this message translates to:
  /// **'Check-in reminder'**
  String get enableCheckInReminder;

  /// No description provided for @enableCheckInReminderSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Notify at class start time to check in via campus app Bluetooth'**
  String get enableCheckInReminderSubtitle;

  /// No description provided for @checkInDisableConfirm1Title.
  ///
  /// In en, this message translates to:
  /// **'Turn off check-in reminders?'**
  String get checkInDisableConfirm1Title;

  /// No description provided for @checkInDisableConfirm1Content.
  ///
  /// In en, this message translates to:
  /// **'You may miss campus app Bluetooth check-in reminders.'**
  String get checkInDisableConfirm1Content;

  /// No description provided for @checkInDisableConfirm2Title.
  ///
  /// In en, this message translates to:
  /// **'Are you sure?'**
  String get checkInDisableConfirm2Title;

  /// No description provided for @checkInDisableConfirm2Content.
  ///
  /// In en, this message translates to:
  /// **'Without reminders, you may forget to check in on time.'**
  String get checkInDisableConfirm2Content;

  /// No description provided for @checkInDisableConfirm3Title.
  ///
  /// In en, this message translates to:
  /// **'Final confirmation'**
  String get checkInDisableConfirm3Title;

  /// No description provided for @checkInDisableConfirm3Content.
  ///
  /// In en, this message translates to:
  /// **'This will disable all check-in reminders. Continue?'**
  String get checkInDisableConfirm3Content;

  /// No description provided for @actionContinue.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get actionContinue;

  /// No description provided for @actionConfirmDisable.
  ///
  /// In en, this message translates to:
  /// **'Turn off'**
  String get actionConfirmDisable;

  /// No description provided for @actionDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get actionDelete;

  /// No description provided for @deleteSession.
  ///
  /// In en, this message translates to:
  /// **'Delete class'**
  String get deleteSession;

  /// No description provided for @deleteSessionShort.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get deleteSessionShort;

  /// No description provided for @courseColorDefault.
  ///
  /// In en, this message translates to:
  /// **'Default'**
  String get courseColorDefault;

  /// No description provided for @deleteSessionConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete this class session?'**
  String get deleteSessionConfirmTitle;

  /// No description provided for @deleteSessionConfirmContent.
  ///
  /// In en, this message translates to:
  /// **'{course}\n{date} {time}{room}'**
  String deleteSessionConfirmContent(
    String course,
    String date,
    String time,
    String room,
  );

  /// No description provided for @sessionDeleted.
  ///
  /// In en, this message translates to:
  /// **'Class session deleted'**
  String get sessionDeleted;

  /// No description provided for @trayShow.
  ///
  /// In en, this message translates to:
  /// **'Show Orbit'**
  String get trayShow;

  /// No description provided for @trayExit.
  ///
  /// In en, this message translates to:
  /// **'Exit'**
  String get trayExit;

  /// No description provided for @trayHiddenHint.
  ///
  /// In en, this message translates to:
  /// **'Orbit is running in the background. Use the tray icon to show or exit.'**
  String get trayHiddenHint;

  /// No description provided for @notificationCheckInTitle.
  ///
  /// In en, this message translates to:
  /// **'Check in now: {course} @ {room}'**
  String notificationCheckInTitle(String course, String room);

  /// No description provided for @notificationCheckInBody.
  ///
  /// In en, this message translates to:
  /// **'Open the campus app and complete Bluetooth check-in for {course}'**
  String notificationCheckInBody(String course);

  /// No description provided for @notificationNextDayTitle.
  ///
  /// In en, this message translates to:
  /// **'Tomorrow\'s schedule'**
  String get notificationNextDayTitle;

  /// No description provided for @notificationNextDayBody.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 class} other{{count} classes}} tomorrow. First class at {time}.'**
  String notificationNextDayBody(int count, String time);

  /// No description provided for @notificationNextDayNoClassTitle.
  ///
  /// In en, this message translates to:
  /// **'Tomorrow\'s schedule'**
  String get notificationNextDayNoClassTitle;

  /// No description provided for @notificationNextDayNoClassBody.
  ///
  /// In en, this message translates to:
  /// **'No classes scheduled for tomorrow.'**
  String get notificationNextDayNoClassBody;

  /// No description provided for @exportScheduleJson.
  ///
  /// In en, this message translates to:
  /// **'Export JSON backup'**
  String get exportScheduleJson;

  /// No description provided for @exportScheduleXlsx.
  ///
  /// In en, this message translates to:
  /// **'Export as xlsx'**
  String get exportScheduleXlsx;

  /// No description provided for @exportScheduleXlsxSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Export in the same format as import'**
  String get exportScheduleXlsxSubtitle;

  /// No description provided for @exportScheduleIcs.
  ///
  /// In en, this message translates to:
  /// **'Export calendar (.ics)'**
  String get exportScheduleIcs;

  /// No description provided for @exportScheduleIcsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Open in any calendar app; times follow the device time zone'**
  String get exportScheduleIcsSubtitle;

  /// No description provided for @restoreFromBackup.
  ///
  /// In en, this message translates to:
  /// **'Restore from backup'**
  String get restoreFromBackup;

  /// No description provided for @restoreFromBackupSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Import schedule from a JSON backup file'**
  String get restoreFromBackupSubtitle;

  /// No description provided for @exportDone.
  ///
  /// In en, this message translates to:
  /// **'Exported {count, plural, =1{1 class session} other{{count} class sessions}}'**
  String exportDone(int count);

  /// No description provided for @exportFailed.
  ///
  /// In en, this message translates to:
  /// **'Export failed: {error}'**
  String exportFailed(String error);

  /// No description provided for @exportNothingToExport.
  ///
  /// In en, this message translates to:
  /// **'No schedule data to export'**
  String get exportNothingToExport;

  /// No description provided for @restoreConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Restore backup?'**
  String get restoreConfirmTitle;

  /// No description provided for @restoreDone.
  ///
  /// In en, this message translates to:
  /// **'Restored {count, plural, =1{1 class session} other{{count} class sessions}}'**
  String restoreDone(int count);

  /// No description provided for @restoreFailed.
  ///
  /// In en, this message translates to:
  /// **'Restore failed: {error}'**
  String restoreFailed(String error);

  /// No description provided for @backupInvalidFormat.
  ///
  /// In en, this message translates to:
  /// **'Invalid backup file format'**
  String get backupInvalidFormat;

  /// No description provided for @backupUnsupportedVersion.
  ///
  /// In en, this message translates to:
  /// **'Unsupported backup version'**
  String get backupUnsupportedVersion;

  /// No description provided for @addSession.
  ///
  /// In en, this message translates to:
  /// **'Add class'**
  String get addSession;

  /// No description provided for @addSessionTitle.
  ///
  /// In en, this message translates to:
  /// **'Add class'**
  String get addSessionTitle;

  /// No description provided for @fieldDate.
  ///
  /// In en, this message translates to:
  /// **'Date'**
  String get fieldDate;

  /// No description provided for @fieldCourseCode.
  ///
  /// In en, this message translates to:
  /// **'Course code'**
  String get fieldCourseCode;

  /// No description provided for @fieldSection.
  ///
  /// In en, this message translates to:
  /// **'Section'**
  String get fieldSection;

  /// No description provided for @defaultClassType.
  ///
  /// In en, this message translates to:
  /// **'General class'**
  String get defaultClassType;

  /// No description provided for @sessionCreated.
  ///
  /// In en, this message translates to:
  /// **'Class added'**
  String get sessionCreated;

  /// No description provided for @sessionCreateRequiredFields.
  ///
  /// In en, this message translates to:
  /// **'Course name and room are required'**
  String get sessionCreateRequiredFields;

  /// No description provided for @sessionSavedWithOverride.
  ///
  /// In en, this message translates to:
  /// **'Saved. Replaced {count, plural, =1{1 overlapping class} other{{count} overlapping classes}}.'**
  String sessionSavedWithOverride(int count);

  /// No description provided for @importStrategyTitle.
  ///
  /// In en, this message translates to:
  /// **'Duplicate weeks detected'**
  String get importStrategyTitle;

  /// No description provided for @importStrategyMessage.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 week in this import already contains classes.} other{{count} weeks in this import already contain classes.}} Choose how to import them.'**
  String importStrategyMessage(int count);

  /// No description provided for @importStrategyReplaceWeek.
  ///
  /// In en, this message translates to:
  /// **'Replace whole week'**
  String get importStrategyReplaceWeek;

  /// No description provided for @importStrategyReplaceWeekDesc.
  ///
  /// In en, this message translates to:
  /// **'Delete all existing classes in those weeks, then import the new ones.'**
  String get importStrategyReplaceWeekDesc;

  /// No description provided for @importStrategyMerge.
  ///
  /// In en, this message translates to:
  /// **'Merge and overwrite conflicts'**
  String get importStrategyMerge;

  /// No description provided for @importStrategyMergeDesc.
  ///
  /// In en, this message translates to:
  /// **'Keep other classes; replace only those whose time overlaps an imported class.'**
  String get importStrategyMergeDesc;

  /// No description provided for @actionCreate.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get actionCreate;

  /// No description provided for @sessionSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed to save: {error}'**
  String sessionSaveFailed(String error);

  /// No description provided for @sessionDiscardTitle.
  ///
  /// In en, this message translates to:
  /// **'Discard changes?'**
  String get sessionDiscardTitle;

  /// No description provided for @sessionDiscardBody.
  ///
  /// In en, this message translates to:
  /// **'Your edits to this class will be lost.'**
  String get sessionDiscardBody;

  /// No description provided for @sessionDiscardAction.
  ///
  /// In en, this message translates to:
  /// **'Discard'**
  String get sessionDiscardAction;

  /// No description provided for @deleteFailed.
  ///
  /// In en, this message translates to:
  /// **'Delete failed: {error}'**
  String deleteFailed(String error);

  /// No description provided for @languageChangedResynced.
  ///
  /// In en, this message translates to:
  /// **'Language updated and reminders resynced'**
  String get languageChangedResynced;

  /// No description provided for @searchSessions.
  ///
  /// In en, this message translates to:
  /// **'Search classes'**
  String get searchSessions;

  /// No description provided for @searchHint.
  ///
  /// In en, this message translates to:
  /// **'Search by course, room, or teacher'**
  String get searchHint;

  /// No description provided for @searchNoResults.
  ///
  /// In en, this message translates to:
  /// **'No matching classes'**
  String get searchNoResults;

  /// No description provided for @searchFailed.
  ///
  /// In en, this message translates to:
  /// **'Search failed: {error}'**
  String searchFailed(String error);

  /// No description provided for @searchResultsTruncated.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Showing only the first result} other{Showing only the first {count} results}}'**
  String searchResultsTruncated(int count);

  /// No description provided for @gridBatchDeleteFailed.
  ///
  /// In en, this message translates to:
  /// **'Batch delete failed: {error}'**
  String gridBatchDeleteFailed(String error);

  /// No description provided for @clearAllFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed to clear schedule: {error}'**
  String clearAllFailed(String error);

  /// No description provided for @launchAtStartupFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed to update startup setting: {error}'**
  String launchAtStartupFailed(String error);

  /// No description provided for @sectionSchedule.
  ///
  /// In en, this message translates to:
  /// **'Schedule'**
  String get sectionSchedule;

  /// No description provided for @gridDefaultWeekTitle.
  ///
  /// In en, this message translates to:
  /// **'Default week'**
  String get gridDefaultWeekTitle;

  /// No description provided for @gridDefaultWeekSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Which week to show when opening the schedule'**
  String get gridDefaultWeekSubtitle;

  /// No description provided for @gridDefaultWeekSmart.
  ///
  /// In en, this message translates to:
  /// **'Smart'**
  String get gridDefaultWeekSmart;

  /// No description provided for @gridDefaultWeekCurrent.
  ///
  /// In en, this message translates to:
  /// **'This week'**
  String get gridDefaultWeekCurrent;

  /// No description provided for @gridDefaultWeekEarliest.
  ///
  /// In en, this message translates to:
  /// **'Earliest week with classes'**
  String get gridDefaultWeekEarliest;

  /// No description provided for @exportInProgress.
  ///
  /// In en, this message translates to:
  /// **'Exporting…'**
  String get exportInProgress;

  /// No description provided for @importFormatTitle.
  ///
  /// In en, this message translates to:
  /// **'Schedule file format'**
  String get importFormatTitle;

  /// No description provided for @importFormatSubtitle.
  ///
  /// In en, this message translates to:
  /// **'XLSX / CSV course lists and weekly grids'**
  String get importFormatSubtitle;

  /// No description provided for @importFormatColumn.
  ///
  /// In en, this message translates to:
  /// **'Col'**
  String get importFormatColumn;

  /// No description provided for @importFormatField.
  ///
  /// In en, this message translates to:
  /// **'Field'**
  String get importFormatField;

  /// No description provided for @importFormatExample.
  ///
  /// In en, this message translates to:
  /// **'Example'**
  String get importFormatExample;

  /// No description provided for @importFormatClassType.
  ///
  /// In en, this message translates to:
  /// **'Class type'**
  String get importFormatClassType;

  /// No description provided for @importFormatClassTypeExample.
  ///
  /// In en, this message translates to:
  /// **'General class'**
  String get importFormatClassTypeExample;

  /// No description provided for @importFormatRoom.
  ///
  /// In en, this message translates to:
  /// **'Room'**
  String get importFormatRoom;

  /// No description provided for @importFormatRoomExample.
  ///
  /// In en, this message translates to:
  /// **'A001'**
  String get importFormatRoomExample;

  /// No description provided for @importFormatCapacity.
  ///
  /// In en, this message translates to:
  /// **'Capacity'**
  String get importFormatCapacity;

  /// No description provided for @importFormatCapacityExample.
  ///
  /// In en, this message translates to:
  /// **'67'**
  String get importFormatCapacityExample;

  /// No description provided for @importFormatFaculty.
  ///
  /// In en, this message translates to:
  /// **'Faculty'**
  String get importFormatFaculty;

  /// No description provided for @importFormatFacultyExample.
  ///
  /// In en, this message translates to:
  /// **'Example Faculty'**
  String get importFormatFacultyExample;

  /// No description provided for @importFormatDate.
  ///
  /// In en, this message translates to:
  /// **'Date'**
  String get importFormatDate;

  /// No description provided for @importFormatDateExample.
  ///
  /// In en, this message translates to:
  /// **'2026-07-27'**
  String get importFormatDateExample;

  /// No description provided for @importFormatWeekday.
  ///
  /// In en, this message translates to:
  /// **'Weekday'**
  String get importFormatWeekday;

  /// No description provided for @importFormatWeekdayExample.
  ///
  /// In en, this message translates to:
  /// **'1 (Mon) – 7 (Sun)'**
  String get importFormatWeekdayExample;

  /// No description provided for @importFormatCourseName.
  ///
  /// In en, this message translates to:
  /// **'Course name'**
  String get importFormatCourseName;

  /// No description provided for @importFormatCourseNameExample.
  ///
  /// In en, this message translates to:
  /// **'Physics'**
  String get importFormatCourseNameExample;

  /// No description provided for @importFormatCourseCode.
  ///
  /// In en, this message translates to:
  /// **'Course code'**
  String get importFormatCourseCode;

  /// No description provided for @importFormatCourseCodeExample.
  ///
  /// In en, this message translates to:
  /// **'P0721'**
  String get importFormatCourseCodeExample;

  /// No description provided for @importFormatSection.
  ///
  /// In en, this message translates to:
  /// **'Section'**
  String get importFormatSection;

  /// No description provided for @importFormatSectionExample.
  ///
  /// In en, this message translates to:
  /// **'EX1'**
  String get importFormatSectionExample;

  /// No description provided for @importFormatStartTime.
  ///
  /// In en, this message translates to:
  /// **'Start time'**
  String get importFormatStartTime;

  /// No description provided for @importFormatStartTimeExample.
  ///
  /// In en, this message translates to:
  /// **'12:30'**
  String get importFormatStartTimeExample;

  /// No description provided for @importFormatEndTime.
  ///
  /// In en, this message translates to:
  /// **'End time'**
  String get importFormatEndTime;

  /// No description provided for @importFormatEndTimeExample.
  ///
  /// In en, this message translates to:
  /// **'15:20'**
  String get importFormatEndTimeExample;

  /// No description provided for @importFormatTeachers.
  ///
  /// In en, this message translates to:
  /// **'Teachers'**
  String get importFormatTeachers;

  /// No description provided for @importFormatTeachersExample.
  ///
  /// In en, this message translates to:
  /// **'Miku,null'**
  String get importFormatTeachersExample;

  /// No description provided for @importFormatSemester.
  ///
  /// In en, this message translates to:
  /// **'Semester'**
  String get importFormatSemester;

  /// No description provided for @importFormatSemesterExample.
  ///
  /// In en, this message translates to:
  /// **'2606'**
  String get importFormatSemesterExample;

  /// No description provided for @xlsxErrorNoSheet.
  ///
  /// In en, this message translates to:
  /// **'No worksheet found in file'**
  String get xlsxErrorNoSheet;

  /// No description provided for @xlsxErrorEmptySheet.
  ///
  /// In en, this message translates to:
  /// **'Schedule file is empty'**
  String get xlsxErrorEmptySheet;

  /// No description provided for @xlsxErrorNoSessions.
  ///
  /// In en, this message translates to:
  /// **'No class sessions parsed'**
  String get xlsxErrorNoSessions;

  /// No description provided for @xlsxErrorInsufficientColumns.
  ///
  /// In en, this message translates to:
  /// **'Insufficient columns ({detail})'**
  String xlsxErrorInsufficientColumns(String detail);

  /// No description provided for @xlsxErrorInvalidDate.
  ///
  /// In en, this message translates to:
  /// **'Invalid date: {detail}'**
  String xlsxErrorInvalidDate(String detail);

  /// No description provided for @xlsxErrorInvalidTime.
  ///
  /// In en, this message translates to:
  /// **'Invalid time: {detail}'**
  String xlsxErrorInvalidTime(String detail);

  /// No description provided for @reminderSyncFailed.
  ///
  /// In en, this message translates to:
  /// **'Reminder sync failed: {error}'**
  String reminderSyncFailed(String error);

  /// No description provided for @reminderResyncFailedBanner.
  ///
  /// In en, this message translates to:
  /// **'Reminders could not be synced. Tap Resync to try again.'**
  String get reminderResyncFailedBanner;

  /// No description provided for @reminderScheduleVerifyFailed.
  ///
  /// In en, this message translates to:
  /// **'Reminders were saved, but Android did not queue them. Check notification, exact alarm, and battery settings, then resync.'**
  String get reminderScheduleVerifyFailed;

  /// No description provided for @reminderScheduleVerifyFailedBanner.
  ///
  /// In en, this message translates to:
  /// **'Android did not queue any reminders. Check notification, exact alarm, and battery settings, then resync.'**
  String get reminderScheduleVerifyFailedBanner;

  /// No description provided for @reminderScheduledCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 reminder} other{{count} reminders}} scheduled'**
  String reminderScheduledCount(int count);

  /// No description provided for @androidNotificationsEnabled.
  ///
  /// In en, this message translates to:
  /// **'Notifications enabled'**
  String get androidNotificationsEnabled;

  /// No description provided for @androidNotificationsDisabled.
  ///
  /// In en, this message translates to:
  /// **'Notifications disabled'**
  String get androidNotificationsDisabled;

  /// No description provided for @androidExactAlarmsEnabled.
  ///
  /// In en, this message translates to:
  /// **'Exact alarms allowed'**
  String get androidExactAlarmsEnabled;

  /// No description provided for @androidExactAlarmsDisabled.
  ///
  /// In en, this message translates to:
  /// **'Exact alarms not allowed'**
  String get androidExactAlarmsDisabled;

  /// No description provided for @actionUndo.
  ///
  /// In en, this message translates to:
  /// **'Undo'**
  String get actionUndo;

  /// No description provided for @trashTitle.
  ///
  /// In en, this message translates to:
  /// **'Recently deleted'**
  String get trashTitle;

  /// No description provided for @trashSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Deleted classes are kept for 7 days'**
  String get trashSubtitle;

  /// No description provided for @trashEmpty.
  ///
  /// In en, this message translates to:
  /// **'No recently deleted classes'**
  String get trashEmpty;

  /// No description provided for @trashDeletedAt.
  ///
  /// In en, this message translates to:
  /// **'Deleted {time}'**
  String trashDeletedAt(String time);

  /// No description provided for @trashRestoreSelected.
  ///
  /// In en, this message translates to:
  /// **'Restore selected'**
  String get trashRestoreSelected;

  /// No description provided for @trashRestoreAll.
  ///
  /// In en, this message translates to:
  /// **'Restore all'**
  String get trashRestoreAll;

  /// No description provided for @trashEmptyAction.
  ///
  /// In en, this message translates to:
  /// **'Empty trash'**
  String get trashEmptyAction;

  /// No description provided for @trashEmptyConfirm1Title.
  ///
  /// In en, this message translates to:
  /// **'Empty trash?'**
  String get trashEmptyConfirm1Title;

  /// No description provided for @trashEmptyConfirm1Content.
  ///
  /// In en, this message translates to:
  /// **'All recently deleted classes will be permanently removed.'**
  String get trashEmptyConfirm1Content;

  /// No description provided for @trashEmptyConfirm2Title.
  ///
  /// In en, this message translates to:
  /// **'Permanently delete?'**
  String get trashEmptyConfirm2Title;

  /// No description provided for @trashEmptyConfirm2Content.
  ///
  /// In en, this message translates to:
  /// **'This action cannot be undone.'**
  String get trashEmptyConfirm2Content;

  /// No description provided for @trashRestoreResult.
  ///
  /// In en, this message translates to:
  /// **'Restored {restored} and skipped {skipped, plural, =1{1 conflicting class} other{{skipped} conflicting classes}}'**
  String trashRestoreResult(int restored, int skipped);

  /// No description provided for @courseScopeTitle.
  ///
  /// In en, this message translates to:
  /// **'Apply changes to'**
  String get courseScopeTitle;

  /// No description provided for @courseScopeSingle.
  ///
  /// In en, this message translates to:
  /// **'This class only'**
  String get courseScopeSingle;

  /// No description provided for @courseScopeFromSelected.
  ///
  /// In en, this message translates to:
  /// **'This and future classes'**
  String get courseScopeFromSelected;

  /// No description provided for @courseScopeAll.
  ///
  /// In en, this message translates to:
  /// **'All matching classes'**
  String get courseScopeAll;

  /// No description provided for @courseOperationSummary.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 class} other{{count} classes}}, {start} to {end}. {conflicts, plural, =1{1 conflict} other{{conflicts} conflicts}} will be replaced.'**
  String courseOperationSummary(
    int count,
    String start,
    String end,
    int conflicts,
  );

  /// No description provided for @courseBatchUpdated.
  ///
  /// In en, this message translates to:
  /// **'Updated {count, plural, =1{1 class} other{{count} classes}}'**
  String courseBatchUpdated(int count);

  /// No description provided for @courseBatchDeleted.
  ///
  /// In en, this message translates to:
  /// **'Deleted {count, plural, =1{1 class} other{{count} classes}}'**
  String courseBatchDeleted(int count);

  /// No description provided for @backupIncludesSettings.
  ///
  /// In en, this message translates to:
  /// **'Includes appearance, schedule, reminder and course color settings'**
  String get backupIncludesSettings;

  /// No description provided for @restorePreviewSummary.
  ///
  /// In en, this message translates to:
  /// **'Backup v{version} ({count, plural, =1{1 class} other{{count} classes}})\n{start} to {end}'**
  String restorePreviewSummary(
    int version,
    int count,
    String start,
    String end,
  );

  /// No description provided for @restoreCoursesOption.
  ///
  /// In en, this message translates to:
  /// **'Restore classes'**
  String get restoreCoursesOption;

  /// No description provided for @restoreSettingsOption.
  ///
  /// In en, this message translates to:
  /// **'Restore app settings'**
  String get restoreSettingsOption;

  /// No description provided for @restoreModeMerge.
  ///
  /// In en, this message translates to:
  /// **'Merge and replace conflicts'**
  String get restoreModeMerge;

  /// No description provided for @restoreModeReplace.
  ///
  /// In en, this message translates to:
  /// **'Replace current schedule'**
  String get restoreModeReplace;

  /// No description provided for @restoreNothingSelected.
  ///
  /// In en, this message translates to:
  /// **'Select classes or app settings to restore'**
  String get restoreNothingSelected;

  /// No description provided for @restoreSettingsDone.
  ///
  /// In en, this message translates to:
  /// **'App settings restored'**
  String get restoreSettingsDone;

  /// No description provided for @addSessionChoiceTitle.
  ///
  /// In en, this message translates to:
  /// **'Add class'**
  String get addSessionChoiceTitle;

  /// No description provided for @addSingleSession.
  ///
  /// In en, this message translates to:
  /// **'Add one class'**
  String get addSingleSession;

  /// No description provided for @addBatchSessions.
  ///
  /// In en, this message translates to:
  /// **'Add recurring classes'**
  String get addBatchSessions;

  /// No description provided for @batchAddTitle.
  ///
  /// In en, this message translates to:
  /// **'Add recurring classes'**
  String get batchAddTitle;

  /// No description provided for @batchFirstWeekMonday.
  ///
  /// In en, this message translates to:
  /// **'Monday of week 1'**
  String get batchFirstWeekMonday;

  /// No description provided for @batchTotalWeeks.
  ///
  /// In en, this message translates to:
  /// **'Semester length'**
  String get batchTotalWeeks;

  /// No description provided for @batchSelectedWeeks.
  ///
  /// In en, this message translates to:
  /// **'Class weeks'**
  String get batchSelectedWeeks;

  /// No description provided for @batchMeetings.
  ///
  /// In en, this message translates to:
  /// **'Weekly meetings'**
  String get batchMeetings;

  /// No description provided for @batchAddMeeting.
  ///
  /// In en, this message translates to:
  /// **'Add weekly meeting'**
  String get batchAddMeeting;

  /// No description provided for @batchRemoveMeeting.
  ///
  /// In en, this message translates to:
  /// **'Remove meeting'**
  String get batchRemoveMeeting;

  /// No description provided for @batchSelectAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get batchSelectAll;

  /// No description provided for @batchSelectOdd.
  ///
  /// In en, this message translates to:
  /// **'Odd weeks'**
  String get batchSelectOdd;

  /// No description provided for @batchSelectEven.
  ///
  /// In en, this message translates to:
  /// **'Even weeks'**
  String get batchSelectEven;

  /// No description provided for @batchClearWeeks.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get batchClearWeeks;

  /// No description provided for @batchMeetingTitle.
  ///
  /// In en, this message translates to:
  /// **'Meeting {index}'**
  String batchMeetingTitle(int index);

  /// No description provided for @batchWeekOption.
  ///
  /// In en, this message translates to:
  /// **'Week {week}'**
  String batchWeekOption(int week);

  /// No description provided for @batchRequiredFields.
  ///
  /// In en, this message translates to:
  /// **'Enter a course name and a room for every meeting'**
  String get batchRequiredFields;

  /// No description provided for @batchNoWeeks.
  ///
  /// In en, this message translates to:
  /// **'Select at least one class week'**
  String get batchNoWeeks;

  /// No description provided for @batchNoMeetings.
  ///
  /// In en, this message translates to:
  /// **'Add at least one weekly meeting'**
  String get batchNoMeetings;

  /// No description provided for @batchInvalidTime.
  ///
  /// In en, this message translates to:
  /// **'Every meeting must end after it starts'**
  String get batchInvalidTime;

  /// No description provided for @batchMeetingOverlap.
  ///
  /// In en, this message translates to:
  /// **'Weekly meetings on the same day cannot overlap'**
  String get batchMeetingOverlap;

  /// No description provided for @batchPreviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Confirm recurring classes'**
  String get batchPreviewTitle;

  /// No description provided for @batchPreviewSummary.
  ///
  /// In en, this message translates to:
  /// **'{generated, plural, =1{1 class} other{{generated} classes}} will be created. {conflicts, plural, =1{1 existing class conflicts.} other{{conflicts} existing classes conflict.}}'**
  String batchPreviewSummary(int generated, int conflicts);

  /// No description provided for @batchSkipConflicts.
  ///
  /// In en, this message translates to:
  /// **'Skip conflicts'**
  String get batchSkipConflicts;

  /// No description provided for @batchOverwriteConflicts.
  ///
  /// In en, this message translates to:
  /// **'Replace conflicts'**
  String get batchOverwriteConflicts;

  /// No description provided for @batchCreateResult.
  ///
  /// In en, this message translates to:
  /// **'Added {created}, skipped {skipped}, and replaced {overwritten, plural, =1{1 conflicting class} other{{overwritten} conflicting classes}}'**
  String batchCreateResult(int created, int skipped, int overwritten);

  /// No description provided for @courseScopeMeetingFromSelected.
  ///
  /// In en, this message translates to:
  /// **'This meeting from here'**
  String get courseScopeMeetingFromSelected;

  /// No description provided for @courseScopeMeetingAll.
  ///
  /// In en, this message translates to:
  /// **'All weeks of this meeting'**
  String get courseScopeMeetingAll;

  /// No description provided for @courseScopeCourseCommon.
  ///
  /// In en, this message translates to:
  /// **'Common details for the whole course'**
  String get courseScopeCourseCommon;

  /// No description provided for @backToTop.
  ///
  /// In en, this message translates to:
  /// **'Back to top'**
  String get backToTop;

  /// No description provided for @scheduleVerticalScaleTitle.
  ///
  /// In en, this message translates to:
  /// **'Schedule vertical scale'**
  String get scheduleVerticalScaleTitle;

  /// No description provided for @scheduleVerticalScaleSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Reduce the height to fit more of your schedule. Applies to the selected display density; short classes and large text may limit compression to keep names and time labels readable.'**
  String get scheduleVerticalScaleSubtitle;

  /// No description provided for @scheduleVerticalScaleReset.
  ///
  /// In en, this message translates to:
  /// **'Restore defaults'**
  String get scheduleVerticalScaleReset;

  /// No description provided for @customReminders.
  ///
  /// In en, this message translates to:
  /// **'Custom reminder times'**
  String get customReminders;

  /// No description provided for @customRemindersSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Independent times, filters, messages and repetitions'**
  String get customRemindersSubtitle;

  /// No description provided for @reminderStrong.
  ///
  /// In en, this message translates to:
  /// **'Strong alert'**
  String get reminderStrong;

  /// No description provided for @reminderStrongConfig.
  ///
  /// In en, this message translates to:
  /// **'Strong alert settings'**
  String get reminderStrongConfig;

  /// No description provided for @reminderStrongDescription.
  ///
  /// In en, this message translates to:
  /// **'Looping sound; respects system volume, Do Not Disturb and permissions'**
  String get reminderStrongDescription;

  /// No description provided for @reminderCatchUp.
  ///
  /// In en, this message translates to:
  /// **'Catch-up'**
  String get reminderCatchUp;

  /// No description provided for @reminderCatchUpNotice.
  ///
  /// In en, this message translates to:
  /// **'This is a catch-up message, not a real-time reminder.'**
  String get reminderCatchUpNotice;

  /// No description provided for @reminderOriginalTime.
  ///
  /// In en, this message translates to:
  /// **'Originally scheduled'**
  String get reminderOriginalTime;

  /// No description provided for @reminderDeliveredTime.
  ///
  /// In en, this message translates to:
  /// **'Catch-up time'**
  String get reminderDeliveredTime;

  /// No description provided for @reminderAcknowledge.
  ///
  /// In en, this message translates to:
  /// **'Acknowledge'**
  String get reminderAcknowledge;

  /// No description provided for @reminderStop.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get reminderStop;

  /// No description provided for @reminderAdd.
  ///
  /// In en, this message translates to:
  /// **'Add rule'**
  String get reminderAdd;

  /// No description provided for @reminderEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit rule'**
  String get reminderEdit;

  /// No description provided for @reminderCopy.
  ///
  /// In en, this message translates to:
  /// **'Duplicate'**
  String get reminderCopy;

  /// No description provided for @reminderDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get reminderDelete;

  /// No description provided for @reminderSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get reminderSave;

  /// No description provided for @reminderDiscard.
  ///
  /// In en, this message translates to:
  /// **'Discard unsaved changes?'**
  String get reminderDiscard;

  /// No description provided for @reminderKeepEditing.
  ///
  /// In en, this message translates to:
  /// **'Keep editing'**
  String get reminderKeepEditing;

  /// No description provided for @reminderName.
  ///
  /// In en, this message translates to:
  /// **'Rule name'**
  String get reminderName;

  /// No description provided for @reminderBasis.
  ///
  /// In en, this message translates to:
  /// **'Time basis'**
  String get reminderBasis;

  /// No description provided for @reminderStart.
  ///
  /// In en, this message translates to:
  /// **'Course start'**
  String get reminderStart;

  /// No description provided for @reminderEnd.
  ///
  /// In en, this message translates to:
  /// **'Course end'**
  String get reminderEnd;

  /// No description provided for @reminderDate.
  ///
  /// In en, this message translates to:
  /// **'Fixed time on course date'**
  String get reminderDate;

  /// No description provided for @reminderBefore.
  ///
  /// In en, this message translates to:
  /// **'Before'**
  String get reminderBefore;

  /// No description provided for @reminderAfter.
  ///
  /// In en, this message translates to:
  /// **'After'**
  String get reminderAfter;

  /// No description provided for @reminderDays.
  ///
  /// In en, this message translates to:
  /// **'Days'**
  String get reminderDays;

  /// No description provided for @reminderHours.
  ///
  /// In en, this message translates to:
  /// **'Hours'**
  String get reminderHours;

  /// No description provided for @reminderMinutes.
  ///
  /// In en, this message translates to:
  /// **'Minutes'**
  String get reminderMinutes;

  /// No description provided for @reminderSeconds.
  ///
  /// In en, this message translates to:
  /// **'Seconds'**
  String get reminderSeconds;

  /// No description provided for @reminderScope.
  ///
  /// In en, this message translates to:
  /// **'Course scope'**
  String get reminderScope;

  /// No description provided for @reminderAll.
  ///
  /// In en, this message translates to:
  /// **'All courses'**
  String get reminderAll;

  /// No description provided for @reminderSeries.
  ///
  /// In en, this message translates to:
  /// **'Course series'**
  String get reminderSeries;

  /// No description provided for @reminderSessions.
  ///
  /// In en, this message translates to:
  /// **'Individual sessions'**
  String get reminderSessions;

  /// No description provided for @reminderWeekdays.
  ///
  /// In en, this message translates to:
  /// **'Weekday filter'**
  String get reminderWeekdays;

  /// No description provided for @reminderTypes.
  ///
  /// In en, this message translates to:
  /// **'Course type filter'**
  String get reminderTypes;

  /// No description provided for @reminderDateRange.
  ///
  /// In en, this message translates to:
  /// **'Course date range'**
  String get reminderDateRange;

  /// No description provided for @reminderClearFilter.
  ///
  /// In en, this message translates to:
  /// **'Clear date filter'**
  String get reminderClearFilter;

  /// No description provided for @reminderTitle.
  ///
  /// In en, this message translates to:
  /// **'Notification title'**
  String get reminderTitle;

  /// No description provided for @reminderBody.
  ///
  /// In en, this message translates to:
  /// **'Notification message'**
  String get reminderBody;

  /// No description provided for @reminderCount.
  ///
  /// In en, this message translates to:
  /// **'Send count (1–100, including first)'**
  String get reminderCount;

  /// No description provided for @reminderInterval.
  ///
  /// In en, this message translates to:
  /// **'Repeat interval (seconds, at least 1)'**
  String get reminderInterval;

  /// No description provided for @reminderUntilAck.
  ///
  /// In en, this message translates to:
  /// **'Stop on acknowledgement, up to the send count'**
  String get reminderUntilAck;

  /// No description provided for @reminderInherit.
  ///
  /// In en, this message translates to:
  /// **'Use global setting'**
  String get reminderInherit;

  /// No description provided for @reminderNormal.
  ///
  /// In en, this message translates to:
  /// **'Normal alert'**
  String get reminderNormal;

  /// No description provided for @reminderPreview.
  ///
  /// In en, this message translates to:
  /// **'Matching courses and delivery preview'**
  String get reminderPreview;

  /// No description provided for @reminderTimingNotice.
  ///
  /// In en, this message translates to:
  /// **'Times include seconds; the system may delay delivery. New or re-enabled rules only schedule future sends.'**
  String get reminderTimingNotice;

  /// No description provided for @reminderInvalid.
  ///
  /// In en, this message translates to:
  /// **'Check numeric ranges, the required name and invalid placeholders'**
  String get reminderInvalid;

  /// No description provided for @reminderSound.
  ///
  /// In en, this message translates to:
  /// **'Sound'**
  String get reminderSound;

  /// No description provided for @reminderVibration.
  ///
  /// In en, this message translates to:
  /// **'Vibration'**
  String get reminderVibration;

  /// No description provided for @reminderSystemSound.
  ///
  /// In en, this message translates to:
  /// **'Choose system sound'**
  String get reminderSystemSound;

  /// No description provided for @reminderImportSound.
  ///
  /// In en, this message translates to:
  /// **'Import audio (MP3/M4A/WAV, up to 5 MiB)'**
  String get reminderImportSound;

  /// No description provided for @reminderPreviewSound.
  ///
  /// In en, this message translates to:
  /// **'Preview / stop'**
  String get reminderPreviewSound;

  /// No description provided for @reminderOverride.
  ///
  /// In en, this message translates to:
  /// **'Override strong alert settings'**
  String get reminderOverride;

  /// No description provided for @reminderEmpty.
  ///
  /// In en, this message translates to:
  /// **'No custom reminder rules yet'**
  String get reminderEmpty;

  /// No description provided for @reminderSoundFallback.
  ///
  /// In en, this message translates to:
  /// **'Missing or unsupported sound replaced with the system default.'**
  String get reminderSoundFallback;

  /// No description provided for @reminderMaintenanceFailed.
  ///
  /// In en, this message translates to:
  /// **'Background maintenance registration failed. Later reminders may not be queued after exit. Please retry.'**
  String get reminderMaintenanceFailed;

  /// No description provided for @reminderStrongDegraded.
  ///
  /// In en, this message translates to:
  /// **'Strong playback was unavailable; the normal notification was retained. Check system restrictions and sound settings.'**
  String get reminderStrongDegraded;

  /// No description provided for @reminderVariableLabels.
  ///
  /// In en, this message translates to:
  /// **'Course|Room|Course date|Weekday|Start time|End time|Teachers|Course code|Send index|Total count|Scheduled time'**
  String get reminderVariableLabels;

  /// No description provided for @reminderWeekdayNames.
  ///
  /// In en, this message translates to:
  /// **'Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday'**
  String get reminderWeekdayNames;

  /// No description provided for @reminderDiscardAction.
  ///
  /// In en, this message translates to:
  /// **'Discard changes'**
  String get reminderDiscardAction;

  /// No description provided for @reminderAudioInvalid.
  ///
  /// In en, this message translates to:
  /// **'The audio cannot be played, or its format or size is unsupported.'**
  String get reminderAudioInvalid;

  /// No description provided for @reminderDateOffset.
  ///
  /// In en, this message translates to:
  /// **'Course date offset'**
  String get reminderDateOffset;

  /// No description provided for @reminderSameDay.
  ///
  /// In en, this message translates to:
  /// **'Course day'**
  String get reminderSameDay;

  /// No description provided for @reminderFixedTime.
  ///
  /// In en, this message translates to:
  /// **'Fixed time (hour / minute / second)'**
  String get reminderFixedTime;

  /// No description provided for @reminderFilterWeekdays.
  ///
  /// In en, this message translates to:
  /// **'Mon|Tue|Wed|Thu|Fri|Sat|Sun'**
  String get reminderFilterWeekdays;

  /// No description provided for @reminderPreviousDay.
  ///
  /// In en, this message translates to:
  /// **'Previous day'**
  String get reminderPreviousDay;

  /// No description provided for @reminderNextDay.
  ///
  /// In en, this message translates to:
  /// **'Next day'**
  String get reminderNextDay;

  /// No description provided for @scheduleFitPage.
  ///
  /// In en, this message translates to:
  /// **'Fit to page'**
  String get scheduleFitPage;

  /// No description provided for @scheduleFitPageHint.
  ///
  /// In en, this message translates to:
  /// **'Show 08:00–22:00 in full. Course text may be hidden; select a course for details.'**
  String get scheduleFitPageHint;

  /// No description provided for @themeMulticolor.
  ///
  /// In en, this message translates to:
  /// **'Multicolor palette'**
  String get themeMulticolor;

  /// No description provided for @themeSchemeNames.
  ///
  /// In en, this message translates to:
  /// **'Vibrant|Expressive|Rainbow|Fruit salad|Content|Fidelity|Neutral|Monochrome'**
  String get themeSchemeNames;

  /// No description provided for @templateLeadMinutes.
  ///
  /// In en, this message translates to:
  /// **'Lead minutes'**
  String get templateLeadMinutes;

  /// No description provided for @templateCourseCount.
  ///
  /// In en, this message translates to:
  /// **'Course count'**
  String get templateCourseCount;

  /// No description provided for @palettePrimary.
  ///
  /// In en, this message translates to:
  /// **'Primary color'**
  String get palettePrimary;

  /// No description provided for @paletteSecondary.
  ///
  /// In en, this message translates to:
  /// **'Secondary color'**
  String get paletteSecondary;

  /// No description provided for @paletteTertiary.
  ///
  /// In en, this message translates to:
  /// **'Third color'**
  String get paletteTertiary;

  /// No description provided for @paletteColors.
  ///
  /// In en, this message translates to:
  /// **'Course palette'**
  String get paletteColors;

  /// No description provided for @paletteCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom combination'**
  String get paletteCustom;

  /// No description provided for @paletteDuplicate.
  ///
  /// In en, this message translates to:
  /// **'This color is already in the palette'**
  String get paletteDuplicate;

  /// No description provided for @paletteUsePrimary.
  ///
  /// In en, this message translates to:
  /// **'Use as primary'**
  String get paletteUsePrimary;

  /// No description provided for @paletteUseSecondary.
  ///
  /// In en, this message translates to:
  /// **'Use as secondary'**
  String get paletteUseSecondary;

  /// No description provided for @paletteUseTertiary.
  ///
  /// In en, this message translates to:
  /// **'Use as third color'**
  String get paletteUseTertiary;

  /// No description provided for @paletteMoveEarlier.
  ///
  /// In en, this message translates to:
  /// **'Move earlier'**
  String get paletteMoveEarlier;

  /// No description provided for @paletteMoveLater.
  ///
  /// In en, this message translates to:
  /// **'Move later'**
  String get paletteMoveLater;

  /// No description provided for @paletteReset.
  ///
  /// In en, this message translates to:
  /// **'Reset multicolor settings?'**
  String get paletteReset;

  /// No description provided for @palettePreview.
  ///
  /// In en, this message translates to:
  /// **'Preview'**
  String get palettePreview;

  /// No description provided for @paletteSingle.
  ///
  /// In en, this message translates to:
  /// **'Single color'**
  String get paletteSingle;

  /// No description provided for @paletteMode.
  ///
  /// In en, this message translates to:
  /// **'Interface colors'**
  String get paletteMode;

  /// No description provided for @paletteAutomatic.
  ///
  /// In en, this message translates to:
  /// **'Automatic from scheme'**
  String get paletteAutomatic;

  /// No description provided for @notificationWarning.
  ///
  /// In en, this message translates to:
  /// **'Notification permission is off. Reminders cannot be delivered.'**
  String get notificationWarning;

  /// No description provided for @notificationOpen.
  ///
  /// In en, this message translates to:
  /// **'Enable notifications'**
  String get notificationOpen;

  /// No description provided for @notificationIgnore.
  ///
  /// In en, this message translates to:
  /// **'Ignore and do not show again'**
  String get notificationIgnore;

  /// No description provided for @notificationIgnoreTitle.
  ///
  /// In en, this message translates to:
  /// **'Ignore the notification warning?'**
  String get notificationIgnoreTitle;

  /// No description provided for @notificationIgnoreBody.
  ///
  /// In en, this message translates to:
  /// **'Without notification permission, reminders will not work. You can restore this warning in Settings.'**
  String get notificationIgnoreBody;

  /// No description provided for @notificationIgnoreConfirm.
  ///
  /// In en, this message translates to:
  /// **'Confirm ignore'**
  String get notificationIgnoreConfirm;

  /// No description provided for @notificationRestore.
  ///
  /// In en, this message translates to:
  /// **'Show permission warnings'**
  String get notificationRestore;

  /// No description provided for @notificationRestoreDescription.
  ///
  /// In en, this message translates to:
  /// **'Warn when notifications are disabled on this device'**
  String get notificationRestoreDescription;

  /// No description provided for @notificationCheckFailed.
  ///
  /// In en, this message translates to:
  /// **'Unable to check notification permission'**
  String get notificationCheckFailed;

  /// No description provided for @notificationAllowed.
  ///
  /// In en, this message translates to:
  /// **'Notifications enabled'**
  String get notificationAllowed;

  /// No description provided for @notificationPermissions.
  ///
  /// In en, this message translates to:
  /// **'Notification permission'**
  String get notificationPermissions;

  /// No description provided for @strongTargets.
  ///
  /// In en, this message translates to:
  /// **'Apply strong reminders to'**
  String get strongTargets;

  /// No description provided for @strongClassLead.
  ///
  /// In en, this message translates to:
  /// **'Before class'**
  String get strongClassLead;

  /// No description provided for @strongCheckIn.
  ///
  /// In en, this message translates to:
  /// **'Check-in'**
  String get strongCheckIn;

  /// No description provided for @strongSummary.
  ///
  /// In en, this message translates to:
  /// **'Next-day summary'**
  String get strongSummary;

  /// No description provided for @strongCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom rules'**
  String get strongCustom;

  /// No description provided for @strongCourses.
  ///
  /// In en, this message translates to:
  /// **'Course range'**
  String get strongCourses;

  /// No description provided for @strongAllRules.
  ///
  /// In en, this message translates to:
  /// **'All inherited rules, including future rules'**
  String get strongAllRules;

  /// No description provided for @strongRuleOverrideNotice.
  ///
  /// In en, this message translates to:
  /// **'Rules explicitly set to Strong or Normal take priority over these selections.'**
  String get strongRuleOverrideNotice;

  /// No description provided for @strongSummaryNotice.
  ///
  /// In en, this message translates to:
  /// **'With a limited course range, the summary is strong only if it includes a selected course.'**
  String get strongSummaryNotice;

  /// No description provided for @settingsNavigationGroup.
  ///
  /// In en, this message translates to:
  /// **'Navigation'**
  String get settingsNavigationGroup;

  /// No description provided for @settingsLayoutGroup.
  ///
  /// In en, this message translates to:
  /// **'Schedule layout'**
  String get settingsLayoutGroup;

  /// No description provided for @settingsMaintenanceGroup.
  ///
  /// In en, this message translates to:
  /// **'Permissions and maintenance'**
  String get settingsMaintenanceGroup;

  /// No description provided for @settingsDangerGroup.
  ///
  /// In en, this message translates to:
  /// **'Delete data'**
  String get settingsDangerGroup;

  /// No description provided for @settingsDiagnosticsGroup.
  ///
  /// In en, this message translates to:
  /// **'Diagnostics'**
  String get settingsDiagnosticsGroup;

  /// No description provided for @settingsBackupGroup.
  ///
  /// In en, this message translates to:
  /// **'Backup and export'**
  String get settingsBackupGroup;

  /// No description provided for @paletteEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit color'**
  String get paletteEdit;

  /// No description provided for @paletteHint.
  ///
  /// In en, this message translates to:
  /// **'Tap a color for actions. Long press to delete.'**
  String get paletteHint;

  /// No description provided for @actionConfirm.
  ///
  /// In en, this message translates to:
  /// **'Confirm'**
  String get actionConfirm;

  /// No description provided for @paletteTonalSpot.
  ///
  /// In en, this message translates to:
  /// **'Tonal spot'**
  String get paletteTonalSpot;

  /// No description provided for @paletteHue.
  ///
  /// In en, this message translates to:
  /// **'Hue'**
  String get paletteHue;

  /// No description provided for @paletteChroma.
  ///
  /// In en, this message translates to:
  /// **'Color intensity'**
  String get paletteChroma;

  /// No description provided for @paletteTone.
  ///
  /// In en, this message translates to:
  /// **'Lightness'**
  String get paletteTone;

  /// No description provided for @paletteScheme.
  ///
  /// In en, this message translates to:
  /// **'Color scheme'**
  String get paletteScheme;

  /// No description provided for @paletteSchemeDescriptions.
  ///
  /// In en, this message translates to:
  /// **'Soft, coordinated hues|Vivid contrasting hues|Rotated expressive triad|Balanced three-hue spectrum|Fresh adjacent hues|Seed-led gentle contrast|Seed-led complementary contrast|Low saturation, subtle differences|Grayscale, no hue contrast'**
  String get paletteSchemeDescriptions;

  /// No description provided for @androidEnhancedReminder.
  ///
  /// In en, this message translates to:
  /// **'Enhanced reminder mode'**
  String get androidEnhancedReminder;

  /// No description provided for @androidEnhancedReminderSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Keeps a quiet ongoing notification while future reminders exist to improve reliability on some phones.'**
  String get androidEnhancedReminderSubtitle;

  /// No description provided for @androidEnhancedReminderLimit.
  ///
  /// In en, this message translates to:
  /// **'A real force stop still prevents Android from delivering alarms until Orbit is opened again.'**
  String get androidEnhancedReminderLimit;

  /// No description provided for @androidEnhancedReminderChannel.
  ///
  /// In en, this message translates to:
  /// **'Reminder reliability'**
  String get androidEnhancedReminderChannel;

  /// No description provided for @androidEnhancedReminderNotificationTitle.
  ///
  /// In en, this message translates to:
  /// **'Enhanced reminders enabled'**
  String get androidEnhancedReminderNotificationTitle;

  /// No description provided for @androidEnhancedReminderNotificationBody.
  ///
  /// In en, this message translates to:
  /// **'Orbit is protecting future course reminders.'**
  String get androidEnhancedReminderNotificationBody;

  /// No description provided for @androidEnhancedReminderDisable.
  ///
  /// In en, this message translates to:
  /// **'Turn off'**
  String get androidEnhancedReminderDisable;

  /// No description provided for @androidOriginOsSettings.
  ///
  /// In en, this message translates to:
  /// **'System background settings'**
  String get androidOriginOsSettings;

  /// No description provided for @androidOriginOsSettingsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'In system settings, allow autostart and remove background battery restrictions. If available, lock Orbit in Recents.'**
  String get androidOriginOsSettingsSubtitle;

  /// No description provided for @androidForcedStopDetected.
  ///
  /// In en, this message translates to:
  /// **'Orbit was force-stopped'**
  String get androidForcedStopDetected;

  /// No description provided for @androidForcedStopDetectedSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Force-stopping Orbit cancels its scheduled alarms. Check the background settings below, then run the one-minute test again.'**
  String get androidForcedStopDetectedSubtitle;

  /// No description provided for @androidReminderReliability.
  ///
  /// In en, this message translates to:
  /// **'Reminder registration'**
  String get androidReminderReliability;

  /// No description provided for @androidReminderReliabilityStatus.
  ///
  /// In en, this message translates to:
  /// **'Android has registered {registered} of {stored, plural, =1{1 future reminder} other{{stored} future reminders}}.'**
  String androidReminderReliabilityStatus(int registered, int stored);

  /// No description provided for @androidReminderDiagnostics.
  ///
  /// In en, this message translates to:
  /// **'Reminder diagnostics'**
  String get androidReminderDiagnostics;

  /// No description provided for @androidReminderDiagnosticsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No native reminder events recorded yet.'**
  String get androidReminderDiagnosticsEmpty;

  /// No description provided for @courseIconSchool.
  ///
  /// In en, this message translates to:
  /// **'School'**
  String get courseIconSchool;

  /// No description provided for @courseIconCalculate.
  ///
  /// In en, this message translates to:
  /// **'Calculation'**
  String get courseIconCalculate;

  /// No description provided for @courseIconFunctions.
  ///
  /// In en, this message translates to:
  /// **'Mathematics'**
  String get courseIconFunctions;

  /// No description provided for @courseIconCode.
  ///
  /// In en, this message translates to:
  /// **'Programming'**
  String get courseIconCode;

  /// No description provided for @courseIconTerminal.
  ///
  /// In en, this message translates to:
  /// **'Terminal'**
  String get courseIconTerminal;

  /// No description provided for @courseIconMemory.
  ///
  /// In en, this message translates to:
  /// **'Computer hardware'**
  String get courseIconMemory;

  /// No description provided for @courseIconScience.
  ///
  /// In en, this message translates to:
  /// **'Lab science'**
  String get courseIconScience;

  /// No description provided for @courseIconBiotech.
  ///
  /// In en, this message translates to:
  /// **'Biotechnology'**
  String get courseIconBiotech;

  /// No description provided for @courseIconArchitecture.
  ///
  /// In en, this message translates to:
  /// **'Architecture'**
  String get courseIconArchitecture;

  /// No description provided for @courseIconRocketLaunch.
  ///
  /// In en, this message translates to:
  /// **'Aerospace'**
  String get courseIconRocketLaunch;

  /// No description provided for @courseIconAnalytics.
  ///
  /// In en, this message translates to:
  /// **'Data analysis'**
  String get courseIconAnalytics;

  /// No description provided for @courseIconLaptopMac.
  ///
  /// In en, this message translates to:
  /// **'Laptop'**
  String get courseIconLaptopMac;

  /// No description provided for @courseIconBuild.
  ///
  /// In en, this message translates to:
  /// **'Engineering'**
  String get courseIconBuild;

  /// No description provided for @courseIconMenuBook.
  ///
  /// In en, this message translates to:
  /// **'Textbook'**
  String get courseIconMenuBook;

  /// No description provided for @courseIconAutoStories.
  ///
  /// In en, this message translates to:
  /// **'Literature'**
  String get courseIconAutoStories;

  /// No description provided for @courseIconTranslate.
  ///
  /// In en, this message translates to:
  /// **'Languages'**
  String get courseIconTranslate;

  /// No description provided for @courseIconHistoryEdu.
  ///
  /// In en, this message translates to:
  /// **'History'**
  String get courseIconHistoryEdu;

  /// No description provided for @courseIconEditNote.
  ///
  /// In en, this message translates to:
  /// **'Writing'**
  String get courseIconEditNote;

  /// No description provided for @courseIconPsychology.
  ///
  /// In en, this message translates to:
  /// **'Psychology'**
  String get courseIconPsychology;

  /// No description provided for @courseIconPublic.
  ///
  /// In en, this message translates to:
  /// **'Global studies'**
  String get courseIconPublic;

  /// No description provided for @courseIconGavel.
  ///
  /// In en, this message translates to:
  /// **'Law'**
  String get courseIconGavel;

  /// No description provided for @courseIconAccountBalance.
  ///
  /// In en, this message translates to:
  /// **'Institutions'**
  String get courseIconAccountBalance;

  /// No description provided for @courseIconLightbulb.
  ///
  /// In en, this message translates to:
  /// **'Ideas'**
  String get courseIconLightbulb;

  /// No description provided for @courseIconPalette.
  ///
  /// In en, this message translates to:
  /// **'Art'**
  String get courseIconPalette;

  /// No description provided for @courseIconMusicNote.
  ///
  /// In en, this message translates to:
  /// **'Music'**
  String get courseIconMusicNote;

  /// No description provided for @courseIconCameraAlt.
  ///
  /// In en, this message translates to:
  /// **'Photography'**
  String get courseIconCameraAlt;

  /// No description provided for @courseIconVideocam.
  ///
  /// In en, this message translates to:
  /// **'Video'**
  String get courseIconVideocam;

  /// No description provided for @courseIconMic.
  ///
  /// In en, this message translates to:
  /// **'Speaking'**
  String get courseIconMic;

  /// No description provided for @courseIconSportsBasketball.
  ///
  /// In en, this message translates to:
  /// **'Basketball'**
  String get courseIconSportsBasketball;

  /// No description provided for @courseIconFitnessCenter.
  ///
  /// In en, this message translates to:
  /// **'Fitness'**
  String get courseIconFitnessCenter;

  /// No description provided for @courseIconMedicalServices.
  ///
  /// In en, this message translates to:
  /// **'Medicine'**
  String get courseIconMedicalServices;

  /// No description provided for @courseIconEco.
  ///
  /// In en, this message translates to:
  /// **'Environment'**
  String get courseIconEco;

  /// No description provided for @courseIconGroups.
  ///
  /// In en, this message translates to:
  /// **'Group work'**
  String get courseIconGroups;

  /// No description provided for @courseIconCampaign.
  ///
  /// In en, this message translates to:
  /// **'Announcements'**
  String get courseIconCampaign;

  /// No description provided for @courseIconQuiz.
  ///
  /// In en, this message translates to:
  /// **'Quiz'**
  String get courseIconQuiz;

  /// No description provided for @courseIconStar.
  ///
  /// In en, this message translates to:
  /// **'Favorite'**
  String get courseIconStar;

  /// No description provided for @backgroundLightFade.
  ///
  /// In en, this message translates to:
  /// **'Light mode fade'**
  String get backgroundLightFade;

  /// No description provided for @backgroundDarkDimming.
  ///
  /// In en, this message translates to:
  /// **'Dark mode dimming'**
  String get backgroundDarkDimming;

  /// No description provided for @backgroundTextProtectionHint.
  ///
  /// In en, this message translates to:
  /// **'Adds soft text shadows when the wallpaper overlay is below 30%.'**
  String get backgroundTextProtectionHint;

  /// No description provided for @widgetPinAdded.
  ///
  /// In en, this message translates to:
  /// **'Widget added to your home screen.'**
  String get widgetPinAdded;

  /// No description provided for @widgetPinChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking widget placement'**
  String get widgetPinChecking;

  /// No description provided for @widgetPinGuideTitle.
  ///
  /// In en, this message translates to:
  /// **'Add from the home screen'**
  String get widgetPinGuideTitle;

  /// No description provided for @widgetPinGuideInstructions.
  ///
  /// In en, this message translates to:
  /// **'Some launchers limit in-app widget placement. Pinch with two fingers or touch and hold an empty area on your home screen, open Widgets, then search for Orbit.'**
  String get widgetPinGuideInstructions;

  /// No description provided for @widgetPinPermissionsHint.
  ///
  /// In en, this message translates to:
  /// **'In App info, check the home screen shortcuts or widget permission if available.'**
  String get widgetPinPermissionsHint;

  /// No description provided for @widgetPinOpenAppInfo.
  ///
  /// In en, this message translates to:
  /// **'Open app info'**
  String get widgetPinOpenAppInfo;

  /// No description provided for @widgetPinAppInfoUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t open App info. Go to Settings → Apps → Orbit.'**
  String get widgetPinAppInfoUnavailable;

  /// No description provided for @widgetPreviewRemaining.
  ///
  /// In en, this message translates to:
  /// **'1/1 left'**
  String get widgetPreviewRemaining;

  /// No description provided for @widgetPreviewDeadlineCount.
  ///
  /// In en, this message translates to:
  /// **'1 DDL'**
  String get widgetPreviewDeadlineCount;

  /// No description provided for @widgetPreviewDeadlineName.
  ///
  /// In en, this message translates to:
  /// **'Lab 4 report'**
  String get widgetPreviewDeadlineName;

  /// No description provided for @deadlineMidnightHint.
  ///
  /// In en, this message translates to:
  /// **'A deadline at 00:00 appears on the selected date in your schedule. Move it one minute earlier to 23:59 on the previous day?'**
  String get deadlineMidnightHint;

  /// No description provided for @deadlineShiftMidnight.
  ///
  /// In en, this message translates to:
  /// **'Move to 23:59 on the previous day'**
  String get deadlineShiftMidnight;

  /// No description provided for @wemustMoodleShiftMidnight.
  ///
  /// In en, this message translates to:
  /// **'Move midnight deadlines one minute earlier'**
  String get wemustMoodleShiftMidnight;

  /// No description provided for @upcomingPullRefreshTitle.
  ///
  /// In en, this message translates to:
  /// **'Pull-to-refresh'**
  String get upcomingPullRefreshTitle;

  /// No description provided for @upcomingPullRefreshSetting.
  ///
  /// In en, this message translates to:
  /// **'Upcoming pull-to-refresh'**
  String get upcomingPullRefreshSetting;

  /// No description provided for @upcomingPullRefreshAsk.
  ///
  /// In en, this message translates to:
  /// **'Ask on first refresh'**
  String get upcomingPullRefreshAsk;

  /// No description provided for @upcomingPullRefreshOnly.
  ///
  /// In en, this message translates to:
  /// **'Refresh page only'**
  String get upcomingPullRefreshOnly;

  /// No description provided for @upcomingPullRefreshAndSync.
  ///
  /// In en, this message translates to:
  /// **'Refresh and sync'**
  String get upcomingPullRefreshAndSync;

  /// No description provided for @upcomingPullRefreshSaved.
  ///
  /// In en, this message translates to:
  /// **'You can change this anytime in Settings.'**
  String get upcomingPullRefreshSaved;

  /// No description provided for @upcomingPullRefreshSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t save the pull-to-refresh preference.'**
  String get upcomingPullRefreshSaveFailed;

  /// No description provided for @wemustHideStudentIdentity.
  ///
  /// In en, this message translates to:
  /// **'Hide personal information'**
  String get wemustHideStudentIdentity;

  /// No description provided for @wemustShowStudentIdentity.
  ///
  /// In en, this message translates to:
  /// **'Show personal information'**
  String get wemustShowStudentIdentity;

  /// No description provided for @webdavTitle.
  ///
  /// In en, this message translates to:
  /// **'WebDAV sync'**
  String get webdavTitle;

  /// No description provided for @webdavEntrySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Sync across devices using your own WebDAV server'**
  String get webdavEntrySubtitle;

  /// No description provided for @webdavIntro.
  ///
  /// In en, this message translates to:
  /// **'Sync with Jianguoyun, a NAS, Nextcloud, or Alist. Your data stays on your chosen server, with no Orbit account required.'**
  String get webdavIntro;

  /// No description provided for @webdavPresetJianguoyun.
  ///
  /// In en, this message translates to:
  /// **'Jianguoyun'**
  String get webdavPresetJianguoyun;

  /// No description provided for @webdavPresetNextcloud.
  ///
  /// In en, this message translates to:
  /// **'Nextcloud'**
  String get webdavPresetNextcloud;

  /// No description provided for @webdavPresetAlist.
  ///
  /// In en, this message translates to:
  /// **'Alist'**
  String get webdavPresetAlist;

  /// No description provided for @webdavPresetCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get webdavPresetCustom;

  /// No description provided for @webdavJianguoyunHint.
  ///
  /// In en, this message translates to:
  /// **'For Jianguoyun, generate an app password in Security Options on the website. Use that password here and keep your account password private.'**
  String get webdavJianguoyunHint;

  /// No description provided for @webdavServerUrl.
  ///
  /// In en, this message translates to:
  /// **'Server URL'**
  String get webdavServerUrl;

  /// No description provided for @webdavRemotePath.
  ///
  /// In en, this message translates to:
  /// **'Remote folder'**
  String get webdavRemotePath;

  /// No description provided for @webdavUsername.
  ///
  /// In en, this message translates to:
  /// **'Username'**
  String get webdavUsername;

  /// No description provided for @webdavPassword.
  ///
  /// In en, this message translates to:
  /// **'Password or app password'**
  String get webdavPassword;

  /// No description provided for @webdavShowPassword.
  ///
  /// In en, this message translates to:
  /// **'Show password'**
  String get webdavShowPassword;

  /// No description provided for @webdavHidePassword.
  ///
  /// In en, this message translates to:
  /// **'Hide password'**
  String get webdavHidePassword;

  /// No description provided for @webdavAllowHttp.
  ///
  /// In en, this message translates to:
  /// **'Allow unencrypted HTTP'**
  String get webdavAllowHttp;

  /// No description provided for @webdavHttpHint.
  ///
  /// In en, this message translates to:
  /// **'Only for a NAS on a trusted local network. HTTP sends your credentials and data unencrypted.'**
  String get webdavHttpHint;

  /// No description provided for @webdavHttpRequired.
  ///
  /// In en, this message translates to:
  /// **'Enable unencrypted HTTP to use this address.'**
  String get webdavHttpRequired;

  /// No description provided for @webdavTestConnection.
  ///
  /// In en, this message translates to:
  /// **'Test connection'**
  String get webdavTestConnection;

  /// No description provided for @webdavConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect and sync'**
  String get webdavConnect;

  /// No description provided for @webdavConnectionSucceeded.
  ///
  /// In en, this message translates to:
  /// **'Connection successful'**
  String get webdavConnectionSucceeded;

  /// No description provided for @webdavInvalidConfig.
  ///
  /// In en, this message translates to:
  /// **'Check the server URL, remote folder, and username.'**
  String get webdavInvalidConfig;

  /// No description provided for @webdavUnauthorized.
  ///
  /// In en, this message translates to:
  /// **'Check your username or app password.'**
  String get webdavUnauthorized;

  /// No description provided for @webdavForbidden.
  ///
  /// In en, this message translates to:
  /// **'Access denied. Check that you can write to the remote folder.'**
  String get webdavForbidden;

  /// No description provided for @webdavRateLimited.
  ///
  /// In en, this message translates to:
  /// **'Too many requests. Try again later.'**
  String get webdavRateLimited;

  /// No description provided for @webdavNetworkError.
  ///
  /// In en, this message translates to:
  /// **'The server could not be reached or the connection timed out. Check your network and try again.'**
  String get webdavNetworkError;

  /// No description provided for @webdavNotFound.
  ///
  /// In en, this message translates to:
  /// **'The WebDAV address, folder, or snapshot could not be found.'**
  String get webdavNotFound;

  /// No description provided for @webdavConflictError.
  ///
  /// In en, this message translates to:
  /// **'WebDAV could not update the current cloud version. Refresh and try again.'**
  String get webdavConflictError;

  /// No description provided for @webdavServerError.
  ///
  /// In en, this message translates to:
  /// **'The WebDAV server is unavailable. Try again later.'**
  String get webdavServerError;

  /// No description provided for @webdavInvalidData.
  ///
  /// In en, this message translates to:
  /// **'The WebDAV server returned data Orbit could not read.'**
  String get webdavInvalidData;

  /// No description provided for @webdavOperationFailed.
  ///
  /// In en, this message translates to:
  /// **'The WebDAV operation failed. Try again.'**
  String get webdavOperationFailed;

  /// No description provided for @webdavSyncNow.
  ///
  /// In en, this message translates to:
  /// **'Sync now'**
  String get webdavSyncNow;

  /// No description provided for @webdavLastSync.
  ///
  /// In en, this message translates to:
  /// **'Last sync: {time}'**
  String webdavLastSync(String time);

  /// No description provided for @webdavNeverSynced.
  ///
  /// In en, this message translates to:
  /// **'Not synced yet'**
  String get webdavNeverSynced;

  /// No description provided for @webdavPending.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 change waiting to upload} other{{count} changes waiting to upload}}'**
  String webdavPending(int count);

  /// No description provided for @webdavConflictCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 conflict} other{{count} conflicts}}'**
  String webdavConflictCount(int count);

  /// No description provided for @webdavSyncing.
  ///
  /// In en, this message translates to:
  /// **'Syncing…'**
  String get webdavSyncing;

  /// No description provided for @webdavSynced.
  ///
  /// In en, this message translates to:
  /// **'Up to date'**
  String get webdavSynced;

  /// No description provided for @webdavOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get webdavOffline;

  /// No description provided for @webdavSyncFailed.
  ///
  /// In en, this message translates to:
  /// **'Sync failed'**
  String get webdavSyncFailed;

  /// No description provided for @webdavHasConflicts.
  ///
  /// In en, this message translates to:
  /// **'Conflicts'**
  String get webdavHasConflicts;

  /// No description provided for @webdavSyncContent.
  ///
  /// In en, this message translates to:
  /// **'Sync content'**
  String get webdavSyncContent;

  /// No description provided for @webdavSyncPreferences.
  ///
  /// In en, this message translates to:
  /// **'Sync preferences'**
  String get webdavSyncPreferences;

  /// No description provided for @webdavAutoSync.
  ///
  /// In en, this message translates to:
  /// **'Automatic sync'**
  String get webdavAutoSync;

  /// No description provided for @webdavSyncOnStartup.
  ///
  /// In en, this message translates to:
  /// **'When Orbit starts'**
  String get webdavSyncOnStartup;

  /// No description provided for @webdavSyncOnResume.
  ///
  /// In en, this message translates to:
  /// **'When Orbit returns to the foreground'**
  String get webdavSyncOnResume;

  /// No description provided for @webdavSyncOnLocalChange.
  ///
  /// In en, this message translates to:
  /// **'After local changes'**
  String get webdavSyncOnLocalChange;

  /// No description provided for @webdavSyncOnNetworkRestored.
  ///
  /// In en, this message translates to:
  /// **'When the network reconnects'**
  String get webdavSyncOnNetworkRestored;

  /// No description provided for @webdavWifiOnly.
  ///
  /// In en, this message translates to:
  /// **'Wi-Fi only'**
  String get webdavWifiOnly;

  /// No description provided for @webdavWifiOnlyHint.
  ///
  /// In en, this message translates to:
  /// **'Ethernet also qualifies on desktop.'**
  String get webdavWifiOnlyHint;

  /// No description provided for @webdavAutoSyncSettingsFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load automatic sync settings.'**
  String get webdavAutoSyncSettingsFailed;

  /// No description provided for @webdavSnapshots.
  ///
  /// In en, this message translates to:
  /// **'Cloud snapshots'**
  String get webdavSnapshots;

  /// No description provided for @webdavCreateSnapshot.
  ///
  /// In en, this message translates to:
  /// **'Create cloud snapshot'**
  String get webdavCreateSnapshot;

  /// No description provided for @webdavManageSnapshots.
  ///
  /// In en, this message translates to:
  /// **'Manage and restore snapshots'**
  String get webdavManageSnapshots;

  /// No description provided for @webdavSnapshotCreated.
  ///
  /// In en, this message translates to:
  /// **'Cloud snapshot created'**
  String get webdavSnapshotCreated;

  /// No description provided for @webdavSnapshotEmpty.
  ///
  /// In en, this message translates to:
  /// **'No cloud snapshots yet.'**
  String get webdavSnapshotEmpty;

  /// No description provided for @webdavRestoreSnapshot.
  ///
  /// In en, this message translates to:
  /// **'Restore snapshot'**
  String get webdavRestoreSnapshot;

  /// No description provided for @webdavRestoreConfirm.
  ///
  /// In en, this message translates to:
  /// **'Restore the snapshot from {time}? Orbit will back up the current cloud data first, then sync the restored version to this device.'**
  String webdavRestoreConfirm(String time);

  /// No description provided for @webdavSnapshotRestored.
  ///
  /// In en, this message translates to:
  /// **'Snapshot restored'**
  String get webdavSnapshotRestored;

  /// No description provided for @webdavConnection.
  ///
  /// In en, this message translates to:
  /// **'WebDAV connection'**
  String get webdavConnection;

  /// No description provided for @webdavHost.
  ///
  /// In en, this message translates to:
  /// **'Server'**
  String get webdavHost;

  /// No description provided for @webdavEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit WebDAV configuration'**
  String get webdavEdit;

  /// No description provided for @webdavSaveConfiguration.
  ///
  /// In en, this message translates to:
  /// **'Save configuration'**
  String get webdavSaveConfiguration;

  /// No description provided for @webdavDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect WebDAV'**
  String get webdavDisconnect;

  /// No description provided for @webdavDisconnectConfirm.
  ///
  /// In en, this message translates to:
  /// **'Disconnecting removes only the configuration on this device. Your local and cloud data will be kept.'**
  String get webdavDisconnectConfirm;

  /// No description provided for @webdavMergeTitle.
  ///
  /// In en, this message translates to:
  /// **'Review initial merge'**
  String get webdavMergeTitle;

  /// No description provided for @webdavMergeLocal.
  ///
  /// In en, this message translates to:
  /// **'{count} local only'**
  String webdavMergeLocal(int count);

  /// No description provided for @webdavMergeRemote.
  ///
  /// In en, this message translates to:
  /// **'{count} cloud only'**
  String webdavMergeRemote(int count);

  /// No description provided for @webdavMergeIdentical.
  ///
  /// In en, this message translates to:
  /// **'{count} identical'**
  String webdavMergeIdentical(int count);

  /// No description provided for @webdavKeepLocal.
  ///
  /// In en, this message translates to:
  /// **'Keep local'**
  String get webdavKeepLocal;

  /// No description provided for @webdavUseRemote.
  ///
  /// In en, this message translates to:
  /// **'Use cloud version'**
  String get webdavUseRemote;

  /// No description provided for @webdavConfirmMerge.
  ///
  /// In en, this message translates to:
  /// **'Confirm and sync'**
  String get webdavConfirmMerge;

  /// No description provided for @webdavPrivacy.
  ///
  /// In en, this message translates to:
  /// **'Privacy policy'**
  String get webdavPrivacy;

  /// No description provided for @webdavConflictTitle.
  ///
  /// In en, this message translates to:
  /// **'Sync conflicts'**
  String get webdavConflictTitle;

  /// No description provided for @webdavNoConflicts.
  ///
  /// In en, this message translates to:
  /// **'No unresolved conflicts'**
  String get webdavNoConflicts;

  /// No description provided for @webdavConflictHint.
  ///
  /// In en, this message translates to:
  /// **'The local and cloud versions differ. Choose the version to keep.'**
  String get webdavConflictHint;

  /// No description provided for @webdavConflictHistoryTitle.
  ///
  /// In en, this message translates to:
  /// **'Conflict history'**
  String get webdavConflictHistoryTitle;

  /// No description provided for @webdavConflictHistoryEmpty.
  ///
  /// In en, this message translates to:
  /// **'No conflicts yet.'**
  String get webdavConflictHistoryEmpty;

  /// No description provided for @webdavConflictHistoryResolved.
  ///
  /// In en, this message translates to:
  /// **'Resolved'**
  String get webdavConflictHistoryResolved;

  /// No description provided for @webdavConflictHistoryPending.
  ///
  /// In en, this message translates to:
  /// **'Pending'**
  String get webdavConflictHistoryPending;

  /// No description provided for @webdavKeepSavedPassword.
  ///
  /// In en, this message translates to:
  /// **'Leave blank to keep the saved password.'**
  String get webdavKeepSavedPassword;

  /// No description provided for @webdavConflictLocalValue.
  ///
  /// In en, this message translates to:
  /// **'Local: {value}'**
  String webdavConflictLocalValue(String value);

  /// No description provided for @webdavConflictRemoteValue.
  ///
  /// In en, this message translates to:
  /// **'Cloud: {value}'**
  String webdavConflictRemoteValue(String value);

  /// No description provided for @webdavConflictDeleted.
  ///
  /// In en, this message translates to:
  /// **'Deleted'**
  String get webdavConflictDeleted;

  /// No description provided for @webdavConflictFieldsChanged.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 field differs} other{{count} fields differ}}'**
  String webdavConflictFieldsChanged(int count);

  /// No description provided for @webdavConfirmingMerge.
  ///
  /// In en, this message translates to:
  /// **'Merging…'**
  String get webdavConfirmingMerge;

  /// No description provided for @webdavMergeAllLocal.
  ///
  /// In en, this message translates to:
  /// **'Keep all local'**
  String get webdavMergeAllLocal;

  /// No description provided for @webdavMergeAllRemote.
  ///
  /// In en, this message translates to:
  /// **'Use cloud for all'**
  String get webdavMergeAllRemote;

  /// No description provided for @webdavMergeProgress.
  ///
  /// In en, this message translates to:
  /// **'Resolved {resolved}/{total, plural, =1{1 conflict} other{{total} conflicts}}'**
  String webdavMergeProgress(int resolved, int total);

  /// No description provided for @webdavConflictExpand.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Review 1 conflict} other{Review {count} conflicts}}'**
  String webdavConflictExpand(int count);

  /// No description provided for @webdavConflictCollapse.
  ///
  /// In en, this message translates to:
  /// **'Hide conflict details'**
  String get webdavConflictCollapse;

  /// No description provided for @webdavJianguoyunGuideAction.
  ///
  /// In en, this message translates to:
  /// **'View Jianguoyun setup guide'**
  String get webdavJianguoyunGuideAction;

  /// No description provided for @webdavJianguoyunGuideTitle.
  ///
  /// In en, this message translates to:
  /// **'Jianguoyun setup guide'**
  String get webdavJianguoyunGuideTitle;

  /// No description provided for @webdavJianguoyunGuideSignIn.
  ///
  /// In en, this message translates to:
  /// **'Sign in to Jianguoyun'**
  String get webdavJianguoyunGuideSignIn;

  /// No description provided for @webdavJianguoyunGuideSignInBody.
  ///
  /// In en, this message translates to:
  /// **'Open the Jianguoyun website and sign in. A free account can sync your phone and computer.'**
  String get webdavJianguoyunGuideSignInBody;

  /// No description provided for @webdavJianguoyunGuideSecurity.
  ///
  /// In en, this message translates to:
  /// **'Open Security Options'**
  String get webdavJianguoyunGuideSecurity;

  /// No description provided for @webdavJianguoyunGuideSecurityBody.
  ///
  /// In en, this message translates to:
  /// **'Select your account name in the upper-right corner, open Account Information, then select Security Options.'**
  String get webdavJianguoyunGuideSecurityBody;

  /// No description provided for @webdavJianguoyunGuidePassword.
  ///
  /// In en, this message translates to:
  /// **'Generate an app password'**
  String get webdavJianguoyunGuidePassword;

  /// No description provided for @webdavJianguoyunGuidePasswordBody.
  ///
  /// In en, this message translates to:
  /// **'In Third-Party App Management, choose Add App Password. Name it Orbit, generate the password, and copy it. Keep your account sign-in password private.'**
  String get webdavJianguoyunGuidePasswordBody;

  /// No description provided for @webdavJianguoyunGuideConnect.
  ///
  /// In en, this message translates to:
  /// **'Test and connect'**
  String get webdavJianguoyunGuideConnect;

  /// No description provided for @webdavJianguoyunGuideConnectBody.
  ///
  /// In en, this message translates to:
  /// **'In Orbit, select Jianguoyun to fill in the server URL and /Orbit folder. Enter your registered email and paste the app password. Tap Test connection, then Connect and sync when the test succeeds.'**
  String get webdavJianguoyunGuideConnectBody;

  /// No description provided for @webdavJianguoyunGuideFaqTitle.
  ///
  /// In en, this message translates to:
  /// **'Quick fixes'**
  String get webdavJianguoyunGuideFaqTitle;

  /// No description provided for @webdavJianguoyunGuideFaq.
  ///
  /// In en, this message translates to:
  /// **'401: Use the app password.\n403: Check write access and use /Orbit under the WebDAV root.\n429: Wait and try again.'**
  String get webdavJianguoyunGuideFaq;

  /// No description provided for @webdavJianguoyunGuideOpenSite.
  ///
  /// In en, this message translates to:
  /// **'Open Jianguoyun website'**
  String get webdavJianguoyunGuideOpenSite;

  /// No description provided for @webdavJianguoyunGuideOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open the Jianguoyun website.'**
  String get webdavJianguoyunGuideOpenFailed;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when language+script codes are specified.
  switch (locale.languageCode) {
    case 'zh':
      {
        switch (locale.scriptCode) {
          case 'Hans':
            return AppLocalizationsZhHans();
          case 'Hant':
            return AppLocalizationsZhHant();
        }
        break;
      }
  }

  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
