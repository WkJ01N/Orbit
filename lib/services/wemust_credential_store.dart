import 'dart:convert';

import 'orbit_api_client.dart';

abstract interface class WemustCredentialStore {
  Future<({String username, String password})?> readCredentials();
  Future<void> saveCredentials(String username, String password);

  Future<String?> readCachedToken({Duration ttl = const Duration(minutes: 25)});
  Future<void> saveToken(String token);
  Future<void> clearToken();

  Future<({String? studentName, String? studentNo})?> readStudentIdentity();
  Future<void> saveStudentIdentity({String? studentName, String? studentNo});

  Future<void> clearAll();
}

class FlutterWemustCredentialStore implements WemustCredentialStore {
  FlutterWemustCredentialStore({
    SecureKeyValueStore? storage,
    DateTime Function()? now,
  }) : _storage = storage ?? FlutterSecureKeyValueStore(),
       _now = now ?? DateTime.now;

  static const _prefix = 'orbit.wemust.';
  static const _usernameKey = '${_prefix}username';
  static const _passwordKey = '${_prefix}password';
  static const _tokenKey = '${_prefix}token';
  static const _tokenSavedAtKey = '${_prefix}token_saved_at';
  static const _studentIdentityKey = '${_prefix}student_identity';

  final SecureKeyValueStore _storage;
  final DateTime Function() _now;
  Future<void> _tail = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  @override
  Future<({String username, String password})?> readCredentials() =>
      _serialized(() async {
        final username = await _storage.read(_usernameKey);
        if (username == null || username.trim().isEmpty) return null;
        final password = await _storage.read(_passwordKey);
        if (password == null || password.isEmpty) return null;
        return (username: username, password: password);
      });

  @override
  Future<void> saveCredentials(String username, String password) =>
      _serialized(() async {
        if (username.trim().isEmpty || password.isEmpty) {
          throw ArgumentError('WeMUST credentials are required.');
        }
        // Commit the username last so an interrupted write cannot pair an old
        // username with a new password or a new username with an old password.
        await _storage.delete(_usernameKey);
        await _clearToken();
        await _storage.delete(_studentIdentityKey);
        await _storage.write(_passwordKey, password);
        await _storage.write(_usernameKey, username);
      });

  @override
  Future<String?> readCachedToken({
    Duration ttl = const Duration(minutes: 25),
  }) => _serialized(() async {
    final timestamp = await _storage.read(_tokenSavedAtKey);
    final savedAt = timestamp == null ? null : DateTime.tryParse(timestamp);
    if (savedAt == null) return null;
    final age = _now().difference(savedAt);
    if (age.isNegative || age >= ttl) return null;
    final token = await _storage.read(_tokenKey);
    return token == null || token.isEmpty ? null : token;
  });

  @override
  Future<void> saveToken(String token) => _serialized(() async {
    if (token.isEmpty) {
      await _clearToken();
      return;
    }
    await _storage.delete(_tokenSavedAtKey);
    await _storage.write(_tokenKey, token);
    await _storage.write(_tokenSavedAtKey, _now().toUtc().toIso8601String());
  });

  Future<void> _clearToken() async {
    await _storage.delete(_tokenSavedAtKey);
    await _storage.delete(_tokenKey);
  }

  @override
  Future<void> clearToken() => _serialized(_clearToken);

  @override
  Future<({String? studentName, String? studentNo})?> readStudentIdentity() =>
      _serialized(() async {
        final raw = await _storage.read(_studentIdentityKey);
        if (raw == null) return null;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! Map<String, dynamic>) return null;
          final studentName = _displayValue(decoded['studentName']);
          final studentNo = _displayValue(decoded['studentNo']);
          return studentName == null && studentNo == null
              ? null
              : (studentName: studentName, studentNo: studentNo);
        } on FormatException {
          return null;
        }
      });

  @override
  Future<void> saveStudentIdentity({String? studentName, String? studentNo}) =>
      _serialized(() async {
        final name = _displayValue(studentName);
        final number = _displayValue(studentNo);
        if (name == null && number == null) {
          await _storage.delete(_studentIdentityKey);
          return;
        }
        await _storage.write(
          _studentIdentityKey,
          jsonEncode({'studentName': name, 'studentNo': number}),
        );
      });

  @override
  Future<void> clearAll() => _serialized(() async {
    await _storage.delete(_usernameKey);
    await _storage.delete(_passwordKey);
    await _clearToken();
    await _storage.delete(_studentIdentityKey);
  });
}

String? _displayValue(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty ? null : text;
}
