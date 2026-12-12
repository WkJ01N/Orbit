import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

/// The only operation on an existing destination is the final same-directory
/// rename. Never fall back to deleting the destination or copying over it.
Future<void> writeVerifiedExport(
  File destination,
  Stream<List<int>> source, {
  required int expectedLength,
  required Digest expectedDigest,
}) async {
  if (expectedLength <= 0) {
    throw const FileSystemException('Cannot export an empty file');
  }
  final target = destination.absolute;
  final temporary = File(
    p.join(target.parent.path, '.orbit-${const Uuid().v4()}.tmp'),
  );
  await temporary.create(exclusive: true);
  try {
    final output = await temporary.open(mode: FileMode.write);
    try {
      var length = 0;
      await for (final chunk in source) {
        length += chunk.length;
        if (length > expectedLength) {
          throw const FileSystemException('Export length changed');
        }
        await output.writeFrom(chunk);
      }
      await output.flush();
    } finally {
      await output.close();
    }
    if (await temporary.length() != expectedLength ||
        await sha256.bind(temporary.openRead()).first != expectedDigest) {
      throw const FileSystemException('Export verification failed');
    }
    await temporary.rename(target.path);
  } catch (_) {
    if (await temporary.exists()) await temporary.delete();
    rethrow;
  }
}

Future<bool> exportScheduleBytes(
  Uint8List bytes, {
  required String filename,
  required String dialogTitle,
}) async {
  if (Platform.isAndroid) {
    // Document providers expose no atomic rename. Stage and verify locally,
    // then use CREATE_DOCUMENT with a fresh name, leaving previous copies alone.
    final staging = await Directory.systemTemp.createTemp('orbit-export-');
    try {
      final source = File(p.join(staging.path, p.basename(filename)));
      await _writeBytes(source, bytes);
      return await FilePicker.platform.saveFile(
            dialogTitle: dialogTitle,
            fileName: _freshName(filename),
            type: FileType.custom,
            allowedExtensions: [p.extension(filename).substring(1)],
            bytes: bytes,
          ) !=
          null;
    } finally {
      await staging.delete(recursive: true);
    }
  }
  final target = await _pickDestination(filename, dialogTitle: dialogTitle);
  if (target == null) return false;
  await _writeBytes(target, bytes);
  return true;
}

String _freshName(String name) =>
    '${p.basenameWithoutExtension(name)}-${DateTime.now().microsecondsSinceEpoch}${p.extension(name)}';

Future<void> _writeBytes(File target, Uint8List bytes) => writeVerifiedExport(
  target,
  Stream.value(bytes),
  expectedLength: bytes.length,
  expectedDigest: sha256.convert(bytes),
);

Future<bool> exportBackupPackage(File source) =>
    exportPersistentFile(source, name: 'orbit-backup.orbit');

Future<bool> exportPersistentFile(File source, {String? name}) async {
  final filename = name ?? p.basename(source.path);
  if (Platform.isAndroid) {
    return await const MethodChannel(
          'com.must.orbit.orbit/files',
        ).invokeMethod<bool>('exportFile', {
          'path': source.path,
          'name': _freshName(filename),
        }) ??
        false;
  }
  final target = await _pickDestination(filename);
  if (target == null) return false;
  await writeVerifiedExport(
    target,
    source.openRead(),
    expectedLength: await source.length(),
    expectedDigest: await sha256.bind(source.openRead()).first,
  );
  return true;
}

Future<File?> _pickDestination(String filename, {String? dialogTitle}) async {
  final destination = await FilePicker.platform.saveFile(
    dialogTitle: dialogTitle,
    fileName: filename,
    type: FileType.custom,
    allowedExtensions: [p.extension(filename).replaceFirst('.', '')],
  );
  if (destination == null) return null;
  final support = p.normalize(
    p.absolute((await getApplicationSupportDirectory()).path),
  );
  final target = p.normalize(p.absolute(destination));
  if (p.equals(support, target) || p.isWithin(support, target)) {
    throw const FileSystemException('Choose a folder outside Orbit app data');
  }
  return File(target);
}
