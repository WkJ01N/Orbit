import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:orbit/models/account_sync.dart';

const _defaultRemotePath = '/Orbit';

enum WebDavPreset {
  jianguoyun('https://dav.jianguoyun.com/dav/'),
  nextcloud('https://your-cloud.example/remote.php/dav/files/username/'),
  alist('https://your-alist.example/dav/'),
  custom(null);

  const WebDavPreset(this.defaultServerUrl);

  final String? defaultServerUrl;
  String get defaultRemotePath => _defaultRemotePath;
}

class WebDavConfig {
  const WebDavConfig({
    required this.serverUrl,
    this.remotePath = _defaultRemotePath,
    required this.username,
    this.preset = WebDavPreset.custom,
    this.allowInsecureHttp = false,
  });

  final String serverUrl;
  final String remotePath;
  final String username;
  final WebDavPreset preset;
  final bool allowInsecureHttp;

  Uri get serverUri =>
      normalizeServerUrl(serverUrl, allowInsecureHttp: allowInsecureHttp);

  String get normalizedServerUrl => serverUri.toString();

  List<String> get remotePathSegments {
    final segments = _pathSegments(remotePath.trim());
    return segments.isEmpty ? const ['Orbit'] : segments;
  }

  String get normalizedRemotePath =>
      '/${remotePathSegments.map(Uri.encodeComponent).join('/')}';

  String get accountUid {
    final accountKey =
        '$normalizedServerUrl|$normalizedRemotePath|${username.trim().toLowerCase()}';
    final digest = sha256.convert(utf8.encode(accountKey)).toString();
    return 'webdav:${digest.substring(0, 24)}';
  }

  SyncAccount toSyncAccount() =>
      SyncAccount(uid: accountUid, email: username, username: serverUri.host);

  void validate() {
    serverUri;
    remotePathSegments;
    if (username.trim().isEmpty ||
        username.contains(':') ||
        _control.hasMatch(username)) {
      throw const FormatException('Invalid WebDAV username.');
    }
  }

  /// Resolves a resource within the configured remote directory.
  Uri resolvePath(String relativePath, {bool directory = false}) {
    final base = serverUri;
    if (relativePath.startsWith('//') || _urlScheme.hasMatch(relativePath)) {
      throw const FormatException('Invalid WebDAV relative path.');
    }
    return base.replace(
      pathSegments: [
        ...base.pathSegments.where((segment) => segment.isNotEmpty),
        ...remotePathSegments,
        ..._pathSegments(relativePath),
        if (directory) '',
      ],
    );
  }

  static Uri normalizeServerUrl(
    String serverUrl, {
    bool allowInsecureHttp = false,
  }) {
    final input = serverUrl.trim();
    final match = _serverUrl.firstMatch(input);
    if (match == null || _control.hasMatch(input)) {
      throw const FormatException('Invalid WebDAV server URL.');
    }
    final authority = match[2]!;
    if (authority.contains('@') || authority.contains(_whitespace)) {
      throw const FormatException('Invalid WebDAV server URL.');
    }
    final uri = Uri.tryParse('${match[1]}://$authority');
    if (uri == null || uri.host.isEmpty) {
      throw const FormatException('Invalid WebDAV server URL.');
    }
    if (uri.scheme == 'http' && !allowInsecureHttp) {
      throw const FormatException('WebDAV HTTP requires explicit permission.');
    }
    // Check raw components before Uri can remove any dot segments.
    final path = _pathSegments(match[3] ?? '');
    return path.isEmpty
        ? uri.replace(path: '/')
        : uri.replace(pathSegments: [...path, '']);
  }
}

class WebDavCredentials {
  const WebDavCredentials({required this.config, required this.password});

  final WebDavConfig config;
  final String password;
}

class WebDavSnapshotInfo {
  const WebDavSnapshotInfo({
    required this.fileName,
    required this.createdAt,
    required this.sizeBytes,
  });

  final String fileName;
  final DateTime createdAt;
  final int sizeBytes;
}

final _serverUrl = RegExp(
  r'^(https?)://([^/?#\\]+)(/[^?#]*)?$',
  caseSensitive: false,
);
final _urlScheme = RegExp(r'^[a-z][a-z0-9+.-]*://', caseSensitive: false);
final _whitespace = RegExp(r'\s');
final _control = RegExp(r'[\x00-\x1f\x7f]');
final _pathSeparators = RegExp(r'[/\\]');
final _escape = RegExp(r'%[a-fA-F0-9]{2}');
final _literalPercent = RegExp(r'%(?![a-fA-F0-9]{2})');

List<String> _pathSegments(String path) => [
  for (final segment in path.split('/'))
    if (segment.isNotEmpty) _decodeSegment(segment),
];

String _decodeSegment(String segment) {
  final decoded = _decodeEscapes(segment);
  var value = decoded;
  // A proxy and the WebDAV server can both decode the same path.
  while (true) {
    if (value == '.' ||
        value == '..' ||
        _pathSeparators.hasMatch(value) ||
        _control.hasMatch(value)) {
      throw const FormatException('Invalid WebDAV path segment.');
    }
    if (!_escape.hasMatch(value)) return decoded;
    value = _decodeEscapes(value);
  }
}

String _decodeEscapes(String value) {
  if (!_escape.hasMatch(value)) return value;
  try {
    return Uri.decodeComponent(value.replaceAll(_literalPercent, '%25'));
  } on FormatException {
    throw const FormatException('Invalid WebDAV path encoding.');
  }
}
