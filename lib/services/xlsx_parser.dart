import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as zip;
import 'package:excel/excel.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/course_session.dart';
import 'package:orbit/services/course_import_identity.dart';

/// Shared by the picker, the import worker and the legacy XLSX adapter.
class ScheduleImportLimits {
  const ScheduleImportLimits({
    this.maxFiles = 12,
    this.maxFileBytes = 8 * 1024 * 1024,
    this.maxTotalBytes = 24 * 1024 * 1024,
    this.maxTemplateBytes = 256 * 1024,
    this.maxRows = 20000,
    this.maxColumns = 256,
    this.maxCellLength = 32768,
    this.maxCells = 500000,
    this.maxXlsxEntries = 512,
    this.maxExpandedBytes = 32 * 1024 * 1024,
  });

  final int maxFiles, maxFileBytes, maxTotalBytes, maxTemplateBytes;
  final int maxRows, maxColumns, maxCellLength, maxCells;
  final int maxXlsxEntries, maxExpandedBytes;

  void checkBytes(int length, {int previous = 0, bool template = false}) {
    if (length < 0 ||
        length > maxFileBytes ||
        length > maxTotalBytes - previous ||
        (template && length > maxTemplateBytes)) {
      throw const FormatException('importLimit');
    }
  }

  /// Inspect the central directory before the archive library allocates an
  /// entry per header. Both the claimed and the observed counts are bounded.
  void checkWorkbooks(Iterable<List<int>> files, {bool verify = false}) {
    var total = 0, count = 0, entries = 0, expanded = 0;
    for (final bytes in files) {
      if (++count > maxFiles) throw const FormatException('importLimit');
      checkBytes(bytes.length, previous: total);
      total += bytes.length;
      final input = zip.InputStream(bytes);
      try {
        final (:offset, :end, :claimed) = _directoryRecord(input);
        if (claimed > maxXlsxEntries - entries) {
          throw const FormatException('importLimit');
        }
        final headers = <zip.ZipFileHeader>[];
        input.position = offset;
        var compressed = 0;
        while (input.position < end) {
          if (++entries > maxXlsxEntries) {
            throw const FormatException('importLimit');
          }
          if (input.readUint32() != zip.ZipFileHeader.SIGNATURE) {
            throw const FormatException('unsupportedFile');
          }
          final header = zip.ZipFileHeader(input);
          final length = header.uncompressedSize!;
          if (length < 0 || length > maxExpandedBytes - expanded) {
            throw const FormatException('importLimit');
          }
          expanded += length;
          if (header.compressedSize! < 0 ||
              header.compressedSize! > offset - compressed ||
              header.localHeaderOffset! < 0 ||
              header.localHeaderOffset! >= offset ||
              header.generalPurposeBitFlag.isOdd) {
            throw const FormatException('unsupportedFile');
          }
          compressed += header.compressedSize!;
          headers.add(header);
        }
        if (input.position != end || headers.length != claimed) {
          throw const FormatException('unsupportedFile');
        }
        if (verify) {
          for (final header in headers) {
            _verifyEntry(input, header, offset);
          }
        }
      } on RangeError {
        throw const FormatException('unsupportedFile');
      } on zip.ArchiveException {
        throw const FormatException('unsupportedFile');
      }
    }
  }
}

// Match ZipDirectory's backwards search, bounded by ZIP's comment limit.
({int offset, int end, int claimed}) _directoryRecord(zip.InputStream input) {
  final length = input.length;
  for (var end = length - 5; end >= 0 && end >= length - 22 - 0xffff; end--) {
    input.position = end;
    if (input.readUint32() != zip.ZipDirectory.eocdLocatorSignature) continue;
    if (end + 22 > length || input.readUint32() != 0) break;
    final diskCount = input.readUint16();
    final claimed = input.readUint16();
    final size = input.readUint32();
    final offset = input.readUint32();
    if (diskCount != claimed ||
        offset + size != end ||
        end + 22 + input.readUint16() != length) {
      break;
    }
    return (offset: offset, end: end, claimed: claimed);
  }
  throw const FormatException('unsupportedFile');
}

void _verifyEntry(zip.InputStream input, zip.ZipFileHeader header, int end) {
  header.readLocalFileHeader(input, null);
  final file = header.file!;
  if (file.flags.isOdd ||
      file.compressionMethod != header.compressionMethod ||
      input.position > end) {
    throw const FormatException('unsupportedFile');
  }
  final raw = file.rawContent!.toUint8List();
  final sink = _ExpandedEntry(header.uncompressedSize!, header.crc32!);
  switch (file.compressionMethod) {
    case zip.ZipFile.zipCompressionStore:
      sink
        ..add(raw)
        ..close();
    case zip.ZipFile.zipCompressionDeflate:
      final decoder = ZLibDecoder(raw: true).startChunkedConversion(sink);
      const step = 16384;
      for (var start = 0; start < raw.length; start += step) {
        decoder.addSlice(
          raw,
          start,
          (start + step).clamp(0, raw.length),
          false,
        );
      }
      decoder.close();
    default:
      throw const FormatException('unsupportedFile');
  }
}

