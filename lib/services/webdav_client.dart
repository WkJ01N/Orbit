import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:orbit/models/webdav_sync.dart';
import 'package:xml/xml.dart';

enum WebDavErrorCode {
  invalidConfig,
  unauthorized,
  forbidden,
  notFound,
  conflict,
  rateLimited,
  serverError,
  networkError,
  invalidData,
}

class WebDavException implements Exception {
  const WebDavException(this.code, this.message, {this.statusCode});

  final WebDavErrorCode code;
  final int? statusCode;
  final String message;

  @override
  String toString() => 'WebDavException(${code.name}): $message';
}

class WebDavHttpRequest {
  const WebDavHttpRequest({
    required this.method,
    required this.uri,
    this.headers = const {},
    this.body = const [],
  });

  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final List<int> body;
}

class WebDavHttpResponse {
  const WebDavHttpResponse({
    required this.statusCode,
    this.headers = const {},
    this.body = const [],
  });

  final int statusCode;
  final Map<String, String> headers;
  final List<int> body;

  String? header(String name) {
    final normalized = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == normalized) return entry.value;
    }
    return null;
  }
}

abstract interface class WebDavHttpTransport {
  Future<WebDavHttpResponse> send(WebDavHttpRequest request);
}

class IoWebDavHttpTransport implements WebDavHttpTransport {
  const IoWebDavHttpTransport({this.timeout = const Duration(seconds: 30)});

  final Duration timeout;

  @override
  Future<WebDavHttpResponse> send(WebDavHttpRequest request) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      return await _send(client, request).timeout(timeout);
    } finally {
      client.close(force: true);
    }
  }

  Future<WebDavHttpResponse> _send(
    HttpClient client,
    WebDavHttpRequest request,
  ) async {
    final outgoing = await client.openUrl(request.method, request.uri);
    // Keep Basic credentials on the configured endpoint, even on redirects.
    outgoing.followRedirects = false;
    request.headers.forEach(outgoing.headers.set);
    outgoing.contentLength = request.body.length;
    if (request.body.isNotEmpty) outgoing.add(request.body);

    final response = await outgoing.close();
    final headers = <String, String>{};
    response.headers.forEach((name, values) {
      headers[name] = values.join(', ');
    });
    final body = BytesBuilder(copy: false);
    await for (final chunk in response) {
      body.add(chunk);
    }
    return WebDavHttpResponse(
      statusCode: response.statusCode,
      headers: headers,
      body: body.takeBytes(),
    );
  }
}

class WebDavGetResult {
  const WebDavGetResult({
    this.bytes = const [],
    this.etag,
    this.notModified = false,
  });

  final List<int> bytes;
  final String? etag;
  final bool notModified;
}

class WebDavDirectoryEntry {
  const WebDavDirectoryEntry({
    required this.fileName,
    required this.path,
    required this.sizeBytes,
    this.lastModified,
    this.isDirectory = false,
  });

  final String fileName;
  final String path;
  final int sizeBytes;
  final DateTime? lastModified;
  final bool isDirectory;
}

class WebDavClient {
  WebDavClient({WebDavHttpTransport? transport})
    : _transport = transport ?? const IoWebDavHttpTransport();

  static const _invalidConfig = WebDavException(
    WebDavErrorCode.invalidConfig,
    'The WebDAV address, credentials, or path are invalid.',
  );
  static const _invalidData = WebDavException(
    WebDavErrorCode.invalidData,
    'The WebDAV server returned an invalid directory listing.',
  );
  static const _xmlType = 'application/xml; charset=utf-8';
  static final _probeProperties = utf8.encode(
    '<?xml version="1.0" encoding="utf-8"?>'
    '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>',
  );
  static final _directoryProperties = utf8.encode(
    '<?xml version="1.0" encoding="utf-8"?>'
    '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/>'
    '<d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>',
  );

  final WebDavHttpTransport _transport;

