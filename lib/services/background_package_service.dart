import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:orbit/models/background_settings.dart';
import 'package:orbit/services/background_asset_service.dart';
import 'package:orbit/services/schedule_backup_service.dart';
import 'package:path/path.dart' as p;

typedef BackupAvailableBytes = Future<int?> Function(Directory directory);

final _kernel32 = DynamicLibrary.open('kernel32.dll');

// Check the volume that will actually receive the files. Where the OS cannot
// report a quota, keep the hard byte limits and propagate write failures.
Future<int?> _availableBytes(Directory directory) async {
  if (!Platform.isWindows) return null;
  final allocate = _kernel32
      .lookupFunction<
        Pointer<Uint64> Function(Uint32, UintPtr),
        Pointer<Uint64> Function(int, int)
      >('LocalAlloc');
  final release = _kernel32
      .lookupFunction<
        Pointer<Void> Function(Pointer<Uint64>),
        Pointer<Void> Function(Pointer<Uint64>)
      >('LocalFree');
  final query = _kernel32
      .lookupFunction<
        Int32 Function(
          Pointer<Uint16>,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Uint64>,
        ),
        int Function(
          Pointer<Uint16>,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Uint64>,
        )
      >('GetDiskFreeSpaceExW');
  // One allocation for the 64-bit result followed by a UTF-16 path.
  final units = [...directory.absolute.path.codeUnits, 0];
  final free = allocate(0, sizeOf<Uint64>() + units.length * sizeOf<Uint16>());
  if (free == nullptr) return null;
  try {
    final path = (free + 1).cast<Uint16>();
    path.asTypedList(units.length).setAll(0, units);
    return query(path, free, nullptr, nullptr) == 0 ? null : free.value;
  } finally {
    release(free);
  }
}

typedef _PackageEntry = ({
  int start,
  int compressed,
  int size,
  int crc,
  bool deflated,
});

class BackgroundPackageService {
  BackgroundPackageService(
    this.assets, {
    this.limits = const BackupLimits(),
    this.availableBytes = _availableBytes,
  });
  final BackgroundAssetService assets;
  final BackupLimits limits;
  final BackupAvailableBytes availableBytes;

  static const _manifest = 'backup.json';
  static final _mediaName = RegExp(
    r'^backgrounds/[a-f0-9]{64}\.(jpg|jpeg|png|webp|gif|mp4|m4v|mov|webm|poster\.png)$',
  );

  int _limit(String name) {
    if (name == _manifest) return limits.maxManifestBytes;
    final extension = p.extension(name).substring(1);
    return BackgroundAssetService.videoExtensions.contains(extension)
        ? assets.limits.maxVideoBytes
        : assets.limits.maxImageBytes;
  }

  Future<File> create(String json, Directory staging) async {
    final backup = ScheduleBackupService(limits: limits).decodeBackup(json);
    final settings = backup.settings?.backgrounds;
    final used = settings == null
        ? null
        : BackgroundAssetService.referencedOnly(settings);
    if (settings != null &&
        used != null &&
        used.assets.length != settings.assets.length) {
      final payload = jsonDecode(json) as Map<String, dynamic>;
      payload['settings']['backgrounds'] = used.toJson();
      json = jsonEncode(payload);
      limits.checkManifest(json);
    }
    final files = {
      _manifest: await File(
        p.join(staging.path, _manifest),
      ).writeAsString(json),
    };
    for (final asset in used?.assets.values ?? const <BackgroundAsset>[]) {
      final file = await assets.file(asset);
      if (!await file.exists()) {
        throw FileSystemException('Missing background: ${asset.name}');
      }
      files[asset.relativePath] = file;
      final poster = await assets.poster(asset);
      if (await poster.exists()) {
        files['backgrounds/${asset.id}.poster.png'] = poster;
      }
    }
    if (files.length > limits.maxEntries) {
      throw ScheduleBackupException('backup_size');
    }
    var declared = 0;
    for (final entry in files.entries) {
      final size = await entry.value.length();
      limits.checkBytes(size, entryLimit: _limit(entry.key));
      declared += size;
      limits.checkBytes(declared);
    }
    for (final asset in used?.assets.values ?? const <BackgroundAsset>[]) {
      await _verifyMedia(
        asset,
        files[asset.relativePath]!,
        files['backgrounds/${asset.id}.poster.png'],
      );
    }
    final output = File(p.join(staging.path, 'orbit-backup.orbit'));
    final encoder = ZipFileEncoder()..create(output.path);
    try {
      for (final entry in files.entries) {
        await encoder.addFile(entry.value, entry.key, 0);
      }
    } finally {
      await encoder.close();
    }
    return output;
  }

  Future<void> _verifyMedia(
    BackgroundAsset asset,
    File original,
    File? poster,
  ) async {
    final video = BackgroundAssetService.videoExtensions.contains(
      asset.extension,
    );
    if ((asset.kind == BackgroundMediaKind.video) != video ||
        (await sha256.bind(original.openRead()).first).toString() != asset.id) {
      throw const FormatException('Background hash or type mismatch');
    }
    try {
      if (!video) await assets.validateImage(original);
      if (poster != null) await assets.validateImage(poster);
    } on BackgroundMediaLimitExceeded {
      throw ScheduleBackupException('backup_size');
    } on FileSystemException {
      rethrow;
    } on Exception {
      throw const FormatException('Invalid backup image');
    }
  }

