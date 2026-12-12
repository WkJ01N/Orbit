import 'dart:convert';

import 'cloud_sync_queue.dart';
import 'secure_key_value_store.dart';

abstract interface class WemustCredentialStore {
  Future<({String username, String password})?> readCredentials();
  Future<void> saveCredentials(String username, String password);

  Future<String?> readCachedToken({Duration ttl = const Duration(minutes: 25)});
  Future<void> saveToken(String token);
  Future<void> clearToken();

  Future<String?> readCachedMoodleToken({
    Duration ttl = const Duration(days: 90),
  });
  Future<void> saveMoodleToken(String token);
  Future<void> clearMoodleToken();

  Future<({String? studentName, String? studentNo})?> readStudentIdentity();
  Future<void> saveStudentIdentity({String? studentName, String? studentNo});

  Future<void> clearAll();
}

typedef _TokenKeys = ({String value, String savedAt});

class FlutterWemustCredentialStore implements WemustCredentialStore {
  FlutterWemustCredentialStore({
    SecureKeyValueStore? storage,
    DateTime Function()? now,
  }) : _storage = storage ?? FlutterSecureKeyValueStore(),
       _now = now ?? DateTime.now;

  static const _prefix = 'orbit.wemust.';
  static const _usernameKey = '${_prefix}username';
  static const _passwordKey = '${_prefix}password';
  static const _timetableToken = (
    value: '${_prefix}token',
    savedAt: '${_prefix}token_saved_at',
  );
  static const _moodleToken = (
    value: '${_prefix}moodle_token',
    savedAt: '${_prefix}moodle_token_saved_at',
  );
  static const _studentIdentityKey = '${_prefix}student_identity';

  final SecureKeyValueStore _storage;
  final DateTime Function() _now;
  // Provider recreation can leave another instance committing the same
  // username, password and token keys.
  static final _operations = SyncOperationQueue();

  Future<T> _serialized<T>(Future<T> Function() operation) =>
      _operations.run(() async {
        try {
          return await operation();
        } catch (_) {
          // Platform exceptions may include the value passed to secure storage.
          throw StateError('WeMUST secure storage operation failed.');
        }
      });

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
  Future<void> saveCredentials(String username, String password) async {
    if (username.trim().isEmpty || password.isEmpty) {
      throw ArgumentError('WeMUST credentials are required.');
    }
    await _serialized(() async {
      // Commit the username last so an interrupted write cannot pair an old
      // username with a new password or a new username with an old password.
      await _storage.delete(_usernameKey);
      await _clearToken(_moodleToken);
      await _clearToken(_timetableToken);
      await _storage.delete(_studentIdentityKey);
      await _storage.write(_passwordKey, password);
      await _storage.write(_usernameKey, username);
    });
  }

  @override
  Future<String?> readCachedToken({
    Duration ttl = const Duration(minutes: 25),
  }) => _serialized(() => _readCachedToken(_timetableToken, ttl));

  @override
  Future<void> saveToken(String token) =>
      _serialized(() => _saveToken(_timetableToken, token));

  @override
  Future<void> clearToken() => _serialized(() => _clearToken(_timetableToken));

  @override
  Future<String?> readCachedMoodleToken({
    Duration ttl = const Duration(days: 90),
  }) => _serialized(() => _readCachedToken(_moodleToken, ttl));

  @override
  Future<void> saveMoodleToken(String token) =>
      _serialized(() => _saveToken(_moodleToken, token));

  @override
  Future<void> clearMoodleToken() =>
      _serialized(() => _clearToken(_moodleToken));

  Future<String?> _readCachedToken(_TokenKeys keys, Duration ttl) async {
    final timestamp = await _storage.read(keys.savedAt);
    final savedAt = timestamp == null ? null : DateTime.tryParse(timestamp);
    if (savedAt == null) return null;
    final age = _now().difference(savedAt);
    if (age.isNegative || age >= ttl) return null;
    final token = await _storage.read(keys.value);
    return token == null || token.isEmpty ? null : token;
  }

  Future<void> _saveToken(_TokenKeys keys, String token) async {
    if (token.isEmpty) {
      await _clearToken(keys);
      return;
    }
    await _storage.delete(keys.savedAt);
    await _storage.write(keys.value, token);
    await _storage.write(keys.savedAt, _now().toUtc().toIso8601String());
  }

  Future<void> _clearToken(_TokenKeys keys) async {
    await _storage.delete(keys.savedAt);
    await _storage.delete(keys.value);
  }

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
    var failed = false;
    for (final key in [
      _usernameKey,
      _passwordKey,
      _moodleToken.savedAt,
      _moodleToken.value,
      _timetableToken.savedAt,
      _timetableToken.value,
      _studentIdentityKey,
    ]) {
      try {
        await _storage.delete(key);
      } catch (_) {
        // A single inaccessible key must not prevent the rest of sign-out.
        failed = true;
      }
    }
    if (failed) throw StateError('Incomplete WeMUST sign-out.');
  });
}

String? _displayValue(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty ? null : text;
}