  Future<void> testConnection(WebDavCredentials creds) async {
    final response = await _send(
      creds,
      'PROPFIND',
      _resolve(creds, '', directory: true),
      headers: const {'Depth': '0', 'Content-Type': _xmlType},
      body: _probeProperties,
    );
    _requireStatus(response, const {200, 207, 404});
  }

  /// Creates the configured directory and each additional segment in order.
  Future<void> ensureDirectory(
    WebDavCredentials creds,
    List<String> segments,
  ) async {
    if (segments.any((s) => s.trim().isEmpty || s.contains('/'))) {
      throw _invalidConfig;
    }
    final target = _resolve(creds, segments.join('/'), directory: true);
    final path = target.pathSegments.where((part) => part.isNotEmpty).toList();
    final baseLength = creds.config.serverUri.pathSegments
        .where((part) => part.isNotEmpty)
        .length;
    for (var length = baseLength + 1; length <= path.length; length++) {
      final directory = target.replace(
        pathSegments: [...path.take(length), ''],
      );
      final response = await _send(creds, 'MKCOL', directory);
      _requireStatus(response, const {200, 201, 204, 301, 405});
    }
  }

  Future<WebDavGetResult?> getFile(
    WebDavCredentials creds,
    String relativeFile, {
    String? ifNoneMatch,
  }) async {
    final response = await _send(
      creds,
      'GET',
      _fileUri(creds, relativeFile),
      headers: {'If-None-Match': ?ifNoneMatch},
    );
    if (response.statusCode == 404) return null;
    final etag = response.header('ETag');
    if (response.statusCode == 304) {
      if (ifNoneMatch == null) {
        throw const WebDavException(
          WebDavErrorCode.invalidData,
          'The WebDAV server returned an unexpected Not Modified response.',
          statusCode: 304,
        );
      }
      return WebDavGetResult(etag: etag ?? ifNoneMatch, notModified: true);
    }
    _requireStatus(response, const {200});
    return WebDavGetResult(bytes: response.body, etag: etag);
  }

  Future<String?> putFile(
    WebDavCredentials creds,
    String relativeFile,
    List<int> bytes, {
    String contentType = 'application/octet-stream',
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    if (ifMatch != null && ifNoneMatch != null) throw _invalidConfig;
    final response = await _send(
      creds,
      'PUT',
      _fileUri(creds, relativeFile),
      headers: {
        'Content-Type': contentType,
        'If-Match': ?ifMatch,
        'If-None-Match': ?ifNoneMatch,
      },
      body: bytes,
    );
    _requireStatus(response, const {200, 201, 204});
    return response.header('ETag');
  }

  Future<void> deleteFile(WebDavCredentials creds, String relativeFile) async {
    final response = await _send(
      creds,
      'DELETE',
      _fileUri(creds, relativeFile),
    );
    _requireStatus(response, const {200, 204, 404});
  }

  Future<List<WebDavDirectoryEntry>> listDirectory(
    WebDavCredentials creds,
    String relativeDir,
  ) async {
    final directory = _resolve(creds, relativeDir, directory: true);
    final response = await _send(
      creds,
      'PROPFIND',
      directory,
      headers: const {'Depth': '1', 'Content-Type': _xmlType},
      body: _directoryProperties,
    );
    if (response.statusCode == 404) return const [];
    _requireStatus(response, const {200, 207});
    try {
      final doc = XmlDocument.parse(utf8.decode(response.body));
      final root = doc.rootElement;
      if (doc.doctypeElement != null || _localName(root) != 'multistatus') {
        throw _invalidData;
      }
      return [
        for (final child in root.childElements.where(
          (node) => _localName(node) == 'response',
        ))
          ?_directoryEntry(child, directory),
      ];
    } on XmlException {
      throw _invalidData;
    } on FormatException {
      throw _invalidData;
    } on StateError {
      throw _invalidData;
    }
  }

  Uri _fileUri(WebDavCredentials creds, String relativeFile) {
    final uri = _resolve(creds, relativeFile);
    if (uri.path == _resolve(creds, '').path) {
      throw _invalidConfig;
    }
    return uri;
  }

  Uri _resolve(
    WebDavCredentials creds,
    String relativePath, {
    bool directory = false,
  }) {
    try {
      creds.config.validate();
      return creds.config.resolvePath(relativePath, directory: directory);
    } on FormatException {
      throw _invalidConfig;
    } on ArgumentError {
      throw _invalidConfig;
    }
  }

  Future<WebDavHttpResponse> _send(
    WebDavCredentials creds,
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int> body = const [],
  }) async {
    final username = creds.config.username;
    final token = base64Encode(utf8.encode('$username:${creds.password}'));
    try {
      return await _transport.send(
        WebDavHttpRequest(
          method: method,
          uri: uri,
          headers: {'Authorization': 'Basic $token', ...headers},
          body: body,
        ),
      );
    } catch (_) {
      // Transport failures can contain request headers or other secrets.
      throw const WebDavException(
        WebDavErrorCode.networkError,
        'Could not reach the WebDAV server.',
      );
    }
  }

