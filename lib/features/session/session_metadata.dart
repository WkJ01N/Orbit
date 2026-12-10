import 'package:flutter/widgets.dart';
import 'package:orbit/core/formatters/date_time_formatters.dart';
import 'package:orbit/core/l10n/locale_utils.dart';
import 'package:orbit/models/course_session.dart';

String sessionTimeRangeLabel(CourseSession session) {
  final startDate = formatIsoDate(session.startAt);
  final endDate = formatIsoDate(session.endAt);
  final endTime = formatTimeHm(session.endAt);
  return '${formatTimeHm(session.startAt)}–'
      '${startDate == endDate ? endTime : '$endDate $endTime'}';
}

String sessionScheduleLabel(CourseSession session) =>
    '${formatIsoDate(session.startAt)} ${sessionTimeRangeLabel(session)}';

String sessionCourseMetadata(CourseSession session, Locale locale) {
  final courseCode = session.courseCode.trim();
  final section = session.section.trim();
  final semester = session.semester.trim();
  final course = courseCode.isEmpty
      ? section
      : section.isEmpty
      ? courseCode
      : localeParenthetical(locale, courseCode, section);
  return [
    if (course.isNotEmpty) course,
    if (semester.isNotEmpty) semester,
  ].join(localeListSeparator(locale));
}
