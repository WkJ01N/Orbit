import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/sync_content.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/services/account_sync_service.dart';
import 'package:orbit/services/webdav_client.dart';

extension WebDavAccountBinding on WebDavSyncBackend {
  bool belongsTo(String uid) =>
      configured && _credentials.config.accountUid == uid;
}

class WebDavSyncBackend implements SyncBackend, OptimizedSyncBackend {
  WebDavSyncBackend({
    required this._client,
    required this._credentials,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  static const _mainFile = 'orbit-sync-v1.json';
  static const _snapshots = 'snapshots';
  static const _snapshotLimit = 5;
  static const _conflictRetries = 2;

  final WebDavClient _client;
  final WebDavCredentials _credentials;
  final DateTime Function() _now;
  ({String etag, int cursor})? _lastRead;

  @override
  bool get configured {
    try {
      _credentials.config.validate();
      return true;
    } on FormatException {
      return false;
    } on ArgumentError {
      return false;
    }
  }

  @override
  Future<SyncExchangeResult> exchange(
    List<SyncMutation> mutations,
    int cursor, {
    int limit = 200,
  }) async {
    if (limit < 1) throw RangeError.value(limit, 'limit', 'Must be positive.');
    final lastRead = _lastRead;
    // A device can still be processing pages from the same document. Only
    // send its validator once this caller has reached that document's cursor.
    final etag = mutations.isEmpty && lastRead?.cursor == cursor
        ? lastRead?.etag
        : null;
    final remote = await _readRemote(ifNoneMatch: etag);
    if (remote == null) {
      return SyncExchangeResult(
        push: SyncPushResult(cursor: cursor),
        pull: SyncPullResult(cursor: cursor),
      );
    }

    return _update((current) {
      final document = current.document;
      final entities = {...document.entities};
      final accepted = <String, int>{};
      final conflicts = <SyncConflict>[];
      final writtenKeys = <String>{};
      var nextCursor = document.cursor;

      for (final mutation in mutations) {
        final local = mutation.entity;
        if (!_consistentIdentity(local)) {
          throw const AccountSyncException('invalid_entity');
        }
        final key = _entityKey(local);
        final existing = entities[key];
        final deleted = mutation.operation == SyncOperation.delete;
        if (existing != null) {
          final matches =
              existing.deleted == deleted &&
              (deleted ||
                  canonicalSyncPayload(existing.payload) ==
                      canonicalSyncPayload(local.payload));
          if (matches) {
            accepted[mutation.mutationId] = existing.revision;
            continue;
          }
          if (existing.revision != mutation.baseRevision) {
            conflicts.add(
              SyncConflict(
                id: mutation.mutationId,
                local: mutation,
                remote: existing,
                createdAt: _now(),
              ),
            );
            continue;
          }
        }

        entities[key] = _atRevision(local, ++nextCursor, deleted: deleted);
        accepted[mutation.mutationId] = nextCursor;
        writtenKeys.add(key);
      }

      final next = writtenKeys.isEmpty
          ? document
          : _WebDavDocument(
              cursor: nextCursor,
              updatedAt: _now(),
              policy: document.policy,
              entities: entities,
            );
      // The remote file can be deleted and reinitialized. Replay its revisions
      // when the caller's previous generation is ahead of the current file.
      final after = cursor > document.cursor ? 0 : cursor;
      final available =
          next.entities.entries
              .where(
                (entry) =>
                    entry.value.revision > after &&
                    !writtenKeys.contains(entry.key),
              )
              .map((entry) => entry.value)
              .toList()
            ..sort(_byRevision);
      final hasMore = available.length > limit;
      final page = hasMore ? available.sublist(0, limit) : available;
      return (
        next,
        SyncExchangeResult(
          push: SyncPushResult(
            accepted: accepted,
            conflicts: conflicts,
            cursor: next.cursor,
          ),
          pull: SyncPullResult(
            entities: page,
            cursor: hasMore ? page.last.revision : next.cursor,
            hasMore: hasMore,
          ),
        ),
      );
    }, first: remote);
  }

  @override
  Future<SyncPushResult> push(List<SyncMutation> mutations, int cursor) async =>
      (await exchange(mutations, cursor)).push;

  @override
  Future<SyncPullResult> pull(int cursor, {int limit = 200}) async =>
      (await exchange(const [], cursor, limit: limit)).pull;

  @override
  Future<List<SyncEntity>> snapshot() async {
    final remote = await _readCurrent();
    return remote.document.entities.values.toList()..sort(_byRevision);
  }

  @override
  Future<void> deleteAccountData() async {
    await _client.deleteFile(_credentials, _mainFile);
    _lastRead = null;
  }

  Future<SyncScopePolicy> loadSyncPolicy() async =>
      (await _readCurrent()).document.policy;

  Future<SyncScopePolicy> saveSyncPolicy(SyncScopePolicy policy) =>
      _update((remote) {
        final document = remote.document;
        if (_samePolicy(document.policy, policy) &&
            policy.revision <= document.policy.revision) {
          return (document, document.policy);
        }
        final saved = SyncScopePolicy(
          mode: policy.mode,
          selection: policy.selection,
          revision: math.max(policy.revision, document.policy.revision + 1),
        );
        return (
          _WebDavDocument(
            cursor: document.cursor,
            updatedAt: _now(),
            policy: saved,
            entities: document.entities,
          ),
          saved,
        );
      });

  Future<WebDavSnapshotInfo> createSnapshotBackup() async =>
      _backupAndTrim(await _readCurrent());

  Future<WebDavSnapshotInfo?> createSnapshotBackupIfExists() async {
    final remote = await _readCurrent();
    return remote.exists ? _backupAndTrim(remote) : null;
  }

  Future<WebDavSnapshotInfo> _backupAndTrim(
    _RemoteDocument remote, {
    String? keep,
  }) async {
    final backup = await _writeSnapshot(remote);
    await _trimSnapshotBackups(keep: keep, newest: backup.fileName);
    return backup;
  }

  Future<List<WebDavSnapshotInfo>> listSnapshotBackups() async {
    final entries = await _client.listDirectory(_credentials, _snapshots);
    final snapshots = [
      for (final entry in entries)
        if (!entry.isDirectory)
          if (_snapshotDate(entry.fileName) case final DateTime createdAt)
            WebDavSnapshotInfo(
              fileName: entry.fileName,
              createdAt: createdAt,
              sizeBytes: entry.sizeBytes,
            ),
    ];
    snapshots.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return snapshots;
  }

  Future<void> restoreSnapshotBackup(String fileName) async {
    if (_snapshotDate(fileName) == null) {
      throw const WebDavException(
        WebDavErrorCode.invalidData,
        'Invalid WebDAV snapshot filename.',
      );
    }
    final file = await _client.getFile(_credentials, '$_snapshots/$fileName');
    if (file == null) {
      throw const WebDavException(
        WebDavErrorCode.notFound,
        'The WebDAV snapshot does not exist.',
        statusCode: 404,
      );
    }
    final backup = _WebDavDocument.decode(file.bytes);

    // Do not replay a destructive restore on a concurrent edit after a 412.
    await _update((remote) async {
      _requireWriteValidator(remote);
      final current = remote.document;
      await _backupAndTrim(remote, keep: fileName);
      final restored = {...current.entities};
      var cursor = math.max(current.cursor, backup.cursor);

      for (final entry in backup.entities.entries) {
        restored[entry.key] = _atRevision(entry.value, ++cursor);
      }
      for (final entry in current.entities.entries) {
        if (!backup.entities.containsKey(entry.key) && !entry.value.deleted) {
          restored[entry.key] = _atRevision(
            entry.value,
            ++cursor,
            deleted: true,
          );
        }
      }

      return (
        _WebDavDocument(
          cursor: math.max(cursor, current.cursor + 1),
          updatedAt: _now(),
          policy: SyncScopePolicy(
            mode: backup.policy.mode,
            selection: backup.policy.selection,
            revision:
                math.max(current.policy.revision, backup.policy.revision) + 1,
          ),
          entities: restored,
        ),
        null,
      );
    }, retries: 0);
  }

  Future<_RemoteDocument> _readCurrent() async => (await _readRemote())!;

  Future<_RemoteDocument?> _readRemote({String? ifNoneMatch}) async {
    final result = await _client.getFile(
      _credentials,
      _mainFile,
      ifNoneMatch: ifNoneMatch,
    );
    if (result == null) {
      _lastRead = null;
      return _RemoteDocument(_WebDavDocument.empty(_now()));
    }
    if (result.notModified) {
      if (ifNoneMatch != null) return null;
      throw const WebDavException(
        WebDavErrorCode.invalidData,
        'An unconditional WebDAV read returned no document.',
      );
    }
    final document = _WebDavDocument.decode(result.bytes);
    _remember(result.etag, document);
    return _RemoteDocument(document, bytes: result.bytes, etag: result.etag);
  }

  Future<T> _update<T>(
    FutureOr<(_WebDavDocument, T)> Function(_RemoteDocument) update, {
    _RemoteDocument? first,
    int retries = _conflictRetries,
  }) async {
    var remote = first ?? await _readCurrent();
    for (var attempt = 0; ; attempt++) {
      final (document, value) = await update(remote);
      if (remote.exists && identical(document, remote.document)) return value;
      _requireWriteValidator(remote);
      final bytes = document.encode();
      await _client.ensureDirectory(_credentials, const []);
      try {
        final etag = await _putVerified(_mainFile, bytes, previous: remote);
        _remember(etag, document);
        return value;
      } on WebDavException catch (error) {
        if (error.statusCode != 412 || attempt == retries) rethrow;
      }
      remote = await _readCurrent();
    }
  }

  Future<String?> _putVerified(
    String path,
    List<int> bytes, {
    _RemoteDocument? previous,
  }) async {
    const jsonType = 'application/json; charset=utf-8';
    String? writtenTag;
    WebDavException? interrupted;
    try {
      writtenTag = await _client.putFile(
        _credentials,
        path,
        bytes,
        contentType: jsonType,
        ifMatch: previous?.etag,
        ifNoneMatch: previous?.exists == true ? null : '*',
      );
    } on WebDavException catch (error) {
      if (error.code != WebDavErrorCode.networkError) rethrow;
      // The connection may have dropped after the server committed the PUT.
      interrupted = error;
    }

    // Neither a 2xx nor a newly issued ETag proves that all bytes arrived.
    // Never acknowledge mutations or rotate backups on an unverified write.
    WebDavGetResult? stored;
    try {
      stored = await _client.getFile(_credentials, path);
    } on WebDavException catch (error) {
      // Retry only the read, never a restore PUT whose outcome is unknown.
      if (error.code != WebDavErrorCode.networkError || interrupted != null) {
        rethrow;
      }
      stored = await _client.getFile(_credentials, path);
    }
    if (stored != null && listEquals(stored.bytes, bytes)) return stored.etag;
    final tag = stored?.etag;
    if (stored != null &&
        previous != null &&
        tag != null &&
        !tag.startsWith('W/') &&
        tag != previous.etag &&
        (writtenTag == tag ||
            (interrupted != null && stored.bytes.isNotEmpty)) &&
        stored.bytes.length < bytes.length &&
        listEquals(stored.bytes, bytes.sublist(0, stored.bytes.length))) {
      // Repair an exact, incomplete prefix once under its strong validator.
      // Restore an existing file, or finish a first creation with no prior
      // bytes to recover. A racing editor must always win.
      final original = previous.bytes;
      try {
        await _client.putFile(
          _credentials,
          path,
          original ?? bytes,
          contentType: jsonType,
          ifMatch: tag,
        );
        if (original == null) {
          final repaired = await _client.getFile(_credentials, path);
          if (repaired != null && listEquals(repaired.bytes, bytes)) {
            return repaired.etag;
          }
        }
      } on WebDavException {
        // Do not replay the original operation on a rollback race.
        throw _invalidDocument;
      }
      throw _invalidDocument;
    }
    if (interrupted != null) throw interrupted;
    if (writtenTag != null && tag != null && writtenTag != tag) {
      throw const WebDavException(
        WebDavErrorCode.conflict,
        'WebDAV content changed during verification.',
      );
    }
    throw _invalidDocument;
  }

  void _remember(String? etag, _WebDavDocument document) {
    final validator = etag?.trim();
    _lastRead = validator == null || validator.isEmpty || validator == '*'
        ? null
        : (etag: validator, cursor: document.cursor);
  }

  static void _requireWriteValidator(_RemoteDocument remote) {
    final etag = remote.etag?.trim();
    if (remote.exists &&
        (etag == null ||
            etag.isEmpty ||
            etag == '*' ||
            etag.startsWith('W/'))) {
      throw const WebDavException(
        WebDavErrorCode.conflict,
        'The WebDAV server did not provide a strong ETag for writing.',
      );
    }
  }

  Future<WebDavSnapshotInfo> _writeSnapshot(_RemoteDocument remote) async {
    final bytes = remote.bytes ?? remote.document.encode();
    await _client.ensureDirectory(_credentials, const [_snapshots]);
    for (var attempt = 0; ; attempt++) {
      final newest = (await listSnapshotBackups()).firstOrNull?.createdAt;
      final now = _now().toUtc();
      var createdAt = DateTime.utc(
        now.year,
        now.month,
        now.day,
        now.hour,
        now.minute,
        now.second,
      );
      if (newest != null && !newest.isBefore(createdAt)) {
        createdAt = newest.add(const Duration(seconds: 1));
      }
      final fileName = _snapshotName(createdAt);
      try {
        await _putVerified('$_snapshots/$fileName', bytes);
        return WebDavSnapshotInfo(
          fileName: fileName,
          createdAt: createdAt,
          sizeBytes: bytes.length,
        );
      } on WebDavException catch (error) {
        if (error.statusCode != 412 || attempt == _conflictRetries) rethrow;
      }
    }
  }

  Future<void> _trimSnapshotBackups({
    required String newest,
    String? keep,
  }) async {
    final backups = await listSnapshotBackups();
    if (backups.length <= _snapshotLimit ||
        !backups.any((backup) => backup.fileName == newest)) {
      return;
    }
    // A failed PUT may leave a file that still matches the naming pattern.
    // Count only readable documents towards the five retained versions.
    final retained = {
      newest,
      if (keep != null && backups.any((b) => b.fileName == keep)) keep,
    };
    for (final backup in backups) {
      if (retained.contains(backup.fileName)) continue;
      if (retained.length < _snapshotLimit) {
        final file = await _client.getFile(
          _credentials,
          '$_snapshots/${backup.fileName}',
        );
        if (file == null) continue;
        try {
          _WebDavDocument.decode(file.bytes);
          retained.add(backup.fileName);
        } on WebDavException catch (error) {
          if (error.code != WebDavErrorCode.invalidData) rethrow;
        }
        continue;
      }
      await _client.deleteFile(_credentials, '$_snapshots/${backup.fileName}');
    }
  }
}

class _RemoteDocument {
  const _RemoteDocument(this.document, {this.bytes, this.etag});

  final _WebDavDocument document;
  final List<int>? bytes;
  final String? etag;

  bool get exists => bytes != null;
}

class _WebDavDocument {
  const _WebDavDocument({
    required this.cursor,
    required this.updatedAt,
    required this.policy,
    required this.entities,
  });

  factory _WebDavDocument.empty(DateTime now) => _WebDavDocument(
    cursor: 0,
    updatedAt: now,
    policy: const SyncScopePolicy(),
    entities: const {},
  );

  final int cursor;
  final DateTime updatedAt;
  final SyncScopePolicy policy;
  final Map<String, SyncEntity> entities;

  List<int> encode() {
    try {
      return utf8.encode(
        jsonEncode({
          'schemaVersion': 1,
          'cursor': cursor,
          'updatedAt': updatedAt.toUtc().toIso8601String(),
          'policy': policy.toJson(),
          'entities': {
            for (final e in entities.entries) e.key: e.value.toJson(),
          },
        }),
      );
    } on JsonUnsupportedObjectError {
      throw _invalidDocument;
    }
  }

  static _WebDavDocument decode(List<int> bytes) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw _invalidDocument;
    }
    if (json case {
      'schemaVersion': 1,
      'cursor': final int cursor,
      'updatedAt': final String updatedAt,
      'entities': final Map<String, dynamic> rawEntities,
    } when cursor >= 0) {
      final timestamp = DateTime.tryParse(updatedAt);
      if (timestamp == null) throw _invalidDocument;
      final entities = <String, SyncEntity>{};
      final revisions = <int>{};
      for (final entry in rawEntities.entries) {
        final entity = _decodeEntity(entry.value, cursor);
        if (!_consistentIdentity(entity) ||
            _entityKey(entity) != entry.key ||
            !revisions.add(entity.revision)) {
          throw _invalidDocument;
        }
        entities[entry.key] = entity;
      }
      return _WebDavDocument(
        cursor: cursor,
        updatedAt: timestamp,
        policy: _decodePolicy(json['policy']),
        entities: entities,
      );
    }
    throw _invalidDocument;
  }