/// Never buffer inflated data. Each entry must fit its share of the already
/// bounded directory total, even when a ZIP header understates its length.
class _ExpandedEntry implements Sink<List<int>> {
  _ExpandedEntry(this.remaining, this.expectedCrc);
  int remaining;
  final int expectedCrc;
  int crc = 0;

  @override
  void add(List<int> chunk) {
    if (chunk.length > remaining) throw const FormatException('importLimit');
    remaining -= chunk.length;
    crc = zip.getCrc32(chunk, crc);
  }

  @override
  void close() {
    if (remaining != 0 || crc != expectedCrc) {
      throw const FormatException('unsupportedFile');
    }
  }
}

enum XlsxParseErrorCode {
  noSheet,
  emptySheet,
  noSessions,
  insufficientColumns,
  invalidDate,
  invalidTime,
}

class XlsxParseException implements Exception {
  XlsxParseException(this.code, {this.detail});

  final XlsxParseErrorCode code;
  final String? detail;

  String localizedMessage(AppLocalizations l10n) {
    return switch (code) {
      XlsxParseErrorCode.noSheet => l10n.xlsxErrorNoSheet,
      XlsxParseErrorCode.emptySheet => l10n.xlsxErrorEmptySheet,
      XlsxParseErrorCode.noSessions => l10n.xlsxErrorNoSessions,
      XlsxParseErrorCode.insufficientColumns =>
        l10n.xlsxErrorInsufficientColumns(detail ?? ''),
      XlsxParseErrorCode.invalidDate => l10n.xlsxErrorInvalidDate(detail ?? ''),
      XlsxParseErrorCode.invalidTime => l10n.xlsxErrorInvalidTime(detail ?? ''),
    };
  }

  @override
  String toString() => 'XlsxParseException($code, $detail)';
}

class XlsxParser {
  const XlsxParser({this.limits = const ScheduleImportLimits()});
  final ScheduleImportLimits limits;

  Excel decodeWorkbook(List<int> bytes) {
    limits.checkWorkbooks([bytes], verify: true);
    final book = Excel.decodeBytes(bytes);
    var remaining = limits.maxCells;
    for (final sheet in book.tables.values) {
      // A sparse worksheet can otherwise turn into a huge dense sheet.rows.
      if (sheet.maxRows > limits.maxRows ||
          sheet.maxColumns > limits.maxColumns ||
          sheet.maxRows * sheet.maxColumns > remaining) {
        throw const FormatException('importLimit');
      }
      remaining -= sheet.maxRows * sheet.maxColumns;
    }
    return book;
  }

  List<CourseSession> parseBytes(List<int> bytes, {String? sourceFile}) {
    final excel = decodeWorkbook(bytes);
    if (excel.tables.isEmpty) {
      throw XlsxParseException(XlsxParseErrorCode.noSheet);
    }

    final sheet = excel.tables.values.first;
    if (sheet.maxRows <= 1) {
      throw XlsxParseException(XlsxParseErrorCode.emptySheet);
    }

    return parseRows([
      for (var index = 0; index < sheet.maxRows; index++)
        _readRow(sheet, index),
    ], sourceFile: sourceFile);
  }

  /// Shared legacy adapter for the import pipeline and the compatibility API.
  List<CourseSession> parseRows(List<List<String>> rows, {String? sourceFile}) {
    if (rows.length <= 1) {
      throw XlsxParseException(XlsxParseErrorCode.emptySheet);
    }
    final sessions = <CourseSession>[];
    for (var rowIndex = 1; rowIndex < rows.length; rowIndex++) {
      final row = rows[rowIndex];
      if (_isRowEmpty(row)) {
        continue;
      }
      sessions.add(
        _parseRow(
          row,
          sourceFile: sourceFile,
          orbitMetadata:
              rows.first.length > 13 && rows.first[13] == 'Orbit metadata',
        ),
      );
    }

    if (sessions.isEmpty) {
      throw XlsxParseException(XlsxParseErrorCode.noSessions);
    }

    return sessions;
  }

  List<CourseSession> parseMany(
    List<({List<int> bytes, String? sourceFile})> files,
  ) {
    limits.checkWorkbooks(files.map((file) => file.bytes));
    final sessions = <CourseSession>[];
    for (final file in files) {
      sessions.addAll(parseBytes(file.bytes, sourceFile: file.sourceFile));
    }
    return sessions;
  }

