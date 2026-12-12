import 'dart:async';

import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/services/cloud_sync_queue.dart';
import 'package:orbit/services/secure_key_value_store.dart';

class WebDavCredentialStore {
  WebDavCredentialStore({SecureKeyValueStore? storage})
    : _storage = storage ?? FlutterSecureKeyValueStore();

  static const _prefix = 'orbit.webdav.';
  static const _serverUrlKey = '${_prefix}server_url';
  static const _remotePathKey = '${_prefix}remote_path';
  static const _usernameKey = '${_prefix}username';
  static const _passwordKey = '${_prefix}password';
  static const _presetKey = '${_prefix}preset';
  static const _allowInsecureHttpKey = '${_prefix}allow_insecure_http';

  final SecureKeyValueStore _storage;
  // All instances use the same credential keys, including after a provider is
  // recreated while a write is still running.
  static final _operations = SyncOperationQueue();

  Future<T> _serialized<T>(Future<T> Function() operation) =>
      _operations.run(() async {
        try {
          return await operation();
        } on FormatException {
          throw const FormatException('Invalid WebDAV credentials.');
        } on TimeoutException {
          throw TimeoutException('WebDAV credential storage timed out.');
        } catch (_) {
          // Platform errors may include the key's value or other account data.
          throw StateError('WebDAV credential storage failed.');
        }
      });

  Future<WebDavCredentials?> readCredentials() => _serialized(() async {
    final username = await _storage.read(_usernameKey);
    if (username == null) return null;
    final serverUrl = await _storage.read(_serverUrlKey);
    final password = await _storage.read(_passwordKey);
    if (serverUrl == null || password == null) return null;
    final remotePath = await _storage.read(_remotePathKey);
    final presetName = await _storage.read(_presetKey);
    final config = WebDavConfig(
      serverUrl: serverUrl,
      remotePath: remotePath ?? WebDavPreset.custom.defaultRemotePath,
      username: username,
      preset:
          WebDavPreset.values.asNameMap()[presetName] ?? WebDavPreset.custom,
      allowInsecureHttp: await _storage.read(_allowInsecureHttpKey) == 'true',
    );
    try {
      config.validate();
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
    return WebDavCredentials(config: config, password: password);
  });

  Future<void> saveCredentials(WebDavCredentials credentials) =>
      _serialized(() async {
        final config = credentials.config;
        config.validate();
        final serverUrl = config.normalizedServerUrl;
        final remotePath = config.normalizedRemotePath;
        // Commit the username last so an interrupted write leaves no usable
        // credentials instead of combining settings from different saves.
        await _storage.delete(_usernameKey);
        await _storage.write(_serverUrlKey, serverUrl);
        await _storage.write(_remotePathKey, remotePath);
        await _storage.write(_passwordKey, credentials.password);
        await _storage.write(_presetKey, config.preset.name);
        await _storage.write(
          _allowInsecureHttpKey,
          '${config.allowInsecureHttp}',
        );
        await _storage.write(_usernameKey, config.username);
      });

  Future<void> clearAll() => _serialized(() async {
    Object? failure;
    for (final key in [
      _usernameKey,
      _passwordKey,
      _serverUrlKey,
      _remotePathKey,
      _presetKey,
      _allowInsecureHttpKey,
    ]) {
      try {
        await _storage.delete(key);
      } catch (error) {
        // A failed username deletion must not leave a readable password.
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
  });
}
