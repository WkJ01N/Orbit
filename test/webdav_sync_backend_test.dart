import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/data/database/app_database.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/deadline.dart';
import 'package:orbit/models/schedule_import.dart';
import 'package:orbit/models/sync_content.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/services/account_sync_service.dart';
import 'package:orbit/services/schedule_sync_coordinator.dart';
import 'package:orbit/services/webdav_client.dart';
import 'package:orbit/services/webdav_sync_backend.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _documentPath = '/dav/Orbit/orbit-sync-v1.json';
const _snapshotPath = '/dav/Orbit/snapshots';
final _initialTime = DateTime.utc(2026, 12, 9, 15, 30);
const _credentials = WebDavCredentials(
  config: WebDavConfig(serverUrl: 'https://dav.example/dav/', username: 'test'),
  password: 'stored password',
);

void main() {
  late _MemoryDav server;
  late WebDavSyncBackend device;

  setUp(() {
    server = _MemoryDav();
    device = _backend(server);
  });

  test('initializes an empty remote document below the DAV root', () async {
    expect(device.configured, isTrue);
    final initial = await device.exchange([], 0);

    expect(initial.push.accepted, isEmpty);
    expect(initial.pull.entities, isEmpty);
    expect(initial.pull.cursor, 0);
    expect(server.document, containsPair('schemaVersion', 1));
    expect(server.document, containsPair('cursor', 0));
    expect(server.document, containsPair('entities', isEmpty));
    expect(server.document['updatedAt'], _initialTime.toIso8601String());
    expect(server.requests.map((request) => request.method), [
      'GET',
      'MKCOL',
      'PUT',
      'GET',
    ]);
    expect(server.mainPuts.single.uri.path, _documentPath);
    expect(_header(server.mainPuts.single, 'If-None-Match'), '*');

    final update = await device.push([_update('lesson', 'Mathematics')], 0);
    expect(update.accepted, {'edit-lesson': 1});
    expect(update.cursor, 1);
    expect((await device.snapshot()).single.id, 'lesson');
  });

  test(
    'an unchanged fully consumed ETag needs one GET and zero bytes',
    () async {
      final result = await device.exchange([
        _update('lesson', 'Mathematics'),
      ], 0);
      final cursor = result.pull.cursor;
      await device.exchange([], cursor);
      server.requests.clear();
      server.getBytes = 0;

      final unchanged = await device.exchange([], cursor);

      expect(unchanged.push.accepted, isEmpty);
      expect(unchanged.push.conflicts, isEmpty);
      expect(unchanged.pull.entities, isEmpty);
      expect(unchanged.pull.cursor, cursor);
      expect(unchanged.pull.hasMore, isFalse);
      expect(server.getBytes, 0);
      expect(server.requests.single.method, 'GET');
      expect(
        _header(server.requests.single, 'If-None-Match'),
        server.documentEtag,
      );
    },
  );

  test('two devices merge distinct entity edits in both directions', () async {
    final other = _backend(server);
    final first = await device.exchange([_update('math', 'Mathematics')], 0);
    final second = await other.exchange([_update('music', 'Music')], 0);

    expect(first.push.accepted, {'edit-math': 1});
    expect(first.pull.entities, isEmpty);
    expect(second.push.accepted, {'edit-music': 2});
    expect(second.push.conflicts, isEmpty);
    expect(second.pull.entities.map((entity) => entity.id), ['math']);
    expect(second.pull.cursor, 2);

    final pulled = await device.pull(first.pull.cursor);
    expect(pulled.entities.map((entity) => entity.id), ['music']);
    expect(pulled.cursor, 2);
    expect((await other.snapshot()).map((entity) => entity.id).toSet(), {
      'math',
      'music',
    });
  });

  test(
    'concurrent edits to one entity return the exact remote conflict',
    () async {
      final other = _backend(server);
      final base = await device.exchange([_update('math', 'Mathematics')], 0);
      final cursor = base.pull.cursor;
      await device.exchange([
        _update('math', 'Algebra', baseRevision: cursor),
      ], cursor);
      final losingEdit = _update('math', 'Geometry', baseRevision: cursor);
      server.requests.clear();

      final result = await other.exchange([losingEdit], cursor);

      expect(result.push.accepted, isEmpty);
      final conflict = result.push.conflicts.single;
      expect(conflict.local.toJson(), losingEdit.toJson());
      expect(conflict.remote.id, 'math');
      expect(conflict.remote.type, SyncEntityType.courseSession);
      expect(conflict.remote.revision, 2);
      expect(conflict.remote.deleted, isFalse);
      expect(conflict.remote.payload, {'title': 'Algebra'});
      expect(conflict.createdAt, _initialTime);
      expect(server.mainPuts, isEmpty);
    },
  );

  test('a stale duplicate is acknowledged at its original revision', () async {
    final original = _update('math', 'Mathematics');
    await device.exchange([original], 0);
    final duplicate = SyncMutation(
      mutationId: 'other-mutation',
      entity: const SyncEntity(
        type: SyncEntityType.courseSession,
        id: 'math',
        payload: {'kind': 'course', 'title': 'Mathematics'},
      ),
      operation: SyncOperation.upsert,
      baseRevision: 0,
    );
    server.requests.clear();

    final result = await device.exchange([duplicate], 1);

    expect(result.push.accepted, {'other-mutation': 1});
    expect(result.push.conflicts, isEmpty);
    expect(result.push.cursor, 1);
    expect(server.mainPuts, isEmpty);
  });

  test(
    'an ETag race reloads and merges the concurrent remote change',
    () async {
      await device.exchange([], 0);
      final originalEtag = server.documentEtag;
      String? concurrentEtag;
      server.beforeMainPut = () {
        server.beforeMainPut = null;
        const remote = SyncEntity(
          type: SyncEntityType.courseSession,
          id: 'remote',
          payload: {'title': 'Chemistry'},
          revision: 1,
        );
        server.seedJson(_documentPath, {
          ...server.document,
          'cursor': 1,
          'entities': {'courseSession|remote': remote.toJson()},
        });
        concurrentEtag = server.documentEtag;
      };
      server.requests.clear();

      final result = await device.exchange([_update('local', 'Physics')], 0);

      expect(result.push.accepted, {'edit-local': 2});
      expect(result.push.conflicts, isEmpty);
      expect(result.pull.entities.map((entity) => entity.id), ['remote']);
      expect(result.pull.cursor, 2);
      expect(server.mainPuts.map((request) => _header(request, 'If-Match')), [
        originalEtag,
        concurrentEtag,
      ]);
    },
  );

  test('gives up after two retries when every put has an ETag race', () async {
    await device.exchange([], 0);
    server.requests.clear();
    server.beforeMainPut = () =>
        server.seedJson(_documentPath, server.document);

    await expectLater(
      device.exchange([_update('math', 'Mathematics')], 0),
      throwsA(
        isA<WebDavException>().having(
          (error) => error.code,
          'code',
          WebDavErrorCode.conflict,
        ),
      ),
    );

    expect(server.mainPuts, hasLength(3));
    expect(server.document['entities'], isEmpty);
  });

  test('rejects replacement without a strong remote ETag', () async {
    await device.exchange([_update('math', 'Mathematics')], 0);
    final beforeEdit = server.document;
    server.requests.clear();
    server.omitGetEtags = true;

    await expectLater(
      device.exchange([_update('math', 'Algebra', baseRevision: 1)], 1),
      throwsA(
        isA<WebDavException>().having(
          (error) => error.code,
          'code',
          WebDavErrorCode.conflict,
        ),
      ),
    );

    expect(server.mainPuts, isEmpty);
    expect(server.document, beforeEdit);
  });

  test(
    'invalid mixed encoding in stored config is not reported as configured',
    () {
      final backend = WebDavSyncBackend(
        client: WebDavClient(transport: server),
        credentials: const WebDavCredentials(
          config: WebDavConfig(
            serverUrl: 'https://dav.example/',
            remotePath: '/中文%20同步',
            username: 'fixture',
          ),
          password: 'fixture',
        ),
      );
      expect(backend.configured, isFalse);
      expect(server.requests, isEmpty);
    },
  );

  test('a lost PUT reply is acknowledged only after exact readback', () async {
    server.dropReply = true;
    final mutation = _update('lesson', 'Mathematics');
    final first = await device.exchange([mutation], 0);
    expect(first.push.accepted, {'edit-lesson': 1});
    final replay = await device.exchange([mutation], 0);
    expect(replay.push.accepted, first.push.accepted);
    expect(server.mainPuts, hasLength(1));
    expect(server.document['cursor'], 1);
  });

  test(
    'IO skips error pages, caps decoded bodies and streams SHA-256',
    () async {
      final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => http.close(force: true));
      final payload = utf8.encode('课程' * 10000);
      http.listen((request) async {
        await request.drain<void>();
        final response = request.response;
        response.done.ignore();
        response.headers.set('X-Ignored', 'private');
        response.headers.set('ETag', '"one"');
        switch (request.uri.path) {
          case '/failure':
          case '/declared':
            // Both responses deliberately stall after one byte.
            response.statusCode = request.uri.path == '/failure' ? 503 : 200;
            response.contentLength = WebDavClient.maxFileBytes + 1;
            response.bufferOutput = false;
            response.add([1]);
            return;
          case '/compressed':
            response.statusCode = 207;
            response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
            response.add(gzip.encode(Uint8List(2 * 1024 * 1024 + 1)));
          case '/verify':
            response.add(payload);
        }
        await response.close();
      });
      const io = IoWebDavHttpTransport(timeout: Duration(seconds: 3));
      Future<WebDavHttpResponse> read(String path) => io.send(
        WebDavHttpRequest(
          uri: Uri.http('127.0.0.1:${http.port}', path),
          method: path == '/compressed' ? 'PROPFIND' : 'GET',
          digestOnly: path == '/verify',
        ),
      );
      final error = await read('/failure');
      expect(error.statusCode, 503);
      expect(error.body, isEmpty);
      expect(error.header('X-Ignored'), isNull);
      for (final path in ['/declared', '/compressed']) {
        await expectLater(
          read(path),
          throwsA(
            isA<WebDavException>().having(
              (e) => e.code,
              'size limit',
              WebDavErrorCode.invalidData,
            ),
          ),
        );
      }
      final verified = await read('/verify');
      expect(verified.body, isEmpty);
      expect(verified.header('ETag'), '"one"');
      expect(verified.digest?.length, payload.length);
      expect(verified.digest?.sha256Hex, sha256.convert(payload).toString());
    },
  );

  test(
    'oversized verification leaves the exact SQLite mutation pending',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final directory = await Directory.systemTemp.createTemp('orbit_dav_');
      addTearDown(() => directory.delete(recursive: true));
      final db = await AppDatabase.open(directory.path);
      addTearDown(db.close);
      final account = _credentials.config.toSyncAccount();
      await db.setActiveSyncAccount(account);
      await db.saveDeadline(
        Deadline(
          id: 'due',
          subject: 'Math',
          title: 'New',
          dueAt: _initialTime,
          leadMinutes: const [],
        ),
      );
      final original = (await db.pendingSyncMutations()).single;
      final coordinator = ScheduleSyncCoordinator(
        database: db,
        backend: device,
        loadConfiguration: () async => const ImportConfiguration(),
        saveConfiguration: (_) async {},
        onCoursesChanged: () async {},
      );
      server.oversizedReadback = true;
      final failed = await coordinator.synchronize();
      expect(failed.phase, SyncPhase.error);
      expect(failed.message, WebDavErrorCode.invalidData.name);
      expect(server.requests.last.digestOnly, isTrue);
      expect(
        (await db.pendingSyncMutations()).single.toJson(),
        original.toJson(),
      );
      expect(await db.syncCursor(account.uid), 0);
      server.oversizedReadback = false;
      expect((await coordinator.synchronize()).phase, SyncPhase.idle);
      expect(await db.pendingSyncMutations(), isEmpty);
      expect(server.mainPuts, hasLength(1));
    },
  );

  test(
    'a partial first creation is completed once with its new ETag',
    () async {
      server.truncate = true;
      server.dropReply = true;
      final result = await device.push([_update('lesson', 'New')], 0);
      expect(result.accepted, {'edit-lesson': 1});
      expect(server.mainPuts, hasLength(2));
      expect(_header(server.mainPuts.first, 'If-None-Match'), '*');
      expect(_header(server.mainPuts.last, 'If-Match'), '"etag-1"');
      expect((await device.snapshot()).single.payload, {'title': 'New'});
    },
  );

  test('a conditional repair stops after a concurrent write', () async {
    await device.exchange([_update('lesson', 'Before')], 0);
    final winner = {...server.document, 'cursor': 7};
    server.requests.clear();
    server.truncate = true;
    server.afterPut = () {
      server.beforeMainPut = () => server.seedJson(_documentPath, winner);
    };
    await expectLater(
      device.push([_update('lesson', 'Next', baseRevision: 1)], 1),
      throwsA(isA<WebDavException>()),
    );
    expect(server.mainPuts, hasLength(2));
    expect(server.document, winner);
  });

  test(
    'transient verification failure retries GET without repeating PUT',
    () async {
      server.afterPut = () => server.failGet = true;
      final result = await device.push([_update('lesson', 'Current')], 0);
      expect(server.mainPuts, hasLength(1));
      expect(result.accepted, {'edit-lesson': 1});
    },
  );

  test(
    'an empty replacement with our own validator restores the prior bytes',
    () async {
      await device.exchange([_update('lesson', 'Before')], 0);
      final original = server.document;
      server.emptyWrite = true;
      await expectLater(
        device.push([_update('lesson', 'After', baseRevision: 1)], 1),
        throwsA(isA<WebDavException>()),
      );
      expect(server.document, original);
    },
  );

  for (final lostReply in [true, false]) {
    test(
      'a truncated replacement is rolled back by ETag (lost reply: $lostReply)',
      () async {
        await device.exchange([_update('lesson', 'Before')], 0);
        final before = server.document;
        server.requests.clear();
        server.truncate = true;
        server.dropReply = lostReply;
        final edit = _update('lesson', 'After', baseRevision: 1);
        await expectLater(
          device.push([edit], 1),
          throwsA(isA<WebDavException>()),
        );
        expect(server.document, before);
        expect(server.mainPuts, hasLength(2));
        expect(_header(server.mainPuts.last, 'If-Match'), '"etag-2"');
        final retry = await device.push([edit], 1);
        expect(retry.accepted, {'edit-lesson': 2});
      },
    );
  }

  test('verification never rolls back a concurrent complete write', () async {
    await device.exchange([_update('lesson', 'Before')], 0);
    final before = server.document;
    server.requests.clear();
    server.afterPut = () =>
        server.seedJson(_documentPath, {...before, 'cursor': 9});
    await expectLater(
      device.push([_update('lesson', 'After', baseRevision: 1)], 1),
      throwsA(
        isA<WebDavException>().having(
          (e) => e.code,
          'code',
          WebDavErrorCode.conflict,
        ),
      ),
    );
    expect(server.mainPuts, hasLength(1));
    expect(server.document['cursor'], 9);
  });

  test(
    'mismatched payload IDs fail before a corrupt document can be merged',
    () async {
      await device.exchange([], 0);
      server.seedJson(_documentPath, {
        ...server.document,
        'cursor': 1,
        'entities': {
          'courseSession|first': const SyncEntity(
            type: SyncEntityType.courseSession,
            id: 'first',
            payload: {'id': 'second'},
            revision: 1,
          ).toJson(),
        },
      });
      server.requests.clear();
      await expectLater(
        device.push([_update('other', 'Other')], 0),
        throwsA(
          isA<WebDavException>().having(
            (e) => e.code,
            'code',
            WebDavErrorCode.invalidData,
          ),
        ),
      );
      expect(server.mainPuts, isEmpty);
    },
  );

  test('ETag caching keeps unread revisions available across pages', () async {
    await device.exchange([
      _update('updated', 'Original'),
      _update('second', 'Two'),
      _update('third', 'Three'),
    ], 0);
    await device.exchange([_update('updated', 'New', baseRevision: 1)], 3);

    final other = _backend(server);
    final first = await other.pull(0, limit: 1);
    final second = await other.pull(first.cursor, limit: 1);
    final third = await other.pull(second.cursor, limit: 1);

    expect(first.entities.single.id, 'second');
    expect(first.cursor, 2);
    expect(first.hasMore, isTrue);
    expect(second.entities.single.id, 'third');
    expect(second.cursor, 3);
    expect(second.hasMore, isTrue);
    expect(third.entities.single.id, 'updated');
    expect(third.entities.single.payload, {'title': 'New'});
    expect(third.cursor, 4);
    expect(third.hasMore, isFalse);
  });

  test('loads and saves policy without overwriting entity changes', () async {
    await device.exchange([_update('math', 'Mathematics')], 0);
    const policy = SyncScopePolicy(
      mode: SyncScopeMode.shared,
      revision: 1,
      selection: SyncSelection({SyncCategory.courses, SyncCategory.colors}),
    );

    await device.saveSyncPolicy(policy);

    final other = _backend(server);
    final loaded = await other.loadSyncPolicy();
    expect(loaded.toJson(), policy.toJson());
    expect((await other.snapshot()).single.payload, {'title': 'Mathematics'});
    expect(server.document['policy'], policy.toJson());
  });

  test(
    'backs up an existing policy-only document before initial merge',
    () async {
      expect(await device.createSnapshotBackupIfExists(), isNull);
      expect(server.requests.map((request) => request.method), ['GET']);
      const policy = SyncScopePolicy(mode: SyncScopeMode.shared, revision: 1);
      await device.saveSyncPolicy(policy);

      final backup = await device.createSnapshotBackupIfExists();

      expect(backup, isNotNull);
      final contents = server.readJson('$_snapshotPath/${backup!.fileName}');
      expect(contents['entities'], isEmpty);
      expect(contents['policy'], policy.toJson());
    },
  );

  test(
    'lists the newest five backups and prunes only Orbit snapshots',
    () async {
      await device.exchange([_update('math', 'Mathematics')], 0);
      server.seedJson('$_snapshotPath/notes.json', {'unrelated': true});
      const collection = '$_snapshotPath/orbit-snapshot-20261208-153000.json';
      server.seedJson('$collection/notes.json', {'unrelated': true});
      final created = <WebDavSnapshotInfo>[];
      for (var index = 0; index < 7; index++) {
        server.now = _initialTime.add(Duration(seconds: index));
        created.add(await device.createSnapshotBackup());
      }

      final listed = await device.listSnapshotBackups();

      expect(listed, hasLength(5));
      expect(listed.map((backup) => backup.fileName), [
        for (final backup in created.reversed.take(5)) backup.fileName,
      ]);
      expect(listed.first.sizeBytes, greaterThan(0));
      expect(listed.first.createdAt.toUtc(), server.now);
      expect(
        server.fileExists('$_snapshotPath/${created.first.fileName}'),
        isFalse,
      );
      expect(server.fileExists('$_snapshotPath/notes.json'), isTrue);
      expect(
        server.requests.where(
          (request) =>
              request.method == 'DELETE' && request.uri.path == collection,
        ),
        isEmpty,
      );
    },
  );

  test('snapshots made during the same second keep both versions', () async {
    await device.exchange([_update('math', 'Mathematics')], 0);
    final originalDocument = server.document;
    final first = await device.createSnapshotBackup();
    await device.exchange([_update('math', 'Algebra', baseRevision: 1)], 1);
    final editedDocument = server.document;
    final second = await _backend(server).createSnapshotBackup();

    expect(first.fileName, isNot(second.fileName));
    expect(
      server.readJson('$_snapshotPath/${first.fileName}'),
      originalDocument,
    );
    expect(
      server.readJson('$_snapshotPath/${second.fileName}'),
      editedDocument,
    );
    expect(await device.listSnapshotBackups(), hasLength(2));
  });

  test(
    'a partial rollback snapshot prevents both rotation and restore',
    () async {
      await device.exchange([_update('lesson', 'Before')], 0);
      final first = await device.createSnapshotBackup();
      for (var i = 0; i < 4; i++) {
        await device.createSnapshotBackup();
      }
      await device.exchange([_update('lesson', 'New', baseRevision: 1)], 1);
      final original = server.document;
      server.requests.clear();
      server.truncate = true;
      await expectLater(
        device.restoreSnapshotBackup(first.fileName),
        throwsA(isA<WebDavException>()),
      );
      expect(server.document, original);
      expect(server.mainPuts, isEmpty);
      expect(server.requests.where((r) => r.method == 'DELETE'), isEmpty);
      final good = await device.createSnapshotBackup();
      expect(server.requests.where((r) => r.method == 'DELETE'), hasLength(1));
      expect(server.readJson('$_snapshotPath/${good.fileName}'), original);
      final files = await device.listSnapshotBackups();
      expect(
        files.where((file) {
          try {
            return server.readJson(
                  '$_snapshotPath/${file.fileName}',
                )['schemaVersion'] ==
                1;
          } on FormatException {
            return false;
          }
        }),
        hasLength(5),
      );
    },
  );

  test(
    'a racing restore retains the selected snapshot and the winning edit',
    () async {
      await device.exchange([_update('lesson', 'Original')], 0);
      final first = await device.createSnapshotBackup();
      for (var i = 0; i < 4; i++) {
        await device.createSnapshotBackup();
      }
      final other = {...server.document, 'cursor': 7};
      server.beforeMainPut = () {
        server.beforeMainPut = null;
        server.seedJson(_documentPath, other);
      };
      server.requests.clear();
      await expectLater(
        device.restoreSnapshotBackup(first.fileName),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'status', 412),
        ),
      );
      expect(server.document, other);
      expect(server.mainPuts, hasLength(1));
      expect(server.fileExists('$_snapshotPath/${first.fileName}'), isTrue);
      expect(await device.listSnapshotBackups(), hasLength(5));
    },
  );

  test(
    'restore advances revisions and makes a usable rollback backup',
    () async {
      final first = await device.exchange([_update('math', 'Mathematics')], 0);
      final backup = await device.createSnapshotBackup();
      final second = await device.exchange([
        _update('math', 'Algebra', baseRevision: 1),
        _update('music', 'Music'),
        SyncMutation(
          mutationId: 'delete-art',
          entity: _update('art', 'Art').entity,
          operation: SyncOperation.delete,
          baseRevision: 0,
        ),
      ], first.pull.cursor);
      final previousCursor = second.pull.cursor;
      final beforeRestore = server.document;
      server.now = server.now.add(const Duration(minutes: 1));

      await device.restoreSnapshotBackup(backup.fileName);

      final other = _backend(server);
      final restored = await other.pull(previousCursor);
      final entities = {
        for (final entity in restored.entities) entity.id: entity,
      };
      expect(entities['math']!.payload, {'title': 'Mathematics'});
      expect(entities['math']!.deleted, isFalse);
      expect(entities['music']!.deleted, isTrue);
      expect(entities['art']!.deleted, isTrue);
      expect(
        entities.values.map((entity) => entity.revision),
        everyElement(greaterThan(previousCursor)),
      );
      expect(restored.cursor, greaterThan(previousCursor));
      expect(server.document['cursor'], restored.cursor);
      final backups = await other.listSnapshotBackups();
      expect(backups, hasLength(2));
      expect(backups.last.fileName, backup.fileName);
      expect(
        server.readJson('$_snapshotPath/${backups.first.fileName}'),
        beforeRestore,
      );
    },
  );

  test(
    'the restore PUT waits for a durable intent and can be ruled out',
    () async {
      await device.push([_update('math', 'Before')], 0);
      final backup = await device.createSnapshotBackup();
      final etag = server.documentEtag;
      server.requests.clear();
      late WebDavRestoreIntent persisted;
      await expectLater(
        device.restoreSnapshotBackup(
          backup.fileName,
          beforePut: (intent) async {
            persisted = WebDavRestoreIntent.fromJson(intent.toJson());
            await Future<void>.delayed(Duration.zero);
            throw StateError('interrupted before PUT');
          },
        ),
        throwsStateError,
      );
      expect(server.mainPuts, isEmpty);
      expect(persisted.previousEtag, etag);
      expect(persisted.previousCursor, 1);
      expect(persisted.accountUid, _credentials.config.accountUid);
      server.requests.clear();
      expect(
        await _backend(server).checkRestoreIntent(persisted),
        WebDavRestoreState.unchanged,
      );
      expect(server.requests.single.method, 'GET');
    },
  );

  test(
    'restarted restore verifies its target on every read-only page',
    () async {
      await device.push([_update('math', 'Before')], 0);
      final backup = await device.createSnapshotBackup();
      await device.push([_update('music', 'Later')], 1);
      late WebDavRestoreIntent persisted;
      server.beforeMainPut = () {
        server.dropReply = true;
        server.failGet = true;
      };
      await expectLater(
        device.restoreSnapshotBackup(
          backup.fileName,
          beforePut: (intent) async {
            persisted = WebDavRestoreIntent.fromJson(intent.toJson());
          },
        ),
        throwsA(
          isA<WebDavException>().having(
            (e) => e.code,
            'lost response',
            WebDavErrorCode.networkError,
          ),
        ),
      );
      final restarted = _backend(server);
      server.requests.clear();
      expect(
        await restarted.checkRestoreIntent(persisted),
        WebDavRestoreState.applied,
      );
      final page = await restarted.pullRestoredPage(
        persisted,
        persisted.previousCursor,
        limit: 1,
      );
      expect(page.entities.single.id, 'math');
      expect(page.hasMore, isTrue);
      server.seedJson(_documentPath, {...server.document, 'cursor': 99});
      expect(
        await restarted.checkRestoreIntent(persisted),
        WebDavRestoreState.uncertain,
      );
      await expectLater(
        restarted.pullRestoredPage(persisted, page.cursor),
        throwsA(
          isA<AccountSyncException>().having(
            (e) => e.code,
            'third version',
            'webdav_restore_uncertain',
          ),
        ),
      );
      expect(server.requests.map((r) => r.method), [
        'GET',
        'GET',
        'GET',
        'GET',
      ]);
    },
  );

  test(
    'an invalid snapshot leaves the current document and backups intact',
    () async {
      await device.exchange([_update('math', 'Mathematics')], 0);
      const invalidName = 'orbit-snapshot-20261209-153000.json';
      server.seedJson('$_snapshotPath/$invalidName', {'schemaVersion': 999});
      final current = server.document;
      server.requests.clear();

      await expectLater(
        device.restoreSnapshotBackup(invalidName),
        throwsA(
          isA<WebDavException>().having(
            (error) => error.code,
            'code',
            WebDavErrorCode.invalidData,
          ),
        ),
      );

      expect(server.document, current);
      expect(
        server.requests.where((request) => request.method == 'PUT'),
        isEmpty,
      );
    },
  );

  test(
    'a rollback backup cleanup failure leaves the live document intact',
    () async {
      await device.exchange([_update('math', 'Mathematics')], 0);
      final first = await device.createSnapshotBackup();
      for (var i = 0; i < 4; i++) {
        await device.createSnapshotBackup();
      }
      await device.exchange([_update('math', 'Algebra', baseRevision: 1)], 1);
      final current = server.document;
      server.requests.clear();
      server.denyDeletes = true;

      await expectLater(
        device.restoreSnapshotBackup(first.fileName),
        throwsA(
          isA<WebDavException>().having(
            (error) => error.code,
            'code',
            WebDavErrorCode.forbidden,
          ),
        ),
      );

      expect(server.mainPuts, isEmpty);
      expect(server.document, current);
      expect(server.fileExists('$_snapshotPath/${first.fileName}'), isTrue);
    },
  );

  test(
    'account data deletion removes the main file and is idempotent',
    () async {
      await device.exchange([_update('math', 'Mathematics')], 0);
      final backup = await device.createSnapshotBackup();

      await device.deleteAccountData();
      await device.deleteAccountData();

      expect(server.fileExists(_documentPath), isFalse);
      expect(server.fileExists('$_snapshotPath/${backup.fileName}'), isTrue);
      expect(await device.snapshot(), isEmpty);
    },
  );
}

