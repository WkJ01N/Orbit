import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/services/webdav_client.dart';
import 'package:orbit/services/webdav_sync_backend.dart';

class _DocumentTransport implements WebDavHttpTransport {
  final requests = <WebDavHttpRequest>[];
  List<int>? _bytes;
  int _version = 0;
  String get _etag => '"$_version"';

  @override
  Future<WebDavHttpResponse> send(WebDavHttpRequest request) async {
    requests.add(request);
    switch (request.method) {
      case 'GET':
        final bytes = _bytes;
        if (bytes == null) return const WebDavHttpResponse(statusCode: 404);
        if (request.headers['If-None-Match'] == _etag) {
          return const WebDavHttpResponse(statusCode: 304);
        }
        return WebDavHttpResponse(
          statusCode: 200,
          headers: {'ETag': _etag},
          body: bytes,
        );
      case 'MKCOL':
        return const WebDavHttpResponse(statusCode: 201);
      case 'PUT':
        final exists = _bytes != null;
        if ((exists && request.headers['If-Match'] != _etag) ||
            (!exists && request.headers['If-None-Match'] != '*')) {
          return const WebDavHttpResponse(statusCode: 412);
        }
        _bytes = request.body;
        _version++;
        return WebDavHttpResponse(statusCode: 201, headers: {'ETag': _etag});
      default:
        throw StateError('Unexpected method: ${request.method}');
    }
  }
}

WebDavSyncBackend _backend(_DocumentTransport transport) => WebDavSyncBackend(
  client: WebDavClient(transport: transport),
  credentials: const WebDavCredentials(
    config: WebDavConfig(
      serverUrl: 'https://example.invalid/dav/',
      username: 'user',
    ),
    password: 'password',
  ),
);

SyncMutation _mutation(
  String id,
  String kind, {
  String room = 'A101',
  int baseRevision = 0,
}) => SyncMutation(
  mutationId: 'change-$id-$room',
  entity: SyncEntity(
    type: SyncEntityType.courseSession,
    id: id,
    payload: {'kind': kind, 'room': room},
  ),
  operation: SyncOperation.upsert,
  baseRevision: baseRevision,
);

void main() {
  test(
    'WebDAV syncs courses and exams together through its entity document',
    () async {
      final transport = _DocumentTransport();
      final backend = _backend(transport);
      final course = _mutation('course|one', 'course');
      final exam = _mutation('exam|one', 'exam');

      final pushed = await backend.push([course, exam], 0);
      final pulled = await _backend(transport).pull(0);

      expect(pushed.accepted, {course.mutationId: 1, exam.mutationId: 2});
      expect(pulled.entities.map((entity) => entity.payload['kind']), [
        'course',
        'exam',
      ]);
      expect(pulled.entities.map((entity) => entity.id), [
        'course|one',
        'exam|one',
      ]);
      expect(transport.requests.map((request) => request.method), [
        'GET',
        'MKCOL',
        'PUT',
        'GET', // Read back the write before acknowledging either mutation.
        'GET',
      ]);
      expect(
        transport.requests
            .where((request) => request.method != 'MKCOL')
            .every(
              (request) => request.uri.path == '/dav/Orbit/orbit-sync-v1.json',
            ),
        isTrue,
      );
    },
  );

  test('a stale exam edit conflicts with the winning revision', () async {
    final transport = _DocumentTransport();
    final first = _backend(transport);
    final second = _backend(transport);
    final exam = _mutation('exam|one', 'exam');
    final seeded = await first.push([exam], 0);
    final originalRevision = seeded.accepted[exam.mutationId]!;
    final winner = _mutation(
      exam.entity.id,
      'exam',
      room: 'B201',
      baseRevision: originalRevision,
    );
    final stale = _mutation(
      exam.entity.id,
      'exam',
      room: 'C301',
      baseRevision: originalRevision,
    );

    final accepted = await first.push([winner], seeded.cursor);
    final conflicted = await second.exchange([stale], seeded.cursor);

    expect(conflicted.push.accepted, isEmpty);
    final conflict = conflicted.push.conflicts.single;
    expect(conflict.local, same(stale));
    expect(conflict.remote.revision, accepted.accepted[winner.mutationId]);
    expect(conflict.remote.payload, winner.entity.payload);
    expect((await second.snapshot()).single.payload['kind'], 'exam');
  });
}
