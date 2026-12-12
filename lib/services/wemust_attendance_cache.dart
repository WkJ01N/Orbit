import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../models/wemust_attendance.dart';
import 'cloud_sync_queue.dart';
import 'secure_key_value_store.dart';

/// One device-local snapshot. An installation secret makes the owner tag
/// opaque even for accounts with a short, predictable student number.
class WemustAttendanceCache {
  WemustAttendanceCache({
    Future<Directory> Function()? supportDirectory,
    SecureKeyValueStore? storage,
  }) : _directory = supportDirectory ?? getApplicationSupportDirectory,
       _storage = storage ?? FlutterSecureKeyValueStore();

  static const _secretKey = 'orbit.wemust.attendance_cache_key';
  static const _limit = 600;
  static const _maxBytes = 4 * 1024 * 1024;
  final _queue = SyncOperationQueue();
  final Future<Directory> Function() _directory;
  final SecureKeyValueStore _storage;

  Future<File> _file() async =>
      File(p.join((await _directory()).path, 'wemust_attendance_v1.json'));

  Future<String> _owner(String account) async {
    if (account.trim().isEmpty) throw ArgumentError('Missing cache owner');
    var secret = await _storage.read(_secretKey);
    if (secret == null) {
      secret = const Uuid().v4();
      await _storage.write(_secretKey, secret);
    }
    return Hmac(
      sha256,
      utf8.encode(secret),
    ).convert(utf8.encode(account.trim())).toString();
  }

  Future<String> ownerTag(String account) => _queue.run(() => _owner(account));

  Future<void> _delete(File file) async {
    if (await file.exists()) await file.delete();
  }

  Future<void> clear() => _queue.run(() async {
    try {
      final file = await _file();
      await _delete(file);
      await _delete(File('${file.path}.tmp'));
    } on MissingPluginException {
      // No application support directory exists on this platform.
    }
  });

  Future<Map<String, WemustSessionAttendance>> load(String account) =>
      _queue.run(() async {
        final file = await _file();
        await _delete(File('${file.path}.tmp'));
        if (!await file.exists()) {
          return const <String, WemustSessionAttendance>{};
        }
        final owner = await _owner(account);
        try {
          if (await file.length() > _maxBytes) throw const FormatException();
          final data = jsonDecode(await file.readAsString());
          if (data is! Map || data['owner'] != owner) {
            throw const FormatException();
          }
          final entries = data['sessions'] as Map<String, dynamic>;
          return <String, WemustSessionAttendance>{
            for (final entry in entries.entries.take(_limit))
              entry.key: WemustSessionAttendance.fromJson(
                entry.value as Map<String, dynamic>,
              ),
          };
        } on Object catch (error) {
          if (error is FileSystemException) rethrow;
          // A different account, truncated file or incompatible row cannot
          // authorize any badges for this login.
          await _delete(file);
          return const <String, WemustSessionAttendance>{};
        }
      });

  Future<void> save(
    String account,
    Map<String, WemustSessionAttendance> sessions,
  ) => _queue.run(() async {
    final file = await _file();
    final owner = await _owner(account);
    final recent = sessions.entries.toList()
      ..sort((a, b) => b.value.updatedAt.compareTo(a.value.updatedAt));
    final rows = <String, dynamic>{};
    var remaining = _maxBytes - 128;
    for (final entry in recent.take(_limit)) {
      final row = entry.value.toJson();
      final length = utf8.encode(jsonEncode({entry.key: row})).length;
      if (length > remaining) continue;
      remaining -= length;
      rows[entry.key] = row;
    }
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    try {
      await temporary.writeAsString(
        jsonEncode({'owner': owner, 'sessions': rows}),
        flush: true,
      );
      await temporary.rename(file.path);
    } finally {
      await _delete(temporary);
    }
  });
}
