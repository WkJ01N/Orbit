import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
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
    this.digestOnly = false,
  });

  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final List<int> body;
  final bool digestOnly;

  // Only the responses consumed by the client have a body budget.
  int _responseLimit(int status) => switch ((method, status)) {
    ('GET', 200) => WebDavClient.maxFileBytes,
    ('PROPFIND', 200 || 207) =>
      headers['Depth'] == '0' ? 64 * 1024 : 2 * 1024 * 1024,
    _ => 0,
  };
}

typedef WebDavFileDigest = ({int length, String sha256Hex, String? etag});

class WebDavHttpResponse {
  const WebDavHttpResponse({
    required this.statusCode,
    this.headers = const {},
    this.body = const [],
    this.digest,
  });

  final int statusCode;
  final Map<String, String> headers;
  final List<int> body;
  final ({int length, String sha256Hex})? digest;

  String? header(String name) {
    final normalized = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == normalized) return entry.value;
    }
    return null;
  }
}

const _tooLarge = WebDavException(
  WebDavErrorCode.invalidData,
  'The WebDAV response exceeds the size limit.',
);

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
    final headers = {
      for (final key in [HttpHeaders.etagHeader, HttpHeaders.locationHeader])
        if (response.headers[key] case final values?) key: values.join(', '),
    };
    final status = response.statusCode;
    final limit = request._responseLimit(status);
    if (limit == 0) {
      // The per-request client is force-closed in send(). Never wait for
      // an error page, redirect, or an unused successful response body.
      return WebDavHttpResponse(statusCode: status, headers: headers);
    }
    if (response.contentLength > limit) throw _tooLarge;
    var length = 0;
    final chunks = response.map((chunk) {
      // HttpClient may have transparently decompressed this chunk.
      length += chunk.length;
      if (length > limit) throw _tooLarge;
      return chunk;
    });
    if (request.digestOnly) {
      final digest = await sha256.bind(chunks).single;
      return WebDavHttpResponse(
        statusCode: status,
        headers: headers,
        digest: (length: length, sha256Hex: digest.toString()),
      );
    }
    final body = BytesBuilder(copy: false);
    await chunks.forEach(body.add);
    return WebDavHttpResponse(
      statusCode: status,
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

  static const maxFileBytes = 16 * 1024 * 1024;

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
    _requireStatus(response.statusCode, const {200, 207, 404});
    if (response.statusCode == 404 || response.body.isEmpty) return;
    // A 207 is only the envelope. A failed Depth: 0 response must not
    // make the caller persist credentials as if the probe had succeeded.
    final resources = _resources(response);
    if (resources.isEmpty) throw _invalidData;
    for (final resource in resources) {
      _checkCollectionStatus(resource);
    }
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
      _requireStatus(response.statusCode, const {200, 201, 204, 301, 405});
      final location = response.header('Location');
      if (response.statusCode == 301 && location != null) {
        final redirect = Uri.tryParse(location);
        if (redirect == null) _throwStatus(301);
        final destination = directory.resolveUri(redirect);
        if (!_isLocalResource(directory, destination) ||
            !_sameCollectionPath(directory, destination)) {
          _throwStatus(301);
        }
      }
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
    final etag = _entityTag(response);
    if (response.statusCode == 304) {
      if (ifNoneMatch == null ||
          (etag == null && response.header('ETag') != null) ||
          (etag != null &&
              _singleTag.hasMatch(ifNoneMatch) &&
              _opaqueTag(etag) != _opaqueTag(ifNoneMatch))) {
        throw const WebDavException(
          WebDavErrorCode.invalidData,
          'The WebDAV server returned an unexpected Not Modified response.',
          statusCode: 304,
        );
      }
      return WebDavGetResult(etag: etag ?? ifNoneMatch, notModified: true);
    }
    _requireStatus(response.statusCode, const {200});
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
    _requireStatus(response.statusCode, const {200, 201, 204});
    return _entityTag(response);
  }

  /// Unconditional verification GET. The IO transport never retains its body.
  Future<WebDavFileDigest?> getFileDigest(
    WebDavCredentials creds,
    String relativeFile,
  ) async {
    // Existing custom clients can supply files by overriding getFile without
    // a transport. Never bypass their implementation with a direct IO request.
    if (runtimeType != WebDavClient) {
      final file = await getFile(creds, relativeFile);
      if (file == null) return null;
      if (file.notModified) throw _invalidData;
      if (file.bytes.length > maxFileBytes) throw _tooLarge;
      return (
        length: file.bytes.length,
        sha256Hex: sha256.convert(file.bytes).toString(),
        etag: file.etag,
      );
    }
    final response = await _send(
      creds,
      'GET',
      _fileUri(creds, relativeFile),
      digestOnly: true,
    );
    if (response.statusCode == 404) return null;
    _requireStatus(response.statusCode, const {200});
    return (
      length: response.digest?.length ?? response.body.length,
      sha256Hex:
          response.digest?.sha256Hex ??
          sha256.convert(response.body).toString(),
      etag: _entityTag(response),
    );
  }

  Future<void> deleteFile(WebDavCredentials creds, String relativeFile) async {
    final response = await _send(
      creds,
      'DELETE',
      _fileUri(creds, relativeFile),
    );
    _requireStatus(response.statusCode, const {200, 204, 404});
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
    _requireStatus(response.statusCode, const {200, 207});
    final entries = <String, WebDavDirectoryEntry>{};
    for (final resource in _resources(response)) {
      final href = _child(resource, 'href')?.innerText.trim();
      if (href == null || href.isEmpty) continue;
      try {
        final uri = directory.resolve(href);
        if (!_isLocalResource(directory, uri)) continue;
        if (_sameCollectionPath(directory, uri)) {
          _checkCollectionStatus(resource);
          continue;
        }
        final entry = _directoryEntry(resource, directory, uri);
        if (entry == null) continue;
        // Retention counts distinct files. If aliases disagree on type,
        // never offer a possible collection for snapshot deletion.
        if (entry.isDirectory || !entries.containsKey(entry.fileName)) {
          entries[entry.fileName] = entry;
        }
      } on FormatException {
        throw _invalidData;
      } on ArgumentError {
        throw _invalidData;
      }
    }
    return entries.values.toList();
  }

  List<XmlElement> _resources(WebDavHttpResponse response) {
    try {
      final doc = XmlDocument.parse(utf8.decode(response.body));
      final root = doc.rootElement;
      if (doc.doctypeElement != null || _localName(root) != 'multistatus') {
        throw _invalidData;
      }
      return root.childElements
          .where((node) => _localName(node) == 'response')
          .toList();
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
      // Uri.decodeComponent accepts escaped bytes only alongside ASCII.
      // Leave existing escapes intact for the model's traversal checks.
      final path = relativePath.replaceAllMapped(
        RegExp(r'[^\x00-\x7f]+'),
        (match) => Uri.encodeComponent(match[0]!),
      );
      return creds.config.resolvePath(path, directory: directory);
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
    bool digestOnly = false,
  }) async {
    final username = creds.config.username;
    final token = base64Encode(utf8.encode('$username:${creds.password}'));
    final request = WebDavHttpRequest(
      method: method,
      uri: uri,
      headers: {'Authorization': 'Basic $token', ...headers},
      body: body,
      digestOnly: digestOnly,
    );
    final WebDavHttpResponse response;
    try {
      response = await _transport.send(request);
    } catch (error) {
      if (identical(error, _tooLarge)) rethrow;
      // Transport failures can contain request headers or other secrets.
      throw const WebDavException(
        WebDavErrorCode.networkError,
        'Could not reach the WebDAV server.',
      );
    }
    // Enforce the same contract on injected transports before parsing.
    final limit = request._responseLimit(response.statusCode);
    if (limit > 0) {
      final declared = int.tryParse(
        response.header(HttpHeaders.contentLengthHeader) ?? '0',
      );
      final hashed = response.digest?.length ?? 0;
      if (declared == null ||
          declared < 0 ||
          declared > limit ||
          response.body.length > limit ||
          hashed < 0 ||
          hashed > limit) {
        throw _tooLarge;
      }
    }
    return response;
  }

  void _checkCollectionStatus(XmlElement resource) {
    final status = _davStatus(resource);
    if (status != null && !_successful(status) && status != 404) {
      _throwStatus(status);
    }
    int? failure;
    for (final part in resource.childElements) {
      if (_localName(part) != 'propstat') continue;
      final code = _davStatus(part);
      // Some servers do not implement every requested property.
      if (_successful(code)) return;
      if (code != 404) failure ??= code;
    }
    if (failure != null) _throwStatus(failure);
  }

  void _requireStatus(int status, Set<int> accepted) {
    if (accepted.contains(status)) return;
    _throwStatus(status);
  }

  Never _throwStatus(int status) {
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

// A response ETag denotes one representation. Replaying a joined header as
// If-Match would allow *any* of the listed versions to be overwritten.
final _singleTag = RegExp(r'^(?:W/)?"[\x21\x23-\x7e\x80-\xff]*"$');

String _opaqueTag(String value) =>
    value.startsWith('W/') ? value.substring(2) : value;

String? _entityTag(WebDavHttpResponse response) {
  final values = response.headers.entries.where(
    (entry) => entry.key.toLowerCase() == 'etag',
  );
  if (values.length != 1) return null;
  final value = values.single.value.trim();
  if (_singleTag.hasMatch(value)) return value;
  // Preserve legacy servers' unquoted, single-token validators.
  if (value.isEmpty ||
      value == '*' ||
      value.toLowerCase().startsWith('w/') ||
      value.contains(RegExp(r'[\x00-\x20",\x7f]'))) {
    return null;
  }
  return value;
}

bool _isLocalResource(Uri directory, Uri uri) =>
    uri.hasAuthority &&
    uri.scheme == directory.scheme &&
    uri.host == directory.host &&
    uri.port == directory.port &&
    uri.userInfo.isEmpty &&
    !uri.hasQuery &&
    !uri.hasFragment;

bool _sameCollectionPath(Uri directory, Uri uri) {
  // Compare segments so a literal '+' and its encoded form agree without
  // allowing an escaped slash to become a path separator.
  try {
    return uri
            .replace(
              pathSegments: [
                ...uri.pathSegments,
                if (!uri.path.endsWith('/')) '',
              ],
            )
            .path ==
        directory.path;
  } on FormatException {
    throw WebDavClient._invalidData;
  }
}

final _statusLine = RegExp(
  r'^(?:HTTP/\d+(?:\.\d+)?\s+)?([1-5]\d\d)(?:\s|$)',
  caseSensitive: false,
);

int? _davStatus(XmlElement element) {
  final status = _child(element, 'status')?.innerText.trim();
  if (status == null) return null;
  final match = _statusLine.firstMatch(status);
  if (match == null) throw WebDavClient._invalidData;
  return int.parse(match[1]!);
}

bool _successful(int? code) => code == null || (code >= 200 && code < 300);

WebDavDirectoryEntry? _directoryEntry(
  XmlElement response,
  Uri directory,
  Uri uri,
) {
  if (!_successful(_davStatus(response))) return null;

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

  final properties = [response];
  var hasPropstat = false;
  var failedType = false;
  for (final part in response.childElements) {
    if (_localName(part) != 'propstat') continue;
    hasPropstat = true;
    final prop = _child(part, 'prop');
    if (prop == null) continue;
    if (_successful(_davStatus(part))) {
      properties.add(prop);
    } else if (_child(prop, 'resourcetype') != null) {
      failedType = true;
    }
  }
  if (hasPropstat && properties.length == 1) return null;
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
  if (failedType && kind == null && !uri.path.endsWith('/')) return null;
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