  static SyncEntity _decodeEntity(Object? json, int cursor) {
    if (json
        case {
          'type': final String type,
          'id': final String id,
          'schemaVersion': final int version,
          'revision': final int revision,
          'deleted': final bool _,
          'payload': final Map<String, dynamic> _,
        }
        when id.isNotEmpty &&
            version >= 1 &&
            revision > 0 &&
            revision <= cursor) {
      if (SyncEntityType.values.any((value) => value.name == type)) {
        return SyncEntity.fromJson(json as Map<String, dynamic>);
      }
    }
    throw _invalidDocument;
  }

  static SyncScopePolicy _decodePolicy(Object? json) {
    if (json == null) return const SyncScopePolicy();
    if (json
        case {
          'mode': final String mode,
          'revision': final int revision,
          'selection': final Map<String, dynamic> selection,
        }
        when revision >= 0 &&
            SyncScopeMode.values.any((value) => value.name == mode) &&
            selection.values.every((value) => value is bool)) {
      return SyncScopePolicy.fromJson(json as Map<String, dynamic>);
    }
    throw _invalidDocument;
  }
}

const _invalidDocument = WebDavException(
  WebDavErrorCode.invalidData,
  'Invalid Orbit WebDAV sync document.',
);

String _entityKey(SyncEntity entity) => '${entity.type.name}|${entity.id}';