  // The archive library reads the entire central directory into RAM. Bound
  // the footer, directory and entry count before using its header parser.
  Future<Map<String, _PackageEntry>> _directory(File source) async {
    final file = await source.open();
    Future<Uint8List> read(int offset, int count) async {
      await file.setPosition(offset);
      final bytes = await file.read(count);
      if (bytes.length != count) {
        throw const FormatException('Truncated ZIP header');
      }
      return bytes;
    }

    try {
      final length = await file.length();
      if (length > limits.maxExpandedBytes + 2 * 1024 * 1024) {
        throw ScheduleBackupException('backup_size');
      }
      final start = math.max(0, length - 22 - 0xffff);
      final tail = ByteData.sublistView(await read(start, length - start));
      var end = tail.lengthInBytes - 22;
      while (end >= 0 &&
          (tail.getUint32(end, Endian.little) !=
                  ZipDirectory.eocdLocatorSignature ||
              end + 22 + tail.getUint16(end + 20, Endian.little) !=
                  tail.lengthInBytes)) {
        end--;
      }
      if (end < 0) throw const FormatException('Missing ZIP directory');
      final count = tail.getUint16(end + 10, Endian.little);
      final size = tail.getUint32(end + 12, Endian.little);
      final offset = tail.getUint32(end + 16, Endian.little);
      if (count > limits.maxEntries || size > 128 * 1024) {
        throw ScheduleBackupException('backup_size');
      }
      if (tail.getUint32(end + 4, Endian.little) != 0 ||
          count != tail.getUint16(end + 8, Endian.little) ||
          offset + size != start + end) {
        throw const FormatException('Invalid ZIP directory');
      }
      final directory = InputStream(await read(offset, size));
      final entries = <String, _PackageEntry>{};
      var declared = 0, compressedTotal = 0;
      for (var i = 0; i < count; i++) {
        if (directory.readUint32() != ZipFileHeader.SIGNATURE) {
          throw const FormatException('Invalid ZIP header');
        }
        final header = ZipFileHeader(directory);
        final name = header.filename;
        final method = header.compressionMethod;
        if ((name != _manifest && !_mediaName.hasMatch(name)) ||
            entries.containsKey(name) ||
            header.diskNumberStart != 0 ||
            (header.externalFileAttributes! >> 16 & 0xF000) == 0xA000 ||
            (header.generalPurposeBitFlag & 1) != 0 ||
            (method != 0 && method != 8)) {
          throw const FormatException('Invalid backup entry');
        }
        final expanded = header.uncompressedSize!;
        limits.checkBytes(expanded, entryLimit: _limit(name));
        declared += expanded;
        limits.checkBytes(declared);
        final localOffset = header.localHeaderOffset!;
        final compressed = header.compressedSize!;
        if (localOffset < 0 ||
            localOffset > offset - 30 ||
            compressed < 0 ||
            compressed > offset - compressedTotal ||
            (method == 0 && compressed != expanded)) {
          throw const FormatException('Invalid ZIP offsets');
        }
        compressedTotal += compressed;
        final input = InputStream(await read(localOffset, 30 + name.length));
        final signature = input.readUint32();
        input.skip(2); // Version needed to extract.
        if (signature != ZipFile.zipFileSignature ||
            input.readUint16() != header.generalPurposeBitFlag ||
            input.readUint16() != method) {
          throw const FormatException('Inconsistent ZIP header');
        }
        input.skip(16);
        final nameLength = input.readUint16();
        final extraLength = input.readUint16();
        if (nameLength != name.length ||
            input.readString(size: nameLength) != name) {
          throw const FormatException('Inconsistent ZIP name');
        }
        final data = localOffset + input.position + extraLength;
        if (data + compressed > offset) {
          throw const FormatException('Truncated ZIP entry');
        }
        entries[name] = (
          start: data,
          compressed: compressed,
          size: expanded,
          crc: header.crc32!,
          deflated: method == 8,
        );
      }
      if (directory.length != 0 || !entries.containsKey(_manifest)) {
        throw const FormatException('Invalid backup directory');
      }
      return entries;
    } on RangeError {
      throw const FormatException('Truncated ZIP header');
    } finally {
      await file.close();
    }
  }

