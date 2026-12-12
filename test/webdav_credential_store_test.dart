import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/services/secure_key_value_store.dart';
import 'package:orbit/services/webdav_credential_store.dart';

const _usernameKey = 'orbit.webdav.username';
const _passwordKey = 'orbit.webdav.password';
const _original = WebDavCredentials(
  config: WebDavConfig(
    serverUrl: 'HTTP://192.168.1.20:8080//dav',
    remotePath: '//school//Orbit/',
    username: 'person',
    preset: WebDavPreset.alist,
    allowInsecureHttp: true,
  ),
  password: ' 密码:with spaces ',
);
const _replacement = WebDavCredentials(
  config: WebDavConfig(
    serverUrl: 'https://example.test/dav/',
    username: 'another',
  ),
  password: 'different',
);

void main() {
  test(
    'stores normalized configuration and password under secure keys',
    () async {
      final secure = _MemorySecureStore();
      final store = WebDavCredentialStore(storage: secure);

      expect(await store.readCredentials(), isNull);
      await store.saveCredentials(_original);

      expect(secure.values, {
        'orbit.webdav.server_url': 'http://192.168.1.20:8080/dav/',
        'orbit.webdav.remote_path': '/school/Orbit',
        _usernameKey: _original.config.username,
        _passwordKey: _original.password,
        'orbit.webdav.preset': 'alist',
        'orbit.webdav.allow_insecure_http': 'true',
      });
      final credentials = (await store.readCredentials())!;
      expect(credentials.config.accountUid, _original.config.accountUid);
      expect(credentials.config.allowInsecureHttp, isTrue);
      expect(credentials.config.preset, WebDavPreset.alist);
      expect(credentials.password, _original.password);

      secure.values['orbit.wemust.password'] = 'another service';
      await store.clearAll();
      expect(await store.readCredentials(), isNull);
      expect(secure.values, {'orbit.wemust.password': 'another service'});
    },
  );

  test('reads wait for writes across store instances', () async {
    final secure = _MemorySecureStore();
    final first = WebDavCredentialStore(storage: secure);
    final second = WebDavCredentialStore(storage: secure);
    await first.saveCredentials(_original);

    final entered = Completer<void>();
    final resume = Completer<void>();
    secure.onWrite = (key) async {
      if (key == _passwordKey) {
        entered.complete();
        await resume.future;
      }
    };
    final saving = first.saveCredentials(_replacement);
    await entered.future;
    var readFinished = false;
    final reading = second.readCredentials().then((credentials) {
      readFinished = true;
      return credentials;
    });
    await Future<void>.value();
    expect(readFinished, isFalse);
    resume.complete();

    await saving;
    final credentials = (await reading)!;
    expect(credentials.config.username, _replacement.config.username);
    expect(credentials.password, _replacement.password);
  });

  test('an interrupted write cannot be read as mixed credentials', () async {
    final secure = _MemorySecureStore();
    final store = WebDavCredentialStore(storage: secure);
    await store.saveCredentials(_original);
    secure.onWrite = (key) async {
      if (key == _passwordKey) throw StateError('Write failed');
    };
    await expectLater(store.saveCredentials(_replacement), throwsStateError);
    expect(await store.readCredentials(), isNull);

    secure.onWrite = null;
    await store.saveCredentials(_replacement);
    expect((await store.readCredentials())?.password, _replacement.password);
  });

  test(
    'a failed key deletion still clears other credentials and releases the queue',
    () async {
      final secure = _MemorySecureStore();
      final store = WebDavCredentialStore(storage: secure);
      await store.saveCredentials(_original);
      secure.onDelete = (key) async {
        if (key == _usernameKey) throw StateError(_original.password);
      };
      await expectLater(
        store.clearAll(),
        throwsA(
          isA<StateError>().having(
            (e) => e.toString(),
            'message',
            isNot(contains(_original.password)),
          ),
        ),
      );
      expect(secure.values.keys, [_usernameKey]);
      expect(await store.readCredentials(), isNull);
      secure.onDelete = null;
      await store.clearAll();
      expect(secure.values, isEmpty);
    },
  );

  test('a timed out save is redacted and a queued save can commit', () async {
    final secure = _MemorySecureStore();
    final store = WebDavCredentialStore(storage: secure);
    secure.onWrite = (key) async {
      if (key == _passwordKey) {
        secure.onWrite = null;
        throw TimeoutException(_original.password);
      }
    };
    final failed = store.saveCredentials(_original);
    final next = WebDavCredentialStore(
      storage: secure,
    ).saveCredentials(_replacement);
    await expectLater(
      failed,
      throwsA(
        isA<TimeoutException>().having(
          (e) => e.toString(),
          'message',
          isNot(contains(_original.password)),
        ),
      ),
    );
    await next;
    expect((await store.readCredentials())?.password, _replacement.password);
  });

  test('a malformed stored path never restores a partial account', () async {
    final secure = _MemorySecureStore();
    final store = WebDavCredentialStore(storage: secure);
    await store.saveCredentials(_original);
    secure.values['orbit.webdav.remote_path'] = '/课表%00A';
    expect(await store.readCredentials(), isNull);
    await store.saveCredentials(_replacement);
    expect((await store.readCredentials())?.password, _replacement.password);
  });
}

class _MemorySecureStore implements SecureKeyValueStore {
  final values = <String, String>{};
  Future<void> Function(String key)? onWrite;
  Future<void> Function(String key)? onDelete;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    await onWrite?.call(key);
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    await onDelete?.call(key);
    values.remove(key);
  }
}
