import 'dart:typed_data';

/// Corrects a displaced line gap in an imported standalone TTF or OTF face.
/// Returns a new byte list only when the font needs normalization.
Uint8List normalizeFontMetrics(Uint8List bytes) {
  final source = ByteData.sublistView(bytes);
  final tables = _readTableDirectory(source);
  if (tables == null) return bytes;

  final head = tables[0x68656164]; // head
  final hhea = tables[0x68686561]; // hhea
  final os2 = tables[0x4f532f32]; // OS/2
  if (head == null ||
      head.length < 54 ||
      hhea == null ||
      hhea.length < 36 ||
      os2 == null ||
      os2.length < 78) {
    return bytes;
  }
  if (source.getUint32(head.offset) != 0x00010000 ||
      source.getUint32(head.offset + 12) != 0x5f0f3cf5 ||
      source.getUint32(hhea.offset) != 0x00010000) {
    return bytes;
  }

  final os2Version = source.getUint16(os2.offset);
  const os2Lengths = [78, 86, 96, 96, 96, 100];
  if (os2Version >= os2Lengths.length || os2.length < os2Lengths[os2Version]) {
    return bytes;
  }

  final unitsPerEm = source.getUint16(head.offset + 18);
  final ascent = source.getInt16(hhea.offset + 4);
  final descent = source.getInt16(hhea.offset + 6);
  final lineGap = source.getInt16(hhea.offset + 8);
  final typoAscent = source.getInt16(os2.offset + 68);
  final typoDescent = source.getInt16(os2.offset + 70);
  final typoLineGap = source.getInt16(os2.offset + 72);
  if (unitsPerEm < 16 ||
      unitsPerEm > 16384 ||
      lineGap != 0 ||
      typoLineGap <= 0 ||
      typoAscent <= 0 ||
      typoAscent >= ascent ||
      typoDescent > 0) {
    return bytes;
  }

  // Require explicit typographic leading. Many CJK fonts intentionally use
  // ascenders near or above one em with no leading to preserve full glyphs.
  final extraAscent = ascent - typoAscent;
  final gapInAscent = (extraAscent - typoLineGap).abs() * 5 <= typoLineGap;
  final oversizedAscent =
      ascent * 100 >= unitsPerEm * 95 &&
      extraAscent * 10 >= unitsPerEm &&
      descent == typoDescent;
  if (!gapInAscent && !oversizedAscent) return bytes;

  final signature = tables[0x44534947]; // DSIG
  if (signature != null &&
      (signature.length < 8 || source.getUint16(signature.offset + 4) != 0)) {
    return bytes;
  }

  final normalized = Uint8List.fromList(bytes);
  final result = ByteData.sublistView(normalized);
  result.setInt16(hhea.offset + 4, typoAscent);
  result.setInt16(hhea.offset + 6, typoDescent);
  result.setInt16(hhea.offset + 8, typoLineGap);
  _writeTableChecksum(result, hhea);

  if (os2Version >= 4) {
    final selection = os2.offset + 62;
    result.setUint16(selection, result.getUint16(selection) | 0x0080);
    _writeTableChecksum(result, os2);
  }

  // The head directory checksum treats checkSumAdjustment as zero.
  final adjustment = head.offset + 8;
  result.setUint32(adjustment, 0);
  _writeTableChecksum(result, head);
  final total = _checksum(result, 0, result.lengthInBytes);
  result.setUint32(adjustment, (0xb1b0afba - total) & 0xffffffff);
  return normalized;
}

typedef _FontTable = ({int entry, int offset, int length});

Map<int, _FontTable>? _readTableDirectory(ByteData data) {
  if (data.lengthInBytes < 12) return null;
  final version = data.getUint32(0);
  if (version != 0x00010000 && version != 0x4f54544f) return null;

  final count = data.getUint16(4);
  final directoryEnd = 12 + count * 16;
  if (count == 0 || directoryEnd > data.lengthInBytes) return null;

  final tables = <int, _FontTable>{};
  for (var entry = 12; entry < directoryEnd; entry += 16) {
    final tag = data.getUint32(entry);
    final offset = data.getUint32(entry + 8);
    final length = data.getUint32(entry + 12);
    if (tables.containsKey(tag) ||
        offset < directoryEnd ||
        offset % 4 != 0 ||
        offset + length > data.lengthInBytes) {
      return null;
    }
    tables[tag] = (entry: entry, offset: offset, length: length);
  }

  final occupied = tables.values.where((table) => table.length > 0).toList()
    ..sort((a, b) => a.offset.compareTo(b.offset));
  var end = directoryEnd;
  for (final table in occupied) {
    if (table.offset < end) return null;
    end = table.offset + table.length;
  }
  return tables;
}

void _writeTableChecksum(ByteData data, _FontTable table) => data.setUint32(
  table.entry + 4,
  _checksum(data, table.offset, table.length),
);

int _checksum(ByteData data, int offset, int length) {
  final end = offset + length;
  var sum = 0;
  var at = offset;
  for (; at + 4 <= end; at += 4) {
    sum = (sum + data.getUint32(at)) & 0xffffffff;
  }
  // The last word of a table or file is zero-padded for the checksum.
  var tail = 0;
  for (var shift = 24; at < end; shift -= 8, at++) {
    tail |= data.getUint8(at) << shift;
  }
  return (sum + tail) & 0xffffffff;
}