  void _requireStatus(WebDavHttpResponse response, Set<int> accepted) {
    final status = response.statusCode;
    if (accepted.contains(status)) return;
    final code = switch (status) {
      401 => WebDavErrorCode.unauthorized,
      403 => WebDavErrorCode.forbidden,
      404 => WebDavErrorCode.notFound,
      409 || 412 => WebDavErrorCode.conflict,
      429 => WebDavErrorCode.rateLimited,
      _ => WebDavErrorCode.serverError,
    };
    throw WebDavException(
      code,
      'The WebDAV server returned HTTP $status.',
      statusCode: status,
    );
  }
}

String _localName(XmlElement element) => element.name.local.toLowerCase();

XmlElement? _child(XmlElement element, String localName) {
  for (final child in element.childElements) {
    if (_localName(child) == localName) return child;
  }
  return null;
}

bool _isSuccessful(XmlElement element) {
  final status = _child(element, 'status')?.innerText;
  return status == null || RegExp(r'\s2\d\d(?:\s|$)').hasMatch(status);
}

WebDavDirectoryEntry? _directoryEntry(XmlElement response, Uri directory) {
  final href = _child(response, 'href')?.innerText.trim();
  if (href == null || href.isEmpty || !_isSuccessful(response)) return null;
  final uri = directory.resolve(href);
  if (!uri.hasAuthority ||
      uri.scheme != directory.scheme ||
      uri.origin != directory.origin) {
    return null;
  }

  final parent = directory.pathSegments
      .where((part) => part.isNotEmpty)
      .toList();
  final path = uri.pathSegments.toList();
  if (path.isNotEmpty && path.last.isEmpty) path.removeLast();
  if (path.length != parent.length + 1) return null;
  for (var i = 0; i < parent.length; i++) {
    if (parent[i] != path[i]) return null;
  }
  final name = path.last;
  if (name.isEmpty ||
      name == '.' ||
      name == '..' ||
      name.contains(RegExp(r'[/\\]'))) {
    return null;
  }

  final properties = [
    response,
    for (final child in response.childElements)
      if (_localName(child) == 'propstat' && _isSuccessful(child))
        ?_child(child, 'prop'),
  ];
  XmlElement? property(String localName) {
    for (final element in properties) {
      final value = _child(element, localName);
      if (value != null) return value;
    }
    return null;
  }

  final size = int.tryParse(
    property('getcontentlength')?.innerText.trim() ?? '',
  );
  final modified = property('getlastmodified')?.innerText.trim();
  final kind = property('resourcetype');
  return WebDavDirectoryEntry(
    fileName: name,
    path: uri.path,
    sizeBytes: size != null && size >= 0 ? size : 0,
    lastModified: modified == null ? null : _tryDate(modified),
    isDirectory:
        uri.path.endsWith('/') ||
        (kind != null && _child(kind, 'collection') != null),
  );
}

DateTime? _tryDate(String value) {
  try {
    return HttpDate.parse(value);
  } on HttpException {
    return DateTime.tryParse(value);
  }
}