  CourseSession _parseRow(
    List<String> row, {
    String? sourceFile,
    bool orbitMetadata = false,
  }) {
    if (row.length < 13) {
      throw XlsxParseException(
        XlsxParseErrorCode.insufficientColumns,
        detail: row.length.toString(),
      );
    }

    final meta = orbitMetadata && row.length > 13 && row[13].isNotEmpty
        ? Map<String, dynamic>.from(jsonDecode(row[13]) as Map)
        : <String, dynamic>{};
    final exam = meta['kind'] == 'exam';
    if (meta.isNotEmpty &&
        (meta['version'] != 1 || !['course', 'exam'].contains(meta['kind']))) {
      throw const FormatException('Orbit metadata');
    }
    if (exam &&
        (meta['id'] is! String ||
            !CourseSession.isExamId(meta['id'] as String) ||
            meta['examLeadMinutes'] is! int ||
            meta['examLeadMinutes'] < 0 ||
            meta['examLeadMinutes'] > 10080 ||
            meta['examReminderEnabled'] is! bool ||
            meta['examStrongReminder'] is! bool)) {
      throw const FormatException('Exam metadata');
    }
    final date = _parseDate(row[4]);
    final weekday = _parseWeekday(row[5], date);
    final startAt = _parseDateTime(date, row[9]);
    final endAt = _parseDateTime(
      exam ? _parseDate(meta['endDate'] as String) : date,
      row[10],
    );
    final teachers = _parseTeachers(row[11]);
    final courseCode = row[7].trim().isEmpty
        ? generatedImportCourseCode(
            courseImportIdentity(row[6], row[8], teachers, row[3]),
          )
        : row[7].trim();
    final section = row[8].trim();
    if (!endAt.isAfter(startAt)) {
      throw XlsxParseException(XlsxParseErrorCode.invalidTime, detail: row[10]);
    }

    return CourseSession(
      kind: exam ? SessionKind.exam : SessionKind.course,
      semesterId: meta['semesterId'] as String?,
      examReminderEnabled: meta['examReminderEnabled'] as bool? ?? true,
      examStrongReminder: meta['examStrongReminder'] as bool? ?? true,
      examLeadMinutes: meta['examLeadMinutes'] as int? ?? 30,
      id: exam
          ? meta['id'] as String
          : CourseSession.buildId(
              date: date,
              courseCode: courseCode,
              startAt: startAt,
              section: section,
            ),
      classType: row[0].trim(),
      room: row[1].trim(),
      date: date,
      weekday: weekday,
      courseName: row[6].trim(),
      courseCode: courseCode,
      section: section,
      startAt: startAt,
      endAt: endAt,
      teachers: teachers,
      faculty: row[3].trim(),
      semester: row[12].trim(),
      sourceFile: sourceFile,
    );
  }

  List<String> _readRow(Sheet sheet, int rowIndex) {
    final values = <String>[];
    for (var columnIndex = 0; columnIndex < 14; columnIndex++) {
      final cell = sheet.cell(
        CellIndex.indexByColumnRow(
          columnIndex: columnIndex,
          rowIndex: rowIndex,
        ),
      );
      values.add(_cellValue(cell));
    }
    return values;
  }

  String _cellValue(Data cell) => cellText(cell.value);

  static String cellText(CellValue? value) {
    if (value == null) {
      return '';
    }
    if (value is TextCellValue) {
      return value.toString().trim();
    }
    if (value is IntCellValue) {
      return value.value.toString();
    }
    if (value is DoubleCellValue) {
      final d = value.value;
      if (d == d.roundToDouble()) {
        return d.toInt().toString();
      }
      return d.toString();
    }
    if (value is DateCellValue) {
      return '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
    }
    if (value is DateTimeCellValue) {
      if (value.hour == 0 && value.minute == 0) {
        return '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
      }
      return '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
    }
    if (value is TimeCellValue) {
      return '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
    }
    return value.toString().trim();
  }

  bool _isRowEmpty(List<String> row) {
    return row.every((value) => value.trim().isEmpty);
  }

  DateTime _parseDate(String raw) {
    final value = raw.trim();
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
    if (match == null) {
      throw XlsxParseException(XlsxParseErrorCode.invalidDate, detail: value);
    }
    final date = DateTime(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    );
    if (date.year != int.parse(match.group(1)!) ||
        date.month != int.parse(match.group(2)!) ||
        date.day != int.parse(match.group(3)!)) {
      throw XlsxParseException(XlsxParseErrorCode.invalidDate, detail: value);
    }
    return date;
  }

  int _parseWeekday(String raw, DateTime date) {
    final parsed = int.tryParse(raw.split('.').first);
    if (parsed != null && parsed >= 1 && parsed <= 6) {
      return parsed;
    }
    return date.weekday;
  }

  DateTime _parseDateTime(DateTime date, String raw) {
    final value = raw.trim();
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value);
    if (match == null) {
      throw XlsxParseException(XlsxParseErrorCode.invalidTime, detail: value);
    }
    if (int.parse(match.group(1)!) > 23 || int.parse(match.group(2)!) > 59) {
      throw XlsxParseException(XlsxParseErrorCode.invalidTime, detail: value);
    }
    return DateTime(
      date.year,
      date.month,
      date.day,
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
    );
  }

  List<String> _parseTeachers(String raw) {
    return raw
        .split(',')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty && part.toLowerCase() != 'null')
        .toList();
  }
}
