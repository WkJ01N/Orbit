import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:lpinyin/lpinyin.dart';

// Search across Moodle and timetable spellings without rewriting stored names.
String courseSearchKey(String value) =>
    ChineseHelper.convertToSimplifiedChinese(
      value
          .toLowerCase()
          .replaceAll('ⅱ', 'ii')
          .replaceAll('Ⅱ', 'ii')
          .replaceAll(RegExp(r'\s+'), ''),
    );

String normalizeImportIdentity(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
String courseImportIdentity(
  String name,
  String section,
  List<String> teachers,
  String faculty,
) => jsonEncode([
  normalizeImportIdentity(name),
  normalizeImportIdentity(section),
  [...teachers.map(normalizeImportIdentity)]..sort(),
  normalizeImportIdentity(faculty),
]);
String generatedImportCourseCode(String identity) =>
    'IMPORT|${sha256.convert(utf8.encode(identity))}';