bool _consistentIdentity(SyncEntity entity) {
  if (entity.id.isEmpty || entity.schemaVersion < 1) return false;
  // SQLite and the import settings decode their row ID from the payload.
  // It must never refer to a different row than the revision/tombstone key.
  return entity.type == SyncEntityType.settingGroup ||
      entity.type == SyncEntityType.statistic ||
      !entity.payload.containsKey('id') ||
      entity.payload['id'] == entity.id;
}

int _byRevision(SyncEntity a, SyncEntity b) => a.revision.compareTo(b.revision);

SyncEntity _atRevision(SyncEntity entity, int revision, {bool? deleted}) =>
    SyncEntity(
      type: entity.type,
      id: entity.id,
      schemaVersion: entity.schemaVersion,
      payload: entity.payload,
      revision: revision,
      deleted: deleted ?? entity.deleted,
    );

bool _samePolicy(SyncScopePolicy a, SyncScopePolicy b) =>
    a.mode == b.mode &&
    a.selection.enabled.length == b.selection.enabled.length &&
    a.selection.enabled.containsAll(b.selection.enabled);

final _snapshotPattern = RegExp(
  r'^orbit-snapshot-(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})\.json$',
);

String _snapshotName(DateTime date) {
  String twoDigits(int value) => value.toString().padLeft(2, '0');
  return 'orbit-snapshot-${date.year.toString().padLeft(4, '0')}'
      '${twoDigits(date.month)}${twoDigits(date.day)}-'
      '${twoDigits(date.hour)}${twoDigits(date.minute)}${twoDigits(date.second)}'
      '.json';
}

DateTime? _snapshotDate(String fileName) {
  final match = _snapshotPattern.firstMatch(fileName);
  if (match == null) return null;
  int part(int index) => int.parse(match[index]!);
  final date = DateTime.utc(
    part(1),
    part(2),
    part(3),
    part(4),
    part(5),
    part(6),
  );
  return _snapshotName(date) == fileName ? date : null;
}
