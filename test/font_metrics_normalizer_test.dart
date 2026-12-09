import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/services/font_metrics_normalizer.dart';
import 'package:orbit/services/font_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final torus = File('resources/Torus Regular.otf');
  test(
    'Torus keeps its original bytes and registers with corrected metrics',
    () async {
      final source = await torus.readAsBytes();
      final original = Uint8List.fromList(source);
      final normalized = normalizeFontMetrics(source);

      expect(_hheaMetrics(source), (1000, -200, 0));
      expect(_hheaMetrics(normalized), (800, -200, 200));
      expect(source, original);
      expect(_tableBytes(normalized, 'OS/2'), _tableBytes(original, 'OS/2'));
      _expectValidChecksums(normalized);

      final directory = await Directory.systemTemp.createTemp('orbit-torus-');
      addTearDown(() => directory.delete(recursive: true));
      final fonts = FontService(directory: directory);
      final imported = await fonts.importBytes('Torus Regular.otf', source);
      expect(await (await fonts.file(imported.font)).readAsBytes(), original);
      expect(await torus.readAsBytes(), original);
    },
    skip: torus.existsSync() ? false : 'Local Torus sample is not present.',
  );

  test('OS/2 v4 uses typo metrics and refreshes directory checksums', () async {
    final source = await _fontWithDisplacedGap();
    _expectValidChecksums(source);
    final normalized = normalizeFontMetrics(source);

    expect(_hheaMetrics(normalized), (800, -200, 200));
    expect(_hheaMetrics(source), (1000, -240, 0));
    final os2 = _directory(normalized)['OS/2']!;
    final resultData = ByteData.sublistView(normalized);
    expect(resultData.getUint16(os2.offset + 62), 0x00c0);
    expect(_tableBytes(normalized, 'CFF '), _tableBytes(source, 'CFF '));
    _expectValidChecksums(normalized);
    expect(normalizeFontMetrics(normalized), same(normalized));
  });

  test(
    'normalizes supported input views without changing their buffer',
    () async {
      final source = await _fontWithDisplacedGap();
      final buffer = Uint8List(source.length + 3)
        ..setRange(1, source.length + 1, source);
      final view = Uint8List.sublistView(buffer, 1, source.length + 1);

      final normalized = normalizeFontMetrics(view);

      expect(_hheaMetrics(normalized), (800, -200, 200));
      expect(view, source);
      _expectValidChecksums(normalized);
    },
  );

  test(
    'font service registers the normalized copy and preserves storage',
    () async {
      final source = await _fontWithDisplacedGap();
      final directory = await Directory.systemTemp.createTemp(
        'orbit-font-metrics-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final fonts = FontService(
        directory: directory,
        register: (_, bytes) async {
          expect(_hheaMetrics(bytes.single), (800, -200, 200));
          _expectValidChecksums(bytes.single);
        },
      );

      final imported = await fonts.importBytes('Imported.otf', source);

      expect(await (await fonts.file(imported.font)).readAsBytes(), source);
    },
  );

  test('normal fonts keep their supplied vertical metrics', () async {
    for (final path in [
      'test/fixtures/typography/tiny.otf',
      'assets/fonts/Nunito.ttf',
      'resources/fonts/ResourceHanRoundedCN-Regular.ttf',
    ]) {
      final source = await File(path).readAsBytes();
      expect(normalizeFontMetrics(source), same(source), reason: path);
    }
  });

  test(
    'truncated, overlapping and unsupported structures are left intact',
    () async {
      final source = await _fontWithDisplacedGap();
      final directory = _directory(source);
      final overlap = Uint8List.fromList(source);
      ByteData.sublistView(
        overlap,
      ).setUint32(directory['hhea']!.entry + 8, directory['head']!.offset);
      final invalidLength = Uint8List.fromList(source);
      ByteData.sublistView(
        invalidLength,
      ).setUint32(directory['hhea']!.entry + 12, 8);
      final missingMetrics = Uint8List.fromList(source);
      ByteData.sublistView(
        missingMetrics,
      ).setUint32(directory['OS/2']!.entry, 0x756e6b6e);
      for (final malformed in [
        Uint8List(4),
        Uint8List(12),
        Uint8List.sublistView(source, 0, source.length - 1),
        overlap,
        invalidLength,
        missingMetrics,
      ]) {
        expect(normalizeFontMetrics(malformed), same(malformed));
      }
    },
  );
}

typedef _Table = ({int entry, int offset, int length});

Map<String, _Table> _directory(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  return {
    for (var index = 0; index < data.getUint16(4); index++)
      _tagAt(bytes, 12 + 16 * index): _entryAt(data, 12 + 16 * index),
  };
}

String _tagAt(Uint8List bytes, int entry) =>
    String.fromCharCodes(bytes, entry, entry + 4);

_Table _entryAt(ByteData data, int entry) => (
  entry: entry,
  offset: data.getUint32(entry + 8),
  length: data.getUint32(entry + 12),
);

Uint8List _tableBytes(Uint8List bytes, String tag) {
  final table = _directory(bytes)[tag]!;
  return bytes.sublist(table.offset, table.offset + table.length);
}

(int, int, int) _hheaMetrics(Uint8List bytes) {
  final offset = _directory(bytes)['hhea']!.offset;
  final data = ByteData.sublistView(bytes);
  return (
    data.getInt16(offset + 4),
    data.getInt16(offset + 6),
    data.getInt16(offset + 8),
  );
}

Future<Uint8List> _fontWithDisplacedGap() async {
  final bytes = await File('test/fixtures/typography/tiny.otf').readAsBytes();
  final data = ByteData.sublistView(bytes);
  final tables = _directory(bytes);
  final os2 = tables['OS/2']!.offset;
  final hhea = tables['hhea']!.offset;
  data.setUint16(os2, 4);
  data.setUint16(os2 + 62, 0x0040);
  data.setInt16(os2 + 72, 200);
  data.setInt16(hhea + 4, 1000);
  data.setInt16(hhea + 6, -240);
  for (final tag in ['hhea', 'OS/2']) {
    data.setUint32(tables[tag]!.entry + 4, _sumWords(_tableBytes(bytes, tag)));
  }
  final adjustment = tables['head']!.offset + 8;
  data.setUint32(adjustment, 0);
  data.setUint32(adjustment, (0xb1b0afba - _sumWords(bytes)) % 0x100000000);
  return bytes;
}

void _expectValidChecksums(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  expect(_sumWords(bytes), 0xb1b0afba);
  for (final MapEntry(key: tag, value: table) in _directory(bytes).entries) {
    final contents = _tableBytes(bytes, tag);
    if (tag == 'head') ByteData.sublistView(contents).setUint32(8, 0);
    expect(_sumWords(contents), data.getUint32(table.entry + 4), reason: tag);
  }
}

int _sumWords(Uint8List bytes) {
  final padded = Uint8List((bytes.length + 3) ~/ 4 * 4)..setAll(0, bytes);
  final words = ByteData.sublistView(padded);
  var sum = 0;
  for (var offset = 0; offset < padded.length; offset += 4) {
    sum = (sum + words.getUint32(offset)) % 0x100000000;
  }
  return sum;
}
