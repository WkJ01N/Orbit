import 'dart:async';
import 'dart:io';

import 'package:orbit/models/account_sync.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/services/webdav_client.dart';
import 'package:orbit/services/webdav_credential_store.dart';

export 'package:orbit/services/account_errors.dart';

bool isAccountNetworkError(Object error) {
  if (error is WebDavException) {
    return error.code == WebDavErrorCode.networkError;
  }
  if (error is SocketException || error is TimeoutException) return true;
  final message = error.toString().toLowerCase();
  return message.contains('network') ||
      message.contains('timeout') ||
      message.contains('socket') ||
      message.contains('unreachable') ||
      message.contains('connection') ||
      message.contains('网络') ||
      message.contains('網路') ||
      message.contains('連線');
}

abstract interface class SyncBackend {
  bool get configured;
  Future<SyncPushResult> push(List<SyncMutation> mutations, int cursor);
  Future<SyncPullResult> pull(int cursor, {int limit = 200});
  Future<List<SyncEntity>> snapshot();
  Future<void> deleteAccountData();
}

abstract interface class OptimizedSyncBackend {
  Future<SyncExchangeResult> exchange(
    List<SyncMutation> mutations,
    int cursor, {
    int limit = 200,
  });
}

class WebDavAccountService {
  WebDavAccountService({
    required this._credentialStore,
    required this._client,
    this._clearSyncCache,
  });

  final WebDavCredentialStore _credentialStore;
  final WebDavClient _client;
  final void Function()? _clearSyncCache;
  Future<void> _pending = Future<void>.value();

  Future<WebDavCredentials?> restoreCredentials() =>
      _credentialStore.readCredentials();

  Future<SyncAccount?> restoreSession() async =>
      (await restoreCredentials())?.config.toSyncAccount();

  Future<void> testConnection(WebDavCredentials credentials) =>
      _client.testConnection(credentials);

  Future<SyncAccount> connect(WebDavCredentials credentials) =>
      _serialize(() async {
        await testConnection(credentials);
        await _client.ensureDirectory(credentials, const []);
        final account = credentials.config.toSyncAccount();
        await _credentialStore.saveCredentials(credentials);
        _clearSyncCache?.call();
        return account;
      });

  Future<void> disconnect() => _serialize(() async {
    try {
      await _credentialStore.clearAll();
    } finally {
      _clearSyncCache?.call();
    }
  });

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _pending.then((_) => operation());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}