WebDavSyncBackend _backend(_MemoryDav server) => WebDavSyncBackend(
  client: WebDavClient(transport: server),
  credentials: _credentials,
  now: () => server.now,
);

SyncMutation _update(String id, String title, {int baseRevision = 0}) =>
    SyncMutation(
      mutationId: 'edit-$id',
      entity: SyncEntity(
        type: SyncEntityType.courseSession,
        id: id,
        payload: {'title': title},
      ),
      operation: SyncOperation.upsert,
      baseRevision: baseRevision,
    );

String? _header(WebDavHttpRequest request, String name) {
  final lowerCaseName = name.toLowerCase();
  for (final header in request.headers.entries) {
    if (header.key.toLowerCase() == lowerCaseName) return header.value;
  }
  return null;
}

typedef _File = ({List<int> bytes, String etag, DateTime modified});

class _MemoryDav implements WebDavHttpTransport {
  final requests = <WebDavHttpRequest>[];
  final _directories = {'/dav'};
  final _files = <String, _File>{};
  DateTime now = _initialTime;
  void Function()? beforeMainPut;
  void Function()? afterPut;
  bool truncate = false;
  bool emptyWrite = false;
  bool failGet = false;
  bool oversizedReadback = false;
  bool dropReply = false;
  int getBytes = 0;
  bool omitGetEtags = false;
  bool denyDeletes = false;
  int _version = 0;