  /// Read only the manifest. Do not create any media until settings are selected.
  Future<PreparedBackgroundPackage> inspect(
    File source,
    Directory staging,
  ) async {
    final entries = await _directory(source);
    final manifest = entries.remove(_manifest)!;
    final backup = await ScheduleBackupService(
      limits: limits,
    ).readManifest(_readEntry(source, manifest, 0), manifest.size);
    final settings = backup.settings?.backgrounds;
    final known = {
      for (final asset
          in settings?.assets.values ?? const <BackgroundAsset>[]) ...[
        asset.relativePath,
        'backgrounds/${asset.id}.poster.png',
      ],
    };
    if (entries.keys.any((name) => !known.contains(name))) {
      throw const FormatException('Unknown media in backup');
    }
    final selected = settings == null
        ? const <BackgroundAsset>[]
        : BackgroundAssetService.referencedOnly(settings).assets.values
              .where((asset) => entries.containsKey(asset.relativePath))
              .toList();
    final media = <BackgroundAsset, File>{};
    Future<void> extract() async {
      if (selected.isEmpty) return;
      final names = {
        for (final asset in selected) ...[
          asset.relativePath,
          'backgrounds/${asset.id}.poster.png',
        ],
      };
      final needed = names.fold<int>(
        0,
        (total, name) => total + (entries[name]?.size ?? 0),
      );
      final available = await availableBytes(staging);
      if (available != null && needed > available) {
        throw ScheduleBackupException('storage_full');
      }
      var expanded = manifest.size;
      final extracted = <String, File>{};
      try {
        for (final name in names) {
          final entry = entries[name];
          if (entry == null) continue;
          final file = File(p.join(staging.path, name));
          await file.parent.create(recursive: true);
          await file.create(exclusive: true);
          extracted[name] = file;
          final output = await file.open(mode: FileMode.write);
          try {
            await for (final bytes in _readEntry(source, entry, expanded)) {
              await output.writeFrom(bytes);
              expanded += bytes.length;
            }
            await output.flush();
          } finally {
            await output.close();
          }
        }
        for (final asset in selected) {
          final original = extracted[asset.relativePath]!;
          await _verifyMedia(
            asset,
            original,
            extracted['backgrounds/${asset.id}.poster.png'],
          );
          media[asset] = original;
        }
      } catch (_) {
        media.clear();
        for (final file in extracted.values) {
          if (await file.exists()) await file.delete();
        }
        rethrow;
      }
    }

    return PreparedBackgroundPackage._(
      backup,
      media,
      staging,
      extract,
      availableBytes,
    );
  }

  Stream<List<int>> _readEntry(
    File source,
    _PackageEntry entry,
    int prior,
  ) async* {
    final chunks = source.openRead(entry.start, entry.start + entry.compressed);
    var length = 0, crc = 0;
    await for (final bytes in entry.deflated ? _inflate(chunks) : chunks) {
      length += bytes.length;
      limits.checkBytes(prior + length);
      if (length > entry.size) {
        throw const FormatException('Invalid backup length');
      }
      crc = getCrc32(bytes, crc);
      yield bytes;
    }
    if (length != entry.size || crc != entry.crc) {
      throw const FormatException('Damaged backup entry');
    }
  }

  // Drain one native output block at a time, so even a highly compressible
  // input chunk cannot fill a paused stream with unchecked output.
  Stream<List<int>> _inflate(Stream<List<int>> chunks) async* {
    final filter = RawZLibFilter.inflateFilter(raw: true);
    await for (final bytes in chunks) {
      filter.process(bytes, 0, bytes.length);
      while (true) {
        final output = filter.processed(flush: false);
        if (output == null) break;
        yield output;
      }
    }
    while (true) {
      final output = filter.processed(end: true);
      if (output == null) break;
      yield output;
    }
  }

  /// For callers that have already chosen to include background media.
  Future<PreparedBackgroundPackage> prepare(
    File source,
    Directory staging,
  ) async {
    final package = await inspect(source, staging);
    await package._extract();
    return package;
  }
}

class PreparedBackgroundPackage {
  PreparedBackgroundPackage._(
    this.backup,
    this.media,
    this.staging,
    this._load,
    this._availableBytes,
  );
  final OrbitBackup backup;
  final Map<BackgroundAsset, File> media;
  final Directory staging;
  final Future<void> Function() _load;
  final BackupAvailableBytes _availableBytes;
  Future<void>? _loaded;
  final _installed = <File>[];

  Future<void> _extract() => _loaded ??= _load();

  Future<void> install(BackgroundAssetService service) async {
    await _extract();
    for (final entry in media.entries) {
      final target = await service.file(entry.key);
      if (await target.exists()) {
        if ((await sha256.bind(target.openRead()).first).toString() !=
            entry.key.id) {
          throw const FormatException('Local background hash mismatch');
        }
      } else {
        await _install(entry.value, target);
      }
      final poster = File(
        p.join(staging.path, 'backgrounds/${entry.key.id}.poster.png'),
      );
      final destination = await service.poster(entry.key);
      if (await poster.exists() && !await destination.exists()) {
        await _install(poster, destination);
      }
    }
  }

  Future<void> _install(File source, File target) async {
    final free = await _availableBytes(target.parent);
    if (free != null && await source.length() > free) {
      throw ScheduleBackupException('storage_full');
    }
    final dir = await target.parent.createTemp('.restore-');
    try {
      final temp = await source.copy(p.join(dir.path, 'media'));
      if (!await target.exists()) {
        await temp.rename(target.path);
        _installed.add(target);
      }
    } finally {
      await dir.delete(recursive: true);
    }
  }

  Future<void> rollback() async {
    for (final file in _installed.reversed) {
      if (await file.exists()) await file.delete();
    }
    _installed.clear();
  }
}
