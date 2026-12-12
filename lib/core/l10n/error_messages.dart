import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:orbit/l10n/app_localizations.dart';

/// Short reasons for operation-specific messages. Native exception strings
/// can include file paths, SQL statements or authenticated URLs.
extension LocalizedErrorMessages on AppLocalizations {
  String errorDetail(Object? error) => switch (error) {
    TimeoutException() => errorTimeout,
    SocketException() || HttpException() || TlsException() => errorConnection,
    PathAccessException() => errorPermission,
    FileSystemException() => errorFileAccess,
    FormatException() => errorInvalidData,
    PlatformException(
      code: 'permission_denied' || 'access_denied' || 'denied',
    ) =>
      errorPermission,
    _ => errorRetry,
  };
}