  Iterable<WebDavHttpRequest> get mainPuts => requests.where(
    (request) => request.method == 'PUT' && request.uri.path == _documentPath,
  );

  Map<String, dynamic> get document => readJson(_documentPath);
  String get documentEtag => _files[_documentPath]!.etag;

  bool fileExists(String path) => _files.containsKey(path);

  Map<String, dynamic> readJson(String path) =>
      jsonDecode(utf8.decode(_files[path]!.bytes)) as Map<String, dynamic>;

  void seedJson(String path, Map<String, dynamic> json) {
    final parent = _parent(path);
    _directories.add(parent);
    _saveFile(path, utf8.encode(jsonEncode(json)));
  }

  _File _saveFile(String path, List<int> bytes) => _files[path] = (
    bytes: List.unmodifiable(bytes),
    etag: '"etag-${++_version}"',
    modified: now,
  );

  String _parent(String path) => path.substring(0, path.lastIndexOf('/'));

  @override
  Future<WebDavHttpResponse> send(WebDavHttpRequest request) async {
    requests.add(request);
    final path = request.uri.path.replaceFirst(RegExp(r'/$'), '');
    switch (request.method) {
      case 'MKCOL':
        if (_directories.contains(path)) {
          return const WebDavHttpResponse(statusCode: 405);
        }
        if (!_directories.contains(_parent(path))) {
          return const WebDavHttpResponse(statusCode: 409);
        }
        _directories.add(path);
        return const WebDavHttpResponse(statusCode: 201);
      case 'GET':
        if (failGet) {
          failGet = false;
          throw const SocketException('transient read failure');
        }
        final file = _files[path];
        if (file == null) return const WebDavHttpResponse(statusCode: 404);
        if (_header(request, 'If-None-Match') == file.etag) {
          return WebDavHttpResponse(
            statusCode: 304,
            headers: {'ETag': file.etag},
          );
        }
        getBytes += file.bytes.length;
        return WebDavHttpResponse(
          statusCode: 200,
          body: file.bytes,
          headers: {
            if (!omitGetEtags) 'ETag': file.etag,
            if (oversizedReadback && request.digestOnly)
              'Content-Length': '${WebDavClient.maxFileBytes + 1}',
          },
        );
      case 'PUT':
        if (!_directories.contains(_parent(path))) {
          return const WebDavHttpResponse(statusCode: 409);
        }
        if (path == _documentPath) beforeMainPut?.call();
        final original = _files[path];
        final ifMatch = _header(request, 'If-Match');
        if ((ifMatch != null && ifMatch != original?.etag) ||
            (_header(request, 'If-None-Match') == '*' && original != null)) {
          return const WebDavHttpResponse(statusCode: 412);
        }
        final file = _saveFile(
          path,
          emptyWrite
              ? []
              : truncate
              ? request.body.sublist(0, request.body.length ~/ 2)
              : request.body,
        );
        emptyWrite = false;
        truncate = false;
        afterPut?.call();
        afterPut = null;
        if (dropReply) {
          dropReply = false;
          throw const SocketException('lost response');
        }
        return WebDavHttpResponse(
          statusCode: original == null ? 201 : 204,
          headers: {'ETag': file.etag},
        );
      case 'PROPFIND':
        if (!_directories.contains(path)) {
          return const WebDavHttpResponse(statusCode: 404);
        }
        final body = StringBuffer('<d:multistatus xmlns:d="DAV:">');
        for (final directory in _directories.where(
          (directory) => directory == path || _parent(directory) == path,
        )) {
          body
            ..write('<d:response><d:href>$directory/</d:href><d:propstat>')
            ..write(
              '<d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>',
            )
            ..write(
              '<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>',
            );
        }
        for (final entry in _files.entries.where(
          (file) => _parent(file.key) == path,
        )) {
          body
            ..write(
              '<d:response><d:href>${entry.key}</d:href><d:propstat><d:prop>',
            )
            ..write(
              '<d:resourcetype/><d:getcontentlength>${entry.value.bytes.length}</d:getcontentlength>',
            )
            ..write(
              '<d:getlastmodified>${HttpDate.format(entry.value.modified)}</d:getlastmodified>',
            )
            ..write(
              '</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>',
            );
        }
        body.write('</d:multistatus>');
        return WebDavHttpResponse(
          statusCode: 207,
          body: utf8.encode(body.toString()),
        );
      case 'DELETE':
        if (denyDeletes) return const WebDavHttpResponse(statusCode: 403);
        return WebDavHttpResponse(
          statusCode: _files.remove(path) == null ? 404 : 204,
        );
      default:
        throw StateError('Unexpected WebDAV method ${request.method}');
    }
  }
}
